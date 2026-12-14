// Oda kodu üretimi ve normalizasyonu.
//
// Kod yalnızca odaya katılmak içindir; kimlik doğrulama veya yeniden bağlanma
// token'ı olarak kullanılmaz.

import { randomBytes } from 'node:crypto';

export const ROOM_CODE_LENGTH = 6;

/**
 * 32 karakter: A–Z (I ve O hariç) + 2–9 (0 ve 1 hariç). 256, 32'ye tam
 * bölündüğü için `bayt & 31` eşlemesi her karakteri eşit olasılıkla seçer.
 */
export const ROOM_CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

const ROOM_CODE_PATTERN = /^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{6}$/;

/** `size` adet rastgele bayt döndüren kaynak (varsayılan: crypto.randomBytes). */
export type RandomBytesSource = (size: number) => Uint8Array;

/** Kriptografik rastgelelikle 6 karakterlik oda kodu üretir (Math.random kullanılmaz). */
export function generateRoomCode(random: RandomBytesSource = randomBytes): string {
  const bytes = random(ROOM_CODE_LENGTH);
  if (bytes.length < ROOM_CODE_LENGTH) {
    throw new RangeError(`rastgele kaynak ${ROOM_CODE_LENGTH} bayt döndürmeli: ${bytes.length}`);
  }
  let code = '';
  for (let i = 0; i < ROOM_CODE_LENGTH; i++) {
    code += ROOM_CODE_ALPHABET.charAt((bytes[i] ?? 0) & 31);
  }
  return code;
}

/** Baştaki/sondaki boşlukları temizler ve büyük harfe çevirir; biçim geçersizse null. */
export function normalizeRoomCode(input: unknown): string | null {
  if (typeof input !== 'string') return null;
  const code = input.trim().toUpperCase();
  return ROOM_CODE_PATTERN.test(code) ? code : null;
}

/** Değer zaten normalize edilmiş geçerli bir oda kodu mu? */
export function isRoomCode(value: unknown): value is string {
  return typeof value === 'string' && ROOM_CODE_PATTERN.test(value);
}
