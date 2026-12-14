import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import {
  BallSimulation,
  DEFAULT_BALL_PHYSICS_CONFIG,
  NEUTRAL_CONTROL,
} from '../../src/physics/ballSimulation.js';
import type { BallPhysicsConfig, BallState, ControlInput } from '../../src/physics/types.js';
import { createLcg } from './lcg.js';

const dt = 1 / 60;
const damping = Math.exp(-2.8 * dt);

function run(sim: BallSimulation, input: ControlInput | null, steps: number): void {
  for (let i = 0; i < steps; i++) sim.step(input);
}

function speedOf(s: BallState): number {
  return Math.sqrt(s.vx * s.vx + s.vy * s.vy);
}

function assertClose(actual: number, expected: number, tolerance: number, message?: string): void {
  assert.ok(
    Math.abs(actual - expected) <= tolerance,
    `${message ?? ''} beklenen ${expected}, gerçek ${actual}`,
  );
}

function assertSaneState(s: BallState): void {
  for (const v of [s.x, s.y, s.vx, s.vy]) assert.ok(Number.isFinite(v), `sonlu değil: ${v}`);
  assert.ok(s.x >= 16 && s.x <= 304, `x alan dışında: ${s.x}`);
  assert.ok(s.y >= 16 && s.y <= 304, `y alan dışında: ${s.y}`);
  assert.ok(speedOf(s) <= 260 + 1e-9, `hız sınırı aşıldı: ${speedOf(s)}`);
}

describe('başlangıç durumu', () => {
  test('varsayılan parametreler mobil prototiple aynıdır', () => {
    assert.deepEqual({ ...DEFAULT_BALL_PHYSICS_CONFIG }, {
      fieldSize: 320,
      ballRadius: 16,
      maxAcceleration: 650,
      maxSpeed: 260,
      friction: 2.8,
      timeStep: 1 / 60,
    });
    assert.ok(Object.isFrozen(DEFAULT_BALL_PHYSICS_CONFIG));
  });

  test('top merkezde (160, 160) ve hareketsiz başlar', () => {
    assert.deepEqual(new BallSimulation().getState(), { x: 160, y: 160, vx: 0, vy: 0 });
  });
});

test('tek adım sırası: ivme → hız → üstel sürtünme → hız sınırı → konum', () => {
  const sim = new BallSimulation();
  sim.step({ x: 1, y: 0 });
  const expectedV = 650 * dt * damping;
  const s = sim.getState();
  assertClose(s.vx, expectedV, 1e-12);
  assert.equal(s.vy, 0);
  assertClose(s.x, 160 + expectedV * dt, 1e-12);
  assert.equal(s.y, 160);
});

describe('dört temel yön', () => {
  const cases: ReadonlyArray<[string, ControlInput]> = [
    ['sağ (+X)', { x: 1, y: 0 }],
    ['sol (−X)', { x: -1, y: 0 }],
    ['aşağı (+Y)', { x: 0, y: 1 }],
    ['yukarı (−Y)', { x: 0, y: -1 }],
  ];
  for (const [name, input] of cases) {
    test(name, () => {
      const sim = new BallSimulation();
      run(sim, input, 30); // 0,5 sn
      const s = sim.getState();
      const dx = s.x - 160;
      const dy = s.y - 160;
      assert.equal(Math.sign(dx), Math.sign(input.x));
      assert.equal(Math.sign(dy), Math.sign(input.y));
      assert.equal(input.x === 0 ? dx : dy, 0, 'diğer eksen değişmez');
      assert.equal(input.x === 0 ? s.vx : s.vy, 0, 'diğer eksende hız yok');
      assert.ok(Math.max(Math.abs(dx), Math.abs(dy)) > 20);
    });
  }
});

describe('çapraz hareket ve ivme sınırı', () => {
  test('çapraz harekette yön 45°dir, ivme büyüklüğü 650 ile sınırlıdır', () => {
    const sim = new BallSimulation();
    sim.step({ x: 1, y: 1 });
    const s = sim.getState();
    assertClose(s.vx, s.vy, 1e-12);
    assertClose(speedOf(s), 650 * dt * damping, 1e-9, 'tek adım hızı');
    run(sim, { x: 1, y: 1 }, 20);
    const t = sim.getState();
    assertClose(t.x - 160, t.y - 160, 1e-9);
    assert.ok(t.x > 160);
  });

  test('aralık dışı bileşenler ±1 ile, vektör büyüklüğü 1 ile sınırlanır', () => {
    const big = new BallSimulation();
    const unit = new BallSimulation();
    big.step({ x: 5, y: 0 });
    unit.step({ x: 1, y: 0 });
    assert.deepEqual(big.getState(), unit.getState());

    const over = new BallSimulation();
    const diag = new BallSimulation();
    over.step({ x: 1e300, y: -1e300 });
    diag.step({ x: 1, y: -1 });
    assert.deepEqual(over.getState(), diag.getState());
  });
});

