// Delik, hedef ve tur sonucu (Aşama 2.2).
//
// Beklentiler üretim kodundaki kural yardımcılarından bağımsızdır:
// - Delik/hedef koşulları bu dosyada `Math.hypot` ile ayrıca hesaplanır.
// - Beklenen sonuç adımı, aynı girdilerle yalnızca fizik çekirdeği çalıştırılarak
//   elde edilen referans yörünge üzerinde her adımda aranır (`expectedOutcome`).
// - Sınır değerleri tam sayılar ve 3-4-5 üçgenleriyle elle seçilmiştir.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { GameRound, isBallInHole, isBallInsideGoal } from '../../src/game/gameRound.js';
import { MIN_GOAL_MARGIN } from '../../src/game/geometry.js';
import type { Goal, Hole, RoundGeometry, RoundState } from '../../src/game/types.js';
import { BallSimulation, NEUTRAL_CONTROL } from '../../src/physics/ballSimulation.js';
import type { BallState, ControlInput, WallRect } from '../../src/physics/types.js';
import { createLcg } from '../physics/lcg.js';

const R = 16;
const FAR_GOAL: Goal = { x: 280, y: 40, radius: 24 };
const INITIAL: RoundState = { status: 'playing', ball: { x: 160, y: 160, vx: 0, vy: 0 }, stepCount: 0, outcome: null };

type Input = ControlInput | null;
type Phase = readonly [Input, number];

function inputsOf(...phases: Phase[]): Input[] {
  return phases.flatMap(([input, n]) => Array.from({ length: n }, () => input));
}

const distance = (s: { x: number; y: number }, c: { x: number; y: number }): number => Math.hypot(s.x - c.x, s.y - c.y);
const inHole = (s: BallState, h: Hole): boolean => distance(s, h) <= h.radius;
const inGoal = (s: BallState, g: Goal): boolean => distance(s, g) + R <= g.radius;

/** Delik ve hedef olmadan, aynı duvarlarla fizik çekirdeğinin yörüngesi. */
function trajectory(walls: readonly WallRect[], inputs: readonly Input[]): BallState[] {
  const sim = new BallSimulation({}, walls);
  return inputs.map((input) => {
    sim.step(input);
    return sim.getState();
  });
}

interface Expected {
  readonly status: 'won' | 'lost';
  readonly step: number;
  readonly holeIndex: number;
  readonly ball: BallState;
}

/** Bağımsız kehanet: yörüngede koşulun ilk sağlandığı adım. */
function expectedOutcome(geometry: RoundGeometry, inputs: readonly Input[]): Expected | null {
  const path = trajectory(geometry.walls ?? [], inputs);
  for (const [k, s] of path.entries()) {
    const holeIndex = (geometry.holes ?? []).findIndex((h) => inHole(s, h));
    if (holeIndex >= 0) return { status: 'lost', step: k + 1, holeIndex, ball: s };
    if (inGoal(s, geometry.goal)) return { status: 'won', step: k + 1, holeIndex: -1, ball: s };
  }
  return null;
}

function play(round: GameRound, inputs: readonly Input[]): void {
  for (const input of inputs) round.step(input);
}

/** Turun sonucunu kehanetle karşılaştırır. */
function assertOutcome(round: GameRound, expected: Expected | null): void {
  const state = round.getState();
  if (expected === null) {
    assert.equal(state.status, 'playing');
    assert.equal(state.outcome, null);
    return;
  }
  const { x, y } = expected.ball;
  assert.deepEqual(state.ball, { x, y, vx: 0, vy: 0 }, 'son konum korunur, hız sıfırlanır');
  assert.equal(state.status, expected.status);
  assert.equal(state.stepCount, expected.step);
  if (expected.status === 'lost') {
    assert.deepEqual(state.outcome, { status: 'lost', reason: 'hole', holeIndex: expected.holeIndex, step: expected.step });
  } else {
    assert.deepEqual(state.outcome, { status: 'won', reason: 'goal', step: expected.step });
  }
}

