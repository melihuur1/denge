// Güvenilen ters vekil (TRUSTED_PROXIES) ve IP tabanlı hız sınırları — Aşama 6.1.
// Gerçek ws istemcileri: 127.0.0.1'den bağlanan test istemcisi, listede ise
// "vekil" rolündedir ve X-Real-IP başlığını kendisi yazar.

import assert from 'node:assert/strict';
import { createServer as createNetServer } from 'node:net';
import { describe, test, type TestContext } from 'node:test';

import type { ClientOptions } from 'ws';

import { TestClient, expectUpgradeRejected, startTestServer } from './testClient.js';

const T = { timeout: 20_000 };

const realIp = (ip: string): ClientOptions => ({ headers: { 'X-Real-IP': ip } });

/** Bu makinede verilen adreste dinlenebiliyor mu (IPv6 kapalı kapsayıcılar için). */
function canListen(host: string): Promise<boolean> {
  return new Promise((resolve) => {
    const probe = createNetServer();
    probe.once('error', () => resolve(false));
    probe.listen(0, host, () => probe.close(() => resolve(true)));
  });
}

/** Sunucu adresinden bağımsız URL ile bağlanır; test sonunda kapatılır. */
async function connectTo(t: TestContext, url: string, options: ClientOptions = {}): Promise<TestClient> {
  const client = await TestClient.connect(url, options);
  t.after(() => client.ws.terminate());
  return client;
}

