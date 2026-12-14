// Daire–dikdörtgen çarpışma geometrisi ve temas çözümü (saf fonksiyonlar).
//
// Top gerçek yarıçaplı bir dairedir. Her duvar için topun merkezine en yakın
// dikdörtgen noktası bulunur; merkez bu noktaya yarıçaptan yakınsa örtüşme
// vardır. Düzeltme normal yönünde yapılır (köşelerde normal köşeden merkeze
// döner, yani gerçek daire geometrisi korunur). Düzeltmede yalnızca duvara
// doğru olan normal hız bileşeni kaldırılır: teğetsel hız korunur, sekme yoktur.

import type { WallRect } from './types.js';

/** Bu derinliğe kadar olan örtüşmeler temas sayılır ve düzeltilmez (birim). */
export const PENETRATION_TOLERANCE = 1e-9;

/** Bir hareket alt adımında çözülebilecek en fazla temas sayısı (sonsuz döngü koruması). */
export const MAX_RESOLVE_ITERATIONS = 16;

/** Bir alt adımda en fazla yol = yarıçap × bu oran. 1'den küçük olmalıdır. */
export const SUBSTEP_DISTANCE_RATIO = 0.5;

/** Bir fizik adımındaki en fazla hareket alt adımı. */
export const MAX_SUBSTEPS = 16;

/** Çarpışma çözümünün yerinde değiştirdiği top durumu. */
export interface MovingCircle {
  x: number;
  y: number;
  vx: number;
  vy: number;
}

export function clamp(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), max);
}

/** (px, py) noktasının dikdörtgene (kenarları dahil) olan uzaklığının karesi. */
export function distanceSquaredToRect(px: number, py: number, rect: WallRect): number {
  const dx = px - clamp(px, rect.x, rect.x + rect.width);
  const dy = py - clamp(py, rect.y, rect.y + rect.height);
  return dx * dx + dy * dy;
}

/** İki dikdörtgen pozitif alanlı bir bölgede kesişiyor mu? Yalnızca kenar/köşe teması `false`. */
export function rectsOverlap(a: WallRect, b: WallRect): boolean {
  const overlapX = Math.min(a.x + a.width, b.x + b.width) - Math.max(a.x, b.x);
  const overlapY = Math.min(a.y + a.height, b.y + b.height) - Math.max(a.y, b.y);
  return overlapX > 0 && overlapY > 0;
}

/** Duvarlar içindeki en büyük örtüşme derinliği (birim; örtüşme yoksa 0). */
export function maxWallPenetration(body: MovingCircle, radius: number, walls: readonly WallRect[]): number {
  let worst = 0;
  for (const wall of walls) {
    const d2 = distanceSquaredToRect(body.x, body.y, wall);
    if (d2 < radius * radius) worst = Math.max(worst, radius - Math.sqrt(d2));
  }
  return worst;
}

/**
 * Topu dış sınırlar ve duvarlarla temas eder hâle getirir; `body` yerinde değişir.
 *
 * Her yinelemede en derin örtüşme (eşitlikte önce dış sınırlar, sonra düşük
 * indisli duvar) çözülür: merkez, temas noktasından normal yönünde tam yarıçap
 * uzaklığa taşınır ve hızın duvara doğru normal bileşeni kaldırılır.
 * Dış sınırlar toleranssız (kesin) uygulanır; iç duvarlarda
 * `PENETRATION_TOLERANCE` kadar örtüşme temas sayılır.
 *
 * `false` dönerse güvenli bir çözüm bulunamamıştır (merkez bir duvarın içinde
 * veya sınırında ya da yineleme sınırında yakınsama olmadı). Çağıran taraf
 * topu son geçerli konuma döndürmelidir.
 */
export function resolveContacts(
  body: MovingCircle,
  radius: number,
  walls: readonly WallRect[],
  minPosition: number,
  maxPosition: number,
): boolean {
  const radiusSquared = radius * radius;
  for (let iteration = 0; iteration < MAX_RESOLVE_ITERATIONS; iteration++) {
    let depth = 0;
    let found = false;
    let nx = 0;
    let ny = 0;
    let targetX = 0;
    let targetY = 0;

    // Dış sınırlar (yarı düzlem kısıtları).
    if (minPosition - body.x > depth) {
      depth = minPosition - body.x;
      found = true;
      nx = 1;
      ny = 0;
      targetX = minPosition;
      targetY = body.y;
    }
    if (body.x - maxPosition > depth) {
      depth = body.x - maxPosition;
      found = true;
      nx = -1;
      ny = 0;
      targetX = maxPosition;
      targetY = body.y;
    }
    if (minPosition - body.y > depth) {
      depth = minPosition - body.y;
      found = true;
      nx = 0;
      ny = 1;
      targetX = body.x;
      targetY = minPosition;
    }
    if (body.y - maxPosition > depth) {
      depth = body.y - maxPosition;
      found = true;
      nx = 0;
      ny = -1;
      targetX = body.x;
      targetY = maxPosition;
    }

    // İç duvarlar (en yakın nokta yöntemi).
    for (const wall of walls) {
      const cx = clamp(body.x, wall.x, wall.x + wall.width);
      const cy = clamp(body.y, wall.y, wall.y + wall.height);
      const dx = body.x - cx;
      const dy = body.y - cy;
      const d2 = dx * dx + dy * dy;
      if (d2 >= radiusSquared) continue;
      // Merkez duvarın içinde veya sınırında: itme yönü belirsiz, güvenli değil.
      if (d2 === 0) return false;
      const distance = Math.sqrt(d2);
      const penetration = radius - distance;
      if (penetration <= depth || penetration <= PENETRATION_TOLERANCE) continue;
      depth = penetration;
      found = true;
      nx = dx / distance;
      ny = dy / distance;
      targetX = cx + nx * radius;
      targetY = cy + ny * radius;
    }

    if (!found) return true;

    body.x = targetX;
    body.y = targetY;
    const normalSpeed = body.vx * nx + body.vy * ny;
    if (normalSpeed < 0) {
      body.vx -= normalSpeed * nx;
      body.vy -= normalSpeed * ny;
    }
  }
  const insideBounds =
    body.x >= minPosition && body.x <= maxPosition && body.y >= minPosition && body.y <= maxPosition;
  return insideBounds && maxWallPenetration(body, radius, walls) <= PENETRATION_TOLERANCE;
}
