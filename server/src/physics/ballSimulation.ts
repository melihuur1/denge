// Deterministik, sabit adımlı top fiziği çekirdeği.
//
// Algoritma mobil prototipteki (mobile/lib/game/prototype/ball_simulation.dart)
// `BallSimulation.step` ile aynı sırayı ve aynı formülleri izler. Bu sınıf
// saat okumaz, zamanlayıcı veya döngü başlatmaz, ağdan bağımsızdır: her
// `step` çağrısı tam olarak bir `timeStep` ilerletir. Döngüyü çağıran taraf
// (ileride sunucu oyun döngüsü) yönetir.
//
// Dart prototipinden bilinçli farklar:
// - Dart'ta `step(NaN, …)` girdiyi 0 sayar (nötr, top sürtünmeyle yavaşlar).
//   Burada sonlu olmayan girdi geçersiz kontrol sayılır ve top anında durur.
// - İç duvarlar (Aşama 2.1) yalnızca burada vardır. Duvar verilmezse konum ve
//   dış sınır adımları Dart ile birebir aynı kod yolunda çalışır.

import {
  MAX_SUBSTEPS,
  SUBSTEP_DISTANCE_RATIO,
  clamp,
  resolveContacts,
  type MovingCircle,
} from './collision.js';
import type { BallPhysicsConfig, BallState, ControlInput, SpawnPoint, WallRect } from './types.js';
import { validateWalls } from './walls.js';

export const DEFAULT_BALL_PHYSICS_CONFIG: BallPhysicsConfig = Object.freeze({
  fieldSize: 320,
  ballRadius: 16,
  maxAcceleration: 650,
  maxSpeed: 260,
  friction: 2.8,
  timeStep: 1 / 60,
});

/** Geçerli nötr girdi: top durmaz, sürtünmeyle yavaşlar. */
export const NEUTRAL_CONTROL: ControlInput = Object.freeze({ x: 0, y: 0 });

export class BallSimulation {
  readonly config: BallPhysicsConfig;

  readonly #walls: readonly WallRect[];
  readonly #damping: number;
  readonly #minPosition: number;
  readonly #maxPosition: number;
  readonly #maxSubstepDistance: number;
  readonly #spawn: SpawnPoint;
  readonly #body: MovingCircle;
  #collisionFallbacks = 0;

  /**
   * @param overrides Varsayılanların üzerine yazılacak fizik parametreleri.
   * @param walls İsteğe bağlı iç duvarlar. Doğrulanır ve kopyalanır; verilen
   *   dizi veya nesneler sonradan değişse de simülasyon etkilenmez.
   * @param spawn İsteğe bağlı başlangıç merkezi; verilmezse alanın merkezi.
   *   Sonlu olmalı, top alanın içinde kalmalı ve duvarlarla örtüşmemelidir.
   */
  constructor(
    overrides: Partial<BallPhysicsConfig> = {},
    walls: readonly WallRect[] = [],
    spawn?: SpawnPoint,
  ) {
    const config = Object.freeze({ ...DEFAULT_BALL_PHYSICS_CONFIG, ...overrides });
    validateConfig(config);
    const start = validateSpawn(spawn, config);
    const frozenWalls = validateWalls(walls, config.fieldSize, config.ballRadius, start.x, start.y);
    const maxSubstepDistance = config.ballRadius * SUBSTEP_DISTANCE_RATIO;
    if (frozenWalls.length > 0 && config.maxSpeed * config.timeStep > MAX_SUBSTEPS * maxSubstepDistance) {
      throw new RangeError(
        `İç duvarlarla bir adımdaki en fazla yol (maxSpeed·timeStep = ${config.maxSpeed * config.timeStep}) ` +
          `${MAX_SUBSTEPS} alt adım × ${maxSubstepDistance} birimi aşamaz`,
      );
    }
    this.config = config;
    this.#walls = frozenWalls;
    this.#damping = Math.exp(-config.friction * config.timeStep);
    this.#minPosition = config.ballRadius;
    this.#maxPosition = config.fieldSize - config.ballRadius;
    this.#maxSubstepDistance = maxSubstepDistance;
    this.#spawn = start;
    this.#body = { x: start.x, y: start.y, vx: 0, vy: 0 };
  }