test('başlangıçta tur playing durumundadır ve top (160, 160) noktasında durur', () => {
  const round = new GameRound({ goal: FAR_GOAL });
  assert.deepEqual(round.getState(), INITIAL);
  assert.ok(Object.isFrozen(round.getState()));
  assert.equal(round.step(NEUTRAL_CONTROL), 'playing');
});

describe('delik', () => {
  test('topa yaklaşırken kenar teması kaybettirmez; merkez girince ilk adımda kaybedilir', () => {
    const hole = { x: 260, y: 160, radius: 16 };
    const geometry = { holes: [hole], goal: FAR_GOAL };
    const inputs = inputsOf([{ x: 1, y: 0 }, 200]);
    const expected = expectedOutcome(geometry, inputs);
    assert.ok(expected && expected.status === 'lost');

    const round = new GameRound(geometry);
    let edgeOverlapWhilePlaying = 0;
    for (const [k, input] of inputs.entries()) {
      round.step(input);
      const s = round.getState();
      if (k + 1 < expected.step) {
        assert.equal(s.status, 'playing', `adım ${k + 1}`);
        const d = distance(s.ball, hole);
        if (d < hole.radius + R) edgeOverlapWhilePlaying++; // top kenarı deliğin üstünde
      }
    }
    assert.ok(edgeOverlapWhilePlaying > 0, 'kenar teması sırasında oyun sürmeli');
    assertOutcome(round, expected);
  });

  test('merkezi hiç deliğe girmeyen top (en yakın uzaklık 20) oyunu sürdürür', () => {
    const hole = { x: 260, y: 180, radius: 16 };
    const round = new GameRound({ holes: [hole], goal: FAR_GOAL });
    let minDistance = Infinity;
    for (let i = 0; i < 300; i++) {
      assert.equal(round.step({ x: 1, y: 0 }), 'playing');
      minDistance = Math.min(minDistance, distance(round.getState().ball, hole));
    }
    // Yörünge y = 160, delik merkezi y = 180: uzaklık hiçbir zaman 20'nin altına inemez.
    assert.ok(minDistance >= 20, `en yakın uzaklık ${minDistance}`);
    assert.ok(minDistance < hole.radius + R, 'top kenarı deliğin üzerinden geçti');
    assert.deepEqual(round.getState().ball, { x: 304, y: 160, vx: 0, vy: 0 });
  });

  test('tam sınır: duvarda duran topun merkezi delik kenarına tam 16 uzaklıktaysa kaybedilir', () => {
    const walls = [{ x: 220, y: 100, width: 10, height: 120 }]; // top x = 204'te durur
    const geometry = { walls, holes: [{ x: 204, y: 176, radius: 16 }], goal: FAR_GOAL };
    const inputs = inputsOf([{ x: 1, y: 0 }, 200]);
    const expected = expectedOutcome(geometry, inputs);
    assert.ok(expected);
    assert.deepEqual(expected.ball, { x: 204, y: 160, vx: 0, vy: 0 });
    const round = new GameRound(geometry);
    play(round, inputs);
    assertOutcome(round, expected);
  });

  test('aynı yerde delik merkezi 0,5 uzakta olursa (uzaklık 16,5) top kenarı deliğe binse de oyun sürer', () => {
    const walls = [{ x: 220, y: 100, width: 10, height: 120 }];
    const round = new GameRound({ walls, holes: [{ x: 204, y: 176.5, radius: 16 }], goal: FAR_GOAL });
    for (let i = 0; i < 600; i++) assert.equal(round.step({ x: 1, y: 0 }), 'playing');
    assert.deepEqual(round.getState().ball, { x: 204, y: 160, vx: 0, vy: 0 });
  });

  test('birden fazla delikte tetiklenen deliğin indisi doğru belirlenir', () => {
    const holes = [
      { x: 60, y: 60, radius: 16 },
      { x: 260, y: 160, radius: 20 },
      { x: 160, y: 264, radius: 16 },
    ];
    const goal = { x: 276, y: 280, radius: 24 };
    const cases: ReadonlyArray<[ControlInput, number]> = [
      [{ x: -1, y: -1 }, 0],
      [{ x: 1, y: 0 }, 1],
      [{ x: 0, y: 1 }, 2],
    ];
    for (const [input, index] of cases) {
      const geometry = { holes, goal };
      const inputs = inputsOf([input, 300]);
      const expected = expectedOutcome(geometry, inputs);
      assert.ok(expected && expected.holeIndex === index, `beklenen indis ${index}`);
      const round = new GameRound(geometry);
      play(round, inputs);
      assertOutcome(round, expected);
    }
  });
});

