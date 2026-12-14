// Bellekte çalışan oda (lobi) yönetimi — Aşama 3.0.
//
// - Ağdan, saatten ve zamanlayıcılardan bağımsızdır; tüm işlemler eşzamanlıdır.
// - Her işlem önce tüm denetimleri yapar, kayıtları ancak hepsi geçerse
//   değiştirir: başarısız işlem hiçbir kaydı kısmen değiştirmez.
// - Roller yalnızca sunucuda atanır: ev sahibi X, misafir Y. Rol seçme veya
//   değiştirme işlemi yoktur.
// - Oyun başlatma, hazır olma, bağlantı kopması ve yeniden bağlanma bu aşamada yoktur.
//
// Hata denetim sırası (ilk sağlanan koşulun kodu döner):
//   createRoom : INVALID_PLAYER_ID → ALREADY_IN_ROOM → INVALID_LEVEL → ROOM_LIMIT_REACHED → ROOM_CODE_UNAVAILABLE
//   joinRoom   : INVALID_PLAYER_ID → INVALID_ROOM_CODE → ROOM_NOT_FOUND → (zaten bu odada: mevcut durum) → ALREADY_IN_ROOM → ROOM_FULL
//   leaveRoom  : INVALID_PLAYER_ID → INVALID_ROOM_CODE → ROOM_NOT_FOUND → NOT_ROOM_MEMBER
//   selectLevel: INVALID_PLAYER_ID → INVALID_ROOM_CODE → ROOM_NOT_FOUND → NOT_ROOM_MEMBER → NOT_HOST → INVALID_LEVEL

import { LevelCatalog } from '../levels/levelCatalog.js';
import { isValidPlayerId } from './playerId.js';
import { generateRoomCode, isRoomCode, normalizeRoomCode } from './roomCode.js';
import { RoomError } from './roomError.js';
import type { RoomLeaveResult, RoomPlayer, RoomState } from './types.js';

export const DEFAULT_LEVEL_ID = 'level-01';
export const DEFAULT_MAX_ROOMS = 100;
export const DEFAULT_MAX_CODE_ATTEMPTS = 10;

export interface RoomManagerOptions {
  /** Bölüm kataloğu (varsayılan: yerleşik üç bölüm). */
  readonly catalog?: LevelCatalog;
  /** Aynı anda açık olabilecek en fazla oda (varsayılan 100). */
  readonly maxRooms?: number;
  /** Oda kodu üreticisi (testlerde değiştirilebilir; varsayılan crypto tabanlı). */
  readonly generateCode?: () => string;
  /** Benzersiz kod için en fazla üretim denemesi (varsayılan 10). */
  readonly maxCodeAttempts?: number;
}

interface RoomRecord {
  readonly code: string;
  levelId: string;
  readonly hostId: string;
  guestId: string | null;
}

export class RoomManager {
  readonly #catalog: LevelCatalog;
  readonly #maxRooms: number;
  readonly #maxCodeAttempts: number;
  readonly #generateCode: () => string;
  /** oda kodu → oda kaydı (ekleme sırası korunur) */
  readonly #rooms = new Map<string, RoomRecord>();
  /** oyuncu kimliği → oda kodu */
  readonly #playerRooms = new Map<string, string>();

  constructor(options: RoomManagerOptions = {}) {
    this.#catalog = options.catalog ?? LevelCatalog.loadBuiltIn();
    this.#maxRooms = positiveInteger(options.maxRooms ?? DEFAULT_MAX_ROOMS, 'maxRooms');
    this.#maxCodeAttempts = positiveInteger(options.maxCodeAttempts ?? DEFAULT_MAX_CODE_ATTEMPTS, 'maxCodeAttempts');
    this.#generateCode = options.generateCode ?? (() => generateRoomCode());
    if (this.#catalog.get(DEFAULT_LEVEL_ID) === undefined) {
      throw new RangeError(`katalogda varsayılan bölüm (${DEFAULT_LEVEL_ID}) yok`);
    }
  }

  get roomCount(): number {
    return this.#rooms.size;
  }

  get maxRooms(): number {
    return this.#maxRooms;
  }

  /** Yeni oda; oluşturan ev sahibi ve X rolündedir. */
  createRoom(hostId: string, levelId: string = DEFAULT_LEVEL_ID): RoomState {
    const playerId = this.#requirePlayerId(hostId);
    this.#requireNotInRoom(playerId);
    const level = this.#requireLevel(levelId);
    if (this.#rooms.size >= this.#maxRooms) {
      throw new RoomError('ROOM_LIMIT_REACHED', `en fazla ${this.#maxRooms} aktif oda olabilir`);
    }
    const code = this.#uniqueCode();

    const record: RoomRecord = { code, levelId: level, hostId: playerId, guestId: null };
    this.#rooms.set(code, record);
    this.#playerRooms.set(playerId, code);
    return toState(record);
  }

  /**
   * Oda koduyla katılma; ikinci oyuncu misafir ve Y rolündedir. Oyuncu zaten bu
   * odadaysa ikinci kayıt oluşturulmaz, mevcut durum döner.
   */
  joinRoom(playerId: string, roomCode: string): RoomState {
    const id = this.#requirePlayerId(playerId);
    const room = this.#requireRoom(roomCode);
    if (room.hostId === id || room.guestId === id) return toState(room);
    this.#requireNotInRoom(id);
    if (room.guestId !== null) throw new RoomError('ROOM_FULL', `oda dolu: ${room.code}`);

    room.guestId = id;
    this.#playerRooms.set(id, room.code);
    return toState(room);
  }

