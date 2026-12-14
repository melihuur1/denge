// Sunucu yapılandırması: varsayılanlar, doğrulama ve ortam değişkenleri.

import { isIP } from 'node:net';

import { isUnspecifiedIp, normalizeIp } from './clientAddress.js';

export interface ServerConfig {
  /** Dinlenecek adres. Varsayılan yalnızca yerel makine: 127.0.0.1. */
  readonly host: string;
  /** 0 = işletim sisteminin verdiği boş port (testler için). */
  readonly port: number;
  readonly path: string;
  /** Origin başlığı gönderen (tarayıcı) istemciler için izinli origin'ler; varsayılan boş = hiçbiri. */
  readonly allowedOrigins: readonly string[];
  /**
   * Aşama 6.1: güvenilen tek ters vekilin tam IP adresleri (kanonik biçimde;
   * CIDR/ana makine adı yok). Varsayılan boş = IP başlıkları hiç okunmaz.
   * Yalnızca bu adreslerden gelen bağlantılarda vekilin üzerine yazdığı
   * `X-Real-IP` başlığı IP tabanlı hız sınırlarının anahtarı olur.
   */
  readonly trustedProxies: readonly string[];
  readonly maxMessageBytes: number;
  readonly maxConnections: number;
  /** Lobi ve kontrol istekleri (input dışındaki tüm mesajlar). */
  readonly messagesPerSecond: number;
  readonly messageBurst: number;
  /** Sensör `input` mesajları (30 Hz akış + titreşim payı). */
  readonly inputMessagesPerSecond: number;
  /**
   * Girdi kovasının anlık kapasitesi. Aşama 3.5C: 40 (önce 15). Wi-Fi'da ~1 sn
   * takılan bir istemcinin biriken girdileri (30 Hz'de ~30–36 mesaj) yığın
   * halinde ulaştığında en güncel girdi (ör. güvenli duruş için null) hız
   * sınırına kaybedilmesin. Sürekli üst sınır inputMessagesPerSecond (45/sn)
   * değişmez; ağ gecikmesinin kendisini ortadan kaldırmaz.
   */
  readonly inputMessageBurst: number;
  /** Tüm mesajlar için ayrıştırma öncesi genel üst sınır. */
  readonly totalMessagesPerSecond: number;
  readonly totalMessageBurst: number;
  /** Gönderilebilecek hata yanıtları; fazlası sessizce atlanır. */
  readonly errorResponsesPerSecond: number;
  readonly errorResponseBurst: number;
  /** Bağlantı aşırı sınırı bu kadar aşarsa (art arda reddedilen mesaj) 1008 ile kapatılır. */
  readonly maxRateViolations: number;
  readonly roomActionLimit: number;
  readonly roomActionWindowMs: number;
  readonly ipRoomActionLimit: number;
  readonly ipRoomActionWindowMs: number;
  readonly ipConnectionLimit: number;
  readonly ipConnectionWindowMs: number;
  readonly ipTrackedMax: number;
  readonly maxBufferedBytes: number;
  /**
   * Heartbeat aralığı. Pong vermeyen bağlantı bir sonraki turda sonlandırılır;
   * sessiz kopma 1–2 aralıkta tespit edilir (Aşama 3.4A: 30 sn → 10 sn;
   * Aşama 4.4: 10 sn → 4 sn, ölçülen tespit ~4–8 sn). Pong'u bir aralıktan
   * geç gelen (gidiş-dönüş > aralık) bağlantı da kopmuş sayılır.
   */
  readonly heartbeatIntervalMs: number;
  /** Beklenmedik kopmada oyuncunun yerinin korunduğu süre (ms, tespit anından). */
  readonly reconnectGraceMs: number;
  /** Etkin bağlantısı olan oyuncu için resume denenirse eski bağlantıya ping; bu sürede pong yoksa kapatılır. */
  readonly resumeProbeTimeoutMs: number;
  /** Yeniden bağlanma süresi ve yoklama denetim aralığı (yalnızca bekleyen kayıt varken çalışır). */
  readonly maintenanceIntervalMs: number;
  /** Oyun başlangıcındaki geri sayım (60 Hz fizik adımı; 180 = 3 sn). */
  readonly countdownSteps: number;
  /** Bir kontrol girdisinin geçerli sayıldığı süre (ms). */
  readonly inputTimeoutMs: number;
  /** Bir döngü turunda en fazla fizik adımı (yakalama sınırı). */
  readonly maxStepsPerTick: number;
  /** Oyun döngüsü zamanlayıcı periyodu (ms); adım sayısı ölçülen zamana göre belirlenir. */
  readonly gameLoopIntervalMs: number;
}

export const DEFAULT_SERVER_CONFIG: ServerConfig = Object.freeze({
  host: '127.0.0.1',
  port: 8080,
  path: '/ws',
  allowedOrigins: Object.freeze([]),
  trustedProxies: Object.freeze([]),
  maxMessageBytes: 8 * 1024,
  maxConnections: 250,
  messagesPerSecond: 20,
  messageBurst: 20,
  inputMessagesPerSecond: 45,
  inputMessageBurst: 40,
  totalMessagesPerSecond: 80,
  totalMessageBurst: 80,
  errorResponsesPerSecond: 5,
  errorResponseBurst: 10,
  maxRateViolations: 50,
  roomActionLimit: 5,
  roomActionWindowMs: 10_000,
  ipRoomActionLimit: 20,
  ipRoomActionWindowMs: 10_000,
  ipConnectionLimit: 30,
  ipConnectionWindowMs: 60_000,
  ipTrackedMax: 10_000,
  maxBufferedBytes: 64 * 1024,
  heartbeatIntervalMs: 4_000,
  reconnectGraceMs: 30_000,
  resumeProbeTimeoutMs: 3_000,
  maintenanceIntervalMs: 250,
  countdownSteps: 180,
  inputTimeoutMs: 300,
  maxStepsPerTick: 5,
  gameLoopIntervalMs: 8,
});

