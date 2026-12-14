// Denge protokolü, sürüm 1 (JSON metin mesajları, WebSocket üzerinden).
// Lobi (Aşama 3.1) + yetkili sunucu oyun döngüsü (Aşama 3.2) +
// oda oturumu kurtarma / yeniden bağlanma (Aşama 3.4A).
// Ayrıntılar ve örnekler: docs/protocol.md

import { GAME_ERROR_CODES, type GameErrorCode, type GameResult, type GameSnapshot, type LobbyInfo } from '../game/gameSession.js';
import type { Goal, Hole } from '../game/types.js';
import type { Difficulty } from '../levels/types.js';
import type { BallState, SpawnPoint, WallRect } from '../physics/types.js';
import { ROOM_ERROR_CODES, type PlayerRole, type RoomErrorCode, type RoomState } from '../rooms/types.js';
import { SESSION_ERROR_CODES, type SessionErrorCode } from './reconnectRegistry.js';

export const PROTOCOL_VERSION = 1 as const;

export const CLIENT_MESSAGE_TYPES = Object.freeze([
  'create_room',
  'join_room',
  'leave_room',
  'select_level',
  'list_levels',
  'set_ready',
  'start_game',
  'input',
  'return_to_lobby',
  'resume_room',
] as const);
export type ClientMessageType = (typeof CLIENT_MESSAGE_TYPES)[number];

interface ClientEnvelope<T extends ClientMessageType, P> {
  readonly v: typeof PROTOCOL_VERSION;
  readonly type: T;
  readonly requestId: string;
  readonly payload: P;
}

/** Doğrulanmış istemci mesajı. Oyuncu kimliği, rol, top durumu veya fizik alanı YOKTUR. */
export type ClientMessage =
  | ClientEnvelope<'create_room', { readonly levelId?: string }>
  | ClientEnvelope<'join_room', { readonly roomCode: string }>
  | ClientEnvelope<'leave_room', { readonly roomCode: string }>
  | ClientEnvelope<'select_level', { readonly roomCode: string; readonly levelId: string }>
  | ClientEnvelope<'list_levels', Readonly<Record<string, never>>>
  | ClientEnvelope<'set_ready', { readonly roomCode: string; readonly ready: boolean }>
  | ClientEnvelope<'start_game', { readonly roomCode: string }>
  | ClientEnvelope<
      'input',
      { readonly roomCode: string; readonly roundId: string; readonly seq: number; readonly value: number | null }
    >
  | ClientEnvelope<'return_to_lobby', { readonly roomCode: string }>
  | ClientEnvelope<'resume_room', { readonly roomCode: string; readonly resumeToken: string }>;

export const NETWORK_ERROR_CODES = Object.freeze([
  'INVALID_MESSAGE',
  'INVALID_JSON',
  'UNSUPPORTED_VERSION',
  'UNKNOWN_MESSAGE_TYPE',
  'RATE_LIMITED',
  'INTERNAL_ERROR',
] as const);
export type NetworkErrorCode = (typeof NETWORK_ERROR_CODES)[number];

/** İstemciye gönderilebilecek tüm hata kodları (ağ + oda + oyun). */
export type ProtocolErrorCode = NetworkErrorCode | RoomErrorCode | GameErrorCode | SessionErrorCode;
export const PROTOCOL_ERROR_CODES: readonly ProtocolErrorCode[] = Object.freeze([
  ...NETWORK_ERROR_CODES,
  ...ROOM_ERROR_CODES,
  ...GAME_ERROR_CODES,
  ...SESSION_ERROR_CODES,
]);

/** Sabit, iç ayrıntı içermeyen hata açıklamaları. */
export const ERROR_MESSAGES: Readonly<Record<ProtocolErrorCode, string>> = Object.freeze({
  INVALID_MESSAGE: 'Mesaj biçimi geçersiz.',
  INVALID_JSON: 'Mesaj geçerli JSON değil.',
  UNSUPPORTED_VERSION: 'Desteklenmeyen protokol sürümü.',
  UNKNOWN_MESSAGE_TYPE: 'Bilinmeyen mesaj türü.',
  RATE_LIMITED: 'Çok fazla istek; biraz bekleyip yeniden deneyin.',
  INTERNAL_ERROR: 'Sunucu hatası.',
  INVALID_PLAYER_ID: 'Geçersiz oyuncu kimliği.',
  INVALID_ROOM_CODE: 'Oda kodu biçimi geçersiz.',
  ROOM_NOT_FOUND: 'Oda bulunamadı.',
  ROOM_FULL: 'Oda dolu.',
  ALREADY_IN_ROOM: 'Zaten bir odadasınız.',
  NOT_ROOM_MEMBER: 'Bu odanın üyesi değilsiniz.',
  NOT_HOST: 'Bu işlemi yalnızca ev sahibi yapabilir.',
  INVALID_LEVEL: 'Bilinmeyen bölüm.',
  ROOM_LIMIT_REACHED: 'Sunucudaki oda sınırına ulaşıldı.',
  ROOM_CODE_UNAVAILABLE: 'Oda kodu üretilemedi; yeniden deneyin.',
  NOT_IN_LOBBY: 'Bu işlem yalnızca lobide yapılabilir.',
  NOT_ENOUGH_PLAYERS: 'Oyun için iki oyuncu gerekir.',
  PLAYERS_NOT_READY: 'İki oyuncu da hazır olmalı.',
  GAME_NOT_ACTIVE: 'Aktif oyun turu yok.',
  GAME_NOT_FINISHED: 'Lobiye yalnızca biten turdan dönülebilir.',
  ROUND_MISMATCH: 'Girdi güncel tura ait değil.',
  STALE_INPUT: 'Girdi sıra numarası artmalı.',
  PLAYER_OFFLINE: 'Diğer oyuncunun bağlantısı kopuk; yeniden bağlanması bekleniyor.',
  RESUME_FAILED: 'Oturum kurtarılamadı; yeniden katılın.',
  SESSION_ACTIVE: 'Bu oyuncunun etkin bir bağlantısı var.',
});