  /**
   * Odadan ayrılma (yalnızca lobi). Misafir ayrılırsa Y rolü boşalır ve oda
   * waiting olur; ev sahibi ayrılırsa oda kapanır ve iki üyelik de temizlenir.
   */
  leaveRoom(playerId: string, roomCode: string): RoomLeaveResult {
    const id = this.#requirePlayerId(playerId);
    const room = this.#requireRoom(roomCode);
    this.#requireMember(room, id);

    if (room.hostId === id) {
      const removed = room.guestId === null ? [room.hostId] : [room.hostId, room.guestId];
      this.#rooms.delete(room.code);
      for (const member of removed) this.#playerRooms.delete(member);
      return Object.freeze({ roomCode: room.code, closed: true, room: null, removedPlayerIds: Object.freeze(removed) });
    }

    room.guestId = null;
    this.#playerRooms.delete(id);
    return Object.freeze({ roomCode: room.code, closed: false, room: toState(room), removedPlayerIds: Object.freeze([id]) });
  }

  /** Yalnızca ev sahibi, katalogdaki geçerli bir bölümü seçebilir (waiting veya full lobide). */
  selectLevel(playerId: string, roomCode: string, levelId: string): RoomState {
    const id = this.#requirePlayerId(playerId);
    const room = this.#requireRoom(roomCode);
    this.#requireMember(room, id);
    if (room.hostId !== id) throw new RoomError('NOT_HOST', 'bölümü yalnızca ev sahibi seçebilir');
    room.levelId = this.#requireLevel(levelId);
    return toState(room);
  }

  /** Oda durumu; geçersiz veya bulunamayan kodda undefined. */
  getRoom(roomCode: string): RoomState | undefined {
    const code = normalizeRoomCode(roomCode);
    const room = code === null ? undefined : this.#rooms.get(code);
    return room === undefined ? undefined : toState(room);
  }

  /** Oyuncunun bulunduğu oda; odada değilse veya kimlik geçersizse undefined. */
  getPlayerRoom(playerId: string): RoomState | undefined {
    if (!isValidPlayerId(playerId)) return undefined;
    const code = this.#playerRooms.get(playerId);
    const room = code === undefined ? undefined : this.#rooms.get(code);
    return room === undefined ? undefined : toState(room);
  }

  /** Tüm aktif odalar, oluşturulma sırasıyla. */
  listRooms(): readonly RoomState[] {
    return Object.freeze([...this.#rooms.values()].map(toState));
  }

  #requirePlayerId(value: unknown): string {
    if (!isValidPlayerId(value)) {
      throw new RoomError('INVALID_PLAYER_ID', `geçersiz oyuncu kimliği: ${describe(value)}`);
    }
    return value;
  }

  #requireRoom(value: unknown): RoomRecord {
    const code = normalizeRoomCode(value);
    if (code === null) throw new RoomError('INVALID_ROOM_CODE', `geçersiz oda kodu biçimi: ${describe(value)}`);
    const room = this.#rooms.get(code);
    if (room === undefined) throw new RoomError('ROOM_NOT_FOUND', `oda bulunamadı: ${code}`);
    return room;
  }

  #requireNotInRoom(playerId: string): void {
    const current = this.#playerRooms.get(playerId);
    if (current !== undefined) throw new RoomError('ALREADY_IN_ROOM', `oyuncu zaten bir odada: ${current}`);
  }

  #requireMember(room: RoomRecord, playerId: string): void {
    if (room.hostId !== playerId && room.guestId !== playerId) {
      throw new RoomError('NOT_ROOM_MEMBER', `oyuncu bu odanın üyesi değil: ${room.code}`);
    }
  }

  #requireLevel(value: unknown): string {
    if (typeof value !== 'string' || this.#catalog.get(value) === undefined) {
      throw new RoomError('INVALID_LEVEL', `bilinmeyen bölüm: ${describe(value)}`);
    }
    return value;
  }

  #uniqueCode(): string {
    for (let attempt = 0; attempt < this.#maxCodeAttempts; attempt++) {
      const candidate: unknown = this.#generateCode();
      if (isRoomCode(candidate) && !this.#rooms.has(candidate)) return candidate;
    }
    throw new RoomError('ROOM_CODE_UNAVAILABLE', `${this.#maxCodeAttempts} denemede benzersiz oda kodu üretilemedi`);
  }
}

function toState(room: RoomRecord): RoomState {
  const host: RoomPlayer = Object.freeze({ playerId: room.hostId, role: 'X', isHost: true });
  const guest: RoomPlayer | null =
    room.guestId === null ? null : Object.freeze({ playerId: room.guestId, role: 'Y', isHost: false });
  return Object.freeze({
    roomCode: room.code,
    levelId: room.levelId,
    host,
    guest,
    playerCount: guest === null ? 1 : 2,
    status: guest === null ? 'waiting' : 'full',
  });
}

function positiveInteger(value: number, name: string): number {
  if (!Number.isInteger(value) || value < 1) throw new RangeError(`${name} pozitif bir tam sayı olmalı: ${value}`);
  return value;
}

/** Hata mesajı için güvenli kısa açıklama (prototipsiz nesnelerde de hata vermez). */
function describe(value: unknown): string {
  if (typeof value === 'string') return JSON.stringify(value.length > 40 ? `${value.slice(0, 40)}…` : value);
  if (value === null) return 'null';
  if (typeof value === 'object') return Array.isArray(value) ? 'dizi' : 'nesne';
  if (typeof value === 'function') return 'fonksiyon';
  return String(value);
}
