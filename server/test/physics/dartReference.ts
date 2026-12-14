// OTOMATİK ÜRETİLDİ, elle düzenlemeyin. Yeniden üretmek için: tools/parity/README.md
//
// Mobil Dart prototipinin (mobile/lib/game/prototype/ball_simulation.dart)
// varsayılan parametrelerle ürettiği referans sonuçlar (Dart SDK 3.14.0).
// Yalnızca duvarsız fizik çekirdeğini kapsar.
// Valid segmentler Dart'ta `step(x, y)` ile, geçersiz segmentler
// `advance(timeStep, GameControl.invalid())` ile çalıştırıldı.
// lcgSeed: Park–Miller (state = state·16807 mod 2^31−1), her adımda önce x
// sonra y için `state / (2^31−1) · 4 − 2`.

export type ParitySegment =
  | { readonly steps: number; readonly x: number; readonly y: number }
  | { readonly steps: number; readonly invalid: true }
  | { readonly steps: number; readonly lcgSeed: number };

export interface ParityScenario {
  readonly name: string;
  readonly label: string;
  readonly segments: readonly ParitySegment[];
  readonly expected: { readonly x: number; readonly y: number; readonly vx: number; readonly vy: number };
}

export const DART_REFERENCE: readonly ParityScenario[] = [
  {
    name: "right60",
    label: "60 adım sağ (tam girdi, duvara ulaşır)",
    segments: [{ steps: 60, x: 1, y: 0 }],
    expected: { x: 304, y: 160, vx: 0, vy: 0 },
  },
  {
    name: "left60",
    label: "60 adım sol (tam girdi, duvara ulaşır)",
    segments: [{ steps: 60, x: -1, y: 0 }],
    expected: { x: 16, y: 160, vx: 0, vy: 0 },
  },
  {
    name: "up60",
    label: "60 adım yukarı (tam girdi, duvara ulaşır)",
    segments: [{ steps: 60, x: 0, y: -1 }],
    expected: { x: 160, y: 16, vx: 0, vy: 0 },
  },
  {
    name: "down60",
    label: "60 adım aşağı (tam girdi, duvara ulaşır)",
    segments: [{ steps: 60, x: 0, y: 1 }],
    expected: { x: 160, y: 304, vx: 0, vy: 0 },
  },
  {
    name: "right60Half",
    label: "60 adım sağ (0.5)",
    segments: [{ steps: 60, x: 0.5, y: 0 }],
    expected: { x: 236.23278887596229, y: 160, vx: 106.48926146134133, vy: 0 },
  },
  {
    name: "left60Half",
    label: "60 adım sol (−0.5)",
    segments: [{ steps: 60, x: -0.5, y: 0 }],
    expected: { x: 83.76721112403769, y: 160, vx: -106.48926146134133, vy: 0 },
  },
  {
    name: "up60Half",
    label: "60 adım yukarı (−0.5)",
    segments: [{ steps: 60, x: 0, y: -0.5 }],
    expected: { x: 160, y: 83.76721112403769, vx: 0, vy: -106.48926146134133 },
  },
  {
    name: "down60Half",
    label: "60 adım aşağı (0.5)",
    segments: [{ steps: 60, x: 0, y: 0.5 }],
    expected: { x: 160, y: 236.23278887596229, vx: 0, vy: 106.48926146134133 },
  },
  {
    name: "diagonal120",
    label: "120 adım çapraz (1, 1), köşeye ulaşır",
    segments: [{ steps: 120, x: 1, y: 1 }],
    expected: { x: 304, y: 304, vx: 0, vy: 0 },
  },
  {
    name: "diagonal40",
    label: "40 adım çapraz (1, 1)",
    segments: [{ steps: 40, x: 1, y: 1 }],
    expected: { x: 219.60855678397076, y: 219.60855678397076, vx: 135.5532604393978, vy: 135.5532604393978 },
  },
  {
    name: "partialDiagonal120",
    label: "120 adım kısmi çapraz (0.45, −0.3)",
    segments: [{ steps: 120, x: 0.45, y: -0.3 }],
    expected: { x: 304, y: 47.58533739823251, vx: 0, vy: -67.77892807183117 },
  },
  {
    name: "neutralAfterMove",
    label: "30 sağ + 120 nötr",
    segments: [{ steps: 30, x: 1, y: 0 }, { steps: 120, x: 0, y: 0 }],
    expected: { x: 273.1637501126115, y: 160, vx: 0.6317723972435507, vy: 0 },
  },
  {
    name: "wallHit",
    label: "180 adım sağ (duvara çarpma)",
    segments: [{ steps: 180, x: 1, y: 0 }],
    expected: { x: 304, y: 160, vx: 0, vy: 0 },
  },
  {
    name: "wallSlide",
    label: "120 sağ + 60 sağ-yukarı (duvar boyunca)",
    segments: [{ steps: 120, x: 1, y: 0 }, { steps: 60, x: 1, y: -1 }],
    expected: { x: 304, y: 52.19055607408938, vx: 0, vy: -150.59855780572317 },
  },
  {
    name: "invalidAfterMove",
    label: "30 çapraz + 10 geçersiz + 30 nötr",
    segments: [{ steps: 30, x: 1, y: 1 }, { steps: 10, invalid: true }, { steps: 30, x: 0, y: 0 }],
    expected: { x: 198.02798895006495, y: 198.02798895006495, vx: 0, vy: 0 },
  },
  {
    name: "outOfRange",
    label: "60 adım aralık dışı girdi (5, −3)",
    segments: [{ steps: 60, x: 5, y: -3 }],
    expected: { x: 267.8094439259106, y: 52.19055607408938, vx: 150.59855780572317, vy: -150.59855780572317 },
  },
  {
    name: "mixedLcg3000",
    label: "3000 adım sözde rastgele girdi (−2…+2)",
    segments: [{ steps: 3000, lcgSeed: 20261125 }],
    expected: { x: 203.81797122037844, y: 130.00057560966835, vx: -11.615266887364895, vy: -15.926561260452806 },
  },
];