describe('hedef', () => {
  test('kısmi giriş: merkez hedef dairesinde olsa da top tamamen girmedikçe oyun sürer', () => {
    const goal = { x: 260, y: 172, radius: 24 }; // en yakın merkez uzaklığı 12 > 24 − 16
    const round = new GameRound({ goal });
    let centerInsideGoalSteps = 0;
    for (let i = 0; i < 300; i++) {
      assert.equal(round.step({ x: 1, y: 0 }), 'playing');
      const d = distance(round.getState().ball, goal);
      if (d < goal.radius) centerInsideGoalSteps++;
      assert.ok(d + R > goal.radius);
    }
    assert.ok(centerInsideGoalSteps > 0);
  });

  test('top tamamen hedefe girdiği ilk adımda kazanılır; durması gerekmez', () => {
    const geometry = { goal: { x: 260, y: 160, radius: 24 } };
    const inputs = inputsOf([{ x: 1, y: 0 }, 200]);
    const expected = expectedOutcome(geometry, inputs);
    assert.ok(expected && expected.status === 'won');
    assert.ok(expected.ball.vx > 100, `tetiklendiğinde top hareket hâlinde (${expected.ball.vx})`);
    const round = new GameRound(geometry);
    play(round, inputs);
    assertOutcome(round, expected);
  });
});

describe('tetikleme sınırları (kural fonksiyonları, elle hesaplanmış değerler)', () => {
  test('delik: uzaklık = yarıçap tetikler; biraz fazlası ve yalnızca kenar teması tetiklemez', () => {
    const hole = { x: 100, y: 100, radius: 16 };
    assert.equal(isBallInHole(116, 100, hole), true);
    assert.equal(isBallInHole(116.000001, 100, hole), false);
    assert.equal(isBallInHole(130, 100, hole), false, 'kenarlar örtüşür (30 < 32) ama merkez dışarıda');
    assert.equal(isBallInHole(112, 116, { x: 100, y: 100, radius: 20 }), true, '3-4-5: uzaklık 20');
    assert.equal(isBallInHole(112, 116, { x: 100, y: 100, radius: 19.999 }), false);
  });

  test('hedef: uzaklık + 16 = yarıçap kazandırır; merkezin içeride olması yetmez', () => {
    const goal = { x: 100, y: 100, radius: 24 };
    assert.equal(isBallInsideGoal(108, 100, R, goal), true, '8 + 16 = 24');
    assert.equal(isBallInsideGoal(108.000001, 100, R, goal), false);
    assert.equal(isBallInsideGoal(115, 100, R, goal), false, 'merkez içeride, top taşıyor');
    assert.equal(isBallInsideGoal(106, 108, R, { x: 100, y: 100, radius: 26 }), true, '3-4-5: 10 + 16 = 26');
    assert.equal(isBallInsideGoal(106, 108, R, { x: 100, y: 100, radius: 25.999 }), false);
  });

  test('en küçük yarıçaplar: delik ≥ 16, hedef ≥ 24', () => {
    assert.equal(MIN_GOAL_MARGIN, 8);
    assert.doesNotThrow(() => new GameRound({ holes: [{ x: 60, y: 60, radius: 16 }], goal: { x: 280, y: 40, radius: 24 } }));
  });
});

