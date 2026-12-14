// Oda oturumu kurtarma ve yeniden bağlanma — Aşama 3.4A.
// Gerçek ws istemcileri; sahte monoton saat, elle oyun döngüsü ve elle bakım
// turu (manualMaintenance) ile zaman sınırları deterministiktir.

import assert from 'node:assert/strict';
import { describe, test, type TestContext } from 'node:test';

import { fixtureInputs } from '../game/fixtureInputs.js';
import { TestClient, startTestServer, type Msg, type TestServer } from './testClient.js';

const T = { timeout: 30_000 };
const STEP = 1000 / 60;
const GRACE = 30_000;
const LIMITS = {
  messagesPerSecond: 100_000,
  messageBurst: 100_000,
  totalMessagesPerSecond: 100_000,
  totalMessageBurst: 100_000,
  inputMessagesPerSecond: 100_000,
  inputMessageBurst: 100_000,
  errorResponsesPerSecond: 100_000,
  errorResponseBurst: 100_000,
  roomActionLimit: 1000,
  ipRoomActionLimit: 1000,
};

interface Game {
  readonly ctx: TestServer;
  readonly clock: { now: number };
  steps(n: number): void;
  advance(ms: number): void;
}

async function gameServer(t: TestContext): Promise<Game> {
  const clock = { now: 0 };
  const ctx = await startTestServer(t, { manualGameLoop: true, manualMaintenance: true, clock: () => clock.now, ...LIMITS });
  return {
    ctx,
    clock,
    steps(n) {
      for (let i = 0; i < n; i++) {
        clock.now += STEP;
        ctx.server.runGameLoop();
      }
    },
    advance(ms) {
      clock.now += ms;
      ctx.server.runMaintenance();
    },
  };
}

interface Room {
  a: TestClient;
  b: TestClient;
  code: string;
  tokenA: string;
  tokenB: string;
}

async function readyRoom(g: Game, levelId?: string): Promise<Room> {
  const a = await g.ctx.connect();
  const b = await g.ctx.connect();
  const created = await a.request('create_room', levelId === undefined ? {} : { levelId });
  const code = created.payload.room.roomCode as string;
  const joined = await b.request('join_room', { roomCode: code });
  await a.event('room_state');
  await b.request('set_ready', { roomCode: code, ready: true });
  await a.event('room_state');
  await a.request('set_ready', { roomCode: code, ready: true });
  await b.event('room_state');
  return { a, b, code, tokenA: created.payload.resumeToken as string, tokenB: joined.payload.resumeToken as string };
}

const snaps = (c: TestClient): Msg[] => c.drain((m) => m.type === 'game_snapshot');

async function startPlaying(g: Game, r: Room): Promise<string> {
  const started = await r.a.request('start_game', { roomCode: r.code });
  await r.b.event('game_started');
  g.steps(180);
  await r.a.barrier();
  await r.b.barrier();
  snaps(r.a);
  snaps(r.b);
  return started.payload.roundId as string;
}

class Inputs {
  readonly #seq = new Map<TestClient, number>();
  constructor(readonly code: string, readonly roundId: string) {}
  send(c: TestClient, value: number | null, seq?: number): void {
    const s = seq ?? this.#seq.get(c) ?? 0;
    this.#seq.set(c, s + 1);
    c.send({ v: 1, type: 'input', requestId: `in${s}`, payload: { roomCode: this.code, roundId: this.roundId, seq: s, value } });
  }
}

async function resume(g: Game, code: string, token: string, options = {}): Promise<{ c: TestClient; res: Msg }> {
  const c = await g.ctx.connect(options);
  const res = await c.request('resume_room', { roomCode: code, resumeToken: token });
  return { c, res };
}

