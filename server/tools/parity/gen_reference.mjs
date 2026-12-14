// scenarios.json + Dart çıktısı -> test/physics/dartReference.ts
// Kullanım (server dizininden):
//   node tools/parity/gen_reference.mjs [scenarios.json] [dart_results.json] [çıktı.ts]
// Varsayılanlar bu betiğin konumuna göredir (bilgisayara özel yol içermez).
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const here = (relative) => fileURLToPath(new URL(relative, import.meta.url));
const [
  scenarioPath = here('./scenarios.json'),
  resultPath = here('./out/dart_results.json'),
  outPath = here('../../test/physics/dartReference.ts'),
] = process.argv.slice(2);

const scenarios = JSON.parse(readFileSync(scenarioPath, 'utf8'));
const dart = JSON.parse(readFileSync(resultPath, 'utf8'));

const num = (v) => {
  if (typeof v !== 'number' || !Number.isFinite(v)) throw new Error(`sonlu olmayan değer: ${v}`);
  return Object.is(v, -0) ? '-0' : String(v);
};
const seg = (s) => {
  if (s.invalid === true) return `{ steps: ${s.steps}, invalid: true }`;
  if ('lcgSeed' in s) return `{ steps: ${s.steps}, lcgSeed: ${s.lcgSeed} }`;
  return `{ steps: ${s.steps}, x: ${num(s.x)}, y: ${num(s.y)} }`;
};

const body = scenarios.map((sc) => {
  const r = dart.results[sc.name];
  if (!r) throw new Error(`Dart sonucu yok: ${sc.name}`);
  return [
    '  {',
    `    name: ${JSON.stringify(sc.name)},`,
    `    label: ${JSON.stringify(sc.label)},`,
    `    segments: [${sc.segments.map(seg).join(', ')}],`,
    `    expected: { x: ${num(r.x)}, y: ${num(r.y)}, vx: ${num(r.vx)}, vy: ${num(r.vy)} },`,
    '  },',
  ].join('\n');
}).join('\n');

const sdk = String(dart.dartVersion).split(' (')[0];
const out = `// OTOMATİK ÜRETİLDİ, elle düzenlemeyin. Yeniden üretmek için: tools/parity/README.md
//
// Mobil Dart prototipinin (mobile/lib/game/prototype/ball_simulation.dart)
// varsayılan parametrelerle ürettiği referans sonuçlar (Dart SDK ${sdk}).
// Yalnızca duvarsız fizik çekirdeğini kapsar.
// Valid segmentler Dart'ta \`step(x, y)\` ile, geçersiz segmentler
// \`advance(timeStep, GameControl.invalid())\` ile çalıştırıldı.
// lcgSeed: Park–Miller (state = state·16807 mod 2^31−1), her adımda önce x
// sonra y için \`state / (2^31−1) · 4 − 2\`.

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
${body}
];
`;
writeFileSync(outPath, out, 'utf8');
console.log(`yazıldı: ${outPath} (${scenarios.length} senaryo)`);
