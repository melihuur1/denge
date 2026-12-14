// Bölüm JSON verisinden SVG önizleme üretir (yalnızca Node.js yerleşik modülleri).
//
// Kullanım (server dizininden, önce `npm run build`):
//   node tools/level-preview/render.mjs            # yörüngeli
//   node tools/level-preview/render.mjs --no-path  # yalnızca geometri
//
// Bölümler derlenmiş yükleyiciyle (dist/src/levels) okunur ve doğrulanır;
// çözüm yörüngesi test/levels/solutions/<id>.solution.json girdilerinin gerçek
// fizikte yeniden oynatılmasıyla hesaplanır. Çıktı: tools/level-preview/out/<id>.svg

import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const catalogModule = join(root, 'dist', 'src', 'levels', 'levelCatalog.js');
if (!existsSync(catalogModule)) {
  console.error('Derlenmiş çıktı bulunamadı. Önce server dizininde `npm run build` çalıştırın.');
  process.exit(1);
}
const { LevelCatalog, createRound } = await import(pathToFileURL(catalogModule).href);

const withPath = !process.argv.includes('--no-path');
const outDir = fileURLToPath(new URL('./out/', import.meta.url));
mkdirSync(outDir, { recursive: true });

const SCALE = 2;
const MARGIN = 20;
const HEADER = 76;
const FOOTER = 96;

const esc = (text) =>
  String(text).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
const n = (v) => Number(v.toFixed(2));

function replaySolution(level) {
  const file = join(root, 'test', 'levels', 'solutions', `${level.id}.solution.json`);
  if (!withPath || !existsSync(file)) return null;
  const fixture = JSON.parse(readFileSync(file, 'utf8'));
  const round = createRound(level);
  const points = [[level.spawn.x, level.spawn.y]];
  for (const seg of fixture.segments) {
    for (let k = 0; k < seg.steps; k++) {
      round.step({ x: seg.x, y: seg.y });
      const b = round.getState().ball;
      points.push([b.x, b.y]);
    }
  }
  return { points, state: round.getState() };
}

function render(level, replay) {
  const size = level.fieldSize * SCALE;
  const width = size + 2 * MARGIN;
  const height = HEADER + size + FOOTER;
  const parts = [];
  parts.push(`<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}" font-family="Segoe UI, Arial, sans-serif">`);
  parts.push(`<title>${esc(level.name)} (${esc(level.id)})</title>`);
  parts.push(`<rect width="${width}" height="${height}" fill="#0f172a"/>`);
  parts.push(`<text x="${MARGIN}" y="34" fill="#f8fafc" font-size="24" font-weight="700">${esc(level.name)}</text>`);
  const meta = `${level.id} · ${level.difficulty} · ${level.walls.length} duvar · ${level.holes.length} delik · hedef r=${level.goal.radius} · alan ${level.fieldSize}×${level.fieldSize}`;
  parts.push(`<text x="${MARGIN}" y="60" fill="#94a3b8" font-size="14">${esc(meta)}</text>`);

  parts.push(`<g transform="translate(${MARGIN} ${HEADER}) scale(${SCALE})">`);
  parts.push(`<rect x="0" y="0" width="${level.fieldSize}" height="${level.fieldSize}" fill="#111827"/>`);
  for (let g = 40; g < level.fieldSize; g += 40) {
    parts.push(`<path d="M${g} 0V${level.fieldSize}M0 ${g}H${level.fieldSize}" stroke="#1f2937" stroke-width="0.5"/>`);
  }
  const { goal } = level;
  parts.push(`<circle cx="${goal.x}" cy="${goal.y}" r="${goal.radius}" fill="#16a34a" fill-opacity="0.3" stroke="#22c55e" stroke-width="1"/>`);
  parts.push(`<circle cx="${goal.x}" cy="${goal.y}" r="${goal.radius - 16}" fill="none" stroke="#86efac" stroke-width="0.6" stroke-dasharray="2 2"/>`);
  level.holes.forEach((h, i) => {
    parts.push(`<circle cx="${h.x}" cy="${h.y}" r="${h.radius}" fill="#020617" stroke="#ef4444" stroke-width="1.2"/>`);
    parts.push(`<text x="${h.x}" y="${h.y + 3}" fill="#fca5a5" font-size="8" text-anchor="middle">${i}</text>`);
  });
  for (const w of level.walls) {
    parts.push(`<rect x="${w.x}" y="${w.y}" width="${w.width}" height="${w.height}" fill="#64748b" stroke="#94a3b8" stroke-width="0.4"/>`);
  }
  if (replay) {
    const pts = replay.points.map(([x, y]) => `${n(x)},${n(y)}`).join(' ');
    parts.push(`<polyline points="${pts}" fill="none" stroke="#38bdf8" stroke-width="1" stroke-linejoin="round" stroke-opacity="0.9"/>`);
    const b = replay.state.ball;
    parts.push(`<circle cx="${n(b.x)}" cy="${n(b.y)}" r="16" fill="none" stroke="#38bdf8" stroke-width="1" stroke-dasharray="3 2"/>`);
  }
  parts.push(`<circle cx="${level.spawn.x}" cy="${level.spawn.y}" r="16" fill="#f97316" stroke="#fed7aa" stroke-width="1"/>`);
  parts.push(`<rect x="0" y="0" width="${level.fieldSize}" height="${level.fieldSize}" fill="none" stroke="#e2e8f0" stroke-width="1.5"/>`);
  parts.push('</g>');

  const y0 = HEADER + size + 26;
  parts.push(`<text x="${MARGIN}" y="${y0}" fill="#cbd5e1" font-size="13">Turuncu: başlangıç topu (r=16) · Gri: duvar · Kırmızı: delik (numara = indis)</text>`);
  parts.push(`<text x="${MARGIN}" y="${y0 + 21}" fill="#cbd5e1" font-size="13">Yeşil: hedef · kesikli yeşil çember: kazanmak için top merkezinin girmesi gereken bölge</text>`);
  const pathText = replay
    ? `Mavi: kayıtlı çözüm yörüngesi, ${replay.points.length - 1} adım (${((replay.points.length - 1) / 60).toFixed(2)} sn), sonuç: ${replay.state.status} · kesikli mavi: son konum`
    : 'Yörünge çizilmedi.';
  parts.push(`<text x="${MARGIN}" y="${y0 + 42}" fill="#cbd5e1" font-size="13">${esc(pathText)}</text>`);
  parts.push('</svg>');
  return parts.join('\n') + '\n';
}

for (const level of LevelCatalog.loadBuiltIn().list()) {
  const replay = replaySolution(level);
  const file = join(outDir, `${level.id}.svg`);
  writeFileSync(file, render(level, replay), 'utf8');
  console.log(`${file}${replay ? ` (yörünge: ${replay.points.length - 1} adım, ${replay.state.status})` : ''}`);
}
