// Aşama 3.5C: geçici ağ gecikmesinden sonra toplu ulaşan girdiler.
// Gerçek ws istemcileri, VARSAYILAN hız sınırları; sahte monoton saat ve elle
// oyun döngüsü ile zaman deterministiktir (kova dolumu sunucu saatine bağlı).
//
// Not: bu düzenleme ağ gecikmesini ortadan kaldırmaz; yalnızca gecikmeden
// sonra yığın halinde gelen meşru girdilerin (özellikle en güncel girdinin)
// hız sınırına takılmadan işlenmesini sağlar.

import assert from 'node:assert/strict';
import { describe, test, type TestContext } from 'node:test';

import { DEFAULT_SERVER_CONFIG } from '../../src/network/config.js';
import { TestClient, startTestServer, type Msg, type TestServer } from './testClient.js';

const T = { timeout: 30_000 };
const STEP = 1000 / 60;
const BURST = DEFAULT_SERVER_CONFIG.inputMessageBurst;
const RATE = DEFAULT_SERVER_CONFIG.inputMessagesPerSecond;

interface Game {
  readonly ctx: TestServer;
  readonly clock: { now: number };
  steps(n: number): void;
}

async function gameServer(t: TestContext): Promise<Game> {
  const clock = { now: 0 };
  const ctx = await startTestServer(t, { manualGameLoop: true, clock: () => clock.now });
  return {
    ctx,
    clock,
    steps(n) {
      for (let i = 0; i < n; i++) {
        clock.now += STEP;
        ctx.server.runGameLoop();
      }
    },
  };
}

class Inputs {
  readonly #seq = new Map<TestClient, number>();
  constructor(readonly code: string, readonly roundId: string) {}
  next(c: TestClient): number {
    return this.#seq.get(c) ?? 0;
  }
  send(c: TestClient, value: number | null, seq = this.next(c)): void {
    this.#seq.set(c, seq + 1);
    c.send({ v: 1, type: 'input', requestId: `i${seq}`, payload: { roomCode: this.code, roundId: this.roundId, seq, value } });
  }
}

const snaps = (c: TestClient): Msg[] => c.drain((m) => m.type === 'game_snapshot');
const lastSnap = (c: TestClient): any => snaps(c).at(-1)?.payload;

async function playing(g: Game): Promise<{ a: TestClient; b: TestClient; inputs: Inputs }> {
  const a = await g.ctx.connect();
  const b = await g.ctx.connect();
  const code = (await a.request('create_room')).payload.room.roomCode as string;
  await b.request('join_room', { roomCode: code });
  await a.event('room_state');
  await b.request('set_ready', { roomCode: code, ready: true });
  await a.event('room_state');
  await a.request('set_ready', { roomCode: code, ready: true });
  await b.event('room_state');
  const started = await a.request('start_game', { roomCode: code });
  await b.event('game_started');
  g.steps(180);
  await a.pingBarrier();
  await b.pingBarrier();
  snaps(a);
  snaps(b);
  return { a, b, inputs: new Inputs(code, started.payload.roundId as string) };
}

/** İki oyuncu nominal 30 Hz (iki fizik adımında bir) girdi gönderir. */
async function stream30(g: Game, a: TestClient, b: TestClient, inputs: Inputs, n: number, va: number | null, vb: number | null): Promise<void> {
  for (let i = 0; i < n; i++) {
    inputs.send(a, va);
    inputs.send(b, vb);
    await a.pingBarrier();
    await b.pingBarrier();
    g.steps(2);
  }
}

