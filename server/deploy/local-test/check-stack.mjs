// Aşama 6.2 yerel doğrulama istemcisi: gerçek Caddy kapsayıcısı üzerinden HTTPS/WSS.
//
// TLS doğrulaması HİÇBİR yerde kapatılmaz. Yalnızca bu istemci, Caddy'nin yerel test
// kök sertifikasına (--ca) güvenir; sistem güven deposu ve hosts dosyası değişmez.
// "denge.test" adı yalnızca bu süreçte --connect hedefine çözülür (TLS adı yine denge.test).
//
//   node deploy/local-test/check-stack.mjs --ca deploy/local-test/out/caddy-local-root.crt \
//     --connect 127.0.0.1 --https-port 28443 --http-port 28480 --scenarios tls,game,spoof
//
// Senaryolar:
//   tls          HTTPS /health, sertifika ayrıntıları, CA'sız ve yanlış adla bağlantının reddi,
//                404/405/426 yanıtları, güvenlik başlıkları, HTTP → HTTPS yönlendirmesi, CA'sız WSS reddi
//   game         iki WSS istemcisi: oda kurma, katılma, hazır, başlatma, snapshot akışı
//   spoof        her denemede farklı sahte X-Real-IP / X-Forwarded-For / Forwarded (çok satırlı dahil);
//                bu süreçteki toplam kabul 30'da durmalı (31. → 429)
//   own-burst    bu istemcinin IP'si kendi kotasıyla: 30 kabul, 31. → 429
//   direct-blocked   --direct-host:--direct-port arka uca doğrudan erişim denemesi BAŞARISIZ olmalı
//   direct-spoof     arka uca doğrudan (Caddy olmadan) sahte X-Real-IP ile 31 bağlantı: 31. → 429
import dns from 'node:dns';
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import { readFileSync } from 'node:fs';
import { parseArgs } from 'node:util';

import WebSocket from 'ws';

const { values: opt } = parseArgs({
  options: {
    domain: { type: 'string', default: 'denge.test' },
    connect: { type: 'string', default: '127.0.0.1' },
    'https-port': { type: 'string', default: '28443' },
    'http-port': { type: 'string', default: '' },
    ca: { type: 'string' },
    scenarios: { type: 'string', default: 'tls,game,spoof' },
    'direct-host': { type: 'string', default: 'denge-server' },
    'direct-port': { type: 'string', default: '8080' },
    label: { type: 'string', default: '' },
  },
});
const DOMAIN = opt.domain;
const HTTPS_PORT = Number(opt['https-port']);
const HTTP_PORT = opt['http-port'] === '' ? null : Number(opt['http-port']);
const CA = opt.ca === undefined ? undefined : [readFileSync(opt.ca, 'utf8')];
const scenarios = new Set(opt.scenarios.split(','));
const WSS_URL = `wss://${DOMAIN}:${HTTPS_PORT}/ws`;
const prefix = opt.label === '' ? '' : `[${opt.label}] `;