describe('en yüksek normal oyun hızında geçiş (60 Hz ayrık tetikleme)', () => {
  // Sol duvardan sağa tam girdi: top ≈222 birim/sn hıza (limit 226,8) ulaşır.
  const fastInputs = inputsOf([{ x: -1, y: 0 }, 120], [{ x: 1, y: 0 }, 200]);

  for (const [name, geometry, status] of [
    ['deliğin içinden geçen top kaybeder', { holes: [{ x: 280, y: 160, radius: 16 }], goal: { x: 40, y: 280, radius: 24 } }, 'lost'],
    ['hedefin içinden geçen top kazanır', { goal: { x: 276, y: 160, radius: 24 } }, 'won'],
  ] as const) {
    test(name, () => {
      const expected = expectedOutcome(geometry, fastInputs);
      assert.ok(expected && expected.status === status);
      const path = trajectory([], fastInputs);
      const before = path[expected.step - 2];
      assert.ok(before && expected.ball.vx > 220, `tetikleme hızı ${expected.ball.vx}`);
      assert.ok(expected.ball.x - before.x > 3.6, 'adım başına yol > 3,6 birim');
      const round = new GameRound(geometry);
      play(round, fastInputs);
      assertOutcome(round, expected);
    });
  }

  test('BELGELENMİŞ SINIRLAMA: iki örnek arasında kalan kısa teğetsel kiriş kaçırılabilir', () => {
    const path = trajectory([], fastInputs);
    const k = path.findIndex((s) => s.x >= 248);
    const a = path[k];
    const b = path[k + 1];
    assert.ok(a && b);
    const gap = b.x - a.x; // ≈3,7 birim
    const halfChord = 0.4 * gap; // kiriş, örnek aralığından kısa
    const offset = Math.sqrt(R * R - halfChord * halfChord); // yörüngenin delik merkezine uzaklığı < 16
    const hole = { x: (a.x + b.x) / 2, y: 160 + offset, radius: R };
    // Bağımsız geometri: sürekli yol deliğin içinden geçer, ama hiçbir örnek içeride değildir.
    assert.ok(offset < hole.radius);
    assert.ok(path.every((s) => distance(s, hole) > hole.radius));

    const missed = new GameRound({ holes: [hole], goal: { x: 40, y: 280, radius: 24 } });
    play(missed, fastInputs);
    assert.equal(missed.getState().status, 'playing', 'ayrık kontrol bu geçişi kaçırır');

    // Aynı delik yörüngeye 1 birim daha yakın olursa kiriş (≈11) adımdan uzundur ve tetiklenir.
    const caught = new GameRound({ holes: [{ ...hole, y: hole.y - 1 }], goal: { x: 40, y: 280, radius: 24 } });
    play(caught, fastInputs);
    assert.equal(caught.getState().status, 'lost');

    // Kaçırılabilecek bant genişliği: adım başına en fazla yol s = 260/60 ≈ 4,33 için
    // delik (ρ = 16) ve en küçük hedef bölgesi (ρ = 24 − 16 = 8): ρ − √(ρ² − (s/2)²).
    const s = 260 / 60;
    const band = (rho: number): number => rho - Math.sqrt(rho * rho - (s / 2) ** 2);
    assert.ok(band(16) < 0.15 && band(8) < 0.3);
  });
});

test('duvar nedeniyle erişilemeyen delik ve hedef tetiklenmez', () => {
  const walls = [{ x: 220, y: 0, width: 10, height: 320 }]; // alanı tamamen ikiye böler
  const holes = [{ x: 246, y: 110, radius: 16 }]; // duvara temas eder
  const goal = { x: 254, y: 220, radius: 24 }; // duvara temas eder
  const round = new GameRound({ walls, holes, goal });
  const next = createLcg(91);
  for (let i = 0; i < 5000; i++) {
    const input = i % 40 < 30 ? { x: 1, y: next() / 2 } : { x: next(), y: next() };
    assert.equal(round.step(input), 'playing', `adım ${i + 1}`);
    assert.ok(round.getState().ball.x <= 204);
  }
});

