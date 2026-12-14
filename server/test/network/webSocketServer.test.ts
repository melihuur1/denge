// WebSocket lobi sunucusu entegrasyon testleri — Aşama 3.1.
// Gerçek ws istemcileri, 127.0.0.1 ve işletim sisteminin verdiği boş port (0)
// kullanılır. Bekleme olay tabanlıdır ve süre sınırlıdır; her test sonunda
// istemciler ve sunucu kapatılır.

import assert from 'node:assert/strict';
import { createServer as createNetServer, type Socket } from 'node:net';
import { describe, test } from 'node:test';

import WebSocket from 'ws';

import { DengeServer } from '../../src/network/webSocketServer.js';
import { TestClient, catalog, expectUpgradeRejected, startTcpProxy, startTestServer, type Msg, type TestServer } from './testClient.js';

const T = { timeout: 20_000 };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

function portIsFree(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    const probe = createNetServer();
    probe.once('error', () => resolve(false));
    probe.listen(port, '127.0.0.1', () => probe.close(() => resolve(true)));
  });
}

/** A ev sahibi (X), B misafir (Y). İki istemcinin aynı full durumunu aldığını doğrular. */
async function twoPlayerRoom(ctx: TestServer, levelId?: string): Promise<{ a: TestClient; b: TestClient; code: string; room: Msg['payload'] }> {
  const a = await ctx.connect();
  const b = await ctx.connect();
  const created = await a.request('create_room', levelId === undefined ? {} : { levelId });
  assert.equal(created.type, 'room_created');
  const code = created.payload.room.roomCode as string;
  const joined = await b.request('join_room', { roomCode: code });
  assert.equal(joined.type, 'room_joined');
  const update = await a.event('room_state');
  assert.deepEqual(update.payload.room, joined.payload.room);
  return { a, b, code, room: joined.payload.room };
}

describe('HTTP ve sunucu yaşam döngüsü', () => {
  test('oluşturmak port dinlemez; start/stop kontrollüdür ve port serbest kalır', T, async () => {
    const server = new DengeServer({ catalog, port: 0 });
    assert.equal(server.address, null);
    assert.equal(server.isRunning, false);
    const address = await server.start();
    assert.equal(address.host, '127.0.0.1');
    assert.ok(address.port > 0);
    assert.equal(address.url, `ws://127.0.0.1:${address.port}/ws`);
    const health = await fetch(address.healthUrl);
    assert.equal(health.status, 200);
    await health.text();
    await assert.rejects(server.start(), /yalnızca bir kez/);
    await server.stop();
    assert.equal(server.isRunning, false);
    await server.stop(); // ikinci çağrı güvenli
    assert.equal(await portIsFree(address.port), true);
    await assert.rejects(fetch(address.healthUrl));
  });

  test('kullanılan porta başlatma açıklayıcı hata verir', T, async (t) => {
    const ctx = await startTestServer(t);
    const second = new DengeServer({ catalog, port: ctx.address.port });
    await assert.rejects(second.start(), (error: NodeJS.ErrnoException) => error.code === 'EADDRINUSE');
    assert.equal(second.isRunning, false);
  });

  test('sağlık uç noktası, bilinmeyen yol 404, yanlış yöntem 405, yükseltmesiz /ws 426', T, async (t) => {
    const { address } = await startTestServer(t);
    const base = `http://127.0.0.1:${address.port}`;
    const health = await fetch(`${base}/health`);
    assert.equal(health.status, 200);
    assert.match(health.headers.get('content-type') ?? '', /application\/json/);
    assert.equal(health.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await health.json(), { status: 'ok', protocolVersion: 1 });
    const missing = await fetch(`${base}/nope`);
    assert.equal(missing.status, 404);
    assert.deepEqual(await missing.json(), { error: 'not_found' });
    const post = await fetch(`${base}/health`, { method: 'POST' });
    assert.equal(post.status, 405);
    assert.equal(post.headers.get('allow'), 'GET, HEAD');
    await post.text();
    const plain = await fetch(`${base}/ws`);
    assert.equal(plain.status, 426);
    await plain.text();
  });

  test('WebSocket yolu: /ws kabul edilir, diğer yollar 404 ile reddedilir', T, async (t) => {
    const ctx = await startTestServer(t);
    const port = ctx.address.port;
    for (const path of ['/', '/wss', '/ws/extra', '/health']) {
      assert.equal(await expectUpgradeRejected(`ws://127.0.0.1:${port}${path}`), 404, path);
    }
    const client = await ctx.connect();
    assert.match(client.playerId, UUID);
    const withQuery = await TestClient.connect(`ws://127.0.0.1:${port}/ws?client=test`);
    withQuery.ws.terminate();
  });
});

