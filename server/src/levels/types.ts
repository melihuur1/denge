// Bölüm veri modeli (şema sürümü 1).
//
// Bölümler yalnızca geometriyi ve meta veriyi tanımlar. Top yarıçapı ve fizik
// parametreleri her zaman fizik çekirdeğinin varsayılanlarıdır; JSON bunları
// değiştiremez (bilinmeyen alanlar reddedilir).

import type { Goal, Hole } from '../game/types.js';
import type { SpawnPoint, WallRect } from '../physics/types.js';

export const LEVEL_SCHEMA_VERSION = 1;

export const DIFFICULTIES = Object.freeze(['easy', 'medium', 'hard'] as const);
export type Difficulty = (typeof DIFFICULTIES)[number];

/** Doğrulanmış ve derinlemesine dondurulmuş bölüm tanımı. */
export interface LevelDefinition {
  readonly schemaVersion: typeof LEVEL_SCHEMA_VERSION;
  readonly id: string;
  readonly name: string;
  readonly description: string;
  readonly difficulty: Difficulty;
  readonly fieldSize: number;
  readonly spawn: SpawnPoint;
  readonly walls: readonly WallRect[];
  readonly holes: readonly Hole[];
  readonly goal: Goal;
}
