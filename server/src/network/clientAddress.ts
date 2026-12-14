// İstemci IP adresinin belirlenmesi (Aşama 6.1).
//
// IP tabanlı hız sınırlarının anahtarı varsayılan olarak doğrudan TCP uzak
// adresidir. Yalnızca TRUSTED_PROXIES listesindeki bir adresten gelen
// bağlantılarda, o ters vekilin üzerine yazarak belirlediği `X-Real-IP`
// başlığı kullanılır. Tek vekil desteklenir (zincir yok); X-Forwarded-For,
// Forwarded ve diğer başlıklar hiçbir durumda okunmaz.
//
// Karşılaştırma tutarlılığı için tüm adresler kanonik biçime getirilir:
// IPv4-mapped IPv6 (::ffff:a.b.c.d) → IPv4, IPv6 → küçük harf RFC 5952.

import { isIPv4, isIPv6 } from 'node:net';

/** Güvenilen vekilin yazdığı başlık (Node başlık adlarını küçük harfe çevirir). */
export const REAL_IP_HEADER = 'x-real-ip';

/** En uzun geçerli metin: "ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255" (45). */
const MAX_IP_TEXT_LENGTH = 45;

export type ClientAddressRejection =
  /** Başlık boş, IP değil, port/köşeli parantez/bölge kimliği içeriyor veya belirsiz adres (0.0.0.0, ::). */
  | 'malformed'
  /** Birden fazla başlık satırı veya virgülle ayrılmış birden fazla adres. */
  | 'multiple';

export type ClientAddress =
  | {
      readonly ok: true;
      /** Hız sınırı anahtarı: kanonik IP (çözümlenemeyen soket adresinde ham metin veya "unknown"). */
      readonly ip: string;
      /**
       * socket: doğrudan bağlantı (başlıklar yok sayıldı);
       * header: güvenilen vekilin X-Real-IP başlığı;
       * proxy: güvenilen vekil başlık göndermedi, vekilin kendi adresi kullanıldı.
       */
      readonly source: 'socket' | 'header' | 'proxy';
    }
  | { readonly ok: false; readonly reason: ClientAddressRejection };

/**
 * IP metnini kanonik biçime getirir; geçerli tek bir IPv4/IPv6 adresi değilse null.
 * Boşluk, port, köşeli parantez, CIDR, bölge kimliği (%eth0) ve ana makine adı reddedilir.
 */
export function normalizeIp(text: string): string | null {
  if (text.length === 0 || text.length > MAX_IP_TEXT_LENGTH || text.includes('%')) return null;
  if (isIPv4(text)) return text;
  if (!isIPv6(text)) return null;
  const groups = parseIPv6(text);
  if (groups === null) return null;
  // ::ffff:0:0/96 (IPv4-mapped) → IPv4; çift yığınlı soketler IPv4 istemcileri böyle bildirir.
  if (groups.slice(0, 5).every((g) => g === 0) && groups[5] === 0xffff) {
    const hi = groups[6] ?? 0;
    const lo = groups[7] ?? 0;
    return `${hi >> 8}.${hi & 0xff}.${lo >> 8}.${lo & 0xff}`;
  }
  return formatIPv6(groups);
}

/** Belirsiz (unspecified) adres: istemci veya vekil adresi olarak anlamsızdır. */
export function isUnspecifiedIp(canonical: string): boolean {
  return canonical === '0.0.0.0' || canonical === '::';
}

/**
 * Bir WebSocket yükseltme isteğinin hız sınırı anahtarını belirler.
 *
 * @param remoteAddress `req.socket.remoteAddress`
 * @param realIpValues `req.headersDistinct['x-real-ip']` (her başlık satırı ayrı öğe)
 * @param trustedProxies kanonik vekil adresleri (boşsa başlıklar hiç okunmaz)
 */
export function resolveClientAddress(
  remoteAddress: string | undefined,
  realIpValues: readonly string[] | undefined,
  trustedProxies: ReadonlySet<string>,
): ClientAddress {
  const peer = remoteAddress === undefined ? null : normalizeIp(remoteAddress);
  if (peer === null || !trustedProxies.has(peer)) {
    // Güvenilmeyen (veya doğrudan) bağlantı: istemcinin gönderdiği IP başlıkları yok sayılır.
    return { ok: true, ip: peer ?? remoteAddress ?? 'unknown', source: 'socket' };
  }
  if (realIpValues === undefined || realIpValues.length === 0) {
    // Vekil başlık yazmadı (ör. vekil makinesindeki bir araç): en sıkı anahtar, vekilin kendi adresi.
    return { ok: true, ip: peer, source: 'proxy' };
  }
  if (realIpValues.length > 1) return { ok: false, reason: 'multiple' };
  const value = (realIpValues[0] ?? '').trim();
  if (value.includes(',')) return { ok: false, reason: 'multiple' };
  const ip = normalizeIp(value);
  if (ip === null || isUnspecifiedIp(ip)) return { ok: false, reason: 'malformed' };
  return { ok: true, ip, source: 'header' };
}

/** Doğrulanmış (isIPv6) metni 8 adet 16 bitlik gruba çevirir. */
function parseIPv6(text: string): number[] | null {
  let s = text.toLowerCase();
  const lastColon = s.lastIndexOf(':');
  const tail = s.slice(lastColon + 1);
  if (tail.includes('.')) {
    if (!isIPv4(tail)) return null;
    const [a = 0, b = 0, c = 0, d = 0] = tail.split('.').map(Number);
    s = `${s.slice(0, lastColon + 1)}${((a << 8) | b).toString(16)}:${((c << 8) | d).toString(16)}`;
  }
  const halves = s.split('::');
  if (halves.length > 2) return null;
  const left = parseGroups(halves[0] ?? '');
  const right = halves.length === 2 ? parseGroups(halves[1] ?? '') : [];
  if (left === null || right === null) return null;
  if (halves.length === 1) return left.length === 8 ? left : null;
  const fill = 8 - left.length - right.length;
  if (fill < 1) return null;
  return [...left, ...new Array<number>(fill).fill(0), ...right];
}

function parseGroups(part: string): number[] | null {
  if (part === '') return [];
  const groups: number[] = [];
  for (const hex of part.split(':')) {
    if (!/^[0-9a-f]{1,4}$/.test(hex)) return null;
    groups.push(parseInt(hex, 16));
  }
  return groups;
}

/** RFC 5952: küçük harf, baştaki sıfırlar yok, en uzun (≥ 2) sıfır dizisi "::" (eşitlikte ilki). */
function formatIPv6(groups: readonly number[]): string {
  let bestStart = -1;
  let bestLength = 0;
  for (let i = 0; i < groups.length; ) {
    if (groups[i] !== 0) {
      i++;
      continue;
    }
    let j = i;
    while (j < groups.length && groups[j] === 0) j++;
    if (j - i > bestLength) {
      bestStart = i;
      bestLength = j - i;
    }
    i = j;
  }
  const hex = groups.map((g) => g.toString(16));
  if (bestLength < 2) return hex.join(':');
  return `${hex.slice(0, bestStart).join(':')}::${hex.slice(bestStart + bestLength).join(':')}`;
}