describe('bağlantı kimliği ve lobi akışı', () => {
  test('welcome mesajı ve benzersiz, sunucu tarafından atanan oyuncu kimlikleri', T, async (t) => {
    const ctx = await startTestServer(t);
    const raw = new WebSocket(ctx.address.url);
    const first = await new Promise<unknown>((resolve) => raw.once('message', (d: WebSocket.RawData) => resolve(JSON.parse(d.toString()))));
    raw.terminate();
    assert.deepEqual(Object.keys(first as object).sort(), ['payload', 'type', 'v']);
    const welcome = first as Msg;
    assert.equal(welcome.type, 'welcome');
    assert.deepEqual(Object.keys(welcome.payload).sort(), ['playerId', 'protocolVersion']);
    assert.equal(welcome.payload.protocolVersion, 1);

    const clients = [await ctx.connect(), await ctx.connect(), await ctx.connect()];
    const ids = clients.map((c) => c.playerId);
    for (const id of ids) assert.match(id, UUID);
    assert.equal(new Set([...ids, welcome.payload.playerId]).size, 4);
  });

  test('oda oluşturma ve katılma: X/Y rolleri, iki istemci aynı oda durumunu alır', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code, room } = await twoPlayerRoom(ctx);
    assert.deepEqual(room, {
      roomCode: code,
      levelId: 'level-01',
      host: { playerId: a.playerId, role: 'X', isHost: true },
      guest: { playerId: b.playerId, role: 'Y', isHost: false },
      playerCount: 2,
      status: 'full',
    });
    assert.deepEqual(ctx.rooms.getRoom(code), room, 'RoomManager tek doğruluk kaynağı');
    await a.expectQuiet();
    await b.expectQuiet();
  });

  test('üçüncü oyuncu reddedilir; başarısız işlem yayın oluşturmaz', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code, room } = await twoPlayerRoom(ctx);
    const c = await ctx.connect();
    const rejected = await c.request('join_room', { roomCode: code });
    assert.deepEqual(rejected, { v: 1, type: 'error', requestId: rejected.requestId, payload: { code: 'ROOM_FULL', message: 'Oda dolu.' } });
    await a.expectQuiet();
    await b.expectQuiet();
    await c.expectQuiet();
    assert.deepEqual(ctx.rooms.getRoom(code), room);
    assert.equal(ctx.rooms.getPlayerRoom(c.playerId), undefined);
  });

  test('ev sahibi bölüm değiştirir, iki istemci yeni durumu alır; misafirin girişimi reddedilir', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code } = await twoPlayerRoom(ctx);
    const denied = await b.request('select_level', { roomCode: code, levelId: 'level-03' });
    assert.equal(denied.payload.code, 'NOT_HOST');
    await a.expectQuiet();
    const response = await a.request('select_level', { roomCode: code, levelId: 'level-02' });
    assert.equal(response.type, 'room_state');
    assert.ok(response.requestId);
    assert.equal(response.payload.room.levelId, 'level-02');
    const event = await b.event('room_state');
    assert.deepEqual(event.payload.room, response.payload.room);
    await a.expectQuiet();
    await b.expectQuiet();
  });

  test('bölüm listesi: kimlik, ad, açıklama ve zorluk (geometri yok)', T, async (t) => {
    const ctx = await startTestServer(t);
    const a = await ctx.connect();
    const list = await a.request('list_levels');
    assert.equal(list.type, 'level_list');
    assert.deepEqual(
      list.payload.levels,
      catalog.list().map((l) => ({ id: l.id, name: l.name, description: l.description, difficulty: l.difficulty })),
    );
    for (const level of list.payload.levels as object[]) assert.deepEqual(Object.keys(level).sort(), ['description', 'difficulty', 'id', 'name']);
  });

  test('özel bölümle oda oluşturma; geçersiz bölüm INVALID_LEVEL', T, async (t) => {
    const ctx = await startTestServer(t);
    const a = await ctx.connect();
    const b = await ctx.connect();
    assert.equal((await a.request('create_room', { levelId: 'level-03' })).payload.room.levelId, 'level-03');
    const bad = await b.request('create_room', { levelId: 'level-99' });
    assert.equal(bad.payload.code, 'INVALID_LEVEL');
    assert.equal(ctx.rooms.roomCount, 1);
  });

  test('oyuncu kimliği ve rol taklidi reddedilir; başka oyuncunun odası etkilenemez', T, async (t) => {
    const ctx = await startTestServer(t);
    const a = await ctx.connect();
    const b = await ctx.connect();
    const created = await a.request('create_room');
    const code = created.payload.room.roomCode as string;
    const room = created.payload.room;

    const spoofs = [
      await b.request('create_room', {}, { playerId: a.playerId }),
      await b.request('join_room', { roomCode: code, role: 'X' }),
      await b.request('join_room', { roomCode: code, isHost: true }),
      await b.request('select_level', { roomCode: code, levelId: 'level-02', playerId: a.playerId }),
      await b.request('leave_room', { roomCode: code }, { role: 'X', isHost: true }),
    ];
    for (const r of spoofs) assert.equal(r.payload.code, 'INVALID_MESSAGE', JSON.stringify(r));
    assert.equal((await b.request('leave_room', { roomCode: code })).payload.code, 'NOT_ROOM_MEMBER');
    assert.equal((await b.request('select_level', { roomCode: code, levelId: 'level-03' })).payload.code, 'NOT_ROOM_MEMBER');
    assert.deepEqual(ctx.rooms.getRoom(code), room);
    await a.expectQuiet();

    const joined = await b.request('join_room', { roomCode: code });
    assert.deepEqual(joined.payload.room.guest, { playerId: b.playerId, role: 'Y', isHost: false });
  });

  test('farklı odalardaki istemciler birbirinin mesajlarını almaz', T, async (t) => {
    const ctx = await startTestServer(t);
    const first = await twoPlayerRoom(ctx);
    const second = await twoPlayerRoom(ctx, 'level-02');
    await first.a.request('select_level', { roomCode: first.code, levelId: 'level-03' });
    await first.b.event('room_state');
    await first.b.request('leave_room', { roomCode: first.code });
    await first.a.event('room_state');
    await first.b.request('join_room', { roomCode: first.code });
    await first.a.event('room_state');
    await first.a.request('leave_room', { roomCode: first.code });
    await first.b.event('room_closed');
    await second.a.expectQuiet();
    await second.b.expectQuiet();
    assert.equal(ctx.rooms.getRoom(second.code)?.status, 'full');
  });

  test('misafirin normal ayrılması: room_left, ev sahibine waiting durumu', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code } = await twoPlayerRoom(ctx);
    const left = await b.request('leave_room', { roomCode: code });
    assert.deepEqual(left, { v: 1, type: 'room_left', requestId: left.requestId, payload: { roomCode: code, closed: false } });
    const update = await a.event('room_state');
    assert.equal(update.payload.room.status, 'waiting');
    assert.equal(update.payload.room.guest, null);
    assert.equal(update.payload.room.host.playerId, a.playerId);
    assert.equal(ctx.rooms.getPlayerRoom(b.playerId), undefined);
    assert.equal((await b.request('create_room')).type, 'room_created', 'ayrılan oyuncu serbest');
    await a.expectQuiet();
  });

  test('ev sahibinin normal ayrılması: misafire room_closed (host_left)', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code } = await twoPlayerRoom(ctx);
    const left = await a.request('leave_room', { roomCode: code });
    assert.deepEqual(left.payload, { roomCode: code, closed: true });
    const closed = await b.event('room_closed');
    assert.deepEqual(closed, { v: 1, type: 'room_closed', payload: { roomCode: code, reason: 'host_left' } });
    assert.equal(ctx.rooms.getRoom(code), undefined);
    assert.equal((await b.request('join_room', { roomCode: code })).payload.code, 'ROOM_NOT_FOUND');
  });

  // Aşama 3.4A (gerekçeli güncelleme): beklenmedik kopmada üyelik hemen silinmez;
  // ev sahibi önce player_disconnected alır, waiting durumu süre (30 sn) dolunca gelir.
  test('misafir bağlantısının beklenmedik kapanışı: yer 30 sn korunur, süre dolunca ev sahibine waiting, kayıtlar temiz', T, async (t) => {
    const clock = { now: 0 };
    const ctx = await startTestServer(t, { clock: () => clock.now, manualMaintenance: true });
    const { a, b, code } = await twoPlayerRoom(ctx);
    b.ws.terminate();
    assert.deepEqual((await a.event('player_disconnected')).payload, { roomCode: code, playerId: b.playerId, role: 'Y', reconnectWindowMs: 30_000 });
    const held = await a.event('room_state');
    assert.equal(held.payload.room.status, 'full', 'yer korunuyor');
    assert.deepEqual(held.payload.presence, { X: 'online', Y: 'reconnecting' });
    await ctx.serverClosed(b.playerId);
    clock.now += 30_000;
    ctx.server.runMaintenance();
    const update = await a.event('room_state');
    assert.deepEqual(update.payload.room, {
      roomCode: code,
      levelId: 'level-01',
      host: { playerId: a.playerId, role: 'X', isHost: true },
      guest: null,
      playerCount: 1,
      status: 'waiting',
    });
    await ctx.serverClosed(b.playerId);
    assert.equal(ctx.rooms.getPlayerRoom(b.playerId), undefined);
    assert.equal(ctx.server.connectionCount, 1);
    await a.expectQuiet();
  });

  // Aşama 3.4A (gerekçeli güncelleme): oda, ev sahibinin yeniden bağlanma süresi dolunca kapanır.
  test('ev sahibi bağlantısının kapanışı: süre dolunca misafire room_closed (host_disconnected)', T, async (t) => {
    const clock = { now: 0 };
    const ctx = await startTestServer(t, { clock: () => clock.now, manualMaintenance: true });
    const { a, b, code } = await twoPlayerRoom(ctx);
    a.ws.close();
    assert.equal((await b.event('player_disconnected')).payload.role, 'X');
    await b.event('room_state');
    await ctx.serverClosed(a.playerId);
    clock.now += 30_000;
    ctx.server.runMaintenance();
    const closed = await b.event('room_closed');
    assert.deepEqual(closed.payload, { roomCode: code, reason: 'host_disconnected' });
    await ctx.serverClosed(a.playerId);
    assert.equal(ctx.rooms.roomCount, 0);
    assert.equal(ctx.rooms.getPlayerRoom(b.playerId), undefined);
    await b.expectQuiet();
    assert.equal((await b.request('create_room')).type, 'room_created');
  });

  // Aşama 3.4A (gerekçeli güncelleme): odalar ve kayıtlar yeniden bağlanma süresi dolunca temizlenir.
  test('kapanış sonrası tüm kayıtlar temizlenir; her bağlantı bir kez temizlenir', T, async (t) => {
    const clock = { now: 0 };
    const ctx = await startTestServer(t, { clock: () => clock.now, manualMaintenance: true });
    const first = await twoPlayerRoom(ctx);
    const second = await twoPlayerRoom(ctx);
    const loner = await ctx.connect(); // odası olmayan istemci
    const all = [first.a, first.b, second.a, second.b, loner];
    first.b.ws.terminate();
    await first.a.event('player_disconnected');
    second.a.ws.close();
    await second.b.event('player_disconnected');
    for (const c of all) c.ws.terminate();
    for (const c of all) await ctx.serverClosed(c.playerId);
    assert.equal(ctx.server.connectionCount, 0);
    assert.equal(ctx.rooms.roomCount, 2, 'süre dolana kadar yerler korunur');
    clock.now += 30_000;
    ctx.server.runMaintenance();
    assert.equal(ctx.rooms.roomCount, 0);
    const r = ctx.server.diagnostics().reconnect;
    assert.deepEqual([r.disconnected, r.tokens, r.maintenanceTimerRunning], [0, 0, false]);
    for (const c of all) assert.equal(ctx.closedPlayers.get(c.playerId), 1, 'tek temizlik');
  });
});

