// İstek sınırlama yapı taşları. Zaman, dışarıdan verilen milisaniye değeridir
// (sunucuda monoton saat; testlerde elle ilerletilen saat).

/** Kapasite kadar patlamaya izin veren, saniyede `refillPerSecond` jeton dolan kova. */
export class TokenBucket {
  readonly capacity: number;
  readonly refillPerSecond: number;
  #tokens: number;
  #last: number;

  constructor(capacity: number, refillPerSecond: number, now: number) {
    this.capacity = capacity;
    this.refillPerSecond = refillPerSecond;
    this.#tokens = capacity;
    this.#last = now;
  }

  tryTake(now: number): boolean {
    const elapsed = Math.max(0, now - this.#last);
    this.#last = Math.max(this.#last, now);
    this.#tokens = Math.min(this.capacity, this.#tokens + (elapsed / 1000) * this.refillPerSecond);
    if (this.#tokens < 1) return false;
    this.#tokens -= 1;
    return true;
  }
}

/** Kayan pencerede en fazla `limit` olay; bellek en fazla `limit` zaman damgasıdır. */
export class SlidingWindowCounter {
  readonly limit: number;
  readonly windowMs: number;
  readonly #times: number[] = [];

  constructor(limit: number, windowMs: number) {
    this.limit = limit;
    this.windowMs = windowMs;
  }

  tryRecord(now: number): boolean {
    while (this.#times.length > 0 && (this.#times[0] ?? 0) <= now - this.windowMs) this.#times.shift();
    if (this.#times.length >= this.limit) return false;
    this.#times.push(now);
    return true;
  }
}

/**
 * Anahtar (ör. uzak IP) başına sabit pencereli kota. Süresi dolan kayıtlar
 * `sweep` ile ve erişimde silinir; kayıt sayısı `maxKeys` ile sınırlıdır
 * (sınırda süresi dolanlar temizlenir, yine doluysa en eski kayıt atılır).
 */
export class KeyedWindowQuota {
  readonly limit: number;
  readonly windowMs: number;
  readonly maxKeys: number;
  readonly #entries = new Map<string, { resetAt: number; count: number }>();

  constructor(limit: number, windowMs: number, maxKeys: number) {
    this.limit = limit;
    this.windowMs = windowMs;
    this.maxKeys = maxKeys;
  }

  get size(): number {
    return this.#entries.size;
  }

  tryConsume(key: string, now: number): boolean {
    let entry = this.#entries.get(key);
    if (entry !== undefined && entry.resetAt <= now) {
      this.#entries.delete(key);
      entry = undefined;
    }
    if (entry === undefined) {
      if (this.#entries.size >= this.maxKeys) {
        this.sweep(now);
        if (this.#entries.size >= this.maxKeys) {
          const oldest = this.#entries.keys().next();
          if (!oldest.done) this.#entries.delete(oldest.value);
        }
      }
      entry = { resetAt: now + this.windowMs, count: 0 };
      this.#entries.set(key, entry);
    }
    if (entry.count >= this.limit) return false;
    entry.count++;
    return true;
  }

  /** Süresi dolmuş kayıtları siler; silinen kayıt sayısını döndürür. */
  sweep(now: number): number {
    let removed = 0;
    for (const [key, entry] of this.#entries) {
      if (entry.resetAt <= now) {
        this.#entries.delete(key);
        removed++;
      }
    }
    return removed;
  }
}
