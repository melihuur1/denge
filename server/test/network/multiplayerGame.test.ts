// İki gerçek WebSocket istemcisiyle yetkili sunucu oyunu — Aşama 3.2.
// Sahte monoton saat + elle döngü turu (manualGameLoop) ve olay tabanlı
// bekleme kullanılır. Sunucu aynı süreçte çalıştığı için runGameLoop()
// snapshot'ları hemen sokete yazar; istemci tarafında bir bariyer isteği
// (list_levels) bu mesajların alındığını garanti eder.

import assert from 'node:assert/strict';
import { describe, test, type TestContext } from 'node:test';

import { LevelCatalog } from '../../src/levels/levelCatalog.js';
import type { LevelDefinition } from '../../src/levels/types.js';
import { BallSimulation } from '../../src/physics/ballSimulation.js';
import { fixtureInputs, type StepInput } from '../game/fixtureInputs.js';
import { TestClient, catalog, startTestServer, type Msg, type TestServer } from './testClient.js';

const T = { timeout: 30_000 };
const STEP = 1000 / 60;
const levelOf = (id: string): LevelDefinition => (catalog as LevelCatalog).get(id) as LevelDefinition;

/** Fixture tekrar oynatırken bariyerler çok sayıda istek gönderir; hız sınırları bu testlerde yükseltilir. */
const HIGH_LIMITS = {
  messagesPerSecond: 100_000,
  messageBurst: 100_000,
  totalMessagesPerSecond: 100_000,
  totalMessageBurst: 100_000,
  inputMessagesPerSecond: 100_000,
  inputMessageBurst: 100_000,
  errorResponsesPerSecond: 100_000,
  errorResponseBurst: 100_000,
};

interface Game {
  readonly ctx: TestServer;
  readonly clock: { now: number };
  steps(n: number): void;
}

async function gameServer(t: TestContext, options: Record<string, unknown> = HIGH_LIMITS): Promise<Game> {
  const clock = { now: 0 };
  const ctx = await startTestServer(t, { manualGameLoop: true, clock: () => clock.now, ...options });
  return {
    ctx,
    clock,
    steps(n: number) {
      for (let i = 0; i < n; i++) {
        clock.now += STEP;
        ctx.server.runGameLoop();
      }
    },
  };
}

async function sync(...clients: TestClient[]): Promise<void> {
  for (const c of clients) await c.barrier();
}

const snapshots = (c: TestClient): Msg[] => c.drain((m) => m.type === 'game_snapshot');

/** A ev sahibi (X), B misafir (Y); iki oyuncu hazır. */
async function readyRoom(g: Game, levelId?: string): Promise<{ a: TestClient; b: TestClient; code: string }> {
  const a = await g.ctx.connect();
  const b = await g.ctx.connect();
  const created = await a.request('create_room', levelId === undefined ? {} : { levelId });
  const code = created.payload.room.roomCode as string;
  await b.request('join_room', { roomCode: code });
  await a.event('room_state');
  await b.request('set_ready', { roomCode: code, ready: true });
  await a.event('room_state');
  const ready = await a.request('set_ready', { roomCode: code, ready: true });
  assert.deepEqual(ready.payload.game.ready, { X: true, Y: true });
  await b.event('room_state');
  return { a, b, code };
}

/** Oyunu başlatır, geri sayımı (180 adım) bitirir; roundId döner. */
async function startPlaying(g: Game, a: TestClient, b: TestClient, code: string): Promise<string> {
  const started = await a.request('start_game', { roomCode: code });
  assert.equal(started.type, 'game_started');
  const event = await b.event('game_started');
  assert.deepEqual(event.payload, started.payload);
  g.steps(180);
  await sync(a, b);
  const last = snapshots(a).at(-1);
  snapshots(b);
  assert.equal(last?.payload.phase, 'playing');
  return started.payload.roundId as string;
}

class Controls {
  #seq = new Map<TestClient, number>();
  constructor(readonly code: string, public roundId: string) {}
  send(client: TestClient, value: number | null): void {
    const seq = this.#seq.get(client) ?? 0;
    this.#seq.set(client, seq + 1);
    client.send({ v: 1, type: 'input', requestId: `in${seq}`, payload: { roomCode: this.code, roundId: this.roundId, seq, value } });
  }
  /** Her 15 adımda (250 ms) girdileri tazeleyerek n adım sürer. */
  async drive(g: Game, a: TestClient, b: TestClient, n: number, x: number | null, y: number | null): Promise<void> {
    for (let done = 0; done < n; ) {
      this.send(a, x);
      this.send(b, y);
      await sync(a, b);
      const chunk = Math.min(15, n - done);
      g.steps(chunk);
      done += chunk;
    }
    await sync(a, b);
  }
}