describe('heartbeat', () => {
  test('manuel tur: pong veren korunur, vermeyen sonlandırılır ve aynı temizlikten geçer', T, async (t) => {
    const ctx = await startTestServer(t);
    // Aşama 3.4A: 30 sn → 10 sn; Aşama 4.4: 10 sn → 4 sn (sessiz kopma 4–8 sn'de tespit edilir).
    assert.equal(ctx.server.config.heartbeatIntervalMs, 4_000, 'varsayılan aralık');
    const a = await ctx.connect();
    const b = await ctx.connect({ autoPong: false });
    const { roomCode } = (await a.request('create_room')).payload.room;
    await b.request('join_room', { roomCode });
    await a.event('room_state');

    const aPing = new Promise((resolve) => a.ws.once('ping', resolve));
    const bPing = new Promise((resolve) => b.ws.once('ping', resolve));
    ctx.server.runHeartbeat();
    await Promise.all([aPing, bPing]);
    await a.barrier(); // A'nın pong'u (ping olayından önce gönderilir) sunucuda işlendi

    ctx.server.runHeartbeat();
    assert.equal((await b.closed).code, 1006, 'B sonlandırıldı');
    // Aşama 3.4A: sonlandırılan oyuncunun yeri korunur; aynı kopma temizliğinden geçer.
    assert.equal((await a.event('player_disconnected')).payload.role, 'Y');
    const update = await a.event('room_state');
    assert.equal(update.payload.room.status, 'full');
    assert.equal(update.payload.presence.Y, 'reconnecting');
    await ctx.serverClosed(b.playerId);
    assert.equal(ctx.server.connectionCount, 1);
    await a.expectQuiet();
  });

  test('otomatik zamanlayıcı yanıt vermeyen bağlantıyı kendiliğinden kapatır', T, async (t) => {
    const ctx = await startTestServer(t, { heartbeatIntervalMs: 100 });
    const silent = await ctx.connect({ autoPong: false });
    assert.equal((await silent.closed).code, 1006);
    await ctx.serverClosed(silent.playerId);
    const healthy = await ctx.connect();
    await healthy.barrier();
  });

  // Aşama 4.4: fiziksel testte Wi-Fi kaybı (FIN/RST olmadan sessiz kopma) sunucuda ~13 sn'de
  // fark edilmişti. Gerçek zamanlayıcı ve gerçek istemciyle, veriyi yutan TCP vekili üzerinden.
  test('sessiz kopma gerçek zamanlayıcıyla en geç ~2 aralıkta tespit edilir; yer ve token korunur', T, async (t) => {
    const interval = 300;
    const ctx = await startTestServer(t, { heartbeatIntervalMs: interval });
    const proxy = await startTcpProxy(t, ctx.address);
    const a = await ctx.connect();
    const b = await TestClient.connect(proxy.url);
    t.after(() => b.ws.terminate());
    const { roomCode } = (await a.request('create_room')).payload.room;
    const joined = await b.request('join_room', { roomCode });
    await a.event('room_state');
    const token = joined.payload.resumeToken as string;

    const silentAt = performance.now();
    proxy.blackhole();
    const lost = await a.next((m) => m.type === 'player_disconnected', 2 * interval + 3_000);
    const detectedMs = performance.now() - silentAt;
    assert.equal(lost.payload.role, 'Y');
    assert.ok(detectedMs <= 2 * interval + 500, `tespit ${detectedMs.toFixed(0)} ms (aralık ${interval} ms)`);
    assert.equal((await a.event('room_state')).payload.presence.Y, 'reconnecting');
    await ctx.serverClosed(b.playerId);
    assert.equal(b.ws.readyState, WebSocket.OPEN, 'istemci kopmayı henüz bilmiyor (sessiz)');

    // Yeniden bağlanma süresi tespit anından başlar: aynı token ile yer geri alınır.
    const back = await ctx.connect();
    const resumed = await back.request('resume_room', { roomCode, resumeToken: token });
    assert.equal(resumed.type, 'room_resumed');
    assert.equal((await a.event('player_reconnected')).payload.role, 'Y');
  });

  test('yavaş ama sağlıklı bağlantı (gidiş-dönüş ≈ 0,6 aralık) birçok heartbeat turunda kapatılmaz', T, async (t) => {
    const interval = 250;
    const ctx = await startTestServer(t, { heartbeatIntervalMs: interval });
    const proxy = await startTcpProxy(t, ctx.address, { delayMs: 75 });
    const slow = await TestClient.connect(proxy.url);
    t.after(() => slow.ws.terminate());
    const fast = await ctx.connect();
    const { roomCode } = (await fast.request('create_room')).payload.room;
    await slow.request('join_room', { roomCode });
    await fast.event('room_state');

    const turns = 12;
    await new Promise<void>((resolve, reject) => {
      let seen = 0;
      const timer = setTimeout(() => reject(new Error(`yalnızca ${seen} ping`)), turns * interval + 3_000);
      slow.ws.on('ping', () => {
        if (++seen < turns) return;
        clearTimeout(timer);
        resolve();
      });
    });
    assert.equal(ctx.closedPlayers.size, 0, 'hiçbir bağlantı kapatılmadı');
    assert.equal(ctx.server.connectionCount, 2);
    await slow.barrier();
    await fast.expectQuiet();
  });
});

