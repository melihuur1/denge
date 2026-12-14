// Ağ testleri için yardımcılar: gerçek ws istemcisi, olay tabanlı bekleme ve
// her test sonunda temizlenen sunucu. Sabit uyku (sleep) kullanılmaz; her
// bekleme süre sınırlıdır.

import assert from 'node:assert/strict';
import { type AddressInfo, connect as connectTcp, createServer as createNetServer, type Socket } from 'node:net';
import type { TestContext } from 'node:test';

import WebSocket, { type ClientOptions } from 'ws';

import { LevelCatalog } from '../../src/levels/levelCatalog.js';
import { DengeServer, type DengeServerOptions, type ServerAddress } from '../../src/network/webSocketServer.js';
import { RoomManager } from '../../src/rooms/roomManager.js';

export const catalog = LevelCatalog.loadBuiltIn();
export const WAIT_MS = 3000;

/** Testlerde sunucu mesajları için gevşek tip. */
export interface Msg {
  readonly v: number;
  readonly type: string;
  readonly requestId?: string;
  readonly payload: any;
}

interface Waiter {
  readonly predicate: (m: Msg) => boolean;
  readonly resolve: (m: Msg) => void;
  readonly reject: (e: Error) => void;
  readonly timer: NodeJS.Timeout;
}

export class TestClient {
  readonly ws: WebSocket;
  readonly closed: Promise<{ code: number; reason: string }>;
  playerId = '';
  readonly #queue: Msg[] = [];
  readonly #waiters: Waiter[] = [];
  #seq = 0;

  private constructor(ws: WebSocket) {
    this.ws = ws;
    ws.on('message', (data: WebSocket.RawData) => {
      const message = JSON.parse(data.toString()) as Msg;
      const index = this.#waiters.findIndex((w) => w.predicate(message));
      const waiter = index >= 0 ? this.#waiters.splice(index, 1)[0] : undefined;
      if (waiter !== undefined) {
        clearTimeout(waiter.timer);
        waiter.resolve(message);
      } else {
        this.#queue.push(message);
      }
    });
    ws.on('error', () => {});
    this.closed = new Promise((resolve) => {
      ws.once('close', (code: number, reason: Buffer) => {
        for (const w of this.#waiters.splice(0)) {
          clearTimeout(w.timer);
          w.reject(new Error(`bağlantı kapandı (${code}) beklenen mesaj gelmeden`));
        }
        resolve({ code, reason: reason.toString() });
      });
    });
  }