/** Fixture girdilerini ağ üzerinden adım adım oynatır: değer değişince veya 15 adımda bir gönderir. */
async function replayOverNetwork(g: Game, a: TestClient, b: TestClient, controls: Controls, inputs: readonly StepInput[]): Promise<void> {
  let lastX: number | undefined;
  let lastY: number | undefined;
  let sinceX = 0;
  let sinceY = 0;
  for (const { x, y } of inputs) {
    const sendX = x !== lastX || sinceX >= 15;
    const sendY = y !== lastY || sinceY >= 15;
    if (sendX) {
      controls.send(a, x);
      lastX = x;
      sinceX = 0;
    }
    if (sendY) {
      controls.send(b, y);
      lastY = y;
      sinceY = 0;
    }
    if (sendX) await a.barrier();
    if (sendY) await b.barrier();
    g.steps(1);
    sinceX++;
    sinceY++;
  }
  await sync(a, b);
}

describe('hazır olma ve başlatma', () => {
  test('yetkiler: tek oyuncu, hazır olmayan oyuncu, misafir başlatamaz; hazır olmak oyunu başlatmaz', T, async (t) => {
    const g = await gameServer(t);
    const a = await g.ctx.connect();
    const created = await a.request('create_room');
    assert.deepEqual(created.payload.game, { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    const code = created.payload.room.roomCode as string;
    assert.equal((await a.request('start_game', { roomCode: code })).payload.code, 'NOT_ENOUGH_PLAYERS');

    const b = await g.ctx.connect();
    await b.request('join_room', { roomCode: code });
    await a.event('room_state');
    assert.equal((await a.request('start_game', { roomCode: code })).payload.code, 'PLAYERS_NOT_READY');

    const bReady = await b.request('set_ready', { roomCode: code, ready: true });
    assert.equal(bReady.type, 'room_state');
    assert.deepEqual(bReady.payload.game.ready, { X: false, Y: true }, 'B yalnızca kendi (Y) durumunu değiştirdi');
    assert.deepEqual((await a.event('room_state')).payload.game.ready, { X: false, Y: true });
    assert.equal((await a.request('start_game', { roomCode: code })).payload.code, 'PLAYERS_NOT_READY');
    assert.equal((await b.request('start_game', { roomCode: code })).payload.code, 'NOT_HOST');

    const c = await g.ctx.connect();
    assert.equal((await c.request('set_ready', { roomCode: code, ready: true })).payload.code, 'NOT_ROOM_MEMBER');
    assert.equal((await b.request('set_ready', { roomCode: code, ready: true, role: 'X' })).payload.code, 'INVALID_MESSAGE');

    await a.request('set_ready', { roomCode: code, ready: true });
    assert.deepEqual((await b.event('room_state')).payload.game.ready, { X: true, Y: true });
    g.steps(30);
    await a.expectQuiet(); // iki oyuncu hazır: otomatik başlama yok
    await b.expectQuiet();
    assert.equal(g.ctx.server.diagnostics().activeGames, 0);
  });

  test('bölüm değişince ve misafir değişince hazır olma sıfırlanır', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const changed = await a.request('select_level', { roomCode: code, levelId: 'level-02' });
    assert.deepEqual(changed.payload.game.ready, { X: false, Y: false });
    assert.deepEqual((await b.event('room_state')).payload.game.ready, { X: false, Y: false });

    await a.request('set_ready', { roomCode: code, ready: true });
    await b.event('room_state');
    await b.request('leave_room', { roomCode: code });
    assert.deepEqual((await a.event('room_state')).payload.game.ready, { X: false, Y: false });
    const c = await g.ctx.connect();
    const joined = await c.request('join_room', { roomCode: code });
    assert.deepEqual(joined.payload.game, { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    await a.event('room_state');
  });

  test('game_started: doğrulanmış geometri, fizik sabitleri, roller ve başlangıç durumu; iki istemciye aynı', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g, 'level-02');
    const started = await a.request('start_game', { roomCode: code });
    const event = await b.event('game_started');
    assert.deepEqual(event.payload, started.payload);
    const p = started.payload;
    const level = levelOf('level-02');
    assert.deepEqual(p.level, {
      id: level.id, name: level.name, difficulty: level.difficulty, fieldSize: 320,
      spawn: level.spawn, walls: level.walls, holes: level.holes, goal: level.goal,
    });
    assert.deepEqual(p.physics, { fieldSize: 320, ballRadius: 16, maxAcceleration: 650, maxSpeed: 260, friction: 2.8, timeStep: 1 / 60 });
    assert.deepEqual(p.timing, {
      physicsHz: 60, snapshotHz: 30, countdownSteps: 180, countdownMs: 3000, inputTimeoutMs: 300, recommendedInputHz: 30, maxInputHz: 100_000,
    });
    assert.deepEqual(p.roles, { X: a.playerId, Y: b.playerId });
    assert.equal(p.snapshot.phase, 'countdown');
    assert.equal(p.snapshot.countdownRemainingMs, 3000);
    assert.deepEqual(p.snapshot.ball, { x: 32, y: 288, vx: 0, vy: 0 });
    assert.match(p.roundId, /^[0-9a-f-]{36}$/);
  });
});

describe('geri sayım ve eksen kontrolü', () => {
  test('180 adımlık geri sayımda top hareketsiz; iki istemci aynı snapshotları alır', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const started = await a.request('start_game', { roomCode: code });
    await b.event('game_started');
    const controls = new Controls(code, started.payload.roundId as string);
    controls.send(a, 1);
    controls.send(b, 1);
    await sync(a, b);
    g.steps(179);
    await sync(a, b);
    const spawn = levelOf('level-01').spawn;
    const fromA = snapshots(a);
    const fromB = snapshots(b);
    assert.ok(fromA.length >= 85);
    assert.deepEqual(fromA, fromB, 'iki istemci aynı yetkili durumu aldı');
    for (const s of fromA) {
      assert.equal(s.payload.phase, 'countdown');
      assert.deepEqual(s.payload.ball, { x: spawn.x, y: spawn.y, vx: 0, vy: 0 });
      assert.ok(Math.abs(s.payload.countdownRemainingMs - (180 - s.payload.tick) * STEP) < 1e-6);
    }
    g.steps(1);
    await sync(a, b);
    const playing = snapshots(a);
    assert.deepEqual(playing, snapshots(b));
    assert.equal(playing.at(-1)?.payload.phase, 'playing');
    assert.equal(playing.at(-1)?.payload.tick, 180);
    assert.deepEqual(playing.at(-1)?.payload.controls, { x: { valid: false, value: null }, y: { valid: false, value: null } });
  });

  for (const [name, x, y] of [
    ['X oyuncusu yalnızca yatay hareketi kontrol eder', 1, 0],
    ['Y oyuncusu yalnızca dikey hareketi kontrol eder', 0, 1],
    ['iki girdi doğru birleşir', 0.6, 0.8],
  ] as const) {
    test(`${name}; her snapshot bağımsız fizikle birebir aynı`, T, async (t) => {
      const g = await gameServer(t);
      const { a, b, code } = await readyRoom(g);
      const controls = new Controls(code, await startPlaying(g, a, b, code));
      await controls.drive(g, a, b, 45, x, y);
      const fromA = snapshots(a);
      assert.deepEqual(fromA, snapshots(b));
      const spawn = levelOf('level-01').spawn;
      const ref = new BallSimulation({}, levelOf('level-01').walls, spawn);
      const trajectory = Array.from({ length: 45 }, () => {
        ref.step({ x, y });
        return ref.getState();
      });
      for (const s of fromA) {
        const expected = trajectory[s.payload.tick - 181];
        assert.ok(expected, `tick ${s.payload.tick}`);
        assert.deepEqual(s.payload.ball, expected);
      }
      const final = fromA.at(-1)?.payload.ball;
      if (x === 0) assert.equal(final.x, spawn.x);
      if (y === 0) assert.equal(final.y, spawn.y);
      assert.ok(final.x !== spawn.x || final.y !== spawn.y);
    });
  }

  test('input mesajları fizik adımı çalıştırmaz; B yalnızca Y eksenini etkiler', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const controls = new Controls(code, await startPlaying(g, a, b, code));
    const before = g.ctx.server.diagnostics().loop.steps;
    for (let i = 0; i < 30; i++) {
      controls.send(a, 0);
      controls.send(b, 1);
    }
    await sync(a, b);
    assert.equal(g.ctx.server.diagnostics().loop.steps, before);
    assert.equal(snapshots(a).length, 0, 'girdiler snapshot da üretmez');
    g.steps(10);
    await sync(a, b);
    const last = snapshots(a).at(-1)?.payload;
    assert.equal(last.ball.x, levelOf('level-01').spawn.x, 'B (Y) yatay ekseni etkilemez');
    assert.ok(last.ball.y > levelOf('level-01').spawn.y);
    assert.deepEqual(last.controls, { x: { valid: true, value: 0 }, y: { valid: true, value: 1 } });
  });
});