describe('doğrulama ve güvenlik', () => {
  test('hatalı JSON, yanlış tipler, bilinmeyen sürüm/tür ve beklenmeyen alanlar; bağlantı açık kalır', T, async (t) => {
    const ctx = await startTestServer(t);
    const a = await ctx.connect();
    const cases: ReadonlyArray<[string, string, string | undefined]> = [
      ['{bozuk', 'INVALID_JSON', undefined],
      [JSON.stringify({ v: 1, type: 'join_room', requestId: 'q1', payload: { roomCode: 5 } }), 'INVALID_MESSAGE', 'q1'],
      [JSON.stringify({ v: 9, type: 'list_levels', requestId: 'q2', payload: {} }), 'UNSUPPORTED_VERSION', 'q2'],
      [JSON.stringify({ v: 1, type: 'fly', requestId: 'q3', payload: {} }), 'UNKNOWN_MESSAGE_TYPE', 'q3'],
      [JSON.stringify({ v: 1, type: 'list_levels', requestId: 'q4', payload: {}, extra: 1 }), 'INVALID_MESSAGE', 'q4'],
      [JSON.stringify({ v: 1, type: 'list_levels', requestId: 'bad id', payload: {} }), 'INVALID_MESSAGE', undefined],
      ['[]', 'INVALID_MESSAGE', undefined],
    ];
    for (const [text, code, requestId] of cases) {
      a.ws.send(text);
      const error = await a.next((m) => m.type === 'error');
      assert.equal(error.payload.code, code, text);
      assert.equal(error.requestId, requestId, text);
      assert.doesNotMatch(error.payload.message, /\\|\/src\/|at |Error/, 'iç ayrıntı sızmaz');
    }
    await a.expectQuiet();
  });

  test('ikili mesaj reddedilir; bağlantı açık kalır', T, async (t) => {
    const ctx = await startTestServer(t);
    const a = await ctx.connect();
    a.ws.send(Buffer.from([1, 2, 3]));
    const error = await a.next((m) => m.type === 'error');
    assert.equal(error.payload.code, 'INVALID_MESSAGE');
    assert.equal(error.requestId, undefined);
    await a.expectQuiet();
  });

  test('8 KiB üzeri mesaj bağlantıyı 1009 ile kapatır; sunucu ve diğer istemciler çalışır', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code } = await twoPlayerRoom(ctx);
    const big = await ctx.connect();
    big.ws.send(JSON.stringify({ v: 1, type: 'list_levels', requestId: 'big', payload: {}, pad: 'x'.repeat(9000) }));
    assert.equal((await big.closed).code, 1009);
    await ctx.serverClosed(big.playerId);
    const response = await a.request('select_level', { roomCode: code, levelId: 'level-02' });
    assert.equal(response.payload.room.levelId, 'level-02');
    await b.event('room_state');
    const exact = await ctx.connect();
    exact.ws.send('x'.repeat(8192)); // tam sınır: kabul edilir, JSON değil
    assert.equal((await exact.next((m) => m.type === 'error')).payload.code, 'INVALID_JSON');
  });

  test('mesaj hızı: 20 mesajlık patlama, fazlası RATE_LIMITED; zamanla yeniden izin', T, async (t) => {
    const clock = { now: 0 };
    const ctx = await startTestServer(t, { clock: () => clock.now });
    const a = await ctx.connect();
    for (let i = 0; i < 25; i++) a.send({ v: 1, type: 'list_levels', requestId: `q${i}`, payload: {} });
    const replies: Msg[] = [];
    for (let i = 0; i < 25; i++) replies.push(await a.next());
    assert.deepEqual(replies.slice(0, 20).map((m) => m.requestId), Array.from({ length: 20 }, (_, i) => `q${i}`));
    for (const r of replies.slice(20)) {
      assert.equal(r.type, 'error');
      assert.equal(r.payload.code, 'RATE_LIMITED');
    }
    clock.now += 1000;
    await a.expectQuiet();
  });

  test('sürekli taşma bağlantıyı 1008 ile kapatır', T, async (t) => {
    const ctx = await startTestServer(t, { clock: () => 0, messageBurst: 2, messagesPerSecond: 1, maxRateViolations: 3 });
    const a = await ctx.connect();
    for (let i = 0; i < 10; i++) a.send({ v: 1, type: 'list_levels', requestId: `q${i}`, payload: {} });
    assert.equal((await a.closed).code, 1008);
    await ctx.serverClosed(a.playerId);
  });

  test('oda oluşturma/katılma: bağlantı başına 10 sn içinde 5 deneme', T, async (t) => {
    const clock = { now: 0 };
    const ctx = await startTestServer(t, { clock: () => clock.now });
    const a = await ctx.connect();
    for (let i = 0; i < 5; i++) {
      const created = await a.request('create_room');
      assert.equal(created.type, 'room_created', `deneme ${i + 1}`);
      await a.request('leave_room', { roomCode: created.payload.room.roomCode });
    }
    const limited = await a.request('create_room');
    assert.equal(limited.payload.code, 'RATE_LIMITED');
    assert.ok(limited.requestId);
    assert.equal(ctx.rooms.roomCount, 0);
    clock.now += 10_001;
    assert.equal((await a.request('create_room')).type, 'room_created');
  });

  test('IP başına oda işlemi kotası bağlantılar arasında paylaşılır', T, async (t) => {
    const ctx = await startTestServer(t, { clock: () => 0, ipRoomActionLimit: 3 });
    const a = await ctx.connect();
    const b = await ctx.connect();
    for (const client of [a, b, a]) {
      const created = await client.request('create_room');
      assert.equal(created.type, 'room_created');
      await client.request('leave_room', { roomCode: created.payload.room.roomCode });
    }
    assert.equal((await b.request('create_room')).payload.code, 'RATE_LIMITED', "B'nin kendi sınırı dolmadı ama IP kotası doldu");
  });

  test('IP başına bağlantı kotası; X-Forwarded-For dikkate alınmaz', T, async (t) => {
    const clock = { now: 0 };
    const ctx = await startTestServer(t, { clock: () => clock.now, ipConnectionLimit: 2 });
    await ctx.connect();
    await ctx.connect({ headers: { 'x-forwarded-for': '203.0.113.9' } });
    assert.equal(await expectUpgradeRejected(ctx.address.url, { headers: { 'x-forwarded-for': '198.51.100.7' } }), 429);
    clock.now += 60_001;
    await ctx.connect();
  });

  test('eşzamanlı bağlantı kapasitesi', T, async (t) => {
    const ctx = await startTestServer(t, { maxConnections: 2 });
    const a = await ctx.connect();
    await ctx.connect();
    assert.equal(await expectUpgradeRejected(ctx.address.url), 503);
    a.ws.close();
    await ctx.serverClosed(a.playerId);
    const c = await ctx.connect();
    await c.barrier();
  });

  test('Origin politikası: varsayılan tarayıcı origin reddi; izin listesi; origin göndermeyen istemci kabul', T, async (t) => {
    const closed = await startTestServer(t);
    assert.equal(await expectUpgradeRejected(closed.address.url, { origin: 'https://evil.example' }), 403);
    assert.equal(await expectUpgradeRejected(closed.address.url, { origin: 'http://127.0.0.1' }), 403);
    await closed.connect(); // Origin yok (yerel/native istemci)

    const allowed = await startTestServer(t, { allowedOrigins: ['https://denge.example'] });
    await allowed.connect({ origin: 'https://DENGE.example' });
    assert.equal(await expectUpgradeRejected(allowed.address.url, { origin: 'https://evil.example' }), 403);
  });

  test('yavaş istemci: gönderim tamponu sınırı aşılınca bağlantı sonlandırılır, diğerleri etkilenmez', T, async (t) => {
    // Hız sınırları bu testte devre dışı bırakılır (Aşama 3.2'de eklenen genel kova dahil);
    // sınanan şey yalnızca gönderim tamponu politikasıdır.
    const ctx = await startTestServer(t, {
      maxBufferedBytes: 16 * 1024,
      messagesPerSecond: 1_000_000,
      messageBurst: 1_000_000,
      totalMessagesPerSecond: 1_000_000,
      totalMessageBurst: 1_000_000,
    });
    const slow = await ctx.connect();
    const other = await ctx.connect();
    const socket = (slow.ws as unknown as { _socket: Socket })._socket;
    socket.pause(); // istemci okumayı bırakır; sunucu yanıtları tamponda birikir
    const serverClosed = ctx.serverClosed(slow.playerId);
    const request = JSON.stringify({ v: 1, type: 'list_levels', requestId: 'flood', payload: {} });
    for (let i = 0; i < 20_000; i++) slow.ws.send(request);
    await serverClosed;
    socket.resume();
    assert.equal((await slow.closed).code, 1006);
    await other.expectQuiet();
  });

  test('bir istemcinin hataları diğer oyuncuların lobi akışını etkilemez', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b, code } = await twoPlayerRoom(ctx);
    const noisy = await ctx.connect();
    noisy.ws.send('{{{');
    noisy.ws.send(Buffer.from([0xff]));
    noisy.send({ v: 1, type: 'leave_room', requestId: 'x', payload: { roomCode: code } });
    await noisy.next((m) => m.requestId === 'x');
    noisy.ws.send('y'.repeat(10_000));
    await noisy.closed;
    const response = await a.request('select_level', { roomCode: code, levelId: 'level-03' });
    assert.equal(response.payload.room.levelId, 'level-03');
    assert.equal((await b.event('room_state')).payload.room.levelId, 'level-03');
    await a.expectQuiet();
    await b.expectQuiet();
  });

  test('stop: tüm bağlantılar 1001 ile kapanır; bağlantı ve oda kayıtları temizlenir', T, async (t) => {
    const ctx = await startTestServer(t);
    const { a, b } = await twoPlayerRoom(ctx);
    const c = await ctx.connect();
    await ctx.server.stop();
    for (const client of [a, b, c]) assert.equal((await client.closed).code, 1001);
    assert.equal(ctx.server.connectionCount, 0);
    assert.equal(ctx.rooms.roomCount, 0);
    assert.equal(await portIsFree(ctx.address.port), true);
  });
});
