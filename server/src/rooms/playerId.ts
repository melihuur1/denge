// Sunucu tarafından verilen oyuncu kimlikleri. Oda kodundan tamamen bağımsızdır.

import { randomUUID } from 'node:crypto';

const PLAYER_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;

/** Yeni ve tahmin edilemez bir oyuncu kimliği (UUID v4). */
export function createPlayerId(): string {
  return randomUUID();
}

/** 1–64 karakter; yalnızca harf, rakam, alt çizgi ve tire. */
export function isValidPlayerId(value: unknown): value is string {
  return typeof value === 'string' && PLAYER_ID_PATTERN.test(value);
}
