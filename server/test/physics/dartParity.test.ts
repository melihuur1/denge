// Dart mobil prototipi ile TypeScript fizik çekirdeğinin sonuç uyumu.
// Beklenen değerler dartReference.ts içinde, Dart uygulamasından üretilmiştir.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { BallSimulation } from '../../src/physics/ballSimulation.js';
import { DART_REFERENCE, type ParitySegment } from './dartReference.js';
import { createLcg } from './lcg.js';

/** Konum (birim) ve hız (birim/sn) bileşenleri için mutlak tolerans. */
const TOLERANCE = 1e-9;

function runSegments(sim: BallSimulation, segments: readonly ParitySegment[]): void {
  for (const seg of segments) {
    if ('invalid' in seg) {
      for (let i = 0; i < seg.steps; i++) sim.step(null);
    } else if ('lcgSeed' in seg) {
      const next = createLcg(seg.lcgSeed);
      for (let i = 0; i < seg.steps; i++) {
        const x = next();
        const y = next();
        sim.step({ x, y });
      }
    } else {
      for (let i = 0; i < seg.steps; i++) sim.step({ x: seg.x, y: seg.y });
    }
  }
}

describe('Dart prototipiyle uyumluluk', () => {
  test('referans senaryolar mevcut', () => {
    assert.ok(DART_REFERENCE.length >= 8);
  });

  for (const scenario of DART_REFERENCE) {
    test(`${scenario.name}: ${scenario.label}`, () => {
      const sim = new BallSimulation();
      runSegments(sim, scenario.segments);
      const actual = sim.getState();
      for (const key of ['x', 'y', 'vx', 'vy'] as const) {
        const diff = Math.abs(actual[key] - scenario.expected[key]);
        assert.ok(
          diff <= TOLERANCE,
          `${key}: TS ${actual[key]} / Dart ${scenario.expected[key]} (fark ${diff})`,
        );
      }
    });
  }
});