describe('eski ve geçersiz girdiler', () => {
  test('eski/tekrarlanan seq, başka tur, sınır dışı değer, taklit alanları ve üye olmayan istemci reddedilir', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const roundId = await startPlaying(g, a, b, code);
    const input = (client: TestClient, payload: Record<string, unknown>): Promise<Msg> =>
      client.request('input', { roomCode: code, roundId, seq: 100, value: 0, ...payload });

    a.send({ v: 1, type: 'input', requestId: 'ok', payload: { roomCode: code, roundId, seq: 5, value: 0.5 } });
    await a.barrier();
    assert.deepEqual(a.pending(), [], 'başarılı girdiye ACK gönderilmez');
    assert.equal((await input(a, { seq: 5 })).payload.code, 'STALE_INPUT');
    assert.equal((await input(a, { seq: 4 })).payload.code, 'STALE_INPUT');
    assert.equal((await input(a, { roundId: 'baska-tur' })).payload.code, 'ROUND_MISMATCH');
    for (const bad of [{ value: 1.5 }, { value: -1.0001 }, { value: '0.5' }, { value: true }, { seq: -1 }, { seq: 1.5 }, { seq: 2 ** 53 }, { roundId: 7 }]) {
      assert.equal((await input(a, bad)).payload.code, 'INVALID_MESSAGE', JSON.stringify(bad));
    }
    // JSON.stringify Infinity'yi null'a çevirir; ham metin `1e999` ayrıştırılınca Infinity olur.
    a.ws.send(`{"v":1,"type":"input","requestId":"inf","payload":{"roomCode":"${code}","roundId":"${roundId}","seq":101,"value":1e999}}`);
    assert.equal((await a.next((m) => m.requestId === 'inf')).payload.code, 'INVALID_MESSAGE', 'sonsuz değer');
    for (const spoof of [{ x: 1 }, { axis: 'y' }, { role: 'Y' }, { playerId: b.playerId }, { vx: 3 }]) {
      assert.equal((await input(a, spoof)).payload.code, 'INVALID_MESSAGE', JSON.stringify(spoof));
    }
    const outsider = await g.ctx.connect();
    assert.equal((await input(outsider, { seq: 0 })).payload.code, 'NOT_ROOM_MEMBER');
    const own = await outsider.request('create_room');
    const foreign = await outsider.request('input', { roomCode: own.payload.room.roomCode, roundId, seq: 0, value: 0 });
    assert.equal(foreign.payload.code, 'GAME_NOT_ACTIVE', 'başka odanın turu kullanılamaz');
    const rejected = g.ctx.server.diagnostics().inputs.rejected;
    assert.ok((rejected['STALE_INPUT'] ?? 0) >= 2 && (rejected['ROUND_MISMATCH'] ?? 0) >= 1 && (rejected['NOT_ROOM_MEMBER'] ?? 0) >= 1);
  });

  test('300 ms girdi gelmezse top güvenle durur; null ≠ 0; güncel girdiyle hareket sürer', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const controls = new Controls(code, await startPlaying(g, a, b, code));
    await controls.drive(g, a, b, 30, 1, 0);
    snapshots(b);
    let last = snapshots(a).at(-1)?.payload;
    assert.ok(last.ball.vx > 0);

    // B'nin girdisi kesilir (bağlantı açık), A göndermeye devam eder.
    for (let i = 0; i < 3; i++) {
      controls.send(a, 1);
      await sync(a, b);
      g.steps(10);
    }
    await sync(a, b);
    const after = snapshots(a);
    snapshots(b);
    last = after.at(-1)?.payload;
    assert.deepEqual({ vx: last.ball.vx, vy: last.ball.vy }, { vx: 0, vy: 0 }, 'top durdu');
    assert.equal(last.controls.y.valid, false);
    assert.equal(last.controls.x.valid, true);
    const stopped = last.ball;
    controls.send(a, 1);
    await sync(a, b);
    g.steps(10);
    await sync(a, b);
    assert.deepEqual(snapshots(a).at(-1)?.payload.ball, stopped, 'eski girdiyle sürüklenme yok');

    await controls.drive(g, a, b, 10, 1, 0);
    const resumed = snapshots(a).at(-1)?.payload.ball;
    assert.ok(resumed.x > stopped.x && resumed.vx > 0, 'B yeniden gönderince hareket sürer');

    await controls.drive(g, a, b, 2, null, 0);
    const halted = snapshots(a).at(-1)?.payload;
    assert.deepEqual({ vx: halted.ball.vx, vy: halted.ball.vy }, { vx: 0, vy: 0 }, 'null: anında duruş');
    assert.equal(halted.controls.x.valid, false);
    await controls.drive(g, a, b, 10, 1, 0);
    const moving = snapshots(a).at(-1)?.payload.ball;
    await controls.drive(g, a, b, 2, 0, 0);
    const glide = snapshots(a).at(-1)?.payload;
    assert.ok(glide.ball.x > moving.x && glide.ball.vx > 0, '0: geçerli nötr, sürtünmeyle kayma');
    assert.deepEqual(glide.controls.x, { valid: true, value: 0 });
  });
});