  /** Doğrulanmış, dondurulmuş iç duvar listesi. */
  get walls(): readonly WallRect[] {
    return this.#walls;
  }

  /** Doğrulanmış, dondurulmuş başlangıç merkezi. */
  get spawn(): SpawnPoint {
    return this.#spawn;
  }

  /**
   * Çarpışma çözümünün güvenli duruşa düştüğü adım sayısı (tanılama için).
   * Tek duvar, düz yüzey, bitişik duvarlar ve dik iç köşelerde 0 kalır. Top
   * çapından dar bir aralığa (ör. iki duvar köşesinin oluşturduğu kama) itildiğinde
   * ardışık düzeltmeler yineleme sınırında yakınsamayabilir; bu durumda top son
   * geçerli konumunda durur (girişin önünde kalır). Bkz. `#moveWithWalls`.
   */
  get collisionFallbacks(): number {
    return this.#collisionFallbacks;
  }

  /** Durumun yeni ve dondurulmuş bir kopyası; iç durumu değiştiremez. */
  getState(): BallState {
    const b = this.#body;
    return Object.freeze({ x: b.x, y: b.y, vx: b.vx, vy: b.vy });
  }

  /** Topu başlangıç konumuna alır ve hızı sıfırlar. Başlangıç konumu duvarlarla örtüşmez (doğrulandı). */
  reset(): void {
    this.#body.x = this.#spawn.x;
    this.#body.y = this.#spawn.y;
    this.halt();
  }

  /** Topu bulunduğu konumda anında durdurur (hız sıfırlanır). */
  halt(): void {
    this.#body.vx = 0;
    this.#body.vy = 0;
  }

  /**
   * Tek bir sabit fizik adımı (`config.timeStep` saniye).
   *
   * Geçersiz girdide (null/undefined, sayı olmayan veya sonlu olmayan bileşen)
   * top anında durur ve konum değişmez.
   */
  step(input: ControlInput | null | undefined): void {
    const rawX: unknown = input?.x;
    const rawY: unknown = input?.y;
    if (!isFiniteNumber(rawX) || !isFiniteNumber(rawY)) {
      this.halt();
      return;
    }
    const b = this.#body;

    // 1–2. Girdiyi −1…+1 aralığına ve birim uzunluğa sınırla.
    let ix = clamp(rawX, -1, 1);
    let iy = clamp(rawY, -1, 1);
    const inputLength = Math.sqrt(ix * ix + iy * iy);
    if (inputLength > 1) {
      ix /= inputLength;
      iy /= inputLength;
    }
    const { maxAcceleration, maxSpeed, timeStep: dt } = this.config;

    // 3. İvme (büyüklüğü en fazla maxAcceleration).
    const ax = ix * maxAcceleration;
    const ay = iy * maxAcceleration;

    // 4. Hız.
    b.vx += ax * dt;
    b.vy += ay * dt;

    // 5. Üstel sürtünme.
    b.vx *= this.#damping;
    b.vy *= this.#damping;

    // 6. Hız vektörünün büyüklüğünü sınırla.
    const speed = Math.sqrt(b.vx * b.vx + b.vy * b.vy);
    if (speed > maxSpeed) {
      const k = maxSpeed / speed;
      b.vx *= k;
      b.vy *= k;
    }

    if (this.#walls.length > 0) {
      // 7–8. Duvarlı hareket: alt adımlar + çarpışma çözümü.
      this.#moveWithWalls(dt);
      return;
    }

    // 7. Konum.
    b.x += b.vx * dt;
    b.y += b.vy * dt;

    // 8. Dış sınırlar: yalnızca duvara doğru olan hız bileşeni sıfırlanır.
    if (b.x < this.#minPosition) {
      b.x = this.#minPosition;
      if (b.vx < 0) b.vx = 0;
    } else if (b.x > this.#maxPosition) {
      b.x = this.#maxPosition;
      if (b.vx > 0) b.vx = 0;
    }
    if (b.y < this.#minPosition) {
      b.y = this.#minPosition;
      if (b.vy < 0) b.vy = 0;
    } else if (b.y > this.#maxPosition) {
      b.y = this.#maxPosition;
      if (b.vy > 0) b.vy = 0;
    }
  }

