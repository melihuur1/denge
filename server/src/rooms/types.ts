// Bellekte çalışan multiplayer lobi (oda) veri modeli — Aşama 3.0.
// Ağdan bağımsızdır; oyuncu adı, hesap veya kişisel bilgi içermez.

/** Oyuncunun kontrol ettiği eksen. Ev sahibi her zaman X, misafir her zaman Y. */
export type PlayerRole = 'X' | 'Y';

/** Lobi durumu: tek oyuncu (waiting) veya iki oyuncu (full). */
export type LobbyStatus = 'waiting' | 'full';

export interface RoomPlayer {
  /** Sunucunun verdiği oyuncu kimliği (oda kodundan bağımsız). */
  readonly playerId: string;
  readonly role: PlayerRole;
  readonly isHost: boolean;
}

/** Odanın dışarıya verilen, değiştirilemez anlık görüntüsü. */
export interface RoomState {
  /** Yalnızca odaya katılmak için kullanılan 6 karakterlik kod. */
  readonly roomCode: string;
  readonly levelId: string;
  readonly host: RoomPlayer;
  readonly guest: RoomPlayer | null;
  readonly playerCount: 1 | 2;
  readonly status: LobbyStatus;
}

/** Odadan ayrılma sonucu. */
export interface RoomLeaveResult {
  readonly roomCode: string;
  /** Ev sahibi ayrıldığında oda kapanır. */
  readonly closed: boolean;
  /** Oda açık kaldıysa güncel durumu; kapandıysa null. */
  readonly room: RoomState | null;
  /** Oda üyeliği temizlenen oyuncular (kapanışta ev sahibi ve misafir). */
  readonly removedPlayerIds: readonly string[];
}

export const ROOM_ERROR_CODES = Object.freeze([
  'INVALID_PLAYER_ID',
  'INVALID_ROOM_CODE',
  'ROOM_NOT_FOUND',
  'ROOM_FULL',
  'ALREADY_IN_ROOM',
  'NOT_ROOM_MEMBER',
  'NOT_HOST',
  'INVALID_LEVEL',
  'ROOM_LIMIT_REACHED',
  'ROOM_CODE_UNAVAILABLE',
] as const);

export type RoomErrorCode = (typeof ROOM_ERROR_CODES)[number];
