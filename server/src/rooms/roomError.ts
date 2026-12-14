import type { RoomErrorCode } from './types.js';

/** Oda işlemi hatası. `code`, makine tarafından ayırt edilebilen sabit hata kodudur. */
export class RoomError extends Error {
  readonly code: RoomErrorCode;

  constructor(code: RoomErrorCode, detail: string) {
    super(`[${code}] ${detail}`);
    this.name = 'RoomError';
    this.code = code;
  }
}