describe('hız sınırları', () => {
  test('normal 30 Hz girdi akışı varsayılan girdi (45/sn) ve genel (80/sn) sınırlarına takılmaz', T, async (t) => {
    // Lobi kovası yalnızca testin bariyer istekleri için yükseltildi; girdi ve genel kovalar varsayılan.
    const g = await gameServer(t, { messagesPerSecond: 1000, messageBurst: 1000 });
    const { a, b, code } = await readyRoom(g);
    const controls = new Controls(code, await startPlaying(g, a, b, code));
    // 3 sn boyunca iki oyuncu 30 Hz: her 33,3 ms'de bir girdi, araya 2 fizik adımı.
    for (let i = 0; i < 90; i++) {
      controls.send(a, 1);
      controls.send(b, 0.5);
      await sync(a, b);
      g.steps(2);
    }
    await sync(a, b);
    const d = g.ctx.server.diagnostics();
    assert.deepEqual(d.inputs.rejected, {}, '30 Hz akışta hiç ret yok');
    assert.equal(d.inputs.accepted, 180);
    assert.equal(d.rateLimitedMessages, 0);
    for (const c of [a, b]) assert.equal(c.drain((m) => m.type === 'error').length, 0);
    assert.ok(snapshots(a).at(-1)?.payload.ball.x > levelOf('level-01').spawn.x);
  });

  test('varsayılan sınırlar: lobi ve sensör kotaları bağımsız; girdi seli hata yağmuru üretmez; hatalı mesajlar sınırı atlayamaz', T, async (t) => {
    const g = await gameServer(t, {});
    const { a, b, code } = await readyRoom(g);
    const started = await a.request('start_game', { roomCode: code });
    await b.event('game_started');
    const controls = new Controls(code, started.payload.roundId as string);

    // 1) Lobi kovası (20) tükenir; girdiler yine kabul edilir; sonraki lobi isteği RATE_LIMITED.
    g.clock.now += 5000;
    for (let i = 0; i < 20; i++) assert.equal((await a.request('list_levels')).type, 'level_list');
    for (let i = 0; i < 10; i++) controls.send(a, 0);
    const limited = await a.request('list_levels');
    assert.equal(limited.payload.code, 'RATE_LIMITED');
    assert.ok(limited.requestId, 'ayrıştırılmış isteğin sınır hatası requestId taşır');
    assert.equal(g.ctx.server.diagnostics().inputs.accepted, 10, 'lobi kovası girdileri etkilemedi');

    // 2) Girdi seli: 60 girdi anında → kova aşılır; en fazla 10 hata yanıtı.
    // Aşama 3.5C (gerekçeli güncelleme): girdi kovasının anlık kapasitesi
    // 15 → 40 (gecikmeden sonra toplu ulaşan meşru girdiler kaybolmasın).
    // Önceki beklenti 10+15 kabul / 45 ret idi; şimdi 10+40 kabul / 20 ret.
    g.clock.now += 5000;
    for (let i = 0; i < 60; i++) controls.send(a, 0);
    await a.barrier(); // lobi kovası dolu: bariyer çalışır
    const errors = a.drain((m) => m.type === 'error');
    assert.ok(errors.length <= 10 && errors.length > 0, `hata yanıtı sayısı ${errors.length}`);
    assert.ok(errors.every((e) => e.payload.code === 'RATE_LIMITED'));
    let d = g.ctx.server.diagnostics();
    assert.equal(d.inputs.accepted, 50);
    assert.equal(d.inputs.rejected['RATE_LIMITED'], 20);
    assert.ok(d.errorResponsesSuppressed >= 10);
    assert.equal(a.ws.readyState, 1, 'bağlantı açık');

    // 3) Hatalı mesajlar lobi kovasından düşer: 25 bozuk mesajın 5'i sınıra takılır.
    g.clock.now += 5000;
    const limitedBefore = d.rateLimitedMessages;
    for (let i = 0; i < 25; i++) a.ws.send('{bozuk');
    await a.pingBarrier(); // hata bütçesi tükendiği için istek tabanlı bariyer kullanılmaz
    const garbageErrors = a.drain((m) => m.type === 'error');
    assert.ok(garbageErrors.length <= 10);
    d = g.ctx.server.diagnostics();
    assert.equal(d.rateLimitedMessages - limitedBefore, 5);
  });

  test('ayrıştırma öncesi genel üst sınır (80 mesaj): tür ne olursa olsun uygulanır', T, async (t) => {
    const g = await gameServer(t, { inputMessagesPerSecond: 1000, inputMessageBurst: 1000, maxRateViolations: 1000 });
    const { a, b, code } = await readyRoom(g);
    const started = await a.request('start_game', { roomCode: code });
    await b.event('game_started');
    const controls = new Controls(code, started.payload.roundId as string);
    g.clock.now += 5000;
    for (let i = 0; i < 100; i++) controls.send(a, 0);
    await a.pingBarrier();
    const d = g.ctx.server.diagnostics();
    assert.equal(d.inputs.accepted, 80, 'genel kova 80 mesajda kesti');
    assert.equal(d.rateLimitedMessages, 20);
  });
});

