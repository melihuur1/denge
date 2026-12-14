// Testler için deterministik sözde rastgele girdi üreteci (Park–Miller).
// Ara değerler 2^53'ün altında kaldığı için Dart (int) ve JS (double) aynı
// diziyi üretir; Dart referans betiği de aynı formülü kullanır.

const MODULUS = 2147483647; // 2^31 − 1
const MULTIPLIER = 16807;

/** −2…+2 aralığında sayı üreten fonksiyon döndürür (aralık dışı girdiyi de sınar). */
export function createLcg(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state * MULTIPLIER) % MODULUS;
    return (state / MODULUS) * 4 - 2;
  };
}