describe('terminal durumlar', () => {
  const lostGeometry = { holes: [{ x: 260, y: 160, radius: 16 }], goal: FAR_GOAL };
  const wonGeometry = { goal: { x: 260, y: 160, radius: 24 } };

  for (const [name, geometry, status] of [
    ['kaybettikten sonra', lostGeometry, 'lost'],
    ['kazandıktan sonra', wonGeometry, 'won'],
  ] as const) {
    test(`${name} hareket durur; yeni girdiler durumu ve sonucu değiştirmez`, () => {
      const round = new GameRound(geometry);
      play(round, inputsOf([{ x: 1, y: 0 }, 200]));
      const final = round.getState();
      assert.equal(final.status, status);
      assert.equal(final.ball.vx, 0);
      assert.equal(final.ball.vy, 0);
      assert.ok(final.outcome && Object.isFrozen(final.outcome));

      const next = createLcg(5);
      for (let i = 0; i < 300; i++) {
        const input = i % 9 === 0 ? null : i % 13 === 0 ? { x: Number.NaN, y: 0 } : { x: next(), y: next() };
        assert.equal(round.step(input), status);
        assert.deepEqual(round.getState(), final);
      }
    });
  }
});

describe('reset', () => {
  for (const [name, geometry] of [
    ['kaybettikten sonra', { holes: [{ x: 260, y: 160, radius: 16 }], goal: FAR_GOAL }],
    ['kazandıktan sonra', { goal: { x: 260, y: 160, radius: 24 } }],
  ] as const) {
    test(`${name} reset: başlangıç durumu, aynı geometri, yeniden oynayınca aynı sonuç`, () => {
      const round = new GameRound(geometry);
      const walls = round.walls;
      const holes = round.holes;
      const goal = round.goal;
      const inputs = inputsOf([{ x: 1, y: 0 }, 200]);
      play(round, inputs);
      const first = round.getState();
      assert.notEqual(first.status, 'playing');

      round.reset();
      assert.deepEqual(round.getState(), INITIAL);
      assert.equal(round.walls, walls);
      assert.equal(round.holes, holes);
      assert.equal(round.goal, goal);

      play(round, inputs);
      assert.deepEqual(round.getState(), first);
    });
  }

  test('tur sürerken reset de başlangıç durumuna döndürür', () => {
    const round = new GameRound({ goal: FAR_GOAL });
    play(round, inputsOf([{ x: -0.3, y: 0.8 }, 40]));
    round.reset();
    assert.deepEqual(round.getState(), INITIAL);
  });
});

describe('geçersiz kontrol girdileri', () => {
  test('geçersiz girdi topu güvenle durdurur, kaybettirmez; geçerli girdiyle oyun sürer', () => {
    const geometry = { holes: [{ x: 260, y: 160, radius: 16 }], goal: FAR_GOAL };
    const invalid: Input[] = [null, { x: Number.NaN, y: 0 }, { x: 0, y: Number.POSITIVE_INFINITY }, 'sağ' as unknown as Input];
    const inputs = [
      ...inputsOf([{ x: 1, y: 0 }, 30]),
      ...Array.from({ length: 60 }, (_, i) => invalid[i % invalid.length] ?? null),
      ...inputsOf([{ x: 1, y: 0 }, 200]),
    ];
    const round = new GameRound(geometry);
    play(round, inputs.slice(0, 30));
    const moving = round.getState().ball;
    assert.ok(moving.vx > 0);
    for (let i = 30; i < 90; i++) {
      assert.equal(round.step(inputs[i]), 'playing');
      const s = round.getState();
      assert.deepEqual(s.ball, { x: moving.x, y: moving.y, vx: 0, vy: 0 });
      assert.equal(s.stepCount, i + 1);
    }
    play(round, inputs.slice(90));
    assertOutcome(round, expectedOutcome(geometry, inputs));
  });

  test('yalnızca geçersiz girdiyle 10.000 adım: tur sürer, top başlangıçta kalır', () => {
    const round = new GameRound({ holes: [{ x: 192, y: 160, radius: 16 }], goal: FAR_GOAL }); // delik başlangıç topuna temas eder
    for (let i = 0; i < 10_000; i++) assert.equal(round.step(i % 2 ? null : { x: Number.NaN, y: 1 }), 'playing');
    assert.deepEqual(round.getState().ball, INITIAL.ball);
  });
});

