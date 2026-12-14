// Bağlantı kaydı ve gönderim (backpressure) politikası.
//
// Oyuncu kimliği yalnızca burada, sunucu tarafında bağlantıya bağlanır. Oda
// üyelikleri burada TUTULMAZ; tek doğruluk kaynağı RoomManager'dır.

import type { ServerMessage } from './protocol.js';
import type { SlidingWindowCounter, TokenBucket } from './rateLimiter.js';

export const SOCKET_OPEN = 1;

/** Bağlantının ihtiyaç duyulan en küçük yüzeyi (ws.WebSocket bunu karşılar). */
export interface ClientSocket {
  readonly readyState: number;
  readonly bufferedAmount: number;
  send(data: string): void;
  ping(): void;
  close(code?: number, reason?: string): void;
  terminate(): void;
}

export interface Connection {
  /**
   * Sunucunun verdiği oyuncu kimliği. Aşama 3.4A: başarılı `resume_room`
   * sonrası bağlantı önceki kimliği devralır ([ConnectionManager.rebind]).
   */
  playerId: string;
  readonly socket: ClientSocket;
  /**
   * IP hız sınırı anahtarı (kanonik): doğrudan uzak TCP adresi; yalnızca güvenilen
   * vekilden gelen bağlantıda vekilin X-Real-IP'si (Aşama 6.1, clientAddress.ts).
   */
  readonly ip: string;
  /** Tüm mesajlar için, ayrıştırmadan önce uygulanan genel üst sınır. */
  readonly allMessages: TokenBucket;
  /** Lobi ve kontrol istekleri (input dışındaki her şey; hatalı mesajlar dahil). */
  readonly messages: TokenBucket;
  /** Yüksek frekanslı `input` mesajları. */
  readonly inputs: TokenBucket;
  /** Gönderilebilecek hata yanıtları (hata yağmurunu önler). */
  readonly errorBudget: TokenBucket;
  readonly roomActions: SlidingWindowCounter;
  /** Son heartbeat'ten beri pong alındı mı? */
  alive: boolean;
  rateViolations: number;
  /** Kayıttan çıkarıldı mı (temizlik bir kez yapılır)? */
  detached: boolean;
}

export class ConnectionManager {
  readonly maxBufferedBytes: number;
  readonly #byPlayer = new Map<string, Connection>();

  constructor(maxBufferedBytes: number) {
    this.maxBufferedBytes = maxBufferedBytes;
  }

  get size(): number {
    return this.#byPlayer.size;
  }

  add(connection: Connection): void {
    if (this.#byPlayer.has(connection.playerId)) throw new Error('oyuncu kimliği zaten kayıtlı');
    this.#byPlayer.set(connection.playerId, connection);
  }

  get(playerId: string): Connection | undefined {
    return this.#byPlayer.get(playerId);
  }

  values(): Connection[] {
    return [...this.#byPlayer.values()];
  }

  /**
   * Bağlantıyı başka bir oyuncu kimliğine bağlar (yeniden bağlanma). Hedef
   * kimliğin etkin bağlantısı varsa reddedilir: aynı oyuncunun iki etkin
   * bağlantısı olamaz.
   */
  rebind(connection: Connection, playerId: string): void {
    if (connection.detached) throw new Error('kapanmış bağlantı yeniden bağlanamaz');
    if (this.#byPlayer.has(playerId)) throw new Error('oyuncunun etkin bağlantısı var');
    if (this.#byPlayer.get(connection.playerId) === connection) this.#byPlayer.delete(connection.playerId);
    connection.playerId = playerId;
    this.#byPlayer.set(playerId, connection);
  }

  /** Kayıttan çıkarır. Yalnızca ilk çağrıda `true` döner (çift temizliği önler). */
  remove(connection: Connection): boolean {
    if (connection.detached) return false;
    connection.detached = true;
    if (this.#byPlayer.get(connection.playerId) === connection) this.#byPlayer.delete(connection.playerId);
    return true;
  }

  send(connection: Connection, message: ServerMessage): boolean {
    return this.sendText(connection, JSON.stringify(message));
  }

  /**
   * Önceden serileştirilmiş mesajı gönderir (aynı snapshot iki oyuncuya aynı
   * metin olarak gider). Bağlantı açık değilse gönderilmez. Gönderim tamponu
   * `maxBufferedBytes` sınırını aşmışsa (yavaş istemci) bağlantı sonlandırılır;
   * temizlik, soketin kapanış olayında yapılır.
   */
  sendText(connection: Connection, text: string): boolean {
    const { socket } = connection;
    if (connection.detached || socket.readyState !== SOCKET_OPEN) return false;
    if (socket.bufferedAmount > this.maxBufferedBytes) {
      socket.terminate();
      return false;
    }
    socket.send(text);
    return true;
  }
}