describe('maksimum hız sınırı', () => {
  test('hız vektörü 260 ile sınırlandırılır (düz ve çapraz)', () => {
    const inputs: readonly ControlInput[] = [
      { x: 1, y: 0 },
      { x: 1, y: 1 },
      { x: -0.7, y: 0.4 },
    ];
    for (const input of inputs) {
      const sim = new BallSimulation({ friction: 0, fieldSize: 100000 });
      for (let i = 0; i < 180; i++) {
        sim.step(input);
        assert.ok(speedOf(sim.getState()) <= 260 + 1e-9);
      }
      assertClose(speedOf(sim.getState()), 260, 1e-9, `girdi ${JSON.stringify(input)}`);
    }
  });

  test('varsayılan ayarlarda limit hız sürtünmeyle ≈226,8 birim/sn olur', () => {
    const sim = new BallSimulation({ fieldSize: 100000 });
    run(sim, { x: 1, y: 0 }, 600);
    const terminal = (650 * dt * damping) / (1 - damping);
    assertClose(sim.getState().vx, terminal, 1e-6);
    assertClose(terminal, 226.8, 0.05);
  });
});

test('geçerli nötr girdide top anında durmaz, sürtünmeyle yavaşlar', () => {
  const sim = new BallSimulation();
  run(sim, { x: 1, y: 0 }, 20);
  const { vx: v0, x: x0 } = sim.getState();

  sim.step(NEUTRAL_CONTROL);
  assertClose(sim.getState().vx, v0 * damping, 1e-9);
  assert.ok(sim.getState().x > x0, 'kaymaya devam eder');

  run(sim, NEUTRAL_CONTROL, 59);
  assertClose(sim.getState().vx, v0 * Math.exp(-2.8), 1e-6); // 1 sn sonra ≈%6
  assert.ok(sim.getState().vx > 0);
});

describe('dış sınırlar', () => {
  const cases: ReadonlyArray<[string, ControlInput, number, number]> = [
    ['sağ duvar', { x: 1, y: 0 }, 304, 160],
    ['sol duvar', { x: -1, y: 0 }, 16, 160],
    ['alt duvar', { x: 0, y: 1 }, 160, 304],
    ['üst duvar', { x: 0, y: -1 }, 160, 16],
  ];
  for (const [name, input, ex, ey] of cases) {
    test(`${name}: top alanda kalır, duvara doğru hız sıfırlanır`, () => {
      const sim = new BallSimulation();
      for (let i = 0; i < 180; i++) {
        sim.step(input);
        assertSaneState(sim.getState());
      }
      assert.deepEqual(sim.getState(), { x: ex, y: ey, vx: 0, vy: 0 });
    });
  }
});

test('duvar boyunca hareket edebilir (yalnızca dik bileşen sıfırlanır)', () => {
  const sim = new BallSimulation();
  run(sim, { x: 1, y: 0 }, 120);
  assert.equal(sim.getState().x, 304);
  const y0 = sim.getState().y;
  for (let i = 0; i < 30; i++) {
    sim.step({ x: 1, y: -1 });
    assert.equal(sim.getState().x, 304);
    assert.equal(sim.getState().vx, 0);
  }
  assert.ok(sim.getState().vy < 0);
  assert.ok(sim.getState().y < y0 - 20);
});

test('geçersiz kontrolde top bulunduğu yerde anında durur', () => {
  const sim = new BallSimulation();
  run(sim, { x: 1, y: 1 }, 20);
  const before = sim.getState();
  assert.ok(speedOf(before) > 50);

  sim.step(null);
  assert.deepEqual(sim.getState(), { x: before.x, y: before.y, vx: 0, vy: 0 });

  run(sim, undefined as unknown as null, 30);
  assert.deepEqual(sim.getState(), { x: before.x, y: before.y, vx: 0, vy: 0 });

  // Geçerli nötre dönüşte hareketsiz başlar.
  sim.step(NEUTRAL_CONTROL);
  assert.deepEqual(sim.getState(), { x: before.x, y: before.y, vx: 0, vy: 0 });

  // halt() da aynı güvenli duruşu sağlar.
  run(sim, { x: -1, y: 0 }, 10);
  const moving = sim.getState();
  sim.halt();
  assert.deepEqual(sim.getState(), { x: moving.x, y: moving.y, vx: 0, vy: 0 });
});

test('NaN, Infinity ve sayı olmayan girdiler geçersiz sayılır, durumu bozmaz', () => {
  const bad: unknown[] = [
    { x: Number.NaN, y: 0 },
    { x: 0, y: Number.NaN },
    { x: Number.POSITIVE_INFINITY, y: 0 },
    { x: 0, y: Number.NEGATIVE_INFINITY },
    { x: Number.NaN, y: Number.POSITIVE_INFINITY },
    { x: '1', y: 0 },
    { x: 1 },
    {},
    42,
    'sağ',
  ];
  for (const input of bad) {
    const sim = new BallSimulation();
    run(sim, { x: 1, y: -1 }, 15);
    const before = sim.getState();
    sim.step(input as ControlInput);
    const after = sim.getState();
    assert.deepEqual(after, { x: before.x, y: before.y, vx: 0, vy: 0 }, JSON.stringify(input));
    assertSaneState(after);

    // Sonraki geçerli girdiler normal çalışır.
    run(sim, { x: 1, y: 0 }, 5);
    assertSaneState(sim.getState());
    assert.ok(sim.getState().vx > 0);
  }
});