describe('geometri doğrulaması', () => {
  const G = FAR_GOAL;
  const rejected: ReadonlyArray<[string, unknown, typeof TypeError | typeof RangeError, RegExp]> = [
    ['geometri nesne değil', null, TypeError, /geometry bir nesne olmalı/],
    ['hedef yok', { holes: [] }, TypeError, /goal bir nesne olmalı/],
    ['delikler dizi değil', { goal: G, holes: {} }, TypeError, /holes bir dizi olmalı/],
    ['delik null', { goal: G, holes: [null] }, TypeError, /holes\[0\] bir nesne olmalı/],
    ['yarıçap eksik', { goal: G, holes: [{ x: 60, y: 60 }] }, TypeError, /holes\[0\]\.radius bir sayı olmalı/],
    ['metin koordinat', { goal: G, holes: [{ x: '60', y: 60, radius: 16 }] }, TypeError, /holes\[0\]\.x bir sayı olmalı/],
    ['NaN koordinat', { goal: G, holes: [{ x: 60, y: Number.NaN, radius: 16 }] }, RangeError, /holes\[0\]\.y sonlu olmalı/],
    ['sonsuz hedef yarıçapı', { goal: { ...G, radius: Number.POSITIVE_INFINITY } }, RangeError, /goal\.radius sonlu olmalı/],
    ['küçük delik', { goal: G, holes: [{ x: 60, y: 60, radius: 15.999 }] }, RangeError, /holes\[0\]\.radius en az top yarıçapı \(16\)/],
    ['küçük hedef', { goal: { ...G, radius: 23.999 } }, RangeError, /goal\.radius en az 24/],
    ['alan dışına taşan delik', { goal: G, holes: [{ x: 10, y: 60, radius: 16 }] }, RangeError, /holes\[0\] oyun alanının/],
    ['alan dışına taşan hedef', { goal: { x: 280, y: 300, radius: 24 } }, RangeError, /goal oyun alanının/],
    ['duvarla örtüşen delik', { walls: [{ x: 40, y: 40, width: 40, height: 10 }], goal: G, holes: [{ x: 60, y: 60, radius: 16 }] }, RangeError, /holes\[0\] ve walls\[0\] örtüşüyor/],
    ['duvarla örtüşen hedef', { walls: [{ x: 260, y: 50, width: 40, height: 10 }], goal: G }, RangeError, /goal ve walls\[0\] örtüşüyor/],
    ['örtüşen delikler', { goal: G, holes: [{ x: 60, y: 60, radius: 16 }, { x: 80, y: 60, radius: 16 }] }, RangeError, /holes\[1\] ve holes\[0\] örtüşüyor/],
    ['hedefle örtüşen delik', { goal: G, holes: [{ x: 250, y: 40, radius: 16 }] }, RangeError, /goal ve holes\[0\] örtüşüyor/],
    ['başlangıç topuyla örtüşen delik', { goal: G, holes: [{ x: 190, y: 160, radius: 16 }] }, RangeError, /holes\[0\] topun başlangıç konumuyla örtüşüyor/],
    ['başlangıç topuyla örtüşen hedef', { goal: { x: 195, y: 160, radius: 24 } }, RangeError, /goal topun başlangıç konumuyla örtüşüyor/],
    ['başlangıç topunu içeren hedef', { goal: { x: 160, y: 160, radius: 60 } }, RangeError, /goal topun başlangıç konumuyla örtüşüyor/],
    ['geçersiz duvarlar', { goal: G, walls: [{ x: 20, y: 200, width: 40, height: 40 }, { x: 50, y: 230, width: 40, height: 40 }] }, RangeError, /walls\[1\] ve walls\[0\] örtüşüyor/],
  ];
  for (const [name, geometry, errorType, message] of rejected) {
    test(`reddedilir: ${name}`, () => {
      assert.throws(() => new GameRound(geometry as RoundGeometry), (error: unknown) => {
        assert.ok(error instanceof errorType, `hata türü: ${String(error)}`);
        assert.match((error as Error).message, message);
        return true;
      });
    });
  }

  test('temas kabul edilir (uzaklık tam olarak yarıçaplar toplamı / yarıçap)', () => {
    const accepted: ReadonlyArray<[string, RoundGeometry]> = [
      ['alan kenarına temas eden delik', { goal: G, holes: [{ x: 16, y: 60, radius: 16 }] }],
      ['duvara temas eden delik', { walls: [{ x: 40, y: 40, width: 40, height: 10 }], goal: G, holes: [{ x: 60, y: 66, radius: 16 }] }],
      ['birbirine temas eden delikler', { goal: G, holes: [{ x: 60, y: 100, radius: 16 }, { x: 92, y: 100, radius: 16 }] }],
      ['hedefe temas eden delik', { goal: G, holes: [{ x: 240, y: 40, radius: 16 }] }],
      ['duvara temas eden hedef', { walls: [{ x: 260, y: 64, width: 40, height: 10 }], goal: G }],
      ['başlangıç topuna temas eden delik', { goal: G, holes: [{ x: 192, y: 160, radius: 16 }] }],
      ['başlangıç topuna çapraz temas eden delik (3-4-5)', { goal: G, holes: [{ x: 184, y: 192, radius: 24 }] }],
      ['başlangıç topuna temas eden hedef', { goal: { x: 200, y: 160, radius: 24 } }],
    ];
    for (const [name, geometry] of accepted) {
      const round = new GameRound(geometry);
      assert.equal(round.step(NEUTRAL_CONTROL), 'playing', name);
      assert.deepEqual(round.getState().ball, INITIAL.ball, name);
    }
  });
});