describe('IP başlıkları ve güvenilen vekil (gerçek WebSocket)', () => {
  test('varsayılan: X-Real-IP / X-Forwarded-For / Forwarded yok sayılır, tüm bağlantılar soket adresini paylaşır', T, async (t) => {
    const warnings: string[] = [];
    const ctx = await startTestServer(t, { ipConnectionLimit: 2, logWarning: (m) => warnings.push(m) });
    assert.deepEqual(ctx.server.config.trustedProxies, []);
    await ctx.connect(realIp('203.0.113.1'));
    await ctx.connect({ headers: { 'X-Forwarded-For': '203.0.113.2', Forwarded: 'for=203.0.113.3' } });
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('203.0.113.4')), 429, 'sahte farklı IP kotayı aşamaz');
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('bozuk, deger')), 429, 'güvenilmeyen kaynakta bozuk başlık 400 değil, yok sayılır');
    assert.deepEqual(ctx.server.diagnostics().clientAddresses, { socket: 2, header: 0, proxy: 0, rejected: { malformed: 0, multiple: 0 } });
    assert.deepEqual(warnings, []);
  });

  test('listede olmayan kaynaktan gelen X-Real-IP yok sayılır (güvenilmeyen vekil)', T, async (t) => {
    const ctx = await startTestServer(t, { ipConnectionLimit: 2, trustedProxies: ['192.0.2.10'] });
    await ctx.connect(realIp('203.0.113.1'));
    await ctx.connect(realIp('198.51.100.1'));
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('2001:db8::1')), 429);
    assert.equal(ctx.server.diagnostics().clientAddresses.socket, 2);
  });

  test('güvenilen vekil: farklı istemci IP\'leri ayrı kotalar; aynı IP (her yazımda) kotayı aşamaz', T, async (t) => {
    const ctx = await startTestServer(t, { ipConnectionLimit: 2, trustedProxies: ['127.0.0.1'] });
    await ctx.connect(realIp('203.0.113.10'));
    await ctx.connect(realIp('203.0.113.10'));
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('203.0.113.10')), 429);
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('::ffff:203.0.113.10')), 429, 'IPv4-mapped yazım aynı anahtar');
    await ctx.connect(realIp('198.51.100.20'));
    await ctx.connect(realIp('198.51.100.20'));
    await ctx.connect(realIp('2001:DB8::1'));
    await ctx.connect(realIp('2001:db8:0:0:0:0:0:1'));
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('2001:db8::0:1')), 429, 'IPv6 yazımları aynı anahtar');
    // Vekilin kendi (başlıksız) kotası istemcilerden bağımsızdır.
    await ctx.connect();
    assert.deepEqual(ctx.server.diagnostics().clientAddresses, { socket: 0, header: 6, proxy: 1, rejected: { malformed: 0, multiple: 0 } });
  });

  test('güvenilen vekil başlık göndermezse vekilin kendi adresi (en sıkı anahtar) kullanılır; uyarı bir kez', T, async (t) => {
    const warnings: string[] = [];
    const ctx = await startTestServer(t, { ipConnectionLimit: 2, trustedProxies: ['127.0.0.1'], logWarning: (m) => warnings.push(m) });
    await ctx.connect();
    await ctx.connect();
    assert.equal(await expectUpgradeRejected(ctx.address.url), 429);
    await ctx.connect(realIp('203.0.113.30'));
    assert.equal(warnings.length, 1);
    assert.match(warnings[0] ?? '', /X-Real-IP başlığı gelmedi/);
    assert.equal(ctx.server.diagnostics().clientAddresses.proxy, 2);
  });

  test('güvenilen vekilden bozuk veya çok adresli X-Real-IP 400 ile reddedilir, kota tüketmez; uyarı tür başına bir kez', T, async (t) => {
    const warnings: string[] = [];
    const ctx = await startTestServer(t, { ipConnectionLimit: 1, trustedProxies: ['127.0.0.1'], logWarning: (m) => warnings.push(m) });
    const malformed = ['', 'unknown', '203.0.113.1:5000', '[2001:db8::1]', 'fe80::1%eth0', '0.0.0.0', '203.0.113.0/24'];
    for (const value of malformed) {
      assert.equal(await expectUpgradeRejected(ctx.address.url, realIp(value)), 400, JSON.stringify(value));
    }
    assert.equal(await expectUpgradeRejected(ctx.address.url, realIp('203.0.113.1, 198.51.100.1')), 400);
    // İki ayrı başlık satırı (vekil üzerine yazmak yerine eklemiş).
    const twoLines = { headers: { 'X-Real-IP': ['203.0.113.1', '198.51.100.1'] } } as unknown as ClientOptions;
    assert.equal(await expectUpgradeRejected(ctx.address.url, twoLines), 400);
    // Reddedilenler kota tüketmedi: hem istemci hem vekil anahtarı hâlâ bir bağlantı alabilir.
    await ctx.connect(realIp('203.0.113.1'));
    await ctx.connect();
    assert.deepEqual(ctx.server.diagnostics().clientAddresses, { socket: 0, header: 1, proxy: 1, rejected: { malformed: malformed.length, multiple: 2 } });
    assert.equal(warnings.filter((w) => /400/.test(w)).length, 2, warnings.join(' | '));
  });

  test("oda işlemi kotası istemci IP'sine göre: aynı IP bağlantılar arasında paylaşır, farklı IP etkilenmez", T, async (t) => {
    const ctx = await startTestServer(t, { clock: () => 0, ipRoomActionLimit: 2, trustedProxies: ['127.0.0.1'] });
    const a1 = await ctx.connect(realIp('203.0.113.50'));
    const a2 = await ctx.connect(realIp('203.0.113.50'));
    const b = await ctx.connect(realIp('198.51.100.50'));
    for (const client of [a1, a2]) {
      const created = await client.request('create_room');
      assert.equal(created.type, 'room_created');
      await client.request('leave_room', { roomCode: created.payload.room.roomCode });
    }
    const limited = await a2.request('create_room');
    assert.equal(limited.payload.code, 'RATE_LIMITED', 'A IP kotası doldu (bağlantı başına sınır dolmadı)');
    assert.equal((await b.request('create_room')).type, 'room_created', 'B ayrı kotada');
  });

  test('çift yığınlı (::) dinlemede IPv4 vekil ::ffff: biçiminde gelir ve IPv4 listesiyle eşleşir', T, async (t) => {
    if (!(await canListen('::'))) return t.skip('IPv6 kullanılamıyor');
    const ctx = await startTestServer(t, { host: '::', ipConnectionLimit: 1, trustedProxies: ['127.0.0.1'] });
    const url = `ws://127.0.0.1:${ctx.address.port}/ws`;
    await connectTo(t, url, realIp('203.0.113.60'));
    assert.equal(await expectUpgradeRejected(url, realIp('203.0.113.60')), 429);
    await connectTo(t, url, realIp('203.0.113.61'));
    assert.equal(ctx.server.diagnostics().clientAddresses.header, 2);
  });

  test('IPv6 vekil (::1): liste kanonikleşir, IPv4-mapped istemci adresi IPv4 ile aynı anahtardır', T, async (t) => {
    if (!(await canListen('::1'))) return t.skip('IPv6 loopback kullanılamıyor');
    const ctx = await startTestServer(t, { host: '::1', ipConnectionLimit: 1, trustedProxies: ['0:0:0:0:0:0:0:1'] });
    assert.deepEqual(ctx.server.config.trustedProxies, ['::1']);
    const url = `ws://[::1]:${ctx.address.port}/ws`;
    await connectTo(t, url, realIp('::ffff:198.51.100.7'));
    assert.equal(await expectUpgradeRejected(url, realIp('198.51.100.7')), 429);
    await connectTo(t, url, realIp('2001:db8::7'));
    assert.equal(ctx.server.diagnostics().clientAddresses.header, 2);
  });
});
