// Oda oturumu kurtarma (Aşama 3.4A): resume token'ları ve bağlantısı kopmuş
// oyuncuların yeniden bağlanma süresi.
//
// - Token: kriptografik olarak güvenli 32 bayt (256 bit) rastgele değer,
//   base64url (43 karakter). Bellekte YALNIZCA SHA-256 özeti tutulur; ham
//   token yalnızca üretildiği anda çağırana döner ve hiçbir yerde saklanmaz,
//   loglanmaz. Oyuncu başına en fazla bir geçerli token vardır.
// - Aşama 3.4A.1: token oda üyeliği boyunca sabittir. Yalnızca odaya girişte
//   (create/join) üretilir; başarılı yeniden bağlanma token'ı yenilemez.
//   `lookup` token'ı tüketmez. İptal yalnızca `revoke`/`revokeRoom` ile olur
//   (açıkça ayrılma, süre dolumu, oda kapanması).
// - Yeniden bağlanma süresi sunucunun kopmayı tespit ettiği andan başlar
//   (monoton saat, ms). `now >= since + graceMs` olduğunda süre dolmuştur.
// - Saf sınıftır: zamanlayıcı ve ağ yoktur; zaman dışarıdan verilir.

import { createHash, randomBytes } from 'node:crypto';

import type { PlayerRole } from '../rooms/types.js';

/** 32 bayt base64url (dolgusuz) = 43 karakter. */
export const RESUME_TOKEN_PATTERN = /^[A-Za-z0-9_-]{43}$/;
export const RESUME_TOKEN_BYTES = 32;

export const SESSION_ERROR_CODES = Object.freeze(['RESUME_FAILED', 'SESSION_ACTIVE'] as const);
export type SessionErrorCode = (typeof SESSION_ERROR_CODES)[number];

/** Yeniden bağlanma hatası. Mesaj token içermez. */
export class SessionError extends Error {
  readonly code: SessionErrorCode;

  constructor(code: SessionErrorCode, detail: string) {
    super(`[${code}] ${detail}`);
    this.name = 'SessionError';
    this.code = code;
  }
}

export interface TokenOwner {
  readonly playerId: string;
  readonly roomCode: string;
}

export interface DisconnectedPlayer {
  readonly playerId: string;
  readonly roomCode: string;
  readonly role: PlayerRole;
  /** Kopmanın tespit edildiği monoton zaman (ms). */
  readonly since: number;
  /** Bu andan itibaren (dahil) süre dolmuştur. */
  readonly deadline: number;
}

const hashToken = (token: string): string => createHash('sha256').update(token, 'utf8').digest('hex');

export class ReconnectRegistry {
  readonly graceMs: number;
  readonly #randomToken: () => string;
  /** token özeti → sahip */
  readonly #byHash = new Map<string, TokenOwner>();
  /** oyuncu → geçerli token özeti */
  readonly #hashByPlayer = new Map<string, string>();
  readonly #disconnected = new Map<string, DisconnectedPlayer>();

  constructor(graceMs: number, randomToken: () => string = () => randomBytes(RESUME_TOKEN_BYTES).toString('base64url')) {
    if (!Number.isInteger(graceMs) || graceMs < 1) throw new RangeError(`graceMs pozitif tam sayı olmalı: ${graceMs}`);
    this.graceMs = graceMs;
    this.#randomToken = randomToken;
  }

  get tokenCount(): number {
    return this.#byHash.size;
  }

  get disconnectedCount(): number {
    return this.#disconnected.size;
  }

  /** Yeni token üretir; oyuncunun önceki token'ı geçersiz olur. Ham token yalnızca burada döner. */
  issue(playerId: string, roomCode: string): string {
    this.#revokeToken(playerId);
    let token = '';
    let hash = '';
    for (let attempt = 0; attempt < 4; attempt++) {
      token = this.#randomToken();
      if (!RESUME_TOKEN_PATTERN.test(token)) throw new Error('token üreticisi geçersiz biçim üretti');
      hash = hashToken(token);
      if (!this.#byHash.has(hash)) break;
    }
    if (this.#byHash.has(hash)) throw new Error('benzersiz token üretilemedi');
    this.#byHash.set(hash, Object.freeze({ playerId, roomCode }));
    this.#hashByPlayer.set(playerId, hash);
    return token;
  }

  /** Token'ın sahibi; geçersiz veya iptal edilmişse undefined. */
  lookup(token: string): TokenOwner | undefined {
    if (!RESUME_TOKEN_PATTERN.test(token)) return undefined;
    return this.#byHash.get(hashToken(token));
  }

  /** Oyuncunun token'ını ve (varsa) kopma kaydını siler. */
  revoke(playerId: string): void {
    this.#revokeToken(playerId);
    this.#disconnected.delete(playerId);
  }

  /** Odaya ait tüm token ve kopma kayıtlarını siler; etkilenen oyuncuları döndürür. */
  revokeRoom(roomCode: string): string[] {
    const affected = new Set<string>();
    for (const [hash, owner] of this.#byHash) {
      if (owner.roomCode === roomCode) {
        this.#byHash.delete(hash);
        this.#hashByPlayer.delete(owner.playerId);
        affected.add(owner.playerId);
      }
    }
    for (const [playerId, record] of this.#disconnected) {
      if (record.roomCode === roomCode) {
        this.#disconnected.delete(playerId);
        affected.add(playerId);
      }
    }
    return [...affected];
  }

  markDisconnected(playerId: string, roomCode: string, role: PlayerRole, now: number): DisconnectedPlayer {
    const record: DisconnectedPlayer = Object.freeze({ playerId, roomCode, role, since: now, deadline: now + this.graceMs });
    this.#disconnected.set(playerId, record);
    return record;
  }

  disconnected(playerId: string): DisconnectedPlayer | undefined {
    return this.#disconnected.get(playerId);
  }

  isDisconnected(playerId: string): boolean {
    return this.#disconnected.has(playerId);
  }

  /** Yeniden bağlanan oyuncunun kopma kaydını kaldırır. */
  clearDisconnected(playerId: string): boolean {
    return this.#disconnected.delete(playerId);
  }

  remainingMs(playerId: string, now: number): number | null {
    const record = this.#disconnected.get(playerId);
    return record === undefined ? null : Math.max(0, record.deadline - now);
  }

  /** Süresi dolmuş kayıtları (son tarih sırasıyla) kaldırıp döndürür. */
  takeExpired(now: number): DisconnectedPlayer[] {
    const expired = [...this.#disconnected.values()].filter((r) => now >= r.deadline).sort((a, b) => a.deadline - b.deadline);
    for (const record of expired) this.#disconnected.delete(record.playerId);
    return expired;
  }

  clear(): void {
    this.#byHash.clear();
    this.#hashByPlayer.clear();
    this.#disconnected.clear();
  }

  #revokeToken(playerId: string): void {
    const hash = this.#hashByPlayer.get(playerId);
    if (hash === undefined) return;
    this.#hashByPlayer.delete(playerId);
    this.#byHash.delete(hash);
  }
}