describe('kazanma, kaybetme ve yeniden oynama (gerçek ağ mesajları, gerçek fizik)', () => {
  test('level-01 çözümüyle kazanma: sonuç iki istemciye tek kez; terminal durum değişmez; lobiye dönüş ve yeni tur', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g, 'level-01');
    const roundId = await startPlaying(g, a, b, code);
    const controls = new Controls(code, roundId);
    const fx = fixtureInputs('level-01.solution.json');
    await replayOverNetwork(g, a, b, controls, fx.inputs);

    const results = [a, b].map((c) => c.drain((m) => m.type === 'game_result'));
    for (const r of results) assert.equal(r.length, 1);
    assert.deepEqual(results[0], results[1]);
    const result = results[0]?.[0]?.payload;
    assert.deepEqual({ ...result, ball: undefined }, {
      roomCode: code, roundId, status: 'won', reason: 'goal', holeIndex: null, step: fx.totalSteps, ball: undefined,
    });
    const goal = levelOf('level-01').goal;
    assert.ok(Math.hypot(result.ball.x - goal.x, result.ball.y - goal.y) + 16 <= goal.radius, 'top hedefin tamamen içinde');
    const finalA = snapshots(a).at(-1)?.payload;
    assert.equal(finalA.phase, 'won');
    assert.deepEqual(finalA.ball, result.ball);
    assert.deepEqual(snapshots(b).at(-1)?.payload, finalA);

    // Terminal durum: yeni girdi ve döngü turları hiçbir şey üretmez.
    controls.send(a, -1);
    controls.send(b, -1);
    g.steps(60);
    await a.expectQuiet();
    await b.expectQuiet();
    assert.equal((await a.request('select_level', { roomCode: code, levelId: 'level-02' })).payload.code, 'NOT_IN_LOBBY');
    assert.equal((await b.request('set_ready', { roomCode: code, ready: false })).payload.code, 'NOT_IN_LOBBY');
    assert.equal((await a.request('start_game', { roomCode: code })).payload.code, 'NOT_IN_LOBBY');

    // Lobiye dönüş: yalnızca ev sahibi; hazır olma sıfırlanır; yeni roundId.
    assert.equal((await b.request('return_to_lobby', { roomCode: code })).payload.code, 'NOT_HOST');
    const back = await a.request('return_to_lobby', { roomCode: code });
    assert.equal(back.type, 'room_state');
    assert.deepEqual(back.payload.game, { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    assert.deepEqual((await b.event('room_state')).payload.game, back.payload.game);
    assert.equal((await a.request('input', { roomCode: code, roundId, seq: 99_999, value: 0 })).payload.code, 'GAME_NOT_ACTIVE');
    await b.request('set_ready', { roomCode: code, ready: true });
    await a.event('room_state');
    await a.request('set_ready', { roomCode: code, ready: true });
    await b.event('room_state');
    const second = await startPlaying(g, a, b, code);
    assert.notEqual(second, roundId);
    assert.equal((await a.request('input', { roomCode: code, roundId, seq: 0, value: 0 })).payload.code, 'ROUND_MISMATCH');
  });

  test('level-02 kaybetme fixture\'ıyla deliğe düşme: lost, doğru delik indisi', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g, 'level-02');
    const roundId = await startPlaying(g, a, b, code);
    const fx = fixtureInputs('level-02.loss.json');
    await replayOverNetwork(g, a, b, new Controls(code, roundId), fx.inputs);
    const result = a.drain((m) => m.type === 'game_result');
    assert.equal(result.length, 1);
    assert.equal(result[0]?.payload.status, 'lost');
    assert.equal(result[0]?.payload.reason, 'hole');
    assert.equal(result[0]?.payload.holeIndex, fx.expectedHoleIndex);
    assert.equal(result[0]?.payload.step, fx.totalSteps);
    assert.deepEqual(b.drain((m) => m.type === 'game_result'), result);
  });

  test('oyun sırasında bölüm değiştirme ve lobiye dönüş reddedilir', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    await a.request('start_game', { roomCode: code });
    await b.event('game_started');
    assert.equal((await a.request('select_level', { roomCode: code, levelId: 'level-03' })).payload.code, 'NOT_IN_LOBBY');
    assert.equal((await a.request('return_to_lobby', { roomCode: code })).payload.code, 'GAME_NOT_FINISHED');
    g.steps(180);
    assert.equal((await a.request('select_level', { roomCode: code, levelId: 'level-03' })).payload.code, 'NOT_IN_LOBBY');
    assert.equal(g.ctx.rooms.getRoom(code)?.levelId, 'level-01');
  });
});

