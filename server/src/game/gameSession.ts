// Tek bir odanın oyun oturumu (Aşama 3.2): hazır olma, oyun evresi, roundId,
// X/Y kontrol girdileri ve fizik adımı.
//
// Saf durum makinesidir: zamanlayıcı, ağ veya saat okuması yoktur; zaman her
// çağrıda dışarıdan (sunucunun monoton saati) verilir. Oda üyeliği burada
// TUTULMAZ (tek kaynak RoomManager); hazır olma ve girdiler role (X/Y) göre tutulur.
// Fizik ve oyun kurallarının tek kaynağı GameRound'dur.

import { createRound } from '../levels/levelCatalog.js';
import type { LevelDefinition } from '../levels/types.js';
import type { BallState } from '../physics/types.js';
import type { PlayerRole } from '../rooms/types.js';
import type { GameRound } from './gameRound.js';

export type GamePhase = 'lobby' | 'countdown' | 'playing' | 'won' | 'lost';

export const GAME_ERROR_CODES = Object.freeze([
  'NOT_IN_LOBBY',
  'NOT_ENOUGH_PLAYERS',
  'PLAYERS_NOT_READY',
  'GAME_NOT_ACTIVE',
  'GAME_NOT_FINISHED',
  'ROUND_MISMATCH',
  'STALE_INPUT',
  'PLAYER_OFFLINE',
] as const);
export type GameErrorCode = (typeof GAME_ERROR_CODES)[number];

export class GameError extends Error {
  readonly code: GameErrorCode;

  constructor(code: GameErrorCode, detail: string) {
    super(`[${code}] ${detail}`);
    this.name = 'GameError';
    this.code = code;
  }
}

export interface GameTiming {
  /** Sabit fizik adımı (ms). Fizik çekirdeğinin timeStep değeriyle aynıdır. */
  readonly stepMs: number;
  /** Geri sayım süresi, fizik adımı cinsinden (varsayılan 180 = 3 sn). */
  readonly countdownSteps: number;
  /** Bir girdinin geçerli sayıldığı en uzun süre (ms, sunucunun alma zamanına göre). */
  readonly inputTimeoutMs: number;
}

export const DEFAULT_GAME_TIMING: GameTiming = Object.freeze({
  stepMs: 1000 / 60,
  countdownSteps: 180,
  inputTimeoutMs: 300,
});

export interface ControlStatus {
  /** Girdi alınmış, null değil ve süresi dolmamış mı? */
  readonly valid: boolean;
  /** Geçerliyse değer, değilse null. */
  readonly value: number | null;
}

export interface GameResult {
  readonly status: 'won' | 'lost';
  readonly reason: 'goal' | 'hole';
  readonly holeIndex: number | null;
  /** Sonucun oluştuğu oyun adımı (playing evresinde, 1'den başlar). */
  readonly step: number;
}

export interface GameSnapshot {
  readonly roomCode: string;
  readonly roundId: string;
  /** Bu tur içinde monoton artan snapshot sıra numarası. */
  readonly seq: number;
  /** Turun başından beri çalışan fizik adımı (geri sayım dahil). */
  readonly tick: number;
  readonly phase: GamePhase;
  readonly countdownRemainingMs: number;
  readonly ball: BallState;
  readonly controls: { readonly x: ControlStatus; readonly y: ControlStatus };
  readonly result: GameResult | null;
  /** Aşama 3.4A: bir oyuncunun bağlantısı koptuğu için fizik ve geri sayım donduruldu mu? */
  readonly paused: boolean;
}

export interface LobbyInfo {
  readonly phase: GamePhase;
  readonly roundId: string | null;
  readonly ready: { readonly X: boolean; readonly Y: boolean };
}

export type StepEvent = 'none' | 'started_playing' | 'finished';

interface ControlSlot {
  lastSeq: number;
  hasValue: boolean;
  value: number | null;
  receivedAt: number;
}

const emptySlot = (): ControlSlot => ({ lastSeq: -1, hasValue: false, value: null, receivedAt: 0 });

export class GameSession {
  readonly roomCode: string;
  readonly timing: GameTiming;
  #phase: GamePhase = 'lobby';
  readonly #ready: Record<PlayerRole, boolean> = { X: false, Y: false };
  #round: GameRound | null = null;
  #level: LevelDefinition | null = null;
  #roundId: string | null = null;
  #countdownLeft = 0;
  #tick = 0;
  #snapshotSeq = 0;
  #result: GameResult | null = null;
  #controls: Record<PlayerRole, ControlSlot> = { X: emptySlot(), Y: emptySlot() };
  /** Bağlantısı kopmuş roller (boş değilse aktif tur duraklatılmıştır). Evre değişmez. */
  readonly #offline = new Set<PlayerRole>();