describe('yeniden bağlanma', () => {
  test('misafir oyunda kopar: top durur, fizik donar; 30 sn içinde döner, aynı oda/kimlik/rol/tur ve konum', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    const inputs = new Inputs(r.code, roundId);
    for (let i = 0; i < 3; i++) {
      inputs.send(r.a, 1);
      inputs.send(r.b, 0);
      await r.a.barrier();
      await r.b.barrier();
      g.steps(12);
    }
    await r.a.barrier();
    const moving = snaps(r.a).at(-1)!.payload;
    assert.ok(moving.ball.vx > 0);

    r.b.ws.terminate();
    assert.deepEqual((await r.a.event('player_disconnected')).payload, { roomCode: r.code, playerId: r.b.playerId, role: 'Y', reconnectWindowMs: GRACE });
    const presence = await r.a.event('room_state');
    assert.deepEqual(presence.payload.presence, { X: 'online', Y: 'reconnecting' });
    const paused = (await r.a.event('game_snapshot')).payload;
    assert.equal(paused.paused, true);
    assert.equal(paused.phase, 'playing');
    assert.equal(paused.ball.vx, 0);
    assert.equal(paused.ball.vy, 0);
    assert.equal(paused.controls.x.valid, false, 'eski girdiler geçersiz');
    await g.ctx.serverClosed(r.b.playerId);

    // Fizik ve snapshot yayını donar; ev sahibinin girdileri yok sayılır.
    const ignoredBefore = g.ctx.server.diagnostics().inputs.ignored;
    inputs.send(r.a, 1);
    await r.a.barrier();
    g.advance(10_000);
    g.steps(300);
    await r.a.barrier();
    assert.equal(snaps(r.a).length, 0, 'duraklamada snapshot yok');
    assert.equal(g.ctx.server.diagnostics().activeGames, 0, 'oturum döngüde değil');
    assert.equal(g.ctx.server.diagnostics().inputs.ignored, ignoredBefore + 1);

    const { c: b2, res } = await resume(g, r.code, r.tokenB);
    assert.equal(res.type, 'room_resumed');
    const p = res.payload;
    assert.equal(p.playerId, r.b.playerId, 'aynı oyuncu kimliği');
    assert.equal(p.role, 'Y');
    assert.equal(p.room.roomCode, r.code);
    assert.equal(p.room.levelId, 'level-01');
    assert.deepEqual(p.presence, { X: 'online', Y: 'online' });
    assert.equal(p.round.roundId, roundId, 'aynı tur');
    assert.equal(p.round.level.walls.length, 3, 'geometri yeniden gönderildi');
    assert.deepEqual([p.round.snapshot.ball.x, p.round.snapshot.ball.y], [paused.ball.x, paused.ball.y], 'aynı top konumu');
    assert.equal(p.round.snapshot.tick, paused.tick, 'tick donuktu');
    assert.equal(p.round.snapshot.paused, false);
    assert.match(p.resumeToken, /^[A-Za-z0-9_-]{43}$/);
    // Aşama 3.4A.1 (gerekçeli güncelleme): token artık dönüşte yenilenmez; yanıt
    // mevcut geçerli token'ı döndürür (kaybolan yanıtta istemci elindekiyle dönebilsin).
    // Karşılaştırma başarısızlıkta token değerini yazdırmaz.
    assert.ok(p.resumeToken === r.tokenB, 'token sabit');

    assert.deepEqual((await r.a.event('player_reconnected')).payload, { roomCode: r.code, playerId: r.b.playerId, role: 'Y' });
    assert.deepEqual((await r.a.event('room_state')).payload.presence, { X: 'online', Y: 'online' });
    assert.equal((await r.a.event('game_snapshot')).payload.paused, false);

    // Eski girdiler kullanılmaz: yeni girdi gelene kadar top hareketsiz.
    g.steps(30);
    await r.a.barrier();
    assert.equal(snaps(r.a).at(-1)!.payload.ball.x, paused.ball.x);
    inputs.send(r.a, 1);
    await r.a.barrier();
    g.steps(10);
    await r.a.barrier();
    assert.equal(snaps(r.a).at(-1)!.payload.ball.x, paused.ball.x, 'yalnız X yetmez');
    // Yeni bağlantı seq'e 0'dan başlayabilir; X'in eski seq'i reddedilir.
    inputs.send(b2, 0, 0);
    inputs.send(r.a, 1);
    const stale = await r.a.request('input', { roomCode: r.code, roundId, seq: 0, value: 1 });
    assert.equal(stale.payload.code, 'STALE_INPUT');
    await b2.barrier();
    g.steps(10);
    await r.a.barrier();
    assert.ok(snaps(r.a).at(-1)!.payload.ball.x > paused.ball.x, 'iki yeni girdiyle oyun sürdü');

    // Aşama 3.4A.1 (gerekçeli güncelleme): önceden "eski token RESUME_FAILED"
    // bekleniyordu. Token artık sabit; sağlıklı b2 varken aynı token ile devralma
    // SESSION_ACTIVE alır, b2 yoklamaya yanıt verir ve oyunda kalır.
    const pinged = new Promise((resolve) => b2.ws.once('ping', resolve));
    const takeover = await resume(g, r.code, r.tokenB);
    assert.equal(takeover.res.payload.code, 'SESSION_ACTIVE');
    await pinged;
    await b2.barrier();
    g.advance(3_000);
    assert.deepEqual([g.ctx.server.diagnostics().reconnect.probesActive, g.ctx.server.diagnostics().reconnect.probeTerminations], [0, 0]);
    g.steps(5);
    await b2.barrier();
    assert.ok(snaps(b2).length > 0, 'sağlıklı bağlantı oyunda');
  });

  test('ev sahibi lobide kopar ve döner: hazır durumu sıfırlanır, rol X korunur', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    r.a.ws.terminate();
    await r.b.event('player_disconnected');
    const state = await r.b.event('room_state');
    assert.deepEqual(state.payload.game.ready, { X: false, Y: true });
    assert.equal(state.payload.room.host.playerId, r.a.playerId, 'yer korunuyor');
    await g.ctx.serverClosed(r.a.playerId);
    const { res } = await resume(g, r.code, r.tokenA);
    assert.equal(res.payload.role, 'X');
    assert.equal(res.payload.room.host.isHost, true);
    assert.equal(res.payload.round, null);
    assert.deepEqual(res.payload.game.ready, { X: false, Y: true });
    assert.equal((await r.b.event('player_reconnected')).payload.role, 'X');
  });

  test('yanlış, başka odaya ait, süresi dolmuş token ve yalnız oda kodu reddedilir', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const other = await readyRoom(g);
    r.b.ws.terminate();
    await r.a.event('player_disconnected');
    await g.ctx.serverClosed(r.b.playerId);

    const c = await g.ctx.connect();
    const wrong = await c.request('resume_room', { roomCode: r.code, resumeToken: 'A'.repeat(43) });
    assert.equal(wrong.payload.code, 'RESUME_FAILED');
    const foreign = await c.request('resume_room', { roomCode: r.code, resumeToken: other.tokenB });
    assert.equal(foreign.payload.code, 'RESUME_FAILED', 'başka odanın token’ı');
    const noToken = await c.request('resume_room', { roomCode: r.code });
    assert.equal(noToken.payload.code, 'INVALID_MESSAGE', 'oda kodu tek başına yetmez');
    assert.equal(JSON.stringify(noToken).includes(other.tokenB), false);
    const join = await c.request('join_room', { roomCode: r.code });
    assert.equal(join.payload.code, 'ROOM_FULL', 'kopan oyuncunun yerine üçüncü oyuncu giremez');

    g.advance(GRACE);
    const expired = await c.request('resume_room', { roomCode: r.code, resumeToken: r.tokenB });
    assert.equal(expired.payload.code, 'RESUME_FAILED', 'süresi dolmuş');
    assert.equal((await c.request('join_room', { roomCode: r.code })).type, 'room_joined', 'süre dolunca yer boşaldı');
  });

  test('etkin bağlantı devralınamaz; yanıt vermeyen eski bağlantı yoklamayla kapatılır', T, async (t) => {
    const g = await gameServer(t);
    const a = await g.ctx.connect();
    const created = await a.request('create_room');
    const code = created.payload.room.roomCode as string;
    const silent = await g.ctx.connect({ autoPong: false });
    const joined = await silent.request('join_room', { roomCode: code });
    await a.event('room_state');

    // Sağlıklı ev sahibi: devralma reddedilir, yoklamaya pong verir ve açık kalır.
    const pinged = new Promise((resolve) => a.ws.once('ping', resolve));
    const c = await g.ctx.connect();
    const taken = await c.request('resume_room', { roomCode: code, resumeToken: created.payload.resumeToken });
    assert.equal(taken.payload.code, 'SESSION_ACTIVE');
    await pinged;
    await a.barrier();
    g.advance(3_000);
    await a.barrier();
    assert.equal(g.ctx.server.diagnostics().reconnect.probesActive, 0);
    assert.equal(g.ctx.server.connectionCount, 3, 'sağlıklı bağlantı kapanmadı');

    // Yanıt vermeyen misafir: yoklama süresi dolunca kapatılır, sonra devralınabilir.
    const again = await c.request('resume_room', { roomCode: code, resumeToken: joined.payload.resumeToken });
    assert.equal(again.payload.code, 'SESSION_ACTIVE');
    g.advance(2_999);
    assert.equal(g.ctx.server.diagnostics().reconnect.probesActive, 1);
    g.advance(1);
    assert.equal((await silent.closed).code, 1006);
    await a.event('player_disconnected');
    await g.ctx.serverClosed(silent.playerId);
    const ok = await c.request('resume_room', { roomCode: code, resumeToken: joined.payload.resumeToken });
    assert.equal(ok.type, 'room_resumed');
    assert.equal(ok.payload.playerId, silent.playerId);
    assert.equal(g.ctx.server.diagnostics().reconnect.probeTerminations, 1);
  });

  test('geri sayım donar ve dönüşte kaldığı yerden sürer', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    await r.a.request('start_game', { roomCode: r.code });
    await r.b.event('game_started');
    g.steps(60);
    await r.b.barrier();
    snaps(r.b);
    r.a.ws.terminate();
    const paused = (await r.b.event('game_snapshot')).payload;
    assert.deepEqual([paused.phase, paused.tick, paused.paused, paused.countdownRemainingMs], ['countdown', 60, true, 120 * STEP]);
    await g.ctx.serverClosed(r.a.playerId);
    g.steps(600);
    const { res } = await resume(g, r.code, r.tokenA);
    assert.deepEqual([res.payload.round.snapshot.phase, res.payload.round.snapshot.tick], ['countdown', 60]);
    g.steps(119);
    await r.b.barrier();
    assert.equal(snaps(r.b).at(-1)!.payload.phase, 'countdown');
    g.steps(1);
    await r.b.barrier();
    const s = snaps(r.b).at(-1)!.payload;
    assert.deepEqual([s.phase, s.tick], ['playing', 180]);
  });

  test('iki oyuncunun da kopması: biri dönünce duraklama sürer; ikisi dönünce devam; ikisi de dönmezse oda temizlenir', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    await startPlaying(g, r);
    r.a.ws.terminate();
    r.b.ws.terminate();
    await g.ctx.serverClosed(r.a.playerId);
    await g.ctx.serverClosed(r.b.playerId);
    assert.equal(g.ctx.server.diagnostics().reconnect.disconnected, 2);
    const { c: a2, res: ra } = await resume(g, r.code, r.tokenA);
    assert.equal(ra.payload.round.snapshot.paused, true, 'misafir hâlâ kopuk');
    assert.deepEqual(ra.payload.presence, { X: 'online', Y: 'reconnecting' });
    g.steps(120);
    await a2.barrier();
    assert.equal(snaps(a2).length, 0);
    const { res: rb } = await resume(g, r.code, r.tokenB);
    assert.equal(rb.payload.round.snapshot.paused, false);
    assert.equal((await a2.event('player_reconnected')).payload.role, 'Y');

    // İkinci oda: ikisi de dönmez.
    const r2 = await readyRoom(g);
    await startPlaying(g, r2);
    r2.a.ws.terminate();
    r2.b.ws.terminate();
    await g.ctx.serverClosed(r2.a.playerId);
    await g.ctx.serverClosed(r2.b.playerId);
    g.advance(GRACE);
    assert.equal(g.ctx.rooms.getRoom(r2.code), undefined);
    assert.equal(g.ctx.server.diagnostics().reconnect.disconnected, 0);
    assert.equal(g.ctx.server.diagnostics().reconnect.maintenanceTimerRunning, false);
  });

  test('30 sn sınırı: 29 999 ms’de dönüş başarılı; 30 000 ms’de süre dolar ve ev sahibi lobiye döner', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    r.b.ws.terminate();
    await r.a.event('player_disconnected');
    await g.ctx.serverClosed(r.b.playerId);
    g.advance(GRACE - 1);
    const { c: b2, res } = await resume(g, r.code, r.tokenB);
    assert.equal(res.type, 'room_resumed', '29 999 ms');
    r.a.drain(() => true);

    b2.ws.terminate();
    await r.a.event('player_disconnected');
    await g.ctx.serverClosed(r.b.playerId);
    g.advance(GRACE - 1);
    await r.a.barrier();
    assert.equal(r.a.drain((m) => m.type === 'game_aborted').length, 0);
    g.advance(1);
    assert.deepEqual((await r.a.event('game_aborted')).payload, { roomCode: r.code, roundId, reason: 'player_disconnected' });
    const lobby = (await r.a.next((m) => m.type === 'room_state' && m.payload.room.status === 'waiting')).payload;
    assert.deepEqual(lobby.game, { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    assert.deepEqual(lobby.presence, { X: 'online', Y: null });
    assert.ok(res.payload.resumeToken === r.tokenB, 'Aşama 3.4A.1: dönüşte token sabit');
    const late = await resume(g, r.code, res.payload.resumeToken);
    assert.equal(late.res.payload.code, 'RESUME_FAILED');
  });

  test('ev sahibinin süresi dolarsa oda kapanır; tüm kayıtlar ve zamanlayıcı temizlenir', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    r.a.ws.terminate();
    await r.b.event('player_disconnected');
    await g.ctx.serverClosed(r.a.playerId);
    g.advance(GRACE);
    assert.deepEqual((await r.b.event('room_closed')).payload, { roomCode: r.code, reason: 'host_disconnected' });
    const d = g.ctx.server.diagnostics().reconnect;
    assert.deepEqual([d.disconnected, d.tokens, d.expired, d.maintenanceTimerRunning], [0, 0, 1, false]);
    assert.equal(g.ctx.rooms.roomCount, 0);
  });

  test('açıkça ayrılma 30 sn beklemez, token geçersiz olur; kopuk misafirle ev sahibi ayrılınca kayıtlar temizlenir', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    await r.b.request('leave_room', { roomCode: r.code });
    assert.deepEqual((await r.a.event('game_aborted')).payload, { roomCode: r.code, roundId, reason: 'player_left' });
    assert.equal((await resume(g, r.code, r.tokenB)).res.payload.code, 'RESUME_FAILED');
    assert.equal(g.ctx.server.diagnostics().reconnect.tokens, 1, 'yalnız ev sahibinin token’ı');

    const joiner = await g.ctx.connect();
    const j = await joiner.request('join_room', { roomCode: r.code });
    await r.a.event('room_state');
    joiner.ws.terminate();
    await r.a.event('player_disconnected');
    await g.ctx.serverClosed(joiner.playerId);
    assert.equal(g.ctx.server.diagnostics().reconnect.disconnected, 1);
    await r.a.request('leave_room', { roomCode: r.code });
    const d = g.ctx.server.diagnostics().reconnect;
    assert.deepEqual([d.disconnected, d.tokens, d.maintenanceTimerRunning], [0, 0, false]);
    assert.equal((await resume(g, r.code, j.payload.resumeToken)).res.payload.code, 'RESUME_FAILED');
  });

  test('terminal sonuç korunur: bitmiş turda kopma duraklatmaz, dönüşte sonuç aynen gelir', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g, 'level-02');
    const roundId = await startPlaying(g, r);
    const inputs = new Inputs(r.code, roundId);
    let lx: number | undefined;
    let ly: number | undefined;
    let since = 0;
    for (const { x, y } of fixtureInputs('level-02.loss.json').inputs) {
      if (x !== lx || y !== ly || since >= 12) {
        inputs.send(r.a, x);
        inputs.send(r.b, y);
        await r.a.barrier();
        await r.b.barrier();
        lx = x;
        ly = y;
        since = 0;
      }
      g.steps(1);
      since++;
    }
    const result = (await r.a.event('game_result')).payload;
    assert.equal(result.status, 'lost');
    r.b.ws.terminate();
    await r.a.event('player_disconnected');
    await g.ctx.serverClosed(r.b.playerId);
    g.steps(60);
    const { res } = await resume(g, r.code, r.tokenB);
    const s = res.payload.round.snapshot;
    assert.equal(s.phase, 'lost');
    assert.deepEqual(s.result, { status: result.status, reason: result.reason, holeIndex: result.holeIndex, step: result.step });
    assert.deepEqual([s.ball.x, s.ball.y], [result.ball.x, result.ball.y]);
    assert.equal(s.paused, false);
    assert.equal((await r.a.request('return_to_lobby', { roomCode: r.code })).type, 'room_state');
  });

  test('token yalnızca sahibine gider: yayınlarda ve diğer oyuncuda görünmez; misafir kopukken oyun başlatılamaz', T, async (t) => {
    const g = await gameServer(t);
    const a = await g.ctx.connect();
    const b = await g.ctx.connect();
    const created = await a.request('create_room');
    const code = created.payload.room.roomCode as string;
    const joined = await b.request('join_room', { roomCode: code });
    const seenByA: Msg[] = [created, await a.event('room_state')];
    await b.request('set_ready', { roomCode: code, ready: true });
    seenByA.push(await a.event('room_state'));
    b.ws.terminate();
    seenByA.push(await a.event('player_disconnected'), await a.event('room_state'));
    const start = await a.request('start_game', { roomCode: code });
    assert.equal(start.payload.code, 'PLAYER_OFFLINE');
    seenByA.push(start);
    await g.ctx.serverClosed(b.playerId);
    const { res } = await resume(g, code, joined.payload.resumeToken);
    seenByA.push(await a.event('player_reconnected'), await a.event('room_state'));
    const tokenB = [joined.payload.resumeToken as string, res.payload.resumeToken as string];
    for (const m of seenByA) {
      const text = JSON.stringify(m);
      for (const token of tokenB) assert.equal(text.includes(token), false, `token sızdı: ${m.type}`);
      if (m.type === 'room_state' || m.type.startsWith('player_')) assert.equal('resumeToken' in m.payload, false);
    }
  });

  test('yeni bağlantı devralmadan önce odaya girdi gönderemez; kendi odası varken devralamaz', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    r.b.ws.terminate();
    await g.ctx.serverClosed(r.b.playerId);
    const c = await g.ctx.connect();
    const before = await c.request('input', { roomCode: r.code, roundId, seq: 0, value: 1 });
    assert.equal(before.payload.code, 'NOT_ROOM_MEMBER');
    const own = await c.request('create_room');
    assert.equal(own.type, 'room_created');
    const busy = await c.request('resume_room', { roomCode: r.code, resumeToken: r.tokenB });
    assert.equal(busy.payload.code, 'ALREADY_IN_ROOM');
  });
});