describe('toplu ulaşan girdiler (varsayılan hız sınırları)', () => {
  test('normal 30 Hz akış: ret yok, hız sınırı yok, hata yanıtı yok', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, inputs } = await playing(g);
    await stream30(g, a, b, inputs, 90, 0.5, 0);
    const d = g.ctx.server.diagnostics();
    assert.equal(d.inputs.accepted, 180);
    assert.deepEqual(d.inputs.rejected, {});
    assert.equal(d.rateLimitedMessages, 0);
    assert.equal(a.drain((m) => m.type === 'error').length, 0);
  });

  test('regresyon: ~1 sn kesintiden sonra 36 sıralı girdi toplu ulaşır → hepsi kabul, en güncel değer uygulanır, ek fizik adımı yok', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, inputs } = await playing(g);
    await stream30(g, a, b, inputs, 30, 0.2, 0); // 1 sn normal akış
    // A'nın ağı ~1 sn takılır: A'dan girdi gelmez, B sürer (A'nın kontrolü zaman aşımına düşer).
    for (let i = 0; i < 30; i++) {
      inputs.send(b, 0);
      await b.pingBarrier();
      g.steps(2);
    }
    await a.pingBarrier();
    const beforeTick = lastSnap(a).tick as number;
    const d0 = g.ctx.server.diagnostics();
    // Biriken 36 girdi aynı anda ulaşır (sunucu saati ilerlemez); son değer ayırt edicidir.
    const values = Array.from({ length: 36 }, (_, i) => Number(((i + 1) / 40).toFixed(3)));
    for (const v of values) inputs.send(a, v);
    await a.pingBarrier();
    const d1 = g.ctx.server.diagnostics();
    const accepted = d1.inputs.accepted - d0.inputs.accepted;
    const limited = d1.rateLimitedMessages - d0.rateLimitedMessages;
    const errors = a.drain((m) => m.type === 'error').map((m) => m.payload.code);
    assert.deepEqual({ accepted, limited, errors: errors.length }, { accepted: 36, limited: 0, errors: 0 },
      `kabul ${accepted}, hız sınırı ${limited}, hata ${errors.join(',')}`);
    // Girdiler fizik adımı çalıştırmaz: sunucu saati ilerlemeden tick aynı kalır.
    assert.equal(g.ctx.server.diagnostics().loop.steps, d0.loop.steps, 'toplu girdi ek fizik adımı çalıştırmadı');
    inputs.send(b, 0);
    await b.pingBarrier();
    g.steps(2);
    await a.pingBarrier();
    const s = lastSnap(a);
    assert.equal(s.tick, beforeTick + 2, 'yalnızca zamanla ilerleyen 2 adım');
    assert.deepEqual(s.controls.x, { valid: true, value: values.at(-1) }, 'fizik en güncel (son) girdiyi kullanır');
    assert.ok(s.ball.vx > 0, 'son değerle hareket');
  });

  test('300 ms girdi zaman aşımı: yeni girdi gelmezse top güvenle durur', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, inputs } = await playing(g);
    await stream30(g, a, b, inputs, 15, 1, 0);
    await a.pingBarrier();
    assert.ok(lastSnap(a).ball.vx > 0);
    // Son girdiden sonra stream30 zaten 2 adım (33 ms) ilerletti.
    g.steps(15); // toplam ≈ 283 ms: hâlâ geçerli (≤ 300 ms)
    await a.pingBarrier();
    assert.equal(lastSnap(a).controls.x.valid, true);
    g.steps(4); // toplam ≈ 350 ms: zaman aşımı (snapshot 30 Hz; sınırın açıkça üstü)
    await a.pingBarrier();
    const s = lastSnap(a);
    assert.deepEqual([s.controls.x.valid, s.controls.y.valid, s.ball.vx, s.ball.vy], [false, false, 0, 0]);
  });

  test('toplu ulaşan girdilerin sonuncusu null ise güvenli duruş uygulanır (son değer kaybolmaz)', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, inputs } = await playing(g);
    await stream30(g, a, b, inputs, 30, 1, 0);
    for (let i = 0; i < 30; i++) {
      inputs.send(b, 0);
      await b.pingBarrier();
      g.steps(2);
    }
    // Kesintiden sonra 35 hareket girdisi + sonda null (sensör geçersiz) toplu ulaşır.
    for (let i = 0; i < 35; i++) inputs.send(a, 1);
    inputs.send(a, null);
    await a.pingBarrier();
    inputs.send(b, 0);
    await b.pingBarrier();
    g.steps(2);
    await a.pingBarrier();
    const s = lastSnap(a);
    assert.deepEqual([s.controls.x.valid, s.controls.x.value, s.ball.vx, s.ball.vy], [false, null, 0, 0],
      'son girdi null: top durur (eski hareket değeri kullanılmaz)');
  });

  test('eski veya tekrarlanan seq reddedilir (STALE_INPUT); toplu gönderimde sıra korunur', T, async (t) => {
    const g = await gameServer(t);
    const { a, b, inputs } = await playing(g);
    await stream30(g, a, b, inputs, 5, 0.3, 0);
    const d0 = g.ctx.server.diagnostics();
    const next = inputs.next(a);
    inputs.send(a, 0.4, next + 10);
    const dup = await a.request('input', { roomCode: inputs.code, roundId: inputs.roundId, seq: next + 10, value: 0.9 });
    const old = await a.request('input', { roomCode: inputs.code, roundId: inputs.roundId, seq: next + 3, value: 0.9 });
    assert.equal(dup.payload.code, 'STALE_INPUT');
    assert.equal(old.payload.code, 'STALE_INPUT');
    const d1 = g.ctx.server.diagnostics();
    assert.equal(d1.inputs.accepted - d0.inputs.accepted, 1);
    assert.equal(d1.inputs.rejected['STALE_INPUT'], 2);
    inputs.send(b, 0);
    await b.pingBarrier();
    g.steps(2);
    await a.pingBarrier();
    assert.equal(lastSnap(a).controls.x.value, 0.4, 'reddedilen girdiler değeri değiştirmedi');
  });

  test('sürekli aşırı girdi gönderen istemci sınırlanır: 100 Hz akışta saniyede 45 kabul; ani sel bağlantıyı kapatır', T, async (t) => {
    const g = await gameServer(t);
    const { a, inputs } = await playing(g);
    g.clock.now += 5000; // kova dolu
    const d0 = g.ctx.server.diagnostics();
    for (let i = 0; i < 200; i++) {
      inputs.send(a, 0);
      await a.pingBarrier();
      g.clock.now += 10; // 100 Hz, 2 sn
    }
    const d1 = g.ctx.server.diagnostics();
    const accepted = d1.inputs.accepted - d0.inputs.accepted;
    const expected = BURST + RATE * 2;
    assert.ok(Math.abs(accepted - expected) <= 2, `kabul ${accepted}, beklenen ≈ ${expected}`);
    assert.equal(d1.rateLimitedMessages - d0.rateLimitedMessages, 200 - accepted);
    assert.equal(a.ws.readyState, 1, 'aralıklı ihlaller bağlantıyı kapatmaz');

    // Ani sel: kova dolu iken kapasitenin çok üstünde girdi → ardışık ihlal sınırı (50) aşılır → 1008.
    g.clock.now += 5000;
    const d2 = g.ctx.server.diagnostics();
    for (let i = 0; i < BURST + 80; i++) inputs.send(a, 0);
    const closed = await a.closed;
    assert.equal(closed.code, 1008);
    const d3 = g.ctx.server.diagnostics();
    assert.equal(d3.inputs.accepted - d2.inputs.accepted, BURST, 'yalnızca anlık kapasite kadar kabul');
    // Kapanış başlatıldığında aynı okumada gelmiş mesajlar da sınır ihlali olarak sayılır.
    assert.ok(d3.rateLimitedMessages - d2.rateLimitedMessages >= DEFAULT_SERVER_CONFIG.maxRateViolations + 1);
  });
});