export class ConfigError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ConfigError';
  }
}

const HOSTNAME_PATTERN = /^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$/;
const ORIGIN_PATTERN = /^https?:\/\/[^\s/?#]+$/;

/** Varsayılanların üzerine yazılan değerleri doğrular; geçersizse ConfigError. */
export function resolveServerConfig(overrides: Partial<ServerConfig> = {}): ServerConfig {
  const c: ServerConfig = { ...DEFAULT_SERVER_CONFIG, ...overrides };
  if (typeof c.host !== 'string' || (isIP(c.host) === 0 && !HOSTNAME_PATTERN.test(c.host))) {
    throw new ConfigError(`host geçerli bir IP adresi veya ana makine adı olmalı: ${JSON.stringify(c.host)}`);
  }
  if (!Number.isInteger(c.port) || c.port < 0 || c.port > 65_535) {
    throw new ConfigError(`port 0–65535 arasında bir tam sayı olmalı: ${String(c.port)}`);
  }
  if (typeof c.path !== 'string' || !/^\/[A-Za-z0-9/_-]*$/.test(c.path)) {
    throw new ConfigError(`path "/" ile başlayan basit bir yol olmalı: ${String(c.path)}`);
  }
  if (!Array.isArray(c.allowedOrigins) || !c.allowedOrigins.every((o) => typeof o === 'string' && ORIGIN_PATTERN.test(o))) {
    throw new ConfigError('allowedOrigins "http(s)://ana-makine[:port]" biçiminde metinlerden oluşmalı');
  }
  if (!Array.isArray(c.trustedProxies)) throw new ConfigError('trustedProxies bir IP adresi listesi olmalı');
  const trustedProxies: string[] = [];
  for (const entry of c.trustedProxies as readonly unknown[]) {
    const ip = typeof entry === 'string' ? normalizeIp(entry) : null;
    if (ip === null || isUnspecifiedIp(ip)) {
      throw new ConfigError(
        `trustedProxies yalnızca tam IPv4/IPv6 adreslerinden oluşmalı (CIDR, port, ana makine adı, 0.0.0.0 veya :: olmaz): ${JSON.stringify(entry)}`,
      );
    }
    if (!trustedProxies.includes(ip)) trustedProxies.push(ip);
  }
  for (const key of [
    'maxMessageBytes', 'maxConnections', 'messagesPerSecond', 'messageBurst', 'maxRateViolations',
    'inputMessagesPerSecond', 'inputMessageBurst', 'totalMessagesPerSecond', 'totalMessageBurst',
    'errorResponsesPerSecond', 'errorResponseBurst',
    'roomActionLimit', 'roomActionWindowMs', 'ipRoomActionLimit', 'ipRoomActionWindowMs',
    'ipConnectionLimit', 'ipConnectionWindowMs', 'ipTrackedMax', 'maxBufferedBytes', 'heartbeatIntervalMs',
    'reconnectGraceMs', 'resumeProbeTimeoutMs', 'maintenanceIntervalMs',
    'countdownSteps', 'inputTimeoutMs', 'maxStepsPerTick', 'gameLoopIntervalMs',
  ] as const) {
    const value = c[key];
    if (!Number.isInteger(value) || value < 1) throw new ConfigError(`${key} pozitif bir tam sayı olmalı: ${String(value)}`);
  }
  return Object.freeze({
    ...c,
    allowedOrigins: Object.freeze(c.allowedOrigins.map((o) => o.toLowerCase())),
    trustedProxies: Object.freeze(trustedProxies),
  });
}

/** HOST, PORT, ALLOWED_ORIGINS ve TRUSTED_PROXIES (virgülle ayrılmış) ortam değişkenlerinden yapılandırma. */
export function loadServerConfig(env: Readonly<Record<string, string | undefined>>): ServerConfig {
  const overrides: { -readonly [K in keyof ServerConfig]?: ServerConfig[K] } = {};
  const host = env['HOST'];
  if (host !== undefined && host !== '') overrides.host = host.trim();
  const port = env['PORT'];
  if (port !== undefined && port !== '') {
    if (!/^\d{1,5}$/.test(port.trim())) throw new ConfigError(`PORT 0–65535 arasında bir tam sayı olmalı: ${JSON.stringify(port)}`);
    overrides.port = Number(port.trim());
  }
  const origins = env['ALLOWED_ORIGINS'];
  if (origins !== undefined && origins.trim() !== '') {
    overrides.allowedOrigins = origins.split(',').map((o) => o.trim()).filter((o) => o !== '');
  }
  const proxies = env['TRUSTED_PROXIES'];
  if (proxies !== undefined && proxies.trim() !== '') {
    overrides.trustedProxies = proxies.split(',').map((p) => p.trim()).filter((p) => p !== '');
  }
  return resolveServerConfig(overrides);
}
