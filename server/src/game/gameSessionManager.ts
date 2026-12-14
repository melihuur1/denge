// Odaların oyun oturumları (Aşama 3.2).
//
// Üyelik ve rol HER ÇAĞRIDA RoomManager'dan okunur; burada ikinci bir üyelik
// kaydı tutulmaz. Bu sınıf yalnızca hazır olma, tur durumu ve girdileri
// GameSession'a yönlendirir. Zamanlama GameLoop'tadır.

import { randomUUID } from 'node:crypto';

import type { LevelCatalog } from '../levels/levelCatalog.js';
import { normalizeRoomCode } from '../rooms/roomCode.js';
import { RoomError } from '../rooms/roomError.js';
import type { RoomManager } from '../rooms/roomManager.js';
import type { PlayerRole, RoomState } from '../rooms/types.js';
import { DEFAULT_GAME_TIMING, GameError, GameSession, type GameTiming, type LobbyInfo } from './gameSession.js';

export interface Membership {
  readonly room: RoomState;
  readonly role: PlayerRole;
  readonly isHost: boolean;
}

export interface GameSessionManagerOptions {
  readonly rooms: RoomManager;
  readonly catalog: LevelCatalog;
  readonly timing?: Partial<GameTiming>;
  readonly createRoundId?: () => string;
}

const LOBBY_DEFAULT: LobbyInfo = Object.freeze({ phase: 'lobby', roundId: null, ready: Object.freeze({ X: false, Y: false }) });

export class GameSessionManager {
  readonly timing: GameTiming;
  readonly #rooms: RoomManager;
  readonly #catalog: LevelCatalog;
  readonly #createRoundId: () => string;
  readonly #sessions = new Map<string, GameSession>();

  constructor(options: GameSessionManagerOptions) {
    this.#rooms = options.rooms;
    this.#catalog = options.catalog;
    this.#createRoundId = options.createRoundId ?? (() => randomUUID());
    this.timing = Object.freeze({ ...DEFAULT_GAME_TIMING, ...options.timing });
  }

  get size(): number {
    return this.#sessions.size;
  }

  /** Oyuncunun bu odadaki rolü; RoomManager'a göre (INVALID_ROOM_CODE / ROOM_NOT_FOUND / NOT_ROOM_MEMBER). */
  membership(playerId: string, roomCode: unknown): Membership {
    const code = normalizeRoomCode(roomCode);
    if (code === null) throw new RoomError('INVALID_ROOM_CODE', 'geçersiz oda kodu biçimi');
    const room = this.#rooms.getRoom(code);
    if (room === undefined) throw new RoomError('ROOM_NOT_FOUND', `oda bulunamadı: ${code}`);
    if (room.host.playerId === playerId) return { room, role: 'X', isHost: true };
    if (room.guest !== null && room.guest.playerId === playerId) return { room, role: 'Y', isHost: false };
    throw new RoomError('NOT_ROOM_MEMBER', `oyuncu bu odanın üyesi değil: ${code}`);
  }

  get(roomCode: string): GameSession | undefined {
    return this.#sessions.get(roomCode);
  }

  lobbyInfo(roomCode: string): LobbyInfo {
    return this.#sessions.get(roomCode)?.lobbyInfo() ?? LOBBY_DEFAULT;
  }

  setReady(playerId: string, roomCode: string, ready: boolean): Membership {
    const member = this.membership(playerId, roomCode);
    this.#sessionFor(member.room.roomCode).setReady(member.role, ready);
    return member;
  }

