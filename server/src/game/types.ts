// Oyun turu (delik, hedef ve sonuç) veri tipleri.
// Koordinatlar fizik çekirdeğiyle aynı mantıksal oyun birimidir (+X sağ, +Y aşağı).

import type { BallState, SpawnPoint, WallRect } from '../physics/types.js';

/** Dairesel delik (tuzak). (x, y) dairenin merkezidir. */
export interface Hole {
  readonly x: number;
  readonly y: number;
  readonly radius: number;
}

/** Dairesel hedef alanı. (x, y) dairenin merkezidir. */
export interface Goal {
  readonly x: number;
  readonly y: number;
  readonly radius: number;
}

export type RoundStatus = 'playing' | 'won' | 'lost';

/** Turun sonucu. `step`, sonucun oluştuğu adımın 1'den başlayan sırasıdır. */
export type RoundOutcome =
  | { readonly status: 'won'; readonly reason: 'goal'; readonly step: number }
  | { readonly status: 'lost'; readonly reason: 'hole'; readonly holeIndex: number; readonly step: number };

/** Turun dışarıya verilen, değiştirilemez durumu. */
export interface RoundState {
  readonly status: RoundStatus;
  readonly ball: BallState;
  /** Tur sürerken işlenen `step` çağrısı sayısı (geçersiz girdili adımlar dahil). */
  readonly stepCount: number;
  readonly outcome: RoundOutcome | null;
}

/**
 * Tur geometrisi. Duvarlar, delikler ve başlangıç konumu isteğe bağlıdır
 * (başlangıç verilmezse alanın merkezi); hedef zorunludur.
 */
export interface RoundGeometry {
  readonly walls?: readonly WallRect[];
  readonly holes?: readonly Hole[];
  readonly goal: Goal;
  readonly spawn?: SpawnPoint;
}
