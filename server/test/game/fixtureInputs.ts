// Aşama 2.3 çözüm/kaybetme fixture'larını adım başına (x, y) girdilerine açar.

import { readFileSync } from 'node:fs';
import { join } from 'node:path';

import { serverRoot } from '../../src/levels/levelLoader.js';

export interface StepInput {
  readonly x: number;
  readonly y: number;
}

export interface FixtureInputs {
  readonly levelId: string;
  readonly inputs: readonly StepInput[];
  readonly totalSteps: number;
  readonly expectedHoleIndex: number | null;
}

export function fixtureInputs(name: string): FixtureInputs {
  const data = JSON.parse(readFileSync(join(serverRoot(), 'test', 'levels', 'solutions', name), 'utf8')) as {
    levelId: string;
    totalSteps: number;
    expectedHoleIndex?: number;
    segments: Array<{ x: number; y: number; steps: number }>;
  };
  const inputs = data.segments.flatMap((s) => Array.from({ length: s.steps }, () => ({ x: s.x, y: s.y })));
  return { levelId: data.levelId, inputs, totalSteps: data.totalSteps, expectedHoleIndex: data.expectedHoleIndex ?? null };
}