test('sıfırlama konumu merkeze, hızı sıfıra getirir ve aynı diziyi yeniden üretir', () => {
  const sim = new BallSimulation();
  const sequence = (s: BallSimulation): BallState => {
    const next = createLcg(7);
    for (let i = 0; i < 500; i++) s.step({ x: next(), y: next() });
    return s.getState();
  };
  const first = sequence(sim);
  sim.reset();
  assert.deepEqual(sim.getState(), { x: 160, y: 160, vx: 0, vy: 0 });
  assert.deepEqual(sequence(sim), first);
});

test('aynı başlangıç ve aynı girdi dizisi birebir aynı sonucu verir', () => {
  const a = new BallSimulation();
  const b = new BallSimulation();
  const nextA = createLcg(123456);
  const nextB = createLcg(123456);
  for (let i = 0; i < 5000; i++) {
    a.step({ x: nextA(), y: nextA() });
    b.step({ x: nextB(), y: nextB() });
    if (i % 250 === 0) assert.deepEqual(a.getState(), b.getState(), `adım ${i}`);
  }
  const sa = a.getState();
  const sb = b.getState();
  for (const key of ['x', 'y', 'vx', 'vy'] as const) assert.ok(Object.is(sa[key], sb[key]), key);
});

test('uzun simülasyonda (100.000 adım, uç girdiler) değerler sonlu ve alanda kalır', () => {
  const sim = new BallSimulation({ friction: 0, maxAcceleration: 5000 });
  const next = createLcg(99);
  for (let i = 0; i < 100_000; i++) {
    let input: ControlInput | null = { x: next(), y: next() };
    if (i % 7 === 0) input = { x: Number.NaN, y: 1 };
    else if (i % 11 === 0) input = { x: 1e308, y: -1e308 };
    else if (i % 13 === 0) input = { x: Number.MIN_VALUE, y: -Number.MAX_VALUE };
    else if (i % 17 === 0) input = null;
    sim.step(input);
    assertSaneState(sim.getState());
  }
});

test('iki bağımsız simülasyon birbirini etkilemez', () => {
  const a = new BallSimulation();
  const b = new BallSimulation({ friction: 0 });
  run(a, { x: 1, y: 0 }, 30);
  assert.deepEqual(b.getState(), { x: 160, y: 160, vx: 0, vy: 0 });
  run(b, { x: 0, y: 1 }, 30);
  assert.equal(a.getState().y, 160);
  assert.equal(b.getState().x, 160);
  assert.equal(a.config.friction, 2.8);
  assert.equal(b.config.friction, 0);
  assert.equal(DEFAULT_BALL_PHYSICS_CONFIG.friction, 2.8);
});

describe('iç durumun korunması', () => {
  test('dışarıya verilen durum nesnesiyle iç durum değiştirilemez', () => {
    const sim = new BallSimulation();
    run(sim, { x: 1, y: 0 }, 10);
    const state = sim.getState();
    const snapshot = { ...state };

    assert.ok(Object.isFrozen(state));
    assert.throws(() => {
      (state as { x: number }).x = 0;
    }, TypeError);
    assert.deepEqual(sim.getState(), snapshot);

    // Her çağrı yeni bir kopya döndürür; eski kopya sonraki adımlardan etkilenmez.
    assert.notEqual(sim.getState(), state);
    run(sim, { x: 1, y: 0 }, 5);
    assert.deepEqual(state, snapshot);

    // İç alanlara dışarıdan erişilemez.
    assert.deepEqual(Object.keys(sim), ['config']);
    assert.equal((sim as unknown as Record<string, unknown>)['x'], undefined);
  });

  test('yapılandırma değiştirilemez ve verilen nesneden bağımsızdır', () => {
    const overrides = { friction: 1 };
    const sim = new BallSimulation(overrides);
    overrides.friction = 50;
    assert.equal(sim.config.friction, 1);
    assert.ok(Object.isFrozen(sim.config));
    assert.throws(() => {
      (sim.config as { maxSpeed: number }).maxSpeed = 1e9;
    }, TypeError);
    assert.equal(sim.config.maxSpeed, 260);
  });
});

test('geçersiz yapılandırma RangeError ile reddedilir', () => {
  const invalid: unknown[] = [
    { fieldSize: 32 },
    { ballRadius: 0 },
    { maxAcceleration: -1 },
    { maxSpeed: 0 },
    { friction: -0.1 },
    { timeStep: 0 },
    { timeStep: Number.NaN },
    { maxSpeed: Number.POSITIVE_INFINITY },
    { friction: undefined },
  ];
  for (const overrides of invalid) {
    assert.throws(
      () => new BallSimulation(overrides as Partial<BallPhysicsConfig>),
      RangeError,
      JSON.stringify(overrides),
    );
  }
});
