// İsteğe bağlı başlangıç konumu (spawn) — Aşama 2.3.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { GameRound } from '../../src/game/gameRound.js';
import { BallSimulation } from '../../src/physics/ballSimulation.js';
import type { SpawnPoint } from '../../src/physics/types.js';

describe('varsayılan merkez davranışı korunur', () => {
  test('spawn verilmezse BallSimulation ve GameRound (160, 160) noktasından başlar ve oraya döner', () => {
    const sim = new BallSimulation();
    assert.deepEqual(sim.spawn, { x: 160, y: 160 });
    for (let i = 0; i < 30; i++) sim.step({ x: 1, y: -1 });
    sim.reset();
    assert.deepEqual(sim.getState(), { x: 160, y: 160, vx: 0, vy: 0 });

    const round = new GameRound({ goal: { x: 280, y: 40, radius: 24 } });
    assert.deepEqual(round.spawn, { x: 160, y: 160 });
    assert.deepEqual(round.getState().ball, { x: 160, y: 160, vx: 0, vy: 0 });
  });

  test('açıkça merkez verilmesi ile verilmemesi birebir aynı sonucu üretir', () => {
    const a = new BallSimulation({}, [{ x: 220, y: 100, width: 10, height: 120 }]);
    const b = new BallSimulation({}, [{ x: 220, y: 100, width: 10, height: 120 }], { x: 160, y: 160 });
    for (let i = 0; i < 400; i++) {
      const input = { x: Math.cos(i / 37), y: Math.sin(i / 23) };
      a.step(input);
      b.step(input);
    }
    assert.deepEqual(a.getState(), b.getState());
  });
});

describe('özel spawn ile başlangıç ve reset', () => {
  test('BallSimulation spawn noktasından sıfır hızla başlar, reset spawn noktasına döner', () => {
    const spawn = { x: 40, y: 34 };
    const sim = new BallSimulation({}, [], spawn);
    assert.deepEqual(sim.getState(), { x: 40, y: 34, vx: 0, vy: 0 });
    for (let i = 0; i < 60; i++) sim.step({ x: 1, y: 1 });
    assert.notDeepEqual(sim.getState(), { x: 40, y: 34, vx: 0, vy: 0 });
    sim.reset();
    assert.deepEqual(sim.getState(), { x: 40, y: 34, vx: 0, vy: 0 });

    spawn.x = 200; // dış nesne sonradan değişse de etkilemez
    sim.reset();
    assert.deepEqual(sim.spawn, { x: 40, y: 34 });
    assert.ok(Object.isFrozen(sim.spawn));
    assert.deepEqual(Object.keys(sim), ['config']);
  });

  test('GameRound kazanma ve kaybetmeden sonra kendi spawn noktasına döner', () => {
    const spawn: SpawnPoint = { x: 40, y: 280 };
    const won = new GameRound({ spawn, goal: { x: 200, y: 280, radius: 24 } });
    const lost = new GameRound({ spawn, holes: [{ x: 200, y: 280, radius: 16 }], goal: { x: 280, y: 40, radius: 24 } });
    for (const round of [won, lost]) {
      assert.deepEqual(round.getState().ball, { x: 40, y: 280, vx: 0, vy: 0 });
      for (let i = 0; i < 200; i++) round.step({ x: 1, y: 0 });
      assert.notEqual(round.getState().status, 'playing');
      round.reset();
      assert.deepEqual(round.getState(), {
        status: 'playing',
        ball: { x: 40, y: 280, vx: 0, vy: 0 },
        stepCount: 0,
        outcome: null,
      });
    }
    assert.equal(won.getState().status, 'playing');
  });

  test('geometri doğrulaması sabit merkez yerine gerçek spawn noktasını kullanır', () => {
    const centerHole = [{ x: 160, y: 160, radius: 20 }];
    const goal = { x: 280, y: 40, radius: 24 };
    // Merkezdeki delik, spawn merkezde değilse geçerlidir...
    assert.doesNotThrow(() => new GameRound({ spawn: { x: 40, y: 280 }, holes: centerHole, goal }));
    // ...ama varsayılan merkezle örtüşür.
    assert.throws(() => new GameRound({ holes: centerHole, goal }), /holes\[0\] topun başlangıç konumuyla örtüşüyor/);
    // Spawn'a yakın delik ve hedef reddedilir; temas kabul edilir (40 − 20 = 20 < 32; 72 − 40 = 32).
    assert.throws(
      () => new GameRound({ spawn: { x: 40, y: 280 }, holes: [{ x: 60, y: 280, radius: 16 }], goal }),
      /holes\[0\] topun başlangıç konumuyla örtüşüyor \(merkez 40, 280/,
    );
    assert.doesNotThrow(() => new GameRound({ spawn: { x: 40, y: 280 }, holes: [{ x: 72, y: 280, radius: 16 }], goal }));
    assert.throws(() => new GameRound({ spawn: { x: 40, y: 280 }, goal: { x: 70, y: 280, radius: 24 } }), /goal topun başlangıç/);
    // Duvar da gerçek spawn'a göre denetlenir.
    assert.throws(
      () => new BallSimulation({}, [{ x: 50, y: 270, width: 20, height: 20 }], { x: 40, y: 280 }),
      /walls\[0\] topun başlangıç konumuyla örtüşüyor \(merkez 40, 280/,
    );
    assert.doesNotThrow(() => new BallSimulation({}, [{ x: 56, y: 260, width: 20, height: 40 }], { x: 40, y: 280 }));
    assert.doesNotThrow(() => new BallSimulation({}, [{ x: 150, y: 150, width: 20, height: 20 }], { x: 40, y: 280 }));
  });
});

describe('geçersiz spawn reddedilir', () => {
  const rejected: ReadonlyArray<[string, unknown, typeof TypeError | typeof RangeError, RegExp]> = [
    ['null', null, TypeError, /spawn bir nesne olmalı/],
    ['sayı', 5, TypeError, /spawn bir nesne olmalı/],
    ['eksik y', { x: 40 }, TypeError, /spawn\.y bir sayı olmalı/],
    ['metin x', { x: '40', y: 40 }, TypeError, /spawn\.x bir sayı olmalı/],
    ['NaN', { x: Number.NaN, y: 40 }, RangeError, /spawn\.x sonlu olmalı/],
    ['Infinity', { x: 40, y: Number.POSITIVE_INFINITY }, RangeError, /spawn\.y sonlu olmalı/],
    ['sol kenardan taşma', { x: 15.999, y: 100 }, RangeError, /spawn topu oyun alanının dışına taşıyor/],
    ['alt kenardan taşma', { x: 100, y: 304.001 }, RangeError, /dışına taşıyor/],
    ['alan dışında', { x: -50, y: 400 }, RangeError, /dışına taşıyor/],
  ];
  for (const [name, spawn, errorType, message] of rejected) {
    test(name, () => {
      assert.throws(() => new BallSimulation({}, [], spawn as SpawnPoint), (error: unknown) => {
        assert.ok(error instanceof errorType, String(error));
        assert.match((error as Error).message, message);
        return true;
      });
    });
  }

  test('alan kenarına tam temas eden spawn kabul edilir', () => {
    for (const spawn of [{ x: 16, y: 16 }, { x: 304, y: 304 }, { x: 16, y: 304 }]) {
      assert.deepEqual(new BallSimulation({}, [], spawn).getState(), { ...spawn, vx: 0, vy: 0 });
    }
  });
});
