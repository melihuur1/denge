// Bölümlerin gerçek fizikle tamamlanabilirliği (Aşama 2.3).
//
// Çözüm ve kaybetme dizileri test/levels/solutions/*.json içinde (x, y, adım)
// segmentleri olarak saklanır. Testler yalnızca bu girdileri normal fizik
// adımlarıyla oynatır: konum, duvar, delik, parametre veya sonuç elle değiştirilmez.
// Beklentiler bağımsız hesaplanır (Math.hypot, kendi en yakın nokta hesabı ve
// aynı girdilerle paralel çalışan saf fizik simülasyonu).

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, test } from 'node:test';

import { LevelCatalog, createRound } from '../../src/levels/levelCatalog.js';
import { serverRoot } from '../../src/levels/levelLoader.js';
import type { LevelDefinition } from '../../src/levels/types.js';
import { BallSimulation } from '../../src/physics/ballSimulation.js';
import type { BallState, ControlInput, WallRect } from '../../src/physics/types.js';

const R = 16;
const catalog = LevelCatalog.loadBuiltIn();

interface Fixture {
  readonly levelId: string;
  readonly kind: 'solution' | 'loss';
  readonly expectedStatus: 'won' | 'lost';
  readonly expectedHoleIndex?: number;
  readonly totalSteps: number;
  readonly inputs: readonly ControlInput[];
}

/** Fixture dosyasını okur, girdileri doğrular ve adım adım genişletir. */
function loadFixture(name: string): Fixture {
  const data = JSON.parse(readFileSync(join(serverRoot(), 'test', 'levels', 'solutions', name), 'utf8')) as Record<string, unknown>;
  const segments = data['segments'];
  assert.ok(Array.isArray(segments) && segments.length > 0, `${name}: segments`);
  const inputs: ControlInput[] = [];
  for (const [i, seg] of (segments as Array<Record<string, unknown>>).entries()) {
    const { x, y, steps } = seg;
    assert.ok(typeof x === 'number' && Number.isFinite(x) && x >= -1 && x <= 1, `${name} segment ${i}: x=${String(x)}`);
    assert.ok(typeof y === 'number' && Number.isFinite(y) && y >= -1 && y <= 1, `${name} segment ${i}: y=${String(y)}`);
    assert.ok(Number.isInteger(steps) && (steps as number) > 0, `${name} segment ${i}: steps`);
    for (let k = 0; k < (steps as number); k++) inputs.push(Object.freeze({ x, y }));
  }
  assert.equal(inputs.length, data['totalSteps'], `${name}: totalSteps`);
  const holeIndex = data['expectedHoleIndex'];
  return {
    levelId: data['levelId'] as string,
    kind: data['kind'] as 'solution' | 'loss',
    expectedStatus: data['expectedStatus'] as 'won' | 'lost',
    ...(typeof holeIndex === 'number' ? { expectedHoleIndex: holeIndex } : {}),
    totalSteps: inputs.length,
    inputs,
  };
}

function levelOf(id: string): LevelDefinition {
  const level = catalog.get(id);
  assert.ok(level, id);
  return level;
}

/** Bağımsız en yakın nokta hesabıyla duvar örtüşmesi (pozitifse içeri girilmiş). */
function wallPenetration(s: BallState, w: WallRect): number {
  const nx = s.x < w.x ? w.x : s.x > w.x + w.width ? w.x + w.width : s.x;
  const ny = s.y < w.y ? w.y : s.y > w.y + w.height ? w.y + w.height : s.y;
  return R - Math.hypot(s.x - nx, s.y - ny);
}

interface Replay {
  readonly final: ReturnType<ReturnType<typeof createRound>['getState']>;
  readonly path: readonly BallState[];
  readonly fallbacks: number;
  readonly minHoleMargin: number;
}

/**
 * Girdileri bir GameRound'da oynatır; aynı girdileri paralel bir saf fizik
 * simülasyonunda da çalıştırır ve her adımda güvenlik denetimleri yapar.
 */
function replay(level: LevelDefinition, inputs: readonly ControlInput[]): Replay {
  const round = createRound(level);
  const sim = new BallSimulation({}, level.walls, level.spawn);
  const path: BallState[] = [];
  let minHoleMargin = Infinity;
  for (const [k, input] of inputs.entries()) {
    assert.equal(round.getState().status, 'playing', `${level.id}: adım ${k + 1} öncesinde tur bitmiş`);
    round.step(input);
    sim.step(input);
    const s = sim.getState();
    path.push(s);
    // Fizik: alan içinde, duvarlara girmeden.
    assert.ok(s.x >= R && s.x <= 320 - R && s.y >= R && s.y <= 320 - R, `${level.id}: adım ${k + 1} alan dışı`);
    for (const [j, wall] of level.walls.entries()) {
      assert.ok(wallPenetration(s, wall) <= 1e-8, `${level.id}: adım ${k + 1} walls[${j}] ihlali`);
    }
    for (const hole of level.holes) minHoleMargin = Math.min(minHoleMargin, Math.hypot(s.x - hole.x, s.y - hole.y) - hole.radius);
    // Tur topu, saf fizikle aynı yoldan gider (sonuç anında yalnızca hız sıfırlanır).
    const b = round.getState().ball;
    assert.equal(b.x, s.x);
    assert.equal(b.y, s.y);
  }
  return { final: round.getState(), path, fallbacks: sim.collisionFallbacks, minHoleMargin };
}