  /** Yalnızca ev sahibi; oda dolu, lobide ve iki oyuncu hazır olmalı. */
  start(playerId: string, roomCode: string): { readonly member: Membership; readonly session: GameSession } {
    const member = this.membership(playerId, roomCode);
    if (!member.isHost) throw new RoomError('NOT_HOST', 'oyunu yalnızca ev sahibi başlatabilir');
    const session = this.#sessionFor(member.room.roomCode);
    if (session.phase !== 'lobby') throw new GameError('NOT_IN_LOBBY', 'oyun zaten başlatılmış');
    if (member.room.guest === null) throw new GameError('NOT_ENOUGH_PLAYERS', 'oyun için iki oyuncu gerekir');
    const level = this.#catalog.get(member.room.levelId);
    if (level === undefined) throw new RoomError('INVALID_LEVEL', `bilinmeyen bölüm: ${member.room.levelId}`);
    session.start(level, this.#createRoundId());
    return { member, session };
  }

  input(playerId: string, roomCode: string, roundId: string, seq: number, value: number | null, now: number): 'accepted' | 'ignored' {
    const member = this.membership(playerId, roomCode);
    const session = this.#sessions.get(member.room.roomCode);
    if (session === undefined) throw new GameError('GAME_NOT_ACTIVE', 'aktif oyun turu yok');
    return session.receiveInput(member.role, roundId, seq, value, now);
  }

  /** Yalnızca ev sahibi, yalnızca biten turdan. */
  returnToLobby(playerId: string, roomCode: string): Membership {
    const member = this.membership(playerId, roomCode);
    if (!member.isHost) throw new RoomError('NOT_HOST', 'lobiye yalnızca ev sahibi döndürebilir');
    const session = this.#sessions.get(member.room.roomCode);
    if (session === undefined) throw new GameError('GAME_NOT_FINISHED', 'biten bir tur yok');
    session.returnToLobby();
    return member;
  }

  /** Bölüm değişikliği gibi lobi işlemlerinden önce: oyun sürüyor veya bitmişse NOT_IN_LOBBY. */
  assertLobby(roomCode: string): void {
    const session = this.#sessions.get(roomCode);
    if (session !== undefined && session.phase !== 'lobby') {
      throw new GameError('NOT_IN_LOBBY', 'bu işlem yalnızca lobide yapılabilir');
    }
  }

  /** Bölüm veya oyuncu değiştiğinde hazır olma durumları sıfırlanır. */
  resetReady(roomCode: string): void {
    this.#sessions.get(roomCode)?.resetReady();
  }

  /**
   * Aşama 3.4A: rolün bağlantısı koptu (üyelik korunur). Rolün hazır olma
   * durumu sıfırlanır; aktif tur duraklatılır. Oturum ve tur duraklatıldıysa
   * `paused: true` döner.
   */
  playerDisconnected(roomCode: string, role: PlayerRole): { readonly session: GameSession | undefined; readonly paused: boolean } {
    const session = this.#sessions.get(roomCode);
    if (session === undefined) return { session: undefined, paused: false };
    session.resetReadyFor(role);
    return { session, paused: session.pause(role) };
  }

  /** Aşama 3.4A: rol yeniden bağlandı. Duraklama bittiyse `resumed: true`. */
  playerReconnected(roomCode: string, role: PlayerRole): { readonly session: GameSession | undefined; readonly resumed: boolean } {
    const session = this.#sessions.get(roomCode);
    if (session === undefined) return { session: undefined, resumed: false };
    session.resetReadyFor(role);
    return { session, resumed: session.resume(role) };
  }

  /**
   * Bir üye ayrıldığında veya bağlantısı koptuğunda (RoomManager güncellendikten
   * SONRA çağrılır): aktif tur iptal edilir, oturum lobiye döner, hazır olma ve
   * girdiler temizlenir; oda kapandıysa oturum silinir.
   */
  memberLeft(roomCode: string, roomClosed: boolean): { readonly abortedRoundId: string | null; readonly session: GameSession | undefined } {
    const session = this.#sessions.get(roomCode);
    if (session === undefined) return { abortedRoundId: null, session: undefined };
    const abortedRoundId = session.abort();
    session.resetToLobby();
    if (roomClosed) this.#sessions.delete(roomCode);
    return { abortedRoundId, session };
  }

  activeSessions(): GameSession[] {
    return [...this.#sessions.values()].filter((s) => s.isActive);
  }

  clear(): void {
    this.#sessions.clear();
  }

  #sessionFor(roomCode: string): GameSession {
    let session = this.#sessions.get(roomCode);
    if (session === undefined) {
      session = new GameSession(roomCode, this.timing);
      this.#sessions.set(roomCode, session);
    }
    return session;
  }
}