  /** Bağlanır ve welcome mesajını bekler. */
  static async connect(url: string, options: ClientOptions = {}): Promise<TestClient> {
    const ws = new WebSocket(url, { perMessageDeflate: false, ...options });
    const client = new TestClient(ws);
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('bağlantı zaman aşımı')), WAIT_MS);
      ws.once('open', () => {
        clearTimeout(timer);
        resolve();
      });
      ws.once('unexpected-response', (_req, res) => {
        clearTimeout(timer);
        reject(new Error(`HTTP ${res.statusCode ?? 0}`));
      });
    });
    const welcome = await client.next((m) => m.type === 'welcome');
    client.playerId = welcome.payload.playerId as string;
    return client;
  }

  /** Koşula uyan ilk (tüketilmemiş) mesaj; yoksa gelmesini bekler. */
  next(predicate: (m: Msg) => boolean = () => true, timeoutMs = WAIT_MS): Promise<Msg> {
    const index = this.#queue.findIndex(predicate);
    if (index >= 0) return Promise.resolve(this.#queue.splice(index, 1)[0] as Msg);
    return new Promise<Msg>((resolve, reject) => {
      const waiter: Waiter = {
        predicate,
        resolve,
        reject,
        timer: setTimeout(() => {
          const i = this.#waiters.indexOf(waiter);
          if (i >= 0) this.#waiters.splice(i, 1);
          reject(new Error(`mesaj beklenirken zaman aşımı; kuyruk: ${JSON.stringify(this.#queue)}`));
        }, timeoutMs),
      };
      this.#waiters.push(waiter);
    });
  }

  event(type: string): Promise<Msg> {
    return this.next((m) => m.type === type && m.requestId === undefined);
  }

  send(message: unknown): void {
    this.ws.send(JSON.stringify(message));
  }

  /** İstek gönderir ve aynı requestId'li yanıtı bekler. */
  request(type: string, payload: Record<string, unknown> = {}, extra: Record<string, unknown> = {}): Promise<Msg> {
    const requestId = `r${++this.#seq}`;
    this.send({ v: 1, type, requestId, payload, ...extra });
    return this.next((m) => m.requestId === requestId);
  }

  /**
   * Bariyer: list_levels isteğinin yanıtını bekler. Sunucu mesajları sırayla
   * işlediği için, bu yanıttan önce gönderilmiş olaylar kuyrukta olur.
   */
  async barrier(): Promise<void> {
    const response = await this.request('list_levels');
    assert.equal(response.type, 'level_list');
  }

  /**
   * Hız kovalarını kullanmayan bariyer: WebSocket ping gönderir ve pong'u
   * bekler. Sunucu çerçeveleri sırayla işlediği için pong, önceki tüm
   * mesajların işlendiğini ve yanıtlarının gönderildiğini gösterir.
   */
  pingBarrier(): Promise<void> {
    const token = Buffer.from(`b${++this.#seq}`);
    return new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.ws.off('pong', onPong);
        reject(new Error('pong zaman aşımı'));
      }, WAIT_MS);
      const onPong = (data: Buffer): void => {
        if (!data.equals(token)) return;
        clearTimeout(timer);
        this.ws.off('pong', onPong);
        resolve();
      };
      this.ws.on('pong', onPong);
      this.ws.ping(token);
    });
  }

  /** Bariyerden sonra tüketilmemiş mesaj kalmadığını doğrular. */
  async expectQuiet(): Promise<void> {
    await this.barrier();
    assert.deepEqual(this.#queue, [], 'beklenmeyen mesaj alındı');
  }

  pending(): readonly Msg[] {
    return [...this.#queue];
  }

  /** Kuyruktaki koşula uyan tüm mesajları çıkarır ve sırasıyla döndürür. */
  drain(predicate: (m: Msg) => boolean): Msg[] {
    const taken: Msg[] = [];
    for (let i = 0; i < this.#queue.length; ) {
      const message = this.#queue[i] as Msg;
      if (predicate(message)) {
        taken.push(message);
        this.#queue.splice(i, 1);
      } else {
        i++;
      }
    }
    return taken;
  }
}

/** [startTcpProxy] ile kurulan, testin sonunda kapatılan TCP vekili. */
export interface TcpProxy {
  /** Vekil üzerinden aynı sunucuya giden WebSocket adresi. */
  readonly url: string;
  /**
   * Bundan sonra iki yöndeki veri sessizce yutulur; soketler açık kalır
   * (FIN/RST yok). Wi-Fi kaybı gibi "sessiz" bir kopmayı canlandırır.
   */
  blackhole(): void;
}

/**
 * Tek bir sunucu adresine TCP vekili (Aşama 4.4). `delayMs` verilirse her yöndeki
 * veri bu kadar geciktirilir (sıra korunur): yavaş ama sağlıklı bağlantı.
 */
export async function startTcpProxy(t: TestContext, target: ServerAddress, options: { delayMs?: number } = {}): Promise<TcpProxy> {
  const delay = options.delayMs ?? 0;
  let hole = false;
  const sockets = new Set<Socket>();
  const forward = (from: Socket, to: Socket): void => {
    from.on('data', (chunk: Buffer) => {
      if (hole) return;
      if (delay === 0) to.write(chunk);
      else setTimeout(() => { if (!hole && !to.destroyed) to.write(chunk); }, delay);
    });
  };
  const server = createNetServer((down) => {
    const up = connectTcp(target.port, target.host);
    for (const s of [down, up]) {
      sockets.add(s);
      s.on('error', () => {});
      s.on('close', () => {
        sockets.delete(s);
        // Yutma başlamadıysa kapanış iki yöne de iletilir (normal vekil davranışı).
        if (!hole) (s === down ? up : down).destroy();
      });
    }
    forward(down, up);
    forward(up, down);
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    for (const s of sockets) s.destroy();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });
  const { port } = server.address() as AddressInfo;
  return {
    url: `ws://127.0.0.1:${port}${new URL(target.url).pathname}`,
    blackhole() {
      hole = true;
    },
  };
}

/** Yükseltme (upgrade) reddedilmeli; HTTP durum kodunu döndürür. */
export function expectUpgradeRejected(url: string, options: ClientOptions = {}): Promise<number> {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url, { perMessageDeflate: false, ...options });
    ws.on('error', () => {});
    const timer = setTimeout(() => {
      ws.terminate();
      reject(new Error('reddetme zaman aşımı'));
    }, WAIT_MS);
    ws.once('unexpected-response', (req, res) => {
      clearTimeout(timer);
      res.resume();
      req.destroy();
      resolve(res.statusCode ?? 0);
    });
    ws.once('open', () => {
      clearTimeout(timer);
      ws.terminate();
      reject(new Error('bağlantı beklenmedik biçimde kabul edildi'));
    });
  });
}

export interface TestServer {
  readonly server: DengeServer;
  readonly address: ServerAddress;
  readonly rooms: RoomManager;
  readonly closedPlayers: ReadonlyMap<string, number>;
  connect(options?: ClientOptions): Promise<TestClient>;
  /** Sunucunun bu oyuncunun bağlantı temizliğini bitirmesini bekler. */
  serverClosed(playerId: string): Promise<void>;
}

/** Port 0'da sunucu başlatır; test sonunda istemcileri ve sunucuyu kapatır. */
export async function startTestServer(t: TestContext, options: DengeServerOptions = {}): Promise<TestServer> {
  const rooms = options.roomManager ?? new RoomManager({ catalog });
  const internalErrors: unknown[] = [];
  const closedPlayers = new Map<string, number>();
  const closeWaiters = new Map<string, () => void>();
  const server = new DengeServer({
    catalog,
    ...options,
    port: 0,
    roomManager: rooms,
    logError: (message, error) => internalErrors.push(`${message}: ${String(error)}`),
    onConnectionClosed: (playerId) => {
      closedPlayers.set(playerId, (closedPlayers.get(playerId) ?? 0) + 1);
      closeWaiters.get(playerId)?.();
    },
  });
  const address = await server.start();
  const clients: TestClient[] = [];
  t.after(async () => {
    for (const client of clients) client.ws.terminate();
    await server.stop();
    assert.deepEqual(internalErrors, [], 'beklenmeyen iç sunucu hatası');
  });
  return {
    server,
    address,
    rooms,
    closedPlayers,
    async connect(clientOptions: ClientOptions = {}) {
      const client = await TestClient.connect(address.url, clientOptions);
      clients.push(client);
      return client;
    },
    serverClosed(playerId: string) {
      if (closedPlayers.has(playerId)) return Promise.resolve();
      return new Promise<void>((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`sunucu temizliği zaman aşımı: ${playerId}`)), WAIT_MS);
        closeWaiters.set(playerId, () => {
          clearTimeout(timer);
          resolve();
        });
      });
    },
  };
}
