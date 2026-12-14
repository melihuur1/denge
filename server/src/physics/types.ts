// Top fiziği çekirdeğinin veri tipleri.
//
// Oyun koordinatları: +X sağ, +Y aşağı. Birimler ekran çözünürlüğünden
// bağımsız mantıksal oyun birimidir; süreler saniyedir.

/** Fizik parametreleri. Varsayılanlar mobil prototipte doğrulanan değerlerdir. */
export interface BallPhysicsConfig {
  /** Kare oyun alanının kenarı (birim). */
  readonly fieldSize: number;
  /** Topun yarıçapı (birim). Topun merkezi [ballRadius, fieldSize − ballRadius] aralığında kalır. */
  readonly ballRadius: number;
  /** Birim uzunluktaki kontrol girdisinde ivme (birim/sn²). */
  readonly maxAcceleration: number;
  /** Hız vektörünün en büyük büyüklüğü (birim/sn). */
  readonly maxSpeed: number;
  /** Üstel sürtünme katsayısı (sn⁻¹): her adımda `v *= exp(−friction·dt)`. */
  readonly friction: number;
  /** Sabit fizik adımı (sn). */
  readonly timeStep: number;
}

/**
 * Bir fizik adımı için kontrol girdisi (−1…+1 beklenir).
 *
 * `null`/`undefined` ya da sonlu sayı olmayan bir bileşen içeren girdi
 * GEÇERSİZ sayılır ve topu anında durdurur. Aralık dışındaki sonlu değerler
 * −1…+1 aralığına, vektör büyüklüğü de en fazla 1'e sınırlandırılır.
 */
export interface ControlInput {
  readonly x: number;
  readonly y: number;
}

/**
 * Eksenlere paralel dikdörtgen iç duvar. (x, y) sol üst köşedir (+Y aşağı);
 * dikdörtgen [x, x + width] × [y, y + height] bölgesini kaplar.
 */
export interface WallRect {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

/** Topun başlangıç (ve reset) merkezi. Verilmezse alanın merkezidir. */
export interface SpawnPoint {
  readonly x: number;
  readonly y: number;
}

/** Simülasyon durumunun dışarıya verilen, değiştirilemez kopyası. */
export interface BallState {
  readonly x: number;
  readonly y: number;
  readonly vx: number;
  readonly vy: number;
}