  /**
   * Adımın yolunu, her biri en fazla `ballRadius · SUBSTEP_DISTANCE_RATIO`
   * uzunlukta alt adımlara böler; her alt adımdan sonra temasları çözer.
   * İvme ve sürtünme adım başında bir kez uygulanmıştır; alt adımlar yalnızca
   * konumu ilerletir (çarpışmanın kırptığı hız sonraki alt adımlarda kullanılır).
   *
   * Alt adım yolu yarıçaptan küçük olduğu için, örtüşmesiz bir konumdan
   * başlayan topun merkezi hiçbir duvarın içine giremez; en yakın nokta her
   * zaman topun geldiği taraftadır ve itme topu ince duvarın karşısına geçiremez.
   * Çözüm başarısız olursa (beklenmeyen geometri) top alt adım başındaki son
   * geçerli konuma döner ve durur.
   */
  #moveWithWalls(dt: number): void {
    const b = this.#body;
    const travel = Math.sqrt(b.vx * b.vx + b.vy * b.vy) * dt;
    const substeps = Math.min(MAX_SUBSTEPS, Math.max(1, Math.ceil(travel / this.#maxSubstepDistance)));
    const subDt = dt / substeps;
    const radius = this.config.ballRadius;
    for (let i = 0; i < substeps; i++) {
      const startX = b.x;
      const startY = b.y;
      b.x += b.vx * subDt;
      b.y += b.vy * subDt;
      if (!resolveContacts(b, radius, this.#walls, this.#minPosition, this.#maxPosition)) {
        b.x = startX;
        b.y = startY;
        b.vx = 0;
        b.vy = 0;
        this.#collisionFallbacks++;
        return;
      }
    }
  }
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value);
}

function validateSpawn(spawn: unknown, c: BallPhysicsConfig): SpawnPoint {
  if (spawn === undefined) return Object.freeze({ x: c.fieldSize / 2, y: c.fieldSize / 2 });
  if (typeof spawn !== 'object' || spawn === null) {
    throw new TypeError(`spawn bir nesne olmalı: ${String(spawn)}`);
  }
  const read = (key: 'x' | 'y'): number => {
    const v: unknown = (spawn as Record<string, unknown>)[key];
    if (typeof v !== 'number') throw new TypeError(`spawn.${key} bir sayı olmalı: ${String(v)}`);
    if (!Number.isFinite(v)) throw new RangeError(`spawn.${key} sonlu olmalı: ${v}`);
    return v;
  };
  const x = read('x');
  const y = read('y');
  const min = c.ballRadius;
  const max = c.fieldSize - c.ballRadius;
  if (x < min || x > max || y < min || y > max) {
    throw new RangeError(`spawn topu oyun alanının dışına taşıyor (merkez ${min}…${max} aralığında olmalı): {x: ${x}, y: ${y}}`);
  }
  return Object.freeze({ x, y });
}

function validateConfig(c: BallPhysicsConfig): void {
  const finite = (name: keyof BallPhysicsConfig): number => {
    const v: unknown = c[name];
    if (!isFiniteNumber(v)) throw new RangeError(`${name} sonlu bir sayı olmalı: ${String(v)}`);
    return v;
  };
  if (finite('ballRadius') <= 0) throw new RangeError('ballRadius > 0 olmalı');
  if (finite('fieldSize') <= 2 * c.ballRadius) throw new RangeError('fieldSize > 2·ballRadius olmalı');
  if (finite('maxAcceleration') < 0) throw new RangeError('maxAcceleration ≥ 0 olmalı');
  if (finite('maxSpeed') <= 0) throw new RangeError('maxSpeed > 0 olmalı');
  if (finite('friction') < 0) throw new RangeError('friction ≥ 0 olmalı');
  if (finite('timeStep') <= 0) throw new RangeError('timeStep > 0 olmalı');
}