describe('üç bölüm gerçek fizikle kazanılır', () => {
  for (const id of ['level-01', 'level-02', 'level-03']) {
    test(`${id}: kayıtlı çözüm hedefe ulaşır`, (t) => {
      const level = levelOf(id);
      const fixture = loadFixture(`${id}.solution.json`);
      assert.equal(fixture.levelId, id);
      assert.equal(fixture.expectedStatus, 'won');

      const { final, path, fallbacks, minHoleMargin } = replay(level, fixture.inputs);
      assert.equal(final.status, 'won');
      assert.ok(final.outcome && final.outcome.status === 'won');
      assert.equal(final.outcome.reason, 'goal');
      assert.equal(final.outcome.step, fixture.totalSteps, 'son girdi sonucu üretir');
      assert.equal(final.ball.vx, 0);
      assert.equal(final.ball.vy, 0);
      // Top hedefin tamamen içinde (bağımsız hesap).
      const g = level.goal;
      assert.ok(Math.hypot(final.ball.x - g.x, final.ball.y - g.y) + R <= g.radius);
      // Hiçbir önceki adımda hedef veya delik koşulu sağlanmadı (bağımsız kehanet).
      for (const s of path.slice(0, -1)) {
        assert.ok(Math.hypot(s.x - g.x, s.y - g.y) + R > g.radius);
        for (const h of level.holes) assert.ok(Math.hypot(s.x - h.x, s.y - h.y) > h.radius);
      }
      // Güvenli duruş (geri alınmış hareket) hiç kullanılmadı.
      assert.equal(fallbacks, 0);
      if (level.holes.length > 0) assert.ok(minHoleMargin > 0);
      t.diagnostic(
        `${id}: ${fixture.totalSteps} adım (${(fixture.totalSteps / 60).toFixed(2)} sn), ` +
          `son (${final.ball.x.toFixed(2)}, ${final.ball.y.toFixed(2)}), deliğe en yakın pay ${minHoleMargin.toFixed(2)}`,
      );
    });
  }
});

describe('Level 02 ve Level 03 kaybedilebilir', () => {
  for (const id of ['level-02', 'level-03']) {
    test(`${id}: kayıtlı dikkatsiz oynanış deliğe düşer`, () => {
      const level = levelOf(id);
      const fixture = loadFixture(`${id}.loss.json`);
      assert.equal(fixture.expectedStatus, 'lost');
      const { final, fallbacks } = replay(level, fixture.inputs);
      assert.equal(final.status, 'lost');
      assert.ok(final.outcome && final.outcome.status === 'lost');
      assert.equal(final.outcome.holeIndex, fixture.expectedHoleIndex);
      assert.equal(final.outcome.step, fixture.totalSteps);
      const hole = level.holes[final.outcome.holeIndex];
      assert.ok(hole && Math.hypot(final.ball.x - hole.x, final.ball.y - hole.y) <= hole.radius);
      assert.deepEqual({ vx: final.ball.vx, vy: final.ball.vy }, { vx: 0, vy: 0 });
      assert.equal(fallbacks, 0);
    });
  }
});

test('aynı çözüm girdileri deterministik sonuç verir; reset sonrası tekrar aynı', () => {
  for (const id of ['level-01', 'level-02', 'level-03']) {
    const level = levelOf(id);
    const { inputs } = loadFixture(`${id}.solution.json`);
    const a = createRound(level);
    const b = createRound(level);
    for (const input of inputs) {
      a.step(input);
      b.step(input);
    }
    const sa = a.getState();
    assert.deepEqual(sa, b.getState());
    for (const key of ['x', 'y'] as const) assert.ok(Object.is(sa.ball[key], b.getState().ball[key]));
    a.reset();
    assert.deepEqual(a.getState().ball, { x: level.spawn.x, y: level.spawn.y, vx: 0, vy: 0 });
    for (const input of inputs) a.step(input);
    assert.deepEqual(a.getState(), sa);
  }
});

test('tek yönde sabit tam eğim hiçbir bölümü kazandırmaz (16 yön × 1500 adım)', () => {
  for (const level of catalog.list()) {
    for (let k = 0; k < 16; k++) {
      const angle = (k * Math.PI) / 8;
      const input = { x: Math.cos(angle), y: Math.sin(angle) };
      const round = createRound(level);
      for (let i = 0; i < 1500 && round.getState().status === 'playing'; i++) round.step(input);
      assert.notEqual(round.getState().status, 'won', `${level.id} yön ${k * 22.5}°`);
    }
  }
});

test('başlangıç ve hedef birbirinden anlamlı uzaklıktadır; zorluk ölçütleri artar', () => {
  const levels = catalog.list();
  for (const level of levels) {
    assert.ok(Math.hypot(level.spawn.x - level.goal.x, level.spawn.y - level.goal.y) >= 150, level.id);
  }
  const [l1, l2, l3] = levels;
  assert.ok(l1 && l2 && l3);
  assert.ok(l1.holes.length === 0 && l2.holes.length >= 2 && l2.holes.length <= 3 && l3.holes.length >= 4 && l3.holes.length <= 5);
  assert.ok(l1.walls.length < l2.walls.length && l2.walls.length < l3.walls.length);
});

test('kazanılan bölümün terminal sonucu dışarıdan değiştirilemez', () => {
  const level = levelOf('level-01');
  const { inputs } = loadFixture('level-01.solution.json');
  const round = createRound(level);
  for (const input of inputs) round.step(input);
  const state = round.getState();
  const before = JSON.stringify(state);
  assert.throws(() => {
    (state.outcome as { status: string }).status = 'lost';
  }, TypeError);
  assert.throws(() => {
    (state as { status: string }).status = 'playing';
  }, TypeError);
  for (let i = 0; i < 100; i++) round.step({ x: -1, y: -1 });
  assert.equal(JSON.stringify(round.getState()), before);
});