  constructor(roomCode: string, timing: GameTiming = DEFAULT_GAME_TIMING) {
    this.roomCode = roomCode;
    this.timing = timing;
  }

  get phase(): GamePhase {
    return this.#phase;
  }

  get roundId(): string | null {
    return this.#roundId;
  }

  get level(): LevelDefinition | null {
    return this.#level;
  }

  get result(): GameResult | null {
    return this.#result;
  }

  /** Geri sayım veya oyun sürüyor mu? */
  get isActive(): boolean {
    return this.#phase === 'countdown' || this.#phase === 'playing';
  }

  get isFinished(): boolean {
    return this.#phase === 'won' || this.#phase === 'lost';
  }

  /** Aktif tur bağlantı kopması nedeniyle duraklatıldı mı? */
  get isPaused(): boolean {
    return this.isActive && this.#offline.size > 0;
  }

  /** Bağlantısı kopmuş roller. */
  get offlineRoles(): readonly PlayerRole[] {
    return [...this.#offline];
  }

  lobbyInfo(): LobbyInfo {
    return Object.freeze({
      phase: this.#phase,
      roundId: this.#roundId,
      ready: Object.freeze({ X: this.#ready.X, Y: this.#ready.Y }),
    });
  }

  /** Oyuncu yalnızca kendi rolünün hazır olma durumunu değiştirir (rolü çağıran belirler). */
  setReady(role: PlayerRole, ready: boolean): void {
    if (this.#phase !== 'lobby') throw new GameError('NOT_IN_LOBBY', 'hazır olma yalnızca lobide değiştirilebilir');
    this.#ready[role] = ready;
  }

  resetReady(): void {
    this.#ready.X = false;
    this.#ready.Y = false;
  }

  /** Tek rolün hazır olma durumunu (her evrede) sıfırlar. */
  resetReadyFor(role: PlayerRole): void {
    this.#ready[role] = false;
  }

  /**
   * Rolün bağlantısı koptu. Aktif turda: top bulunduğu yerde durdurulur (hız
   * sıfır), iki rolün girdileri geçersiz kılınır; fizik adımı ve geri sayım
   * duraklama bitene kadar donar. Bitmiş turda ve lobide sonuç/durum değişmez.
   * Aktif tur duraklatıldıysa 	rue.
   */
  pause(role: PlayerRole): boolean {
    this.#offline.add(role);
    if (!this.isActive || this.#round === null) return false;
    this.#round.halt();
    this.#clearControlValues();
    return true;
  }

  /**
   * Rol yeniden bağlandı. Eski bağlantı kapandığı için rolün sıra numarası
   * kaydı sıfırlanır (yeni bağlantı 0'dan başlayabilir). Kopuk rol kalmadıysa
   * duraklama biter; eski girdiler kullanılmaz: iki oyuncudan da yeni geçerli
   * girdi gelene kadar top hareket etmez. Aktif tur devam ettiyse 	rue.
   */
  resume(role: PlayerRole): boolean {
    const wasOffline = this.#offline.delete(role);
    this.#controls[role].lastSeq = -1;
    if (!wasOffline || this.#offline.size > 0 || !this.isActive) return false;
    this.#clearControlValues();
    return true;
  }

  /** Yeni tur: seçili bölümden yeni GameRound, yeni roundId, geri sayım. */
  start(level: LevelDefinition, roundId: string): void {
    if (this.#phase !== 'lobby') throw new GameError('NOT_IN_LOBBY', 'oyun yalnızca lobiden başlatılabilir');
    if (!this.#ready.X || !this.#ready.Y) throw new GameError('PLAYERS_NOT_READY', 'iki oyuncu da hazır olmalı');
    this.#round = createRound(level);
    this.#level = level;
    this.#roundId = roundId;
    this.#phase = 'countdown';
    this.#countdownLeft = this.timing.countdownSteps;
    this.#tick = 0;
    this.#snapshotSeq = 0;
    this.#result = null;
    this.#controls = { X: emptySlot(), Y: emptySlot() };
  }

  /**
   * Kontrol girdisi kaydı (fizik adımı ÇALIŞTIRMAZ). Bitmiş turda girdi yok
   * sayılır ('ignored'). Hatalar GameError olarak fırlatılır.
   */
  receiveInput(role: PlayerRole, roundId: string, seq: number, value: number | null, now: number): 'accepted' | 'ignored' {
    if (this.#roundId === null) throw new GameError('GAME_NOT_ACTIVE', 'aktif oyun turu yok');
    if (roundId !== this.#roundId) throw new GameError('ROUND_MISMATCH', 'girdi başka bir tura ait');
    if (this.isFinished || this.isPaused) return 'ignored';
    const slot = this.#controls[role];
    if (seq <= slot.lastSeq) throw new GameError('STALE_INPUT', 'sıra numarası artmalı');
    slot.lastSeq = seq;
    slot.hasValue = true;
    slot.value = value;
    slot.receivedAt = now;
    return 'accepted';
  }

  controlStatus(role: PlayerRole, now: number): ControlStatus {
    const slot = this.#controls[role];
    const valid = slot.hasValue && slot.value !== null && now - slot.receivedAt <= this.timing.inputTimeoutMs;
    return Object.freeze({ valid, value: valid ? slot.value : null });
  }

  /**
   * Bir sabit fizik adımı. Geri sayımda top hareket etmez; geri sayım bitince
   * kontrol kayıtları temizlenir (ilk hareket için iki oyuncudan da yeni girdi
   * gerekir). Oyunda iki girdi de geçerliyse {x: X değeri, y: Y değeri}, değilse
   * null verilir (fizik çekirdeği topu bulunduğu yerde durdurur, hızı sıfırlar).
   */
  step(now: number): StepEvent {
    if (this.isPaused) return 'none'; // fizik ve geri sayım donar
    if (this.#phase === 'countdown') {
      this.#tick++;
      this.#countdownLeft--;
      if (this.#countdownLeft > 0) return 'none';
      this.#phase = 'playing';
      for (const slot of Object.values(this.#controls)) {
        slot.hasValue = false;
        slot.value = null;
      }
      return 'started_playing';
    }
    if (this.#phase !== 'playing' || this.#round === null) return 'none';
    this.#tick++;
    const x = this.controlStatus('X', now);
    const y = this.controlStatus('Y', now);
    const status = this.#round.step(x.valid && y.valid ? { x: x.value as number, y: y.value as number } : null);
    if (status === 'playing') return 'none';
    const outcome = this.#round.getState().outcome;
    if (outcome === null) return 'none';
    this.#phase = outcome.status;
    this.#result = Object.freeze({
      status: outcome.status,
      reason: outcome.reason,
      holeIndex: outcome.status === 'lost' ? outcome.holeIndex : null,
      step: outcome.step,
    });
    return 'finished';
  }

  /** Güncel yetkili durum. Her çağrı yeni bir snapshot sıra numarası verir. */
  snapshot(now: number): GameSnapshot {
    if (this.#round === null || this.#roundId === null) throw new GameError('GAME_NOT_ACTIVE', 'aktif oyun turu yok');
    this.#snapshotSeq++;
    return Object.freeze({
      roomCode: this.roomCode,
      roundId: this.#roundId,
      seq: this.#snapshotSeq,
      tick: this.#tick,
      phase: this.#phase,
      countdownRemainingMs: this.#phase === 'countdown' ? this.#countdownLeft * this.timing.stepMs : 0,
      ball: this.#round.getState().ball,
      controls: Object.freeze({ x: this.controlStatus('X', now), y: this.controlStatus('Y', now) }),
      result: this.#result,
      paused: this.isPaused,
    });
  }

  /** Aktif turu iptal eder ve lobiye döner; iptal edilen roundId'yi döndürür (aktif değilse null). */
  abort(): string | null {
    if (!this.isActive) return null;
    const roundId = this.#roundId;
    this.resetToLobby();
    return roundId;
  }

  /** Yalnızca bitmiş turdan lobiye dönüş. */
  returnToLobby(): void {
    if (!this.isFinished) throw new GameError('GAME_NOT_FINISHED', 'lobiye yalnızca biten turdan dönülebilir');
    this.resetToLobby();
  }

  /** Her evreden lobiye: tur, girdiler, sonuç ve hazır olma durumları temizlenir. */
  resetToLobby(): void {
    this.#phase = 'lobby';
    this.#round = null;
    this.#level = null;
    this.#roundId = null;
    this.#result = null;
    this.#countdownLeft = 0;
    this.#tick = 0;
    this.#controls = { X: emptySlot(), Y: emptySlot() };
    this.#offline.clear();
    this.resetReady();
  }

  #clearControlValues(): void {
    for (const slot of Object.values(this.#controls)) {
      slot.hasValue = false;
      slot.value = null;
    }
  }
}