// Aşama 3.4A.1: resume token oda üyeliği boyunca sabittir; başarılı dönüş
// token'ı yenilemez. Böylece room_resumed yanıtı istemciye ulaşmadan bağlantı
// yeniden koparsa istemci elindeki token ile tekrar dönebilir.
describe('yeniden bağlanma güvenilirliği (sabit token)', () => {
  test('regresyon: room_resumed yanıtı istemciye ulaşmadan bağlantı koparsa elde kalan token ile dönüş başarılı', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    const seenByA: Msg[] = [];
    r.b.ws.terminate();
    seenByA.push(await r.a.event('player_disconnected'));
    await g.ctx.serverClosed(r.b.playerId);

    // İstemci tek bildiği token ile döner; sunucu isteği başarıyla işler...
    const b2 = await g.ctx.connect();
    b2.send({ v: 1, type: 'resume_room', requestId: 'lost', payload: { roomCode: r.code, resumeToken: r.tokenB } });
    seenByA.push(await r.a.event('player_reconnected'));
    // ...ama yanıt işlenemeden bağlantı tekrar kopar: b2'nin gelen kutusu hiç okunmaz,
    // istemci yanıttaki token'ı kaydedemez.
    b2.ws.terminate();
    const again = await r.a.event('player_disconnected');
    seenByA.push(again);
    assert.equal(again.payload.playerId, r.b.playerId);

    // İstemci elindeki (ilk) token ile yeniden dener.
    const { c: b3, res } = await resume(g, r.code, r.tokenB);
    assert.equal(res.type, 'room_resumed', `beklenen room_resumed, gelen: ${res.type} ${res.payload.code ?? ''}`);
    assert.equal(res.payload.playerId, r.b.playerId, 'aynı oyuncu kimliği');
    assert.equal(res.payload.role, 'Y');
    assert.equal(res.payload.round.roundId, roundId, 'aynı tur');
    assert.ok(res.payload.resumeToken === r.tokenB, 'yanıt mevcut geçerli token’ı döndürür');
    seenByA.push(await r.a.event('player_reconnected'));
    await r.a.barrier();
    seenByA.push(...r.a.drain(() => true));

    // Oyun iki yeni girdiyle sürer.
    const at = res.payload.round.snapshot.ball.x as number;
    const inputs = new Inputs(r.code, roundId);
    inputs.send(r.a, 1);
    inputs.send(b3, 0);
    await r.a.barrier();
    await b3.barrier();
    g.steps(10);
    await r.a.barrier();
    const moved = snaps(r.a);
    assert.ok(moved.at(-1)!.payload.ball.x > at, 'oyun sürdü');
    seenByA.push(...moved);
    for (const m of seenByA) assert.equal(JSON.stringify(m).includes(r.tokenB), false, `token diğer oyuncuya sızdı: ${m.type}`);
    const d = g.ctx.server.diagnostics().reconnect;
    assert.deepEqual([d.tokens, d.disconnected, d.resumes, d.disconnects], [2, 0, 2, 2]);
  });

  test('art arda kopma ve dönüş (misafir ve ev sahibi): her seferinde aynı token, kimlik, rol ve tur; kayıt birikmez', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    const who = {
      X: { c: r.a, id: r.a.playerId, token: r.tokenA },
      Y: { c: r.b, id: r.b.playerId, token: r.tokenB },
    };
    const order = ['Y', 'X', 'Y', 'Y', 'X', 'Y'] as const;
    for (const [i, role] of order.entries()) {
      const me = who[role];
      const other = who[role === 'X' ? 'Y' : 'X'];
      me.c.ws.terminate();
      const lost = await other.c.event('player_disconnected');
      assert.deepEqual([lost.payload.playerId, lost.payload.role], [me.id, role]);
      await g.ctx.serverClosed(me.id);
      g.advance(10_000);
      const { c, res } = await resume(g, r.code, me.token);
      assert.equal(res.type, 'room_resumed', `döngü ${i + 1}: ${res.payload.code ?? ''}`);
      assert.deepEqual([res.payload.playerId, res.payload.role, res.payload.round.roundId], [me.id, role, roundId], `döngü ${i + 1}`);
      assert.ok(res.payload.resumeToken === me.token, `döngü ${i + 1}: token sabit`);
      assert.equal((await other.c.event('player_reconnected')).payload.role, role);
      await other.c.barrier();
      other.c.drain(() => true);
      me.c = c;
      const d = g.ctx.server.diagnostics().reconnect;
      assert.deepEqual([d.tokens, d.disconnected, d.resumes, d.disconnects], [2, 0, i + 1, i + 1]);
    }
    assert.equal(g.ctx.server.diagnostics().reconnect.maintenanceTimerRunning, false);

    // Son durumda iki yeni bağlantıyla oyun sürer.
    await who.X.c.barrier();
    who.X.c.drain(() => true);
    const inputs = new Inputs(r.code, roundId);
    const before = g.ctx.server.diagnostics().inputs.accepted;
    inputs.send(who.X.c, 1);
    inputs.send(who.Y.c, 0);
    await who.X.c.barrier();
    await who.Y.c.barrier();
    assert.equal(g.ctx.server.diagnostics().inputs.accepted, before + 2, 'iki yeni bağlantının girdisi kabul edildi');
    g.steps(10);
    await who.X.c.barrier();
    const s = snaps(who.X.c).at(-1)!.payload;
    assert.equal(s.paused, false);
    assert.ok(s.ball.vx > 0, 'oyun sürdü');
  });

  test('aynı token ile eşzamanlı iki dönüş: yalnızca biri devralır, diğeri SESSION_ACTIVE alır; sağlıklı bağlantı korunur', T, async (t) => {
    const g = await gameServer(t);
    const r = await readyRoom(g);
    const roundId = await startPlaying(g, r);
    r.b.ws.terminate();
    await r.a.event('player_disconnected');
    await g.ctx.serverClosed(r.b.playerId);

    const c1 = await g.ctx.connect();
    const c2 = await g.ctx.connect();
    const pinged = new Map([c1, c2].map((c) => [c, new Promise((resolve) => c.ws.once('ping', resolve))] as const));
    const [x1, x2] = await Promise.all([
      c1.request('resume_room', { roomCode: r.code, resumeToken: r.tokenB }),
      c2.request('resume_room', { roomCode: r.code, resumeToken: r.tokenB }),
    ]);
    assert.deepEqual([x1.type, x2.type].sort(), ['error', 'room_resumed']);
    const [winner, loser, lost] = x1.type === 'room_resumed' ? [c1, c2, x2] : [c2, c1, x1];
    assert.equal(lost.payload.code, 'SESSION_ACTIVE', 'ikinci deneme etkin bağlantıyı devralamaz');

    // Sağlıklı kazanan yoklamaya pong verir ve açık kalır; kaybeden odaya üye değildir.
    await pinged.get(winner);
    await winner.barrier();
    g.advance(3_000);
    const d = g.ctx.server.diagnostics().reconnect;
    assert.deepEqual([d.probesActive, d.probeTerminations, d.resumes], [0, 0, 1]);
    assert.equal(g.ctx.server.connectionCount, 3, 'ev sahibi + kazanan + kaybeden');
    const retry = await loser.request('resume_room', { roomCode: r.code, resumeToken: r.tokenB });
    assert.equal(retry.payload.code, 'SESSION_ACTIVE', 'tekrar deneme de devralamaz');
    const input = await loser.request('input', { roomCode: r.code, roundId, seq: 0, value: 1 });
    assert.equal(input.payload.code, 'NOT_ROOM_MEMBER');
    await r.a.barrier();
    assert.equal(r.a.drain((m) => m.type === 'player_reconnected').length, 1);
  });

  test('sabit token yine de açıkça ayrılma, süre dolumu ve oda kapanmasıyla geçersiz olur', T, async (t) => {
    const g = await gameServer(t);
    const dropAndResume = async (room: Room, role: 'X' | 'Y'): Promise<{ c: TestClient; token: string }> => {
      const [me, other, token] = role === 'X' ? [room.a, room.b, room.tokenA] : [room.b, room.a, room.tokenB];
      me.ws.terminate();
      await other.event('player_disconnected');
      await g.ctx.serverClosed(me.playerId);
      const { c, res } = await resume(g, room.code, token);
      assert.equal(res.type, 'room_resumed');
      return { c, token: res.payload.resumeToken as string };
    };

    // 1) Dönüşten sonra açıkça ayrılma.
    const r1 = await readyRoom(g);
    const s1 = await dropAndResume(r1, 'Y');
    await s1.c.request('leave_room', { roomCode: r1.code });
    assert.equal((await resume(g, r1.code, s1.token)).res.payload.code, 'RESUME_FAILED', 'ayrılınca iptal');

    // 2) Dönüşten sonra yeniden kopma ve süre dolumu.
    const r2 = await readyRoom(g);
    const s2 = await dropAndResume(r2, 'Y');
    s2.c.ws.terminate();
    await r2.a.event('player_disconnected');
    g.advance(GRACE);
    await r2.a.next((m) => m.type === 'room_state' && m.payload.room.guest === null);
    assert.equal((await resume(g, r2.code, s2.token)).res.payload.code, 'RESUME_FAILED', 'süre dolunca iptal');

    // 3) Ev sahibi dönüp ayrılır, oda kapanır: iki oyuncunun token'ı da geçersiz.
    const r3 = await readyRoom(g);
    const s3 = await dropAndResume(r3, 'X');
    await s3.c.request('leave_room', { roomCode: r3.code });
    await r3.b.event('room_closed');
    assert.equal((await resume(g, r3.code, s3.token)).res.payload.code, 'RESUME_FAILED', 'oda kapandı (ev sahibi)');
    assert.equal((await resume(g, r3.code, r3.tokenB)).res.payload.code, 'RESUME_FAILED', 'oda kapandı (misafir)');

    // Geriye yalnızca r1 ve r2 ev sahiplerinin token'ları kalır.
    const d = g.ctx.server.diagnostics().reconnect;
    assert.deepEqual([d.tokens, d.disconnected, d.maintenanceTimerRunning], [2, 0, false]);
  });
});
