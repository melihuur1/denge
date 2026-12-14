// İç duvar listesinin doğrulanması ve değiştirilemez kopyasının oluşturulması.
//
// Örtüşme politikası: duvarlar yalnızca kenar veya köşe ile birbirine temas
// edebilir. Pozitif alanlı kesişim (kısmi örtüşme, kapsama, aynı duvarın iki
// kez verilmesi) reddedilir; karmaşık şekiller bitişik dikdörtgenlerle kurulur.

import { distanceSquaredToRect, rectsOverlap } from './collision.js';
import type { WallRect } from './types.js';

export function validateWalls(
  walls: unknown,
  fieldSize: number,
  ballRadius: number,
  startX: number = fieldSize / 2,
  startY: number = fieldSize / 2,
): readonly WallRect[] {
  if (!Array.isArray(walls)) {
    throw new TypeError(`walls bir dizi olmalı: ${describe(walls)}`);
  }
  const result: WallRect[] = [];
  for (let i = 0; i < walls.length; i++) {
    const label = `walls[${i}]`;
    const raw: unknown = walls[i];
    if (typeof raw !== 'object' || raw === null) {
      throw new TypeError(`${label} bir nesne olmalı: ${describe(raw)}`);
    }
    const wall: WallRect = Object.freeze({
      x: readNumber(raw, 'x', label),
      y: readNumber(raw, 'y', label),
      width: readNumber(raw, 'width', label),
      height: readNumber(raw, 'height', label),
    });
    const text = `{x: ${wall.x}, y: ${wall.y}, width: ${wall.width}, height: ${wall.height}}`;

    if (wall.width <= 0 || wall.height <= 0) {
      throw new RangeError(`${label} genişliği ve yüksekliği pozitif olmalı: ${text}`);
    }
    if (wall.x < 0 || wall.y < 0 || wall.x + wall.width > fieldSize || wall.y + wall.height > fieldSize) {
      throw new RangeError(`${label} oyun alanının (0…${fieldSize}) dışına taşıyor: ${text}`);
    }
    if (distanceSquaredToRect(startX, startY, wall) < ballRadius * ballRadius) {
      throw new RangeError(
        `${label} topun başlangıç konumuyla örtüşüyor (merkez ${startX}, ${startY}; yarıçap ${ballRadius}): ${text}`,
      );
    }
    for (const [j, other] of result.entries()) {
      if (rectsOverlap(wall, other)) {
        throw new RangeError(
          `${label} ve walls[${j}] örtüşüyor (pozitif alanlı kesişim); yalnızca kenar veya köşe teması desteklenir: ${text}`,
        );
      }
    }
    result.push(wall);
  }
  return Object.freeze(result);
}

function readNumber(raw: object, key: keyof WallRect, label: string): number {
  const value: unknown = (raw as Record<string, unknown>)[key];
  if (typeof value !== 'number') {
    throw new TypeError(`${label}.${key} bir sayı olmalı: ${describe(value)}`);
  }
  if (!Number.isFinite(value)) {
    throw new RangeError(`${label}.${key} sonlu olmalı: ${value}`);
  }
  return value;
}

function describe(value: unknown): string {
  return typeof value === 'string' ? JSON.stringify(value) : String(value);
}