export interface LevelSummary {
  readonly id: string;
  readonly name: string;
  readonly description: string;
  readonly difficulty: Difficulty;
}

export type RoomClosedReason = 'host_left' | 'host_disconnected';
export type GameAbortReason = 'player_left' | 'player_disconnected' | 'server_shutdown';

/** Oyuncu bağlantı durumu (Aşama 3.4A). reconnecting: bağlantı koptu, yeri korunuyor. */
export type PresenceStatus = 'online' | 'reconnecting';

/** room_created / room_joined / room_state yükü: lobi kapasitesi (room) + oyun evresi (game) + bağlantı durumu (presence). */
export interface RoomPayload {
  readonly room: RoomState;
  readonly game: LobbyInfo;
  /** Rol başına bağlantı durumu; boş rol null. */
  readonly presence: { readonly X: PresenceStatus; readonly Y: PresenceStatus | null };
}

/** Yalnızca ilgili oyuncuya özel yanıtlarda (room_created, room_joined, room_resumed). Yayınlarda YOKTUR. */
export interface ResumeCredential {
  readonly resumeToken: string;
}

/** resume_room başarılı yanıtı. */
export interface RoomResumedPayload extends RoomPayload, ResumeCredential {
  readonly playerId: string;
  readonly role: PlayerRole;
  /** Tur varsa (aktif, duraklatılmış veya bitmiş) güncel geometri + yetkili durum; yoksa null. */
  readonly round: GameStartedPayload | null;
}

export interface GameStartedPayload {
  readonly roomCode: string;
  readonly roundId: string;
  readonly roles: { readonly X: string; readonly Y: string };
  readonly level: {
    readonly id: string;
    readonly name: string;
    readonly difficulty: Difficulty;
    readonly fieldSize: number;
    readonly spawn: SpawnPoint;
    readonly walls: readonly WallRect[];
    readonly holes: readonly Hole[];
    readonly goal: Goal;
  };
  readonly physics: {
    readonly fieldSize: number;
    readonly ballRadius: number;
    readonly maxAcceleration: number;
    readonly maxSpeed: number;
    readonly friction: number;
    readonly timeStep: number;
  };
  readonly timing: {
    readonly physicsHz: number;
    readonly snapshotHz: number;
    readonly countdownSteps: number;
    readonly countdownMs: number;
    readonly inputTimeoutMs: number;
    readonly recommendedInputHz: number;
    readonly maxInputHz: number;
  };
  readonly snapshot: GameSnapshot;
}

export interface GameResultPayload extends GameResult {
  readonly roomCode: string;
  readonly roundId: string;
  readonly ball: BallState;
}

/** Sunucudan istemciye mesajlar. `requestId` yalnızca doğrudan istek yanıtlarında bulunur. */
export type ServerMessage =
  | { readonly v: 1; readonly type: 'welcome'; readonly payload: { readonly playerId: string; readonly protocolVersion: 1 } }
  | { readonly v: 1; readonly type: 'room_created'; readonly requestId: string; readonly payload: RoomPayload & ResumeCredential }
  | { readonly v: 1; readonly type: 'room_joined'; readonly requestId: string; readonly payload: RoomPayload & ResumeCredential }
  | { readonly v: 1; readonly type: 'room_resumed'; readonly requestId: string; readonly payload: RoomResumedPayload }
  | {
      readonly v: 1;
      readonly type: 'player_disconnected';
      readonly payload: { readonly roomCode: string; readonly playerId: string; readonly role: PlayerRole; readonly reconnectWindowMs: number };
    }
  | {
      readonly v: 1;
      readonly type: 'player_reconnected';
      readonly payload: { readonly roomCode: string; readonly playerId: string; readonly role: PlayerRole };
    }
  | { readonly v: 1; readonly type: 'room_state'; readonly requestId?: string; readonly payload: RoomPayload }
  | {
      readonly v: 1;
      readonly type: 'room_left';
      readonly requestId: string;
      readonly payload: { readonly roomCode: string; readonly closed: boolean };
    }
  | { readonly v: 1; readonly type: 'room_closed'; readonly payload: { readonly roomCode: string; readonly reason: RoomClosedReason } }
  | { readonly v: 1; readonly type: 'level_list'; readonly requestId: string; readonly payload: { readonly levels: readonly LevelSummary[] } }
  | { readonly v: 1; readonly type: 'game_started'; readonly requestId?: string; readonly payload: GameStartedPayload }
  | { readonly v: 1; readonly type: 'game_snapshot'; readonly payload: GameSnapshot }
  | { readonly v: 1; readonly type: 'game_result'; readonly payload: GameResultPayload }
  | {
      readonly v: 1;
      readonly type: 'game_aborted';
      readonly payload: { readonly roomCode: string; readonly roundId: string; readonly reason: GameAbortReason };
    }
  | {
      readonly v: 1;
      readonly type: 'error';
      readonly requestId?: string;
      readonly payload: { readonly code: ProtocolErrorCode; readonly message: string };
    };

/** Hata mesajı; requestId biliniyorsa eklenir. */
export function errorMessage(code: ProtocolErrorCode, requestId?: string, message: string = ERROR_MESSAGES[code]): ServerMessage {
  return requestId === undefined
    ? { v: PROTOCOL_VERSION, type: 'error', payload: { code, message } }
    : { v: PROTOCOL_VERSION, type: 'error', requestId, payload: { code, message } };
}