test('geometri ve durum nesneleri değiştirilemez; dış nesneler sonradan değişse de tur etkilenmez', () => {
  const walls: WallRect[] = [{ x: 220, y: 100, width: 10, height: 120 }];
  const holes: Hole[] = [{ x: 260, y: 40, radius: 16 }];
  const goal = { x: 204, y: 270, radius: 24 };
  const round = new GameRound({ walls, holes, goal });
  const pristine = new GameRound({
    walls: [{ x: 220, y: 100, width: 10, height: 120 }],
    holes: [{ x: 260, y: 40, radius: 16 }],
    goal: { x: 204, y: 270, radius: 24 },
  });

  (walls[0]! as { x: number }).x = 0;
  (holes[0]! as { y: number }).y = 160;
  holes.push({ x: 180, y: 220, radius: 16 });
  goal.radius = 300;

  assert.deepEqual(round.holes, [{ x: 260, y: 40, radius: 16 }]);
  assert.deepEqual(round.goal, { x: 204, y: 270, radius: 24 });
  for (const obj of [round.walls, round.holes, round.goal, round.holes[0], round.getState(), round.getState().ball]) {
    assert.ok(Object.isFrozen(obj));
  }
  assert.throws(() => (round.holes as Hole[]).push({ x: 1, y: 1, radius: 16 }), TypeError);
  assert.throws(() => {
    (round.goal as { radius: number }).radius = 1;
  }, TypeError);
  const state = round.getState();
  assert.throws(() => {
    (state as { status: string }).status = 'won';
  }, TypeError);
  assert.notEqual(round.getState(), state, 'her çağrı yeni kopya');
  assert.deepEqual(Object.keys(round), [], 'iç alanlar dışarıdan görünmez');

  const inputs = inputsOf([{ x: 0.4, y: 1 }, 400]);
  play(round, inputs);
  play(pristine, inputs);
  assert.deepEqual(round.getState(), pristine.getState());
  assert.equal(round.getState().status, 'won');
});