describe('eşzamanlı odalar ve bağlantı kopması', () => {
  test('iki eşzamanlı oda bağımsız çalışır; snapshotlar karışmaz', T, async (t) => {
    const g = await gameServer(t);
    const one = await readyRoom(g);
    const two = await readyRoom(g, 'level-03');
    const controlsOne = new Controls(one.code, await startPlaying(g, one.a, one.b, one.code));
    await startPlaying(g, two.a, two.b, two.code);
    await controlsOne.drive(g, one.a, one.b, 30, 1, 0);
    await sync(two.a, two.b);
    for (const c of [one.a, one.b]) for (const s of snapshots(c)) assert.equal(s.payload.roomCode, one.code);
    const twoSnaps = snapshots(two.a);
    assert.ok(twoSnaps.length > 0);
    for (const s of twoSnaps) {
      assert.equal(s.payload.roomCode, two.code);
      assert.deepEqual(s.payload.ball, { ...levelOf('level-03').spawn, vx: 0, vy: 0 });
    }
  });

  test('aktif oyunda misafirin normal ayrılması: ev sahibine game_aborted sonra waiting; snapshot durur', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const roundId = await startPlaying(g, a, b, code);
    const left = await b.request('leave_room', { roomCode: code });
    assert.deepEqual(left.payload, { roomCode: code, closed: false });
    const aborted = await a.event('game_aborted');
    assert.deepEqual(aborted.payload, { roomCode: code, roundId, reason: 'player_left' });
    const state = await a.event('room_state');
    assert.equal(state.payload.room.status, 'waiting');
    assert.deepEqual(state.payload.game, { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    g.steps(30);
    await a.expectQuiet();
    assert.equal(g.ctx.server.diagnostics().activeGames, 0);
  });

  // Aşama 3.4A (gerekçeli güncelleme): beklenmedik kopmada tur hemen iptal edilmez;
  // önce duraklatılır (player_disconnected), iptal yeniden bağlanma süresi (30 sn)
  // dolunca eski kurallarla yapılır.
  test('aktif oyunda misafirin beklenmedik kopması: önce duraklama, süre dolunca game_aborted tek kez, ev sahibi waiting', T, async (t) => {
    const g = await gameServer(t, { ...HIGH_LIMITS, manualMaintenance: true });
    const { a, b, code } = await readyRoom(g);
    const roundId = await startPlaying(g, a, b, code);
    b.ws.terminate();
    assert.equal((await a.event('player_disconnected')).payload.role, 'Y');
    const held = await a.event('room_state');
    assert.equal(held.payload.room.status, 'full', 'yer korunuyor');
    await g.ctx.serverClosed(b.playerId);
    g.clock.now += 29_999;
    g.ctx.server.runMaintenance();
    await a.barrier();
    assert.equal(a.drain((m) => m.type === 'game_aborted').length, 0, 'süre dolmadan iptal yok');
    g.clock.now += 1;
    g.ctx.server.runMaintenance();
    assert.deepEqual((await a.event('game_aborted')).payload, { roomCode: code, roundId, reason: 'player_disconnected' });
    assert.equal((await a.event('room_state')).payload.room.status, 'waiting');
    g.steps(30);
    await a.barrier();
    assert.equal(a.drain((m) => m.type === 'game_aborted').length, 0, 'tek iptal');
    assert.equal(g.ctx.closedPlayers.get(b.playerId), 1);
  });

  // Aşama 3.4A (gerekçeli güncelleme): iptal ve oda kapanışı 30 sn süre dolunca.
  test('geri sayımda ev sahibinin kopması: süre dolunca misafire game_aborted, sonra room_closed', T, async (t) => {
    const g = await gameServer(t, { ...HIGH_LIMITS, manualMaintenance: true });
    const { a, b, code } = await readyRoom(g);
    const started = await a.request('start_game', { roomCode: code });
    await b.event('game_started');
    g.steps(60);
    a.ws.close();
    assert.equal((await b.event('player_disconnected')).payload.role, 'X');
    await g.ctx.serverClosed(a.playerId);
    g.clock.now += 30_000;
    g.ctx.server.runMaintenance();
    assert.deepEqual((await b.event('game_aborted')).payload, { roomCode: code, roundId: started.payload.roundId, reason: 'player_disconnected' });
    assert.deepEqual((await b.event('room_closed')).payload, { roomCode: code, reason: 'host_disconnected' });
    snapshots(b);
    b.drain((m) => m.type === 'room_state'); // kopma anındaki presence güncellemesi
    g.steps(30);
    await b.expectQuiet();
    assert.equal(g.ctx.rooms.roomCount, 0);
    assert.equal(g.ctx.server.diagnostics().reconnect.tokens, 0, 'oda kapanınca token kalmaz');
  });

  test('sunucu kapatılınca oyuncular game_aborted alır; döngü, oturumlar ve bağlantılar temizlenir', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, code } = await readyRoom(g);
    const roundId = await startPlaying(g, a, b, code);
    await g.ctx.server.stop();
    for (const c of [a, b]) {
      assert.deepEqual((await c.next((m) => m.type === 'game_aborted')).payload, { roomCode: code, roundId, reason: 'server_shutdown' });
      assert.equal((await c.closed).code, 1001);
    }
    const d = g.ctx.server.diagnostics();
    assert.equal(d.activeGames, 0);
    assert.equal(d.connections, 0);
    assert.equal(d.rooms, 0);
    assert.equal(g.ctx.server.gameLoopTimerRunning, false);
  });
});

describe('gerçek zamanlayıcı', () => {
  test('gerçek saat ve zamanlayıcıyla fizik ilerler ve snapshot üretilir', T, async (t) => {
    const ctx = await startTestServer(t, { countdownSteps: 6 });
    const a = await ctx.connect();
    const b = await ctx.connect();
    const code = (await a.request('create_room')).payload.room.roomCode as string;
    await b.request('join_room', { roomCode: code });
    await b.request('set_ready', { roomCode: code, ready: true });
    await a.request('set_ready', { roomCode: code, ready: true });
    const started = await a.request('start_game', { roomCode: code });
    assert.equal(ctx.server.gameLoopTimerRunning, true);
    const controls = new Controls(code, started.payload.roundId as string);
    const timer = setInterval(() => {
      controls.send(a, 1);
      controls.send(b, 0);
    }, 33);
    try {
      const spawnX = levelOf('level-01').spawn.x;
      const moved = await a.next((m) => m.type === 'game_snapshot' && m.payload.phase === 'playing' && m.payload.ball.x > spawnX + 10, 5000);
      assert.ok(moved.payload.tick > 6);
      assert.ok(ctx.server.diagnostics().loop.steps > 6);
    } finally {
      clearInterval(timer);
    }
  });
});
