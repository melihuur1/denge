// Tek bir oyun turu: fizik çekirdeği + delik/hedef kuralları + sonuç durumu.
//
// BallSimulation top hareketinden ve çarpışmalardan sorumludur; GameRound yalnızca
// kuralları ve sonucu yönetir. Fizik her zaman varsayılan parametrelerle çalışır.
// Saat, zamanlayıcı veya ağ kullanılmaz; her `step` çağrısı bir sabit fizik adımıdır.
//
// Tetikleme ayrıktır: koşullar her adımın sonunda, çarpışmaları çözülmüş son top
// konumu üzerinden değerlendirilir. Adım içindeki ara konumlara bakılmaz; bu
// nedenle bir deliğin veya hedef bölgesinin kenarına çok yakın, kısa süreli
// teğetsel geçişler (iki örnek arasında kalan kısa kirişler) kaçırılabilir.
// Sürekli çarpışma tespiti YOKTUR.

import { BallSimulation } from '../physics/ballSimulation.js';
import type { ControlInput, SpawnPoint, WallRect } from '../physics/types.js';
import { validateGoal, validateHoles } from './geometry.js';
import type { Goal, Hole, RoundGeometry, RoundOutcome, RoundState, RoundStatus } from './types.js';

/** Kaybetme koşulu: top merkezinin delik merkezine uzaklığı ≤ delik yarıçapı. */
export function isBallInHole(ballX: number, ballY: number, hole: Hole): boolean {
  const dx = ballX - hole.x;
  const dy = ballY - hole.y;
  return Math.sqrt(dx * dx + dy * dy) <= hole.radius;
}

/** Kazanma koşulu: uzaklık(top merkezi, hedef merkezi) + top yarıçapı ≤ hedef yarıçapı. */
export function isBallInsideGoal(ballX: number, ballY: number, ballRadius: number, goal: Goal): boolean {
  const dx = ballX - goal.x;
  const dy = ballY - goal.y;
  return Math.sqrt(dx * dx + dy * dy) + ballRadius <= goal.radius;
}

export class GameRound {
  readonly #simulation: BallSimulation;
  readonly #holes: readonly Hole[];
  readonly #goal: Goal;
  #status: RoundStatus = 'playing';
  #outcome: RoundOutcome | null = null;
  #stepCount = 0;

  /**
   * Geometri doğrulanır ve kopyalanır; verilen nesneler sonradan değişse de tur
   * etkilenmez. Geçersiz tanımlar TypeError/RangeError ile reddedilir.
   */
  constructor(geometry: RoundGeometry) {
    if (typeof geometry !== 'object' || geometry === null) {
      throw new TypeError(`geometry bir nesne olmalı: ${String(geometry)}`);
    }
    this.#simulation = new BallSimulation({}, geometry.walls ?? [], geometry.spawn);
    const { fieldSize, ballRadius } = this.#simulation.config;
    const ctx = {
      fieldSize,
      ballRadius,
      startX: this.#simulation.spawn.x,
      startY: this.#simulation.spawn.y,
      walls: this.#simulation.walls,
    };
    this.#holes = validateHoles(geometry.holes ?? [], ctx);
    this.#goal = validateGoal(geometry.goal, ctx, this.#holes);
  }

  get walls(): readonly WallRect[] {
    return this.#simulation.walls;
  }

  get holes(): readonly Hole[] {
    return this.#holes;
  }

  get goal(): Goal {
    return this.#goal;
  }

  /** Topun başlangıç (ve reset) merkezi. */
  get spawn(): SpawnPoint {
    return this.#simulation.spawn;
  }

  /** Durumun yeni ve dondurulmuş bir kopyası. */
  getState(): RoundState {
    return Object.freeze({
      status: this.#status,
      ball: this.#simulation.getState(),
      stepCount: this.#stepCount,
      outcome: this.#outcome,
    });
  }

  /**
   * Tur sürüyorsa bir sabit fizik adımı çalıştırır ve kuralları değerlendirir.
   * Tur bitmişse (won/lost) hiçbir şey değiştirmez. Geçersiz girdi topu güvenle
   * durdurur (fizik çekirdeğinin davranışı) ve tek başına kaybettirmez.
   */
  step(input: ControlInput | null | undefined): RoundStatus {
    if (this.#status !== 'playing') return this.#status;

    this.#simulation.step(input);
    this.#stepCount++;

    const ball = this.#simulation.getState();
    const holeIndex = this.#holes.findIndex((hole) => isBallInHole(ball.x, ball.y, hole));
    if (holeIndex >= 0) {
      this.#finish({ status: 'lost', reason: 'hole', holeIndex, step: this.#stepCount });
    } else if (isBallInsideGoal(ball.x, ball.y, this.#simulation.config.ballRadius, this.#goal)) {
      this.#finish({ status: 'won', reason: 'goal', step: this.#stepCount });
    }
    return this.#status;
  }

  /**
   * Aşama 3.4A: topu bulunduğu yerde durdurur (hız sıfır), fizik adımı
   * ÇALIŞTIRMAZ ve adım sayacını değiştirmez. Bağlantı kopması duraklaması
   * içindir; mevcut BallSimulation.halt() davranışını kullanır. Tur bittiyse
   * hiçbir şey değiştirmez.
   */
  halt(): void {
    if (this.#status === 'playing') this.#simulation.halt();
  }

  /** Topu kendi başlangıç konumuna (spawn) alır, hızı ve sonucu sıfırlar; geometri korunur. */
  reset(): void {
    this.#simulation.reset();
    this.#status = 'playing';
    this.#outcome = null;
    this.#stepCount = 0;
  }

  #finish(outcome: RoundOutcome): void {
    this.#simulation.halt(); // son konum korunur, hız sıfırlanır
    this.#status = outcome.status;
    this.#outcome = Object.freeze(outcome);
  }
}