test('regresyon: getState().outcome dışarıdan değiştirilerek iç sonuç bozulamaz', () => {
  for (const geometry of [
    { goal: { x: 260, y: 160, radius: 24 } },
    { holes: [{ x: 260, y: 160, radius: 16 }], goal: FAR_GOAL },
  ]) {
    const round = new GameRound(geometry);
    play(round, inputsOf([{ x: 1, y: 0 }, 200]));
    const state = round.getState();
    const outcome = state.outcome as Record<string, unknown> | null;
    assert.ok(outcome && Object.isFrozen(outcome));
    const snapshot = JSON.parse(JSON.stringify(state)) as unknown;
    assert.throws(() => {
      outcome['status'] = outcome['status'] === 'won' ? 'lost' : 'won';
    }, TypeError);
    assert.throws(() => {
      outcome['step'] = 1;
    }, TypeError);
    assert.throws(() => Object.defineProperty(outcome, 'holeIndex', { value: 99 }), TypeError);
    assert.throws(() => {
      delete outcome['reason'];
    }, TypeError);
    assert.deepEqual(round.getState(), snapshot);
    assert.equal(round.step({ x: -1, y: 0 }), state.status);
    assert.deepEqual(round.getState(), snapshot);
  }
});

test('bağımsız turlar birbirini etkilemez', () => {
  const a = new GameRound({ holes: [{ x: 260, y: 160, radius: 16 }], goal: FAR_GOAL });
  const b = new GameRound({ goal: { x: 160, y: 260, radius: 24 } });
  play(a, inputsOf([{ x: 1, y: 0 }, 200]));
  assert.equal(a.getState().status, 'lost');
  assert.deepEqual(b.getState(), INITIAL);
  const aState = a.getState();
  play(b, inputsOf([{ x: 0, y: 1 }, 200]));
  assert.equal(b.getState().status, 'won');
  assert.deepEqual(a.getState(), aState);
  b.reset();
  assert.deepEqual(a.getState(), aState);
});

describe('determinizm ve rastgele kehanet karşılaştırması', () => {
  const geometry: RoundGeometry = {
    walls: [
      { x: 100, y: 60, width: 10, height: 80 },
      { x: 210, y: 180, width: 80, height: 10 },
    ],
    holes: [
      { x: 60, y: 260, radius: 18 },
      { x: 250, y: 100, radius: 16 },
      { x: 140, y: 240, radius: 16 },
    ],
    goal: { x: 270, y: 260, radius: 28 },
  };

  /** Her 30 adımda bir yeni yön; −2…+2 aralığı ve ara sıra geçersiz girdi. */
  function randomInputs(seed: number, count: number): Input[] {
    const next = createLcg(seed);
    const inputs: Input[] = [];
    let current: Input = { x: 0, y: 0 };
    for (let i = 0; i < count; i++) {
      if (i % 30 === 0) current = { x: next(), y: next() };
      inputs.push(i % 97 === 0 ? null : current);
    }
    return inputs;
  }

  test('aynı girdilerle iki tur birebir aynı sonucu ve durumu üretir; sonuç kehanetle aynıdır', (t) => {
    const counts = { won: 0, lost: 0, playing: 0 };
    for (let seed = 1; seed <= 60; seed++) {
      const inputs = randomInputs(seed, 3000);
      const a = new GameRound(geometry);
      const b = new GameRound(geometry);
      for (const input of inputs) {
        a.step(input);
        b.step(input);
      }
      const sa = a.getState();
      const sb = b.getState();
      assert.deepEqual(sa, sb, `tohum ${seed}`);
      for (const key of ['x', 'y', 'vx', 'vy'] as const) assert.ok(Object.is(sa.ball[key], sb.ball[key]));
      assertOutcome(a, expectedOutcome(geometry, inputs));
      counts[sa.status]++;
    }
    t.diagnostic(`60 tohum: won=${counts.won}, lost=${counts.lost}, playing=${counts.playing}`);
    assert.ok(counts.won > 0 && counts.lost > 0, 'iki sonuç türü de oluşmalı');
  });
});