let failures = 0;
const check = (ok, label) => {
  console.log(`${prefix}${ok ? 'GEÇTİ ' : 'KALDI '} ${label}`);
  if (!ok) failures++;
};
const info = (text) => console.log(`${prefix}BİLGİ  ${text}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** Test alan adları (denge.test, baska.test) --connect hedefine çözülür; diğer adlar normal DNS. */
const lookup = (hostname, options, callback) => {
  const target = hostname.endsWith('.test') ? opt.connect : hostname;
  dns.lookup(target, options, callback);
};

/**
 * HTTPS isteği; TLS doğrulaması her zaman açık. testCa=false iken yalnızca sistemin varsayılan
 * kök sertifikalarına güvenilir (test CA'sı verilmez). Yanıt veya hata nesnesi döner.
 */
function httpsRequest(path, { method = 'GET', testCa = true, host = DOMAIN } = {}) {
  return new Promise((resolve) => {
    const req = https.request(
      { host, port: HTTPS_PORT, path, method, ca: testCa ? CA : undefined, lookup, agent: false, timeout: 5000 },
      (res) => {
        const socket = res.socket;
        const tls = { protocol: socket.getProtocol?.(), cipher: socket.getCipher?.()?.name, cert: socket.getPeerCertificate?.(true) };
        let body = '';
        res.setEncoding('utf8');
        res.on('data', (d) => (body += d));
        res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body, tls }));
      },
    );
    req.on('timeout', () => req.destroy(new Error('zaman aşımı')));
    req.on('error', (error) => resolve({ error }));
    req.end();
  });
}

class Client {
  constructor(ws) {
    this.ws = ws;
    this.queue = [];
    this.waiters = [];
    this.snapshots = [];
    this.n = 0;
    ws.on('message', (data) => {
      const m = JSON.parse(data.toString());
      if (m.type === 'game_snapshot') this.snapshots.push({ at: Date.now(), ...m.payload });
      const i = this.waiters.findIndex((w) => w.match(m));
      if (i >= 0) this.waiters.splice(i, 1)[0].resolve(m);
      else if (m.type !== 'game_snapshot') this.queue.push(m);
    });
  }
  next(match, timeoutMs = 5000) {
    const fn = typeof match === 'string' ? (m) => m.type === match : match;
    const qi = this.queue.findIndex(fn);
    if (qi >= 0) return Promise.resolve(this.queue.splice(qi, 1)[0]);
    return new Promise((resolve, reject) => {
      const w = { match: fn, resolve };
      this.waiters.push(w);
      setTimeout(() => {
        const k = this.waiters.indexOf(w);
        if (k >= 0) {
          this.waiters.splice(k, 1);
          reject(new Error(`zaman aşımı: ${typeof match === 'string' ? match : 'eşleşme'}`));
        }
      }, timeoutMs);
    });
  }
  request(type, payload = {}) {
    const requestId = `q${++this.n}`;
    this.ws.send(JSON.stringify({ v: 1, type, requestId, payload }));
    return this.next((m) => m.requestId === requestId);
  }
  send(type, payload) {
    this.ws.send(JSON.stringify({ v: 1, type, requestId: `q${++this.n}`, payload }));
  }
}

const opened = [];
let acceptedUpgrades = 0;
/** WebSocket bağlantısı: { ok, client } veya { ok: false, status | error }. */
function open(url, { headers, testCa = true } = {}) {
  return new Promise((resolve) => {
    const ws = new WebSocket(url, { perMessageDeflate: false, headers, ca: testCa ? CA : undefined, lookup, handshakeTimeout: 5000 });
    const client = new Client(ws);
    let settled = false;
    const done = (value) => {
      if (!settled) {
        settled = true;
        resolve(value);
      }
    };
    ws.on('error', (error) => done({ ok: false, error }));
    ws.once('unexpected-response', (req, res) => {
      res.resume();
      req.destroy();
      done({ ok: false, status: res.statusCode });
    });
    ws.once('open', () => {
      opened.push(ws);
      acceptedUpgrades++;
      client.next('welcome').then(() => done({ ok: true, client }), (error) => done({ ok: false, error }));
    });
  });
}
const closeAll = async () => {
  for (const ws of opened.splice(0)) ws.terminate();
  await sleep(150);
};
const isCertError = (error) =>
  /CERT|SELF_SIGNED|UNABLE_TO|certificate|altname|ERR_TLS/i.test(`${error?.code ?? ''} ${error?.message ?? ''}`);

/** Her denemede farklı sahte IP başlıkları; ilk reddedilene kadar (en fazla max) bağlanır. */
async function burst(url, max, makeHeaders) {
  let firstRejection = null;
  let accepted = 0;
  for (let i = 0; i < max && firstRejection === null; i++) {
    const r = await open(url, { headers: makeHeaders?.(i) });
    if (r.ok) accepted++;
    else firstRejection = { attempt: i + 1, status: r.status ?? r.error?.code ?? r.error?.message };
  }
  return { accepted, firstRejection };
}
const spoofHeaders = (i) => ({
  'X-Real-IP': i % 3 === 0 ? [`198.51.100.${i}`, `203.0.113.${i}`] : `198.51.100.${i}`,
  'X-Forwarded-For': `203.0.113.${i}, 192.0.2.${i}`,
  Forwarded: `for=192.0.2.${i}`,
});

try {
  if (scenarios.has('tls')) {
    info(`TLS: https://${DOMAIN}:${HTTPS_PORT} → ${opt.connect} (TLS adı ${DOMAIN}, yalnızca --ca güvenilir)`);
    const health = await httpsRequest('/health');
    if (health.error) check(false, `HTTPS /health: ${health.error.code ?? health.error.message}`);
    else {
      const cert = health.tls.cert;
      check(health.status === 200 && JSON.parse(health.body).status === 'ok', `HTTPS /health → ${health.status} ${health.body}`);
      info(`TLS ${health.tls.protocol}, ${health.tls.cipher}; sertifika CN=${cert.subject?.CN ?? '-'} SAN=${cert.subjectaltname}; veren=${cert.issuer?.CN}; geçerlilik sonu ${cert.valid_to}`);
      info(`SERTİFİKA_PARMAK_İZİ=${cert.fingerprint256}`);
      info(`KÖK=${cert.issuerCertificate?.issuerCertificate?.subject?.CN ?? cert.issuerCertificate?.subject?.CN}`);
      check(/DNS:denge\.test/.test(cert.subjectaltname ?? '') || cert.subjectaltname?.includes(`DNS:${DOMAIN}`), 'sertifika alan adını kapsıyor');
      check(health.headers['strict-transport-security'] === 'max-age=31536000' && health.headers['x-content-type-options'] === 'nosniff' && health.headers.server === undefined, `güvenlik başlıkları: HSTS=${health.headers['strict-transport-security']}, nosniff, Server başlığı ${health.headers.server === undefined ? 'yok' : health.headers.server}`);
    }
    const noCa = await httpsRequest('/health', { testCa: false });
    check(noCa.error !== undefined && isCertError(noCa.error), `CA verilmeden HTTPS reddedildi: ${noCa.error?.code ?? `durum ${noCa.status}`}`);
    const wrongName = await httpsRequest('/health', { host: 'baska.test' });
    check(wrongName.error !== undefined, `yanlış ad (baska.test) reddedildi: ${wrongName.error?.code ?? wrongName.error?.message ?? `durum ${wrongName.status}`}`);
    const other = await httpsRequest('/admin');
    const root = await httpsRequest('/');
    const post = await httpsRequest('/health', { method: 'POST' });
    const plainWs = await httpsRequest('/ws');
    check(other.status === 404 && root.status === 404, `bilinmeyen yollar Caddy'de 404 (/admin=${other.status}, /=${root.status})`);
    check(post.status === 405 && plainWs.status === 426, `/health POST=${post.status}, yükseltmesiz /ws=${plainWs.status} (arka uçtan)`);
    if (HTTP_PORT !== null) {
      const redirect = await new Promise((resolve) => {
        const req = http.request({ host: DOMAIN, port: HTTP_PORT, path: '/health', lookup, agent: false, timeout: 5000 }, (res) => {
          res.resume();
          resolve({ status: res.statusCode, location: res.headers.location });
        });
        req.on('error', (error) => resolve({ error }));
        req.end();
      });
      check(redirect.status === 308 && redirect.location === `https://${DOMAIN}/health`, `HTTP → HTTPS: ${redirect.status} ${redirect.location} (arka uca düz HTTP ulaşmaz)`);
    }
    const wssNoCa = await open(WSS_URL, { testCa: false });
    check(!wssNoCa.ok && isCertError(wssNoCa.error), `CA verilmeden WSS reddedildi: ${wssNoCa.error?.code ?? wssNoCa.status}`);
  }

  if (scenarios.has('game')) {
    info(`WSS oyun akışı: ${WSS_URL}`);
    const a = (await open(WSS_URL)).client;
    const b = (await open(WSS_URL)).client;
    check(a !== undefined && b !== undefined, 'iki WSS istemcisi bağlandı (welcome alındı)');
    const created = await a.request('create_room', { levelId: 'level-01' });
    const code = created.payload.room.roomCode;
    const joined = await b.request('join_room', { roomCode: code });
    const full = await a.next((m) => m.type === 'room_state' && m.payload.room.playerCount === 2);
    check(created.type === 'room_created' && joined.type === 'room_joined' && full.payload.room.status === 'full', `oda ${code} kuruldu, misafir katıldı`);
    await a.request('set_ready', { roomCode: code, ready: true });
    const ready = await b.request('set_ready', { roomCode: code, ready: true });
    check(ready.payload.game.ready.X && ready.payload.game.ready.Y, 'iki oyuncu hazır');
    const started = await a.request('start_game', { roomCode: code });
    const startedB = await b.next('game_started');
    const roundId = started.payload.roundId;
    check(started.type === 'game_started' && startedB.payload.roundId === roundId, `oyun başladı (tur ${roundId.slice(0, 8)}…)`);
    let seq = 0;
    const timer = setInterval(() => {
      seq++;
      a.send('input', { roomCode: code, roundId, seq, value: 0.25 });
      b.send('input', { roomCode: code, roundId, seq, value: 0.35 });
    }, 33);
    await sleep(5000);
    clearInterval(timer);
    const sa = a.snapshots.filter((s) => s.roundId === roundId);
    const sb = b.snapshots.filter((s) => s.roundId === roundId);
    const hz = (sa.length - 1) / ((sa.at(-1).at - sa[0].at) / 1000);
    const last = sa.at(-1);
    const phases = [...new Set(sa.map((s) => s.phase))];
    const seqA = new Set(sa.map((s) => s.seq));
    info(`snapshot: A=${sa.length}, B=${sb.length} (~${hz.toFixed(1)} Hz), evreler ${phases.join('→')}, top=(${last.ball.x.toFixed(1)}, ${last.ball.y.toFixed(1)})`);
    check(phases.includes('countdown') && phases.includes('playing') && hz > 25 && hz < 35, 'geri sayım → oynanış, ~30 Hz');
    check(last.controls.x.valid && last.controls.y.valid && last.controls.x.value === 0.25 && last.controls.y.value === 0.35, 'iki oyuncunun girdisi geçerli (X=0,25, Y=0,35)');
    check(sb.filter((s) => seqA.has(s.seq)).length >= sb.length - 2, 'iki istemci aynı snapshot dizisini aldı');
    const errors = [...a.queue, ...b.queue].filter((m) => m.type === 'error');
    check(errors.length === 0, `hata mesajı yok (${errors.length})`);
    await a.request('leave_room', { roomCode: code });
    await closeAll();
  }

  if (scenarios.has('spoof')) {
    const before = acceptedUpgrades;
    const r = await burst(WSS_URL, 40, spoofHeaders);
    info(`sahte başlıklarla: bu denemede ${r.accepted} kabul (öncesinde bu süreçte ${before}), ilk ret ${r.firstRejection?.attempt}. denemede: ${r.firstRejection?.status}`);
    check(before + r.accepted === 30 && r.firstRejection?.status === 429, `aynı istemci her denemede farklı sahte IP gönderse de toplam 30 bağlantıda durdu (31. → 429)`);
    await closeAll();
  }

  if (scenarios.has('own-burst')) {
    const r = await burst(WSS_URL, 40, spoofHeaders);
    check(r.accepted === 30 && r.firstRejection?.status === 429, `bu istemcinin IP'si kendi kotasında: ${r.accepted} kabul, ${r.firstRejection?.attempt}. deneme ${r.firstRejection?.status}`);
    await closeAll();
  }

  if (scenarios.has('direct-blocked')) {
    const host = opt['direct-host'];
    const port = Number(opt['direct-port']);
    // Önce ad çözümü ayrı raporlanır (DNS'in yavaş NXDOMAIN'i bağlantı zaman aşımıyla karışmasın).
    const resolved = net.isIP(host)
      ? { address: host }
      : await new Promise((resolve) => dns.lookup(host, (error, address) => resolve(error ? { error: error.code } : { address })));
    if (resolved.error !== undefined) info(`${host} adı çözülemedi: ${resolved.error}`);
    const outcome = resolved.error !== undefined ? `ad çözülemedi (${resolved.error})` : await new Promise((resolve) => {
      const socket = net.connect({ host: resolved.address, port, timeout: 3000 });
      socket.once('connect', () => {
        socket.destroy();
        resolve('BAĞLANDI');
      });
      socket.once('timeout', () => {
        socket.destroy();
        resolve('zaman aşımı (yol yok)');
      });
      socket.once('error', (error) => resolve(error.code ?? error.message));
    });
    check(outcome !== 'BAĞLANDI', `arka uca doğrudan TCP ${host}:${port} → ${outcome}`);
  }

  if (scenarios.has('direct-spoof')) {
    const url = `ws://${opt['direct-host']}:${opt['direct-port']}/ws`;
    const r = await burst(url, 40, spoofHeaders);
    check(r.accepted === 30 && r.firstRejection?.status === 429, `Caddy olmadan ${url}: sahte X-Real-IP güvenilmedi, ${r.accepted} kabul, ${r.firstRejection?.attempt}. deneme ${r.firstRejection?.status}`);
    await closeAll();
  }
} catch (error) {
  failures++;
  console.log(`${prefix}KALDI  beklenmeyen hata: ${error.stack ?? error}`);
} finally {
  await closeAll();
}
console.log(`${prefix}SONUÇ: ${failures === 0 ? 'tüm kontroller geçti' : `${failures} kontrol kaldı`}`);
process.exit(failures === 0 ? 0 : 1);
