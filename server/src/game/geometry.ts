// Delik ve hedef geometrisinin doğrulanması.
//
// Temas ve örtüşme ayrımı: iki şeklin yalnızca sınırları değiyorsa (uzaklık tam
// olarak yarıçapların toplamı ya da daire–dikdörtgen uzaklığı tam olarak
// yarıçap) bu TEMAS'tır ve kabul edilir. Pozitif alanlı kesişim (uzaklık daha
// küçük) ÖRTÜŞME'dir ve reddedilir. Karşılaştırmalar uzaklığın karesiyle yapılır.
//
// Geçerli bir geometri, bölümün çözülebilir olduğu anlamına gelmez; erişilebilirlik
// burada denetlenmez.

import { distanceSquaredToRect } from '../physics/collision.js';
import type { WallRect } from '../physics/types.js';
import type { Goal, Hole } from './types.js';

/** Hedef yarıçapı en az `ballRadius + MIN_GOAL_MARGIN` olmalıdır. */
export const MIN_GOAL_MARGIN = 8;

export interface GeometryContext {
  readonly fieldSize: number;
  readonly ballRadius: number;
  readonly startX: number;
  readonly startY: number;
  readonly walls: readonly WallRect[];
}

interface Circle {
  readonly x: number;
  readonly y: number;
  readonly radius: number;
}

export function validateHoles(holes: unknown, ctx: GeometryContext): readonly Hole[] {
  if (!Array.isArray(holes)) throw new TypeError(`holes bir dizi olmalı: ${describe(holes)}`);
  const result: Hole[] = [];
  for (let i = 0; i < holes.length; i++) {
    const label = `holes[${i}]`;
    const hole = readCircle(holes[i], label);
    if (hole.radius < ctx.ballRadius) {
      throw new RangeError(`${label}.radius en az top yarıçapı (${ctx.ballRadius}) olmalı: ${hole.radius}`);
    }
    checkPlacement(hole, label, ctx);
    for (const [j, other] of result.entries()) {
      if (circlesOverlap(hole, other)) {
        throw new RangeError(`${label} ve holes[${j}] örtüşüyor (yalnızca temas desteklenir): ${text(hole)}`);
      }
    }
    result.push(hole);
  }
  return Object.freeze(result);
}

export function validateGoal(goal: unknown, ctx: GeometryContext, holes: readonly Hole[]): Goal {
  const label = 'goal';
  const result = readCircle(goal, label);
  const minRadius = ctx.ballRadius + MIN_GOAL_MARGIN;
  if (result.radius < minRadius) {
    throw new RangeError(`${label}.radius en az ${minRadius} (top yarıçapı + ${MIN_GOAL_MARGIN}) olmalı: ${result.radius}`);
  }
  checkPlacement(result, label, ctx);
  for (const [j, hole] of holes.entries()) {
    if (circlesOverlap(result, hole)) {
      throw new RangeError(`${label} ve holes[${j}] örtüşüyor (yalnızca temas desteklenir): ${text(result)}`);
    }
  }
  return result;
}

/** Alan içinde olma, duvarlarla ve başlangıç topuyla örtüşmeme. */
function checkPlacement(c: Circle, label: string, ctx: GeometryContext): void {
  if (c.x - c.radius < 0 || c.y - c.radius < 0 || c.x + c.radius > ctx.fieldSize || c.y + c.radius > ctx.fieldSize) {
    throw new RangeError(`${label} oyun alanının (0…${ctx.fieldSize}) dışına taşıyor: ${text(c)}`);
  }
  for (const [j, wall] of ctx.walls.entries()) {
    if (distanceSquaredToRect(c.x, c.y, wall) < c.radius * c.radius) {
      throw new RangeError(`${label} ve walls[${j}] örtüşüyor (pozitif alanlı kesişim): ${text(c)}`);
    }
  }
  const start: Circle = { x: ctx.startX, y: ctx.startY, radius: ctx.ballRadius };
  if (circlesOverlap(c, start)) {
    throw new RangeError(
      `${label} topun başlangıç konumuyla örtüşüyor (merkez ${ctx.startX}, ${ctx.startY}; yarıçap ${ctx.ballRadius}): ${text(c)}`,
    );
  }
}

function circlesOverlap(a: Circle, b: Circle): boolean {
  const dx = a.x - b.x;
  const dy = a.y - b.y;
  const reach = a.radius + b.radius;
  return dx * dx + dy * dy < reach * reach;
}

function readCircle(raw: unknown, label: string): Circle {
  if (typeof raw !== 'object' || raw === null) throw new TypeError(`${label} bir nesne olmalı: ${describe(raw)}`);
  return Object.freeze({
    x: readNumber(raw, 'x', label),
    y: readNumber(raw, 'y', label),
    radius: readNumber(raw, 'radius', label),
  });
}

function readNumber(raw: object, key: keyof Circle, label: string): number {
  const value: unknown = (raw as Record<string, unknown>)[key];
  if (typeof value !== 'number') throw new TypeError(`${label}.${key} bir sayı olmalı: ${describe(value)}`);
  if (!Number.isFinite(value)) throw new RangeError(`${label}.${key} sonlu olmalı: ${value}`);
  return value;
}

function text(c: Circle): string {
  return `{x: ${c.x}, y: ${c.y}, radius: ${c.radius}}`;
}

function describe(value: unknown): string {
  return typeof value === 'string' ? JSON.stringify(value) : String(value);
}
