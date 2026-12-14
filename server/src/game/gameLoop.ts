// Tek merkezi sunucu oyun döngüsü (Aşama 3.2).
//
// - Sabit fizik adımı (varsayılan 1/60 sn), monoton saat ve biriktirici
//   (accumulator): zamanlayıcının tam 60 Hz çalıştığı varsayılmaz; her turda
//   gerçek geçen süre kadar adım çalışır.
// - Bir turda en fazla `maxStepsPerTick` (5) adım. Daha fazla birikmiş zaman
//   (uzun gecikme) atılır ve `droppedMs` olarak ölçülür: sonsuz yakalama döngüsü yok.
// - Snapshot'lar zamana göre en fazla `snapshotIntervalMs` (≈33,3 ms → 30 Hz)
//   aralıkla ve turda en fazla bir kez gönderilir; gecikmede birikmiş eski
//   snapshot'lar arka arkaya gönderilmez. Oyun evresi değişince (geri sayım
//   bitti / sonuç oluştu) ilgili oturum için snapshot hemen gönderilir.
// - Yalnızca aktif (countdown/playing) oturumlar döngüdedir; aktif oturum yoksa
//   zamanlayıcı durur. Oda başına ayrı zamanlayıcı yoktur.

import type { GameResult, GameSession, GameSnapshot } from './gameSession.js';

export interface GameLoopListener {
  /** Periyodik veya evre değişikliği snapshot'ı. */
  snapshot(session: GameSession, snapshot: GameSnapshot): void;
  /** Tur bitti: son snapshot ve sonuç (oturum başına bir kez). */
  finished(session: GameSession, snapshot: GameSnapshot, result: GameResult): void;
}

export interface GameLoopOptions {
  readonly clock: () => number;
  readonly listener: GameLoopListener;
  readonly stepMs?: number;
  readonly maxStepsPerTick?: number;
  readonly snapshotIntervalMs?: number;
  /** Zamanlayıcı periyodu (ms). Adım sayısı buna değil, ölçülen zamana göre belirlenir. */
  readonly timerIntervalMs?: number;
  /** false ise zamanlayıcı kurulmaz; `tick()` elle çağrılır (testler). */
  readonly useTimer?: boolean;
}

export interface GameLoopStats {
  readonly ticks: number;
  readonly steps: number;
  readonly droppedMs: number;
  readonly periodicSnapshotRounds: number;
  readonly maxStepsInTick: number;
}

const EPSILON_MS = 1e-6;

export class GameLoop {
  readonly stepMs: number;
  readonly maxStepsPerTick: number;
  readonly snapshotIntervalMs: number;
  readonly timerIntervalMs: number;
  readonly #clock: () => number;
  readonly #listener: GameLoopListener;
  readonly #useTimer: boolean;
  readonly #sessions = new Set<GameSession>();
  #timer: NodeJS.Timeout | null = null;
  #last = 0;
  #accumulator = 0;
  #lastSnapshotAt = 0;
  #stats = { ticks: 0, steps: 0, droppedMs: 0, periodicSnapshotRounds: 0, maxStepsInTick: 0 };

  constructor(options: GameLoopOptions) {
    this.#clock = options.clock;
    this.#listener = options.listener;
    this.stepMs = options.stepMs ?? 1000 / 60;
    this.maxStepsPerTick = options.maxStepsPerTick ?? 5;
    this.snapshotIntervalMs = options.snapshotIntervalMs ?? 1000 / 30;
    this.timerIntervalMs = options.timerIntervalMs ?? 8;
    this.#useTimer = options.useTimer ?? true;
  }

  get stats(): GameLoopStats {
    return Object.freeze({ ...this.#stats });
  }

  get activeCount(): number {
    return this.#sessions.size;
  }

  get timerRunning(): boolean {
    return this.#timer !== null;
  }

  has(session: GameSession): boolean {
    return this.#sessions.has(session);
  }

  /** Aktif oturum ekler. Döngü boştaysa saat ve biriktirici sıfırdan başlar. */
  add(session: GameSession): void {
    if (this.#sessions.size === 0) {
      this.#last = this.#clock();
      this.#accumulator = 0;
      this.#lastSnapshotAt = this.#last;
    }
    this.#sessions.add(session);
    if (this.#useTimer && this.#timer === null) {
      this.#timer = setInterval(() => this.tick(), this.timerIntervalMs);
      this.#timer.unref();
    }
  }

  remove(session: GameSession): void {
    this.#sessions.delete(session);
    if (this.#sessions.size === 0) this.#stopTimer();
  }

  /** Bir döngü turu: geçen süre kadar (en fazla maxStepsPerTick) fizik adımı ve snapshot. */
  tick(now: number = this.#clock()): void {
    if (this.#sessions.size === 0) return;
    this.#stats.ticks++;
    const elapsed = Math.max(0, now - this.#last);
    this.#last = Math.max(this.#last, now);
    this.#accumulator += elapsed;
    const maxBacklog = this.maxStepsPerTick * this.stepMs;
    if (this.#accumulator > maxBacklog) {
      this.#stats.droppedMs += this.#accumulator - maxBacklog;
      this.#accumulator = maxBacklog;
    }

    const sentThisTick = new Set<GameSession>();
    let steps = 0;
    while (this.#accumulator >= this.stepMs - EPSILON_MS && steps < this.maxStepsPerTick && this.#sessions.size > 0) {
      this.#accumulator -= this.stepMs;
      steps++;
      this.#stats.steps++;
      for (const session of [...this.#sessions]) {
        const event = session.step(now);
        if (event === 'started_playing') {
          this.#listener.snapshot(session, session.snapshot(now));
          sentThisTick.add(session);
        } else if (event === 'finished') {
          const snapshot = session.snapshot(now);
          this.#sessions.delete(session);
          const result = session.result;
          if (result !== null) this.#listener.finished(session, snapshot, result);
        }
      }
    }
    if (this.#accumulator < 0) this.#accumulator = 0;
    this.#stats.maxStepsInTick = Math.max(this.#stats.maxStepsInTick, steps);

    // Periyodik snapshot: turda en fazla bir; gecikmede birikmiş olanlar gönderilmez.
    if (this.#sessions.size > 0 && now - this.#lastSnapshotAt >= this.snapshotIntervalMs - EPSILON_MS) {
      const behind = now - this.#lastSnapshotAt;
      this.#lastSnapshotAt = behind >= 2 * this.snapshotIntervalMs ? now : this.#lastSnapshotAt + this.snapshotIntervalMs;
      this.#stats.periodicSnapshotRounds++;
      for (const session of [...this.#sessions]) {
        if (!sentThisTick.has(session)) this.#listener.snapshot(session, session.snapshot(now));
      }
    }
    if (this.#sessions.size === 0) this.#stopTimer();
  }

  /** Tüm oturumları bırakır ve zamanlayıcıyı durdurur. */
  stop(): void {
    this.#sessions.clear();
    this.#stopTimer();
  }

  #stopTimer(): void {
    if (this.#timer !== null) {
      clearInterval(this.#timer);
      this.#timer = null;
    }
  }
}
