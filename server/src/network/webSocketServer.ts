// Denge sunucusu: Node.js yerleşik HTTP sunucusu + ws (WebSocket).
// Lobi (Aşama 3.1) + yetkili sunucu oyun döngüsü (Aşama 3.2) +
// oda oturumu kurtarma / yeniden bağlanma (Aşama 3.4A).
//
// - Modülü içe aktarmak port dinlemez; `start()` / `stop()` ile kontrol edilir.
// - Oyuncu kimliği her bağlantıya sunucuda verilir; tüm işlemler kimliği yalnızca
//   bağlantı kaydından alır. Rol (X/Y) her işlemde RoomManager'dan türetilir.
// - Tek doğruluk kaynakları: oda üyeliği → RoomManager; fizik ve kurallar →
//   GameRound (GameSession içinde). Burada ikinci bir kayıt tutulmaz.
// - Gönderim sırası: bir isteğin doğrudan yanıtı (requestId ile) ÖNCE, aynı
//   işlemin diğer oda üyesine olayları (requestId olmadan) SONRA gönderilir.
// - Fizik yalnızca GameLoop'ta ilerler; `input` mesajı yalnızca kayıt günceller.
// - Beklenmedik kopmada üyelik silinmez: oyuncunun yeri reconnectGraceMs boyunca
//   korunur, aktif tur duraklatılır; süre dolarsa mevcut ayrılma kuralları uygulanır.

import { STATUS_CODES, createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import { performance } from 'node:perf_hooks';
import type { Duplex } from 'node:stream';

import WebSocket, { WebSocketServer } from 'ws';

import { GameLoop, type GameLoopStats } from '../game/gameLoop.js';
import { GameError, type GameResult, type GameSession, type GameSnapshot } from '../game/gameSession.js';
import { GameSessionManager } from '../game/gameSessionManager.js';
import { LevelCatalog } from '../levels/levelCatalog.js';
import { DEFAULT_BALL_PHYSICS_CONFIG } from '../physics/ballSimulation.js';
import { createPlayerId } from '../rooms/playerId.js';
import { normalizeRoomCode } from '../rooms/roomCode.js';
import { RoomError } from '../rooms/roomError.js';
import { RoomManager } from '../rooms/roomManager.js';
import type { PlayerRole, RoomLeaveResult, RoomState } from '../rooms/types.js';
import { REAL_IP_HEADER, resolveClientAddress } from './clientAddress.js';
import { resolveServerConfig, type ServerConfig } from './config.js';
import { ConnectionManager, type Connection } from './connectionManager.js';
import { parseClientMessage } from './messageValidator.js';
import {
  PROTOCOL_VERSION,
  errorMessage,
  type ClientMessage,
  type GameAbortReason,
  type GameStartedPayload,
  type LevelSummary,
  type PresenceStatus,
  type RoomClosedReason,
  type RoomPayload,
  type ServerMessage,
} from './protocol.js';
import { ReconnectRegistry, SessionError, type DisconnectedPlayer } from './reconnectRegistry.js';
import { KeyedWindowQuota, SlidingWindowCounter, TokenBucket } from './rateLimiter.js';

export interface DengeServerOptions extends Partial<ServerConfig> {
  /** Oda yöneticisi (varsayılan: yeni RoomManager). Üyeliğin tek doğruluk kaynağıdır. */
  readonly roomManager?: RoomManager;
  /** Bölüm kataloğu (varsayılan: yerleşik bölümler). */
  readonly catalog?: LevelCatalog;
  /** Milisaniye cinsinden monoton saat (varsayılan performance.now; testlerde değiştirilebilir). */
  readonly clock?: () => number;
  /** true ise oyun döngüsü zamanlayıcısı kurulmaz; `runGameLoop()` elle çağrılır (testler). */
  readonly manualGameLoop?: boolean;
  /** true ise yeniden bağlanma bakım zamanlayıcısı kurulmaz; `runMaintenance()` elle çağrılır (testler). */
  readonly manualMaintenance?: boolean;
  /** Tur kimliği üreticisi (varsayılan randomUUID). */
  readonly createRoundId?: () => string;
  /** Beklenmeyen iç hatalar için günlük (varsayılan console.error). */
  readonly logError?: (message: string, error: unknown) => void;
  /** Yapılandırma uyarıları, ör. güvenilen vekilden eksik/bozuk X-Real-IP (tür başına bir kez; varsayılan console.warn). */
  readonly logWarning?: (message: string) => void;
  /** Bir bağlantının temizliği tamamlandığında çağrılır (gözlem/test için). */
  readonly onConnectionClosed?: (playerId: string) => void;
}

export interface ServerAddress {
  readonly host: string;
  readonly port: number;
  /** WebSocket adresi, ör. ws://127.0.0.1:8080/ws */
  readonly url: string;
  readonly healthUrl: string;
}

export interface ServerDiagnostics {
  readonly connections: number;
  readonly rooms: number;
  readonly activeGames: number;
  readonly loop: GameLoopStats;
  readonly inputs: { readonly accepted: number; readonly ignored: number; readonly rejected: Readonly<Record<string, number>> };
  readonly snapshotMessagesSent: number;
  /** Herhangi bir hız kovasına takılarak işlenmeyen mesaj sayısı. */
  readonly rateLimitedMessages: number;
  readonly errorResponsesSuppressed: number;
  /**
   * Aşama 6.1: kabul edilen yükseltmelerde hız sınırı anahtarının kaynağı
   * (socket: doğrudan, header: güvenilen vekilin X-Real-IP'si, proxy: başlıksız
   * vekil bağlantısı) ve güvenilen vekilden gelen hatalı başlık nedeniyle 400 ile
   * reddedilen yükseltmeler.
   */
  readonly clientAddresses: {
    readonly socket: number;
    readonly header: number;
    readonly proxy: number;
    readonly rejected: { readonly malformed: number; readonly multiple: number };
  };
  /** Aşama 3.4A yeniden bağlanma sayaçları (token değerleri asla raporlanmaz). */
  readonly reconnect: {
    readonly disconnected: number;
    readonly tokens: number;
    readonly disconnects: number;
    readonly resumes: number;
    readonly expired: number;
    readonly probesActive: number;
    readonly probeTerminations: number;
    readonly maintenanceTimerRunning: boolean;
  };
}

type ServerState = 'idle' | 'starting' | 'running' | 'stopping' | 'stopped';

/** Oda işlemi (create/join) sınırı aşıldığında içeride kullanılan hata. */
class RateLimitError extends Error {}

export class DengeServer {
  readonly config: ServerConfig;
  readonly #rooms: RoomManager;
  readonly #catalog: LevelCatalog;
  readonly #sessions: GameSessionManager;
  readonly #loop: GameLoop;
  readonly #levelSummaries: readonly LevelSummary[];
  readonly #clock: () => number;
  readonly #logError: (message: string, error: unknown) => void;
  readonly #onConnectionClosed: ((playerId: string) => void) | undefined;
  readonly #connections: ConnectionManager;
  readonly #ipConnections: KeyedWindowQuota;
  readonly #ipRoomActions: KeyedWindowQuota;
  readonly #trustedProxies: ReadonlySet<string>;
  readonly #logWarning: (message: string) => void;
  readonly #warned = new Set<string>();
  readonly #addressStats = { socket: 0, header: 0, proxy: 0, malformed: 0, multiple: 0 };
  readonly #inputStats = { accepted: 0, ignored: 0, rejected: {} as Record<string, number> };
  readonly #reconnect: ReconnectRegistry;
  readonly #reconnectStats = { disconnects: 0, resumes: 0, expired: 0, probeTerminations: 0 };
  /** Etkin bağlantısı olan oyuncu için resume denendiğinde eski bağlantıya yapılan canlılık yoklaması. */
  readonly #probes = new Map<Connection, { readonly sentAt: number; readonly deadline: number }>();
  readonly #lastPong = new WeakMap<Connection, number>();
  readonly #manualMaintenance: boolean;
  #maintenance: NodeJS.Timeout | null = null;
  #snapshotMessagesSent = 0;
  #rateLimitedMessages = 0;
  #errorResponsesSuppressed = 0;
  #http: Server | null = null;
  #wss: WebSocketServer | null = null;
  #heartbeat: NodeJS.Timeout | null = null;
  #state: ServerState = 'idle';
  #address: ServerAddress | null = null;
  #drained: (() => void) | null = null;

  constructor(options: DengeServerOptions = {}) {
    const { roomManager, catalog, clock, manualGameLoop, manualMaintenance, createRoundId, logError, logWarning, onConnectionClosed, ...overrides } =
      options;
    this.config = resolveServerConfig(overrides);
    this.#trustedProxies = new Set(this.config.trustedProxies);
    this.#logWarning = logWarning ?? ((message) => console.warn(`[denge] ${message}`));
    this.#catalog = catalog ?? LevelCatalog.loadBuiltIn();
    this.#rooms = roomManager ?? new RoomManager({ catalog: this.#catalog });
    this.#levelSummaries = Object.freeze(
      this.#catalog.list().map((l) => Object.freeze({ id: l.id, name: l.name, description: l.description, difficulty: l.difficulty })),
    );
    this.#clock = clock ?? (() => performance.now());
    this.#logError = logError ?? ((message, error) => console.error(`[denge] ${message}:`, error));
    this.#onConnectionClosed = onConnectionClosed;
    this.#manualMaintenance = manualMaintenance === true;
    this.#reconnect = new ReconnectRegistry(this.config.reconnectGraceMs);
    this.#connections = new ConnectionManager(this.config.maxBufferedBytes);
    this.#ipConnections = new KeyedWindowQuota(this.config.ipConnectionLimit, this.config.ipConnectionWindowMs, this.config.ipTrackedMax);
    this.#ipRoomActions = new KeyedWindowQuota(this.config.ipRoomActionLimit, this.config.ipRoomActionWindowMs, this.config.ipTrackedMax);
    this.#sessions = new GameSessionManager({
      rooms: this.#rooms,
      catalog: this.#catalog,
      timing: { stepMs: DEFAULT_BALL_PHYSICS_CONFIG.timeStep * 1000, countdownSteps: this.config.countdownSteps, inputTimeoutMs: this.config.inputTimeoutMs },
      ...(createRoundId === undefined ? {} : { createRoundId }),
    });
    this.#loop = new GameLoop({
      clock: this.#clock,
      stepMs: DEFAULT_BALL_PHYSICS_CONFIG.timeStep * 1000,
      maxStepsPerTick: this.config.maxStepsPerTick,
      timerIntervalMs: this.config.gameLoopIntervalMs,
      useTimer: manualGameLoop !== true,
      listener: {
        snapshot: (session, snapshot) => this.#broadcastSnapshot(session, snapshot),
        finished: (session, snapshot, result) => this.#broadcastFinished(session, snapshot, result),
      },
    });
  }

  get isRunning(): boolean {
    return this.#state === 'running';
  }

  get address(): ServerAddress | null {
    return this.#address;
  }

  get connectionCount(): number {
    return this.#connections.size;
  }

  get gameLoopTimerRunning(): boolean {
    return this.#loop.timerRunning;
  }

  diagnostics(): ServerDiagnostics {
    return Object.freeze({
      connections: this.#connections.size,
      rooms: this.#rooms.roomCount,
      activeGames: this.#loop.activeCount,
      loop: this.#loop.stats,
      inputs: Object.freeze({
        accepted: this.#inputStats.accepted,
        ignored: this.#inputStats.ignored,
        rejected: Object.freeze({ ...this.#inputStats.rejected }),
      }),
      snapshotMessagesSent: this.#snapshotMessagesSent,
      rateLimitedMessages: this.#rateLimitedMessages,
      errorResponsesSuppressed: this.#errorResponsesSuppressed,
      clientAddresses: Object.freeze({
        socket: this.#addressStats.socket,
        header: this.#addressStats.header,
        proxy: this.#addressStats.proxy,
        rejected: Object.freeze({ malformed: this.#addressStats.malformed, multiple: this.#addressStats.multiple }),
      }),
      reconnect: Object.freeze({
        disconnected: this.#reconnect.disconnectedCount,
        tokens: this.#reconnect.tokenCount,
        ...this.#reconnectStats,
        probesActive: this.#probes.size,
        maintenanceTimerRunning: this.#maintenance !== null,
      }),
    });
  }

  /** Oyun döngüsünün bir turu (manualGameLoop modunda testler çağırır). */
  runGameLoop(): void {
    if (this.#state === 'running') this.#loop.tick(this.#clock());
  }

  /** HTTP sunucusunu başlatır ve dinlemeye geçer. Yalnızca bir kez çağrılabilir. */
  async start(): Promise<ServerAddress> {
    if (this.#state !== 'idle') throw new Error('Sunucu yalnızca bir kez başlatılabilir');
    this.#state = 'starting';
    const wss = new WebSocketServer({
      noServer: true,
      maxPayload: this.config.maxMessageBytes,
      perMessageDeflate: false,
      clientTracking: false,
    });
    const http = createServer((req, res) => this.#handleHttp(req, res));
    http.on('upgrade', (req: IncomingMessage, socket: Duplex, head: Buffer) => this.#handleUpgrade(wss, req, socket, head));
    http.on('clientError', (_error, socket) => {
      if (socket.writable) socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
      else socket.destroy();
    });

    try {
      await new Promise<void>((resolve, reject) => {
        const onError = (error: Error): void => {
          http.off('listening', onListening);
          reject(error);
        };
        const onListening = (): void => {
          http.off('error', onError);
          resolve();
        };
        http.once('error', onError);
        http.once('listening', onListening);
        http.listen(this.config.port, this.config.host);
      });
    } catch (error) {
      this.#state = 'stopped';
      wss.close();
      throw error;
    }
    http.on('error', (error) => this.#logError('HTTP sunucu hatası', error));

    this.#http = http;
    this.#wss = wss;
    const info = http.address() as AddressInfo;
    const hostForUrl = info.family === 'IPv6' ? `[${info.address}]` : info.address;
    this.#address = Object.freeze({
      host: info.address,
      port: info.port,
      url: `ws://${hostForUrl}:${info.port}${this.config.path}`,
      healthUrl: `http://${hostForUrl}:${info.port}/health`,
    });
    this.#heartbeat = setInterval(() => this.runHeartbeat(), this.config.heartbeatIntervalMs);
    this.#heartbeat.unref();
    this.#state = 'running';
    return this.#address;
  }

  /**
   * Kontrollü durdurma: aktif oyunlara game_aborted (server_shutdown) gönderilir,
   * oyun döngüsü ve oturumlar temizlenir, heartbeat durur, tüm bağlantılara 1001
   * ile kapanış gönderilir (1 sn içinde kapanmayanlar sonlandırılır), oda
   * üyelikleri temizlenir ve HTTP sunucusu kapanır. Birden fazla çağrı güvenlidir.
   */
  async stop(): Promise<void> {
    if (this.#state !== 'running') return;
    this.#state = 'stopping';
    for (const session of this.#sessions.activeSessions()) {
      const roundId = session.roundId;
      const room = this.#rooms.getRoom(session.roomCode);
      if (roundId !== null && room !== undefined) {
        for (const id of memberIds(room)) this.#sendGameAborted(id, session.roomCode, roundId, 'server_shutdown');
      }
    }
    this.#loop.stop();
    this.#sessions.clear();
    this.#stopMaintenance();
    this.#probes.clear();
    if (this.#heartbeat !== null) {
      clearInterval(this.#heartbeat);
      this.#heartbeat = null;
    }
    if (this.#connections.size > 0) {
      await new Promise<void>((resolve) => {
        let finished = false;
        const finish = (): void => {
          if (finished) return;
          finished = true;
          clearTimeout(forceTimer);
          clearTimeout(giveUpTimer);
          resolve();
        };
        this.#drained = finish;
        for (const connection of this.#connections.values()) connection.socket.close(1001, 'Sunucu kapanıyor');
        const forceTimer = setTimeout(() => {
          for (const connection of this.#connections.values()) connection.socket.terminate();
        }, 1000);
        const giveUpTimer = setTimeout(finish, 3000);
      });
      this.#drained = null;
    }
    // Kapanışta odadaki bağlantılar yeniden bağlanma beklemeden temizlendi; kalan kayıtlar silinir.
    this.#reconnect.clear();
    this.#wss?.close();
    const http = this.#http;
    if (http !== null) {
      await new Promise<void>((resolve) => {
        http.close(() => resolve());
        http.closeAllConnections();
      });
    }
    this.#http = null;
    this.#wss = null;
    this.#state = 'stopped';
  }

  /**
   * Bir heartbeat turu: önceki turdan beri pong göndermeyen bağlantılar
   * sonlandırılır (temizlik kapanış olayında), diğerlerine ping gönderilir;
   * süresi dolan IP kotası kayıtları silinir.
   */
  runHeartbeat(): void {
    if (this.#state !== 'running') return;
    for (const connection of this.#connections.values()) {
      if (!connection.alive) {
        connection.socket.terminate();
        continue;
      }
      connection.alive = false;
      try {
        connection.socket.ping();
      } catch {
        connection.socket.terminate();
      }
    }
    const now = this.#clock();
    this.#ipConnections.sweep(now);
    this.#ipRoomActions.sweep(now);
  }

  #handleHttp(req: IncomingMessage, res: ServerResponse): void {
    const path = requestPath(req.url);
    if (path === '/health') {
      if (req.method !== 'GET' && req.method !== 'HEAD') {
        sendJson(req, res, 405, { error: 'method_not_allowed' }, { Allow: 'GET, HEAD' });
        return;
      }
      sendJson(req, res, 200, { status: 'ok', protocolVersion: PROTOCOL_VERSION });
      return;
    }
    if (path === this.config.path) {
      sendJson(req, res, 426, { error: 'upgrade_required' }, { Upgrade: 'websocket' });
      return;
    }
    sendJson(req, res, 404, { error: 'not_found' });
  }

  #handleUpgrade(wss: WebSocketServer, req: IncomingMessage, socket: Duplex, head: Buffer): void {
    const onSocketError = (): void => {
      socket.destroy();
    };
    socket.on('error', onSocketError);
    if (this.#state !== 'running') return rejectUpgrade(socket, 503);
    if (requestPath(req.url) !== this.config.path) return rejectUpgrade(socket, 404);
    const origin = req.headers.origin;
    if (origin !== undefined && !this.config.allowedOrigins.includes(origin.toLowerCase())) return rejectUpgrade(socket, 403);
    if (this.#connections.size >= this.config.maxConnections) return rejectUpgrade(socket, 503);
    // Hız sınırı anahtarı (Aşama 6.1): doğrudan TCP uzak adresi; yalnızca TRUSTED_PROXIES'teki
    // vekilden gelen bağlantıda vekilin yazdığı X-Real-IP. X-Forwarded-For vb. hiç okunmaz.
    const client = resolveClientAddress(req.socket.remoteAddress, req.headersDistinct[REAL_IP_HEADER], this.#trustedProxies);
    if (!client.ok) {
      this.#addressStats[client.reason]++;
      this.#warnOnce(
        client.reason,
        client.reason === 'multiple'
          ? 'güvenilen vekilden birden fazla X-Real-IP değeri geldi; yükseltme 400 ile reddedildi (vekil başlığı üzerine yazmalı, eklememeli)'
          : 'güvenilen vekilden geçersiz X-Real-IP geldi; yükseltme 400 ile reddedildi',
      );
      return rejectUpgrade(socket, 400);
    }
    if (client.source === 'proxy') {
      this.#warnOnce('missing', 'güvenilen vekilden X-Real-IP başlığı gelmedi; hız sınırında vekilin kendi adresi kullanılıyor');
    }
    const ip = client.ip;
    if (!this.#ipConnections.tryConsume(ip, this.#clock())) return rejectUpgrade(socket, 429);
    wss.handleUpgrade(req, socket, head, (ws) => {
      socket.off('error', onSocketError);
      this.#addressStats[client.source]++;
      this.#onConnection(ws, ip);
    });
  }

  /** Yapılandırma uyarısı; günlük taşmasın diye her tür için süreç başına bir kez. */
  #warnOnce(kind: string, message: string): void {
    if (this.#warned.has(kind)) return;
    this.#warned.add(kind);
    this.#logWarning(message);
  }

  #onConnection(ws: WebSocket, ip: string): void {
    if (this.#state !== 'running' || this.#connections.size >= this.config.maxConnections) {
      ws.close(1013, 'Sunucu dolu');
      return;
    }
    const now = this.#clock();
    const c = this.config;
    const connection: Connection = {
      playerId: createPlayerId(),
      socket: ws,
      ip,
      allMessages: new TokenBucket(c.totalMessageBurst, c.totalMessagesPerSecond, now),
      messages: new TokenBucket(c.messageBurst, c.messagesPerSecond, now),
      inputs: new TokenBucket(c.inputMessageBurst, c.inputMessagesPerSecond, now),
      errorBudget: new TokenBucket(c.errorResponseBurst, c.errorResponsesPerSecond, now),
      roomActions: new SlidingWindowCounter(c.roomActionLimit, c.roomActionWindowMs),
      alive: true,
      rateViolations: 0,
      detached: false,
    };
    this.#connections.add(connection);
    ws.on('pong', () => {
      connection.alive = true;
      this.#lastPong.set(connection, this.#clock());
    });
    ws.on('message', (data: WebSocket.RawData, isBinary: boolean) => this.#onMessage(connection, data, isBinary));
    ws.on('error', () => {
      // Protokol hataları (ör. çok büyük mesaj) ws tarafından kapanışa çevrilir; temizlik 'close' olayında.
    });
    ws.on('close', () => this.#cleanup(connection));
    this.#send(connection, { v: PROTOCOL_VERSION, type: 'welcome', payload: { playerId: connection.playerId, protocolVersion: PROTOCOL_VERSION } });
  }

  /**
   * Hız sınırlama sırası: (1) tüm mesajlar için ayrıştırma öncesi genel kova;
   * (2) ayrıştırmadan sonra türe göre ayrı kova: `input` → girdi kovası, diğer
   * her şey (hatalı/bilinmeyen mesajlar dahil) → lobi kovası. Hata yanıtları
   * ayrıca bir hata bütçesiyle sınırlıdır.
   */
  #onMessage(connection: Connection, data: WebSocket.RawData, isBinary: boolean): void {
    if (connection.detached || this.#state !== 'running') return;
    const now = this.#clock();
    if (!connection.allMessages.tryTake(now)) {
      this.#violation(connection, now, errorMessage('RATE_LIMITED'));
      return;
    }
    if (isBinary) {
      if (!connection.messages.tryTake(now)) {
        this.#violation(connection, now, errorMessage('RATE_LIMITED'));
        return;
      }
      connection.rateViolations = 0;
      this.#sendError(connection, now, errorMessage('INVALID_MESSAGE', undefined, 'İkili (binary) mesajlar desteklenmez; JSON metin gönderin.'));
      return;
    }
    const parsed = parseClientMessage(rawDataToString(data));
    const isInput = parsed.ok && parsed.message.type === 'input';
    const requestId = parsed.ok ? parsed.message.requestId : parsed.requestId;
    if (!(isInput ? connection.inputs : connection.messages).tryTake(now)) {
      if (isInput) this.#countRejectedInput('RATE_LIMITED');
      this.#violation(connection, now, errorMessage('RATE_LIMITED', requestId));
      return;
    }
    connection.rateViolations = 0;
    if (!parsed.ok) {
      this.#sendError(connection, now, errorMessage(parsed.code, parsed.requestId, parsed.message));
      return;
    }
    try {
      this.#dispatch(connection, parsed.message, now);
    } catch (error) {
      const id = parsed.message.requestId;
      let code: string;
      if (error instanceof RoomError || error instanceof GameError || error instanceof SessionError) {
        code = error.code;
        this.#sendError(connection, now, errorMessage(error.code, id));
      } else if (error instanceof RateLimitError) {
        code = 'RATE_LIMITED';
        this.#sendError(connection, now, errorMessage('RATE_LIMITED', id));
      } else {
        code = 'INTERNAL_ERROR';
        this.#logError('İstek işlenemedi', error);
        this.#sendError(connection, now, errorMessage('INTERNAL_ERROR', id));
      }
      if (isInput) this.#countRejectedInput(code);
    }
  }

  /** Doğrulanmış mesajı işler. Oyuncu kimliği YALNIZCA bağlantı kaydından gelir. */
  #dispatch(connection: Connection, message: ClientMessage, now: number): void {
    const { playerId } = connection;
    const { requestId } = message;
    switch (message.type) {
      case 'list_levels': {
        this.#send(connection, { v: PROTOCOL_VERSION, type: 'level_list', requestId, payload: { levels: this.#levelSummaries } });
        return;
      }
      case 'create_room': {
        this.#limitRoomAction(connection, now);
        const { levelId } = message.payload;
        const room = levelId === undefined ? this.#rooms.createRoom(playerId) : this.#rooms.createRoom(playerId, levelId);
        // Resume token yalnızca bu oyuncuya özel yanıtta gönderilir.
        const resumeToken = this.#reconnect.issue(playerId, room.roomCode);
        this.#send(connection, { v: PROTOCOL_VERSION, type: 'room_created', requestId, payload: { ...this.#roomPayload(room), resumeToken } });
        return;
      }
      case 'join_room': {
        this.#limitRoomAction(connection, now);
        const before = this.#rooms.getPlayerRoom(playerId);
        const room = this.#rooms.joinRoom(playerId, message.payload.roomCode);
        const isNewMember = before?.roomCode !== room.roomCode;
        if (isNewMember) this.#sessions.resetReady(room.roomCode);
        const resumeToken = this.#reconnect.issue(playerId, room.roomCode);
        this.#send(connection, { v: PROTOCOL_VERSION, type: 'room_joined', requestId, payload: { ...this.#roomPayload(room), resumeToken } });
        if (isNewMember) this.#broadcastRoomState(room, playerId);
        return;
      }
      case 'leave_room': {
        const result = this.#rooms.leaveRoom(playerId, message.payload.roomCode);
        // Açıkça ayrılma: yeniden bağlanma beklenmez, token geçersiz olur.
        this.#reconnect.revoke(playerId);
        this.#send(connection, {
          v: PROTOCOL_VERSION,
          type: 'room_left',
          requestId,
          payload: { roomCode: result.roomCode, closed: result.closed },
        });
        this.#afterLeave(result, playerId, 'host_left', 'player_left');
        return;
      }
      case 'select_level': {
        const member = this.#sessions.membership(playerId, message.payload.roomCode);
        if (!member.isHost) throw new RoomError('NOT_HOST', 'bölümü yalnızca ev sahibi seçebilir');
        this.#sessions.assertLobby(member.room.roomCode);
        const room = this.#rooms.selectLevel(playerId, member.room.roomCode, message.payload.levelId);
        this.#sessions.resetReady(room.roomCode);
        this.#replyRoomState(connection, requestId, room);
        return;
      }
      case 'set_ready': {
        const member = this.#sessions.setReady(playerId, message.payload.roomCode, message.payload.ready);
        this.#replyRoomState(connection, requestId, member.room);
        return;
      }
      case 'start_game': {
        const pre = this.#sessions.membership(playerId, message.payload.roomCode);
        if (pre.isHost && pre.room.guest !== null && this.#reconnect.isDisconnected(pre.room.guest.playerId)) {
          throw new GameError('PLAYER_OFFLINE', 'misafirin bağlantısı kopuk');
        }
        const { member, session } = this.#sessions.start(playerId, message.payload.roomCode);
        this.#loop.add(session);
        const payload = this.#gameStartedPayload(member.room, session, now);
        this.#send(connection, { v: PROTOCOL_VERSION, type: 'game_started', requestId, payload });
        const guest = member.room.guest;
        if (guest !== null) this.#sendTo(guest.playerId, { v: PROTOCOL_VERSION, type: 'game_started', payload });
        return;
      }
      case 'input': {
        const { roomCode, roundId, seq, value } = message.payload;
        const outcome = this.#sessions.input(playerId, roomCode, roundId, seq, value, now);
        this.#inputStats[outcome]++;
        return; // başarılı girdiye yanıt (ACK) gönderilmez
      }
      case 'return_to_lobby': {
        const member = this.#sessions.returnToLobby(playerId, message.payload.roomCode);
        this.#replyRoomState(connection, requestId, member.room);
        return;
      }
      case 'resume_room': {
        this.#limitRoomAction(connection, now);
        this.#resume(connection, message.payload.roomCode, message.payload.resumeToken, requestId, now);
        return;
      }
    }
  }

  #limitRoomAction(connection: Connection, now: number): void {
    if (!connection.roomActions.tryRecord(now) || !this.#ipRoomActions.tryConsume(connection.ip, now)) {
      throw new RateLimitError();
    }
  }

  #roomPayload(room: RoomState): RoomPayload {
    const presence = (id: string): PresenceStatus => (this.#reconnect.isDisconnected(id) ? 'reconnecting' : 'online');
    return {
      room,
      game: this.#sessions.lobbyInfo(room.roomCode),
      presence: { X: presence(room.host.playerId), Y: room.guest === null ? null : presence(room.guest.playerId) },
    };
  }

  /** İstekte bulunana requestId'li room_state, diğer üyeye requestId'siz room_state. */
  #replyRoomState(connection: Connection, requestId: string, room: RoomState): void {
    this.#send(connection, { v: PROTOCOL_VERSION, type: 'room_state', requestId, payload: this.#roomPayload(room) });
    this.#broadcastRoomState(room, connection.playerId);
  }

  /** Odanın (istekte bulunan hariç) üyelerine requestId'siz room_state olayı. */
  #broadcastRoomState(room: RoomState, exceptPlayerId: string): void {
    const payload = this.#roomPayload(room);
    for (const id of memberIds(room)) {
      if (id !== exceptPlayerId) this.#sendTo(id, { v: PROTOCOL_VERSION, type: 'room_state', payload });
    }
  }

  /**
   * Ayrılma/kopma sonrası (RoomManager güncellendikten sonra): aktif tur iptal
   * edilir ve döngüden çıkarılır; kalan üyeye önce game_aborted, sonra
   * room_state (misafir ayrıldı) veya room_closed (ev sahibi ayrıldı) gönderilir.
   */
  #afterLeave(result: RoomLeaveResult, leaverId: string, closeReason: RoomClosedReason, abortReason: GameAbortReason): void {
    const { abortedRoundId, session } = this.#sessions.memberLeft(result.roomCode, result.closed);
    if (session !== undefined) this.#loop.remove(session);
    // Oda kapandıysa odaya ait tüm token ve yeniden bağlanma kayıtları silinir.
    if (result.closed) this.#reconnect.revokeRoom(result.roomCode);
    this.#updateMaintenanceTimer();
    const survivors = result.closed
      ? result.removedPlayerIds.filter((id) => id !== leaverId)
      : result.room === null
        ? []
        : memberIds(result.room).filter((id) => id !== leaverId);
    if (abortedRoundId !== null) {
      for (const id of survivors) this.#sendGameAborted(id, result.roomCode, abortedRoundId, abortReason);
    }
    if (result.closed) {
      for (const id of survivors) {
        this.#sendTo(id, { v: PROTOCOL_VERSION, type: 'room_closed', payload: { roomCode: result.roomCode, reason: closeReason } });
      }
    } else if (result.room !== null) {
      this.#broadcastRoomState(result.room, leaverId);
    }
  }

  #sendGameAborted(playerId: string, roomCode: string, roundId: string, reason: GameAbortReason): void {
    this.#sendTo(playerId, { v: PROTOCOL_VERSION, type: 'game_aborted', payload: { roomCode, roundId, reason } });
  }

  #gameStartedPayload(room: RoomState, session: GameSession, now: number): GameStartedPayload {
    const level = session.level;
    const roundId = session.roundId;
    if (level === null || roundId === null || room.guest === null) throw new Error('oyun turu başlatılmamış');
    const p = DEFAULT_BALL_PHYSICS_CONFIG;
    const timing = session.timing;
    return {
      roomCode: room.roomCode,
      roundId,
      roles: { X: room.host.playerId, Y: room.guest.playerId },
      level: {
        id: level.id,
        name: level.name,
        difficulty: level.difficulty,
        fieldSize: level.fieldSize,
        spawn: level.spawn,
        walls: level.walls,
        holes: level.holes,
        goal: level.goal,
      },
      physics: {
        fieldSize: p.fieldSize,
        ballRadius: p.ballRadius,
        maxAcceleration: p.maxAcceleration,
        maxSpeed: p.maxSpeed,
        friction: p.friction,
        timeStep: p.timeStep,
      },
      timing: {
        physicsHz: Math.round(1000 / timing.stepMs),
        snapshotHz: Math.round(1000 / this.#loop.snapshotIntervalMs),
        countdownSteps: timing.countdownSteps,
        countdownMs: timing.countdownSteps * timing.stepMs,
        inputTimeoutMs: timing.inputTimeoutMs,
        recommendedInputHz: 30,
        maxInputHz: this.config.inputMessagesPerSecond,
      },
      snapshot: session.snapshot(now),
    };
  }

  /** Aynı snapshot bir kez serileştirilir ve iki oyuncuya aynı metin olarak gönderilir. */
  #broadcastSnapshot(session: GameSession, snapshot: GameSnapshot): void {
    const room = this.#rooms.getRoom(session.roomCode);
    if (room === undefined) return;
    const text = JSON.stringify({ v: PROTOCOL_VERSION, type: 'game_snapshot', payload: snapshot });
    for (const id of memberIds(room)) {
      const connection = this.#connections.get(id);
      if (connection !== undefined && this.#sendTextSafe(connection, text)) this.#snapshotMessagesSent++;
    }
  }

  /** Son snapshot ve tek seferlik game_result. */
  #broadcastFinished(session: GameSession, snapshot: GameSnapshot, result: GameResult): void {
    this.#broadcastSnapshot(session, snapshot);
    const room = this.#rooms.getRoom(session.roomCode);
    if (room === undefined) return;
    const text = JSON.stringify({
      v: PROTOCOL_VERSION,
      type: 'game_result',
      payload: { roomCode: session.roomCode, roundId: snapshot.roundId, ...result, ball: snapshot.ball },
    });
    for (const id of memberIds(room)) {
      const connection = this.#connections.get(id);
      if (connection !== undefined) this.#sendTextSafe(connection, text);
    }
  }

  #violation(connection: Connection, now: number, message: ServerMessage): void {
    this.#rateLimitedMessages++;
    connection.rateViolations++;
    if (connection.rateViolations > this.config.maxRateViolations) {
      connection.socket.close(1008, 'Mesaj sınırı aşıldı');
      return;
    }
    this.#sendError(connection, now, message);
  }

  /** Hata yanıtları bütçelidir; bütçe bitince yanıt gönderilmez (sayılır). */
  #sendError(connection: Connection, now: number, message: ServerMessage): void {
    if (!connection.errorBudget.tryTake(now)) {
      this.#errorResponsesSuppressed++;
      return;
    }
    this.#send(connection, message);
  }

  #countRejectedInput(code: string): void {
    this.#inputStats.rejected[code] = (this.#inputStats.rejected[code] ?? 0) + 1;
  }

  #sendTo(playerId: string, message: ServerMessage): void {
    const connection = this.#connections.get(playerId);
    if (connection !== undefined) this.#send(connection, message);
  }

  #send(connection: Connection, message: ServerMessage): void {
    this.#sendTextSafe(connection, JSON.stringify(message));
  }

  #sendTextSafe(connection: Connection, text: string): boolean {
    try {
      return this.#connections.sendText(connection, text);
    } catch (error) {
      this.#logError('Mesaj gönderilemedi', error);
      connection.socket.terminate();
      return false;
    }
  }

  /**
   * Bağlantı kapandığında bir kez çalışır. Sunucu çalışırken beklenmedik kopmada
   * oda üyeliği SİLİNMEZ: oyuncunun yeri reconnectGraceMs boyunca korunur
   * (Aşama 3.4A). Sunucu kapanırken üyelik hemen temizlenir.
   */
  #cleanup(connection: Connection): void {
    if (!this.#connections.remove(connection)) return;
    this.#probes.delete(connection);
    try {
      const room = this.#rooms.getPlayerRoom(connection.playerId);
      if (room !== undefined) {
        if (this.#state === 'running') {
          this.#onUnexpectedDisconnect(connection.playerId, room, this.#clock());
        } else {
          this.#reconnect.revoke(connection.playerId);
          const result = this.#rooms.leaveRoom(connection.playerId, room.roomCode);
          this.#afterLeave(result, connection.playerId, 'host_disconnected', 'player_disconnected');
        }
      }
    } catch (error) {
      this.#logError('Bağlantı temizliği başarısız', error);
    }
    try {
      this.#onConnectionClosed?.(connection.playerId);
    } catch (error) {
      this.#logError('onConnectionClosed hatası', error);
    }
    if (this.#connections.size === 0 && this.#drained !== null) this.#drained();
  }

  /**
   * Beklenmedik kopma (Aşama 3.4A): üyelik ve rol korunur; yeniden bağlanma süresi
   * bu tespit anından başlar. Aktif turda top durdurulur, girdiler geçersiz
   * kılınır, fizik ve geri sayım donar (oturum döngüden çıkarılır). Kalan üyeye
   * player_disconnected, ardından room_state (presence/hazır) ve duraklatılmışsa
   * son snapshot gönderilir.
   */
  #onUnexpectedDisconnect(playerId: string, room: RoomState, now: number): void {
    const role: PlayerRole = room.host.playerId === playerId ? 'X' : 'Y';
    this.#reconnect.markDisconnected(playerId, room.roomCode, role, now);
    this.#reconnectStats.disconnects++;
    const { session, paused } = this.#sessions.playerDisconnected(room.roomCode, role);
    if (paused && session !== undefined) this.#loop.remove(session);
    for (const id of memberIds(room)) {
      if (id === playerId) continue;
      this.#sendTo(id, {
        v: PROTOCOL_VERSION,
        type: 'player_disconnected',
        payload: { roomCode: room.roomCode, playerId, role, reconnectWindowMs: this.config.reconnectGraceMs },
      });
    }
    this.#broadcastRoomState(room, playerId);
    if (paused && session !== undefined) this.#broadcastSnapshot(session, session.snapshot(now));
    this.#updateMaintenanceTimer();
  }

  /**
   * resume_room: geçerli token sahibi, süre dolmadan önceki üyeliğini, kimliğini
   * ve rolünü geri alır. Bağlantı önceki oyuncu kimliğini devralır. Sağlıklı
   * etkin bağlantı devralınamaz.
   *
   * Aşama 3.4A.1: token oda üyeliği boyunca SABİTTİR; başarılı dönüşte
   * yenilenmez. room_resumed yanıtı istemciye ulaşmadan bağlantı tekrar koparsa
   * istemci elindeki token ile yeniden dönebilir. Yanıttaki resumeToken,
   * istemcinin bu istekte gönderdiği ve özetiyle doğrulanmış mevcut token'dır;
   * sunucu ham token'ı saklamaz.
   */
  #resume(connection: Connection, rawRoomCode: string, token: string, requestId: string, now: number): void {
    if (this.#rooms.getPlayerRoom(connection.playerId) !== undefined) {
      throw new RoomError('ALREADY_IN_ROOM', 'bu bağlantı zaten bir odada');
    }
    const owner = this.#reconnect.lookup(token);
    const code = normalizeRoomCode(rawRoomCode);
    // Geçersiz, süresi dolmuş, iptal edilmiş veya başka odaya ait token aynı yanıtı alır.
    if (owner === undefined || code === null || owner.roomCode !== code) {
      throw new SessionError('RESUME_FAILED', 'oturum kurtarılamadı');
    }
    const room = this.#rooms.getRoom(code);
    const role: PlayerRole | null =
      room === undefined ? null : room.host.playerId === owner.playerId ? 'X' : room.guest?.playerId === owner.playerId ? 'Y' : null;
    if (room === undefined || role === null) {
      this.#reconnect.revoke(owner.playerId);
      throw new SessionError('RESUME_FAILED', 'oturum kurtarılamadı');
    }
    if (!this.#reconnect.isDisconnected(owner.playerId)) {
      // Etkin bağlantı devralınmaz; yanıt vermiyorsa yoklama ile kapatılır, istemci yeniden dener.
      const active = this.#connections.get(owner.playerId);
      if (active !== undefined) this.#probe(active, now);
      throw new SessionError('SESSION_ACTIVE', 'oyuncunun etkin bağlantısı var');
    }

    this.#reconnect.clearDisconnected(owner.playerId);
    this.#connections.rebind(connection, owner.playerId);
    const resumeToken = token; // rotasyon yok: mevcut geçerli token
    this.#reconnectStats.resumes++;
    const { session, resumed } = this.#sessions.playerReconnected(code, role);
    if (resumed && session !== undefined) this.#loop.add(session);

    const current = this.#rooms.getRoom(code) ?? room;
    const round =
      session !== undefined && session.roundId !== null && session.level !== null && current.guest !== null
        ? this.#gameStartedPayload(current, session, now)
        : null;
    this.#send(connection, {
      v: PROTOCOL_VERSION,
      type: 'room_resumed',
      requestId,
      payload: { playerId: owner.playerId, role, resumeToken, ...this.#roomPayload(current), round },
    });
    for (const id of memberIds(current)) {
      if (id === owner.playerId) continue;
      this.#sendTo(id, { v: PROTOCOL_VERSION, type: 'player_reconnected', payload: { roomCode: code, playerId: owner.playerId, role } });
    }
    this.#broadcastRoomState(current, owner.playerId);
    if (resumed && session !== undefined) this.#broadcastSnapshot(session, session.snapshot(now));
    this.#updateMaintenanceTimer();
  }

  /** Etkin bağlantıya canlılık yoklaması: ping; resumeProbeTimeoutMs içinde pong yoksa kapatılır. */
  #probe(connection: Connection, now: number): void {
    if (this.#probes.has(connection)) return;
    this.#probes.set(connection, { sentAt: now, deadline: now + this.config.resumeProbeTimeoutMs });
    try {
      connection.socket.ping();
    } catch {
      connection.socket.terminate();
    }
    this.#updateMaintenanceTimer();
  }

  /**
   * Bakım turu (yalnızca bekleyen kayıt varken zamanlayıcıyla; testlerde elle):
   * süresi dolan kopuk oyuncular için mevcut ayrılma kuralları uygulanır ve
   * süresi dolan yoklamalarda pong vermeyen bağlantılar kapatılır.
   */
  runMaintenance(): void {
    if (this.#state !== 'running') return;
    const now = this.#clock();
    for (const record of this.#reconnect.takeExpired(now)) this.#expire(record);
    for (const [connection, probe] of [...this.#probes]) {
      if ((this.#lastPong.get(connection) ?? Number.NEGATIVE_INFINITY) >= probe.sentAt) {
        this.#probes.delete(connection);
      } else if (now >= probe.deadline) {
        this.#probes.delete(connection);
        this.#reconnectStats.probeTerminations++;
        connection.socket.terminate();
      }
    }
    this.#updateMaintenanceTimer();
  }

  /** Yeniden bağlanma süresi doldu: açıkça ayrılmış gibi işlem yapılır. */
  #expire(record: DisconnectedPlayer): void {
    this.#reconnect.revoke(record.playerId);
    const room = this.#rooms.getRoom(record.roomCode);
    if (room === undefined || !memberIds(room).includes(record.playerId)) return;
    this.#reconnectStats.expired++;
    const result = this.#rooms.leaveRoom(record.playerId, room.roomCode);
    this.#afterLeave(result, record.playerId, 'host_disconnected', 'player_disconnected');
  }

  #updateMaintenanceTimer(): void {
    const needed = this.#state === 'running' && (this.#reconnect.disconnectedCount > 0 || this.#probes.size > 0);
    if (needed && this.#maintenance === null && !this.#manualMaintenance) {
      this.#maintenance = setInterval(() => this.runMaintenance(), this.config.maintenanceIntervalMs);
      this.#maintenance.unref();
    } else if (!needed) {
      this.#stopMaintenance();
    }
  }

  #stopMaintenance(): void {
    if (this.#maintenance !== null) {
      clearInterval(this.#maintenance);
      this.#maintenance = null;
    }
  }
}
function memberIds(room: RoomState): string[] {
  return room.guest === null ? [room.host.playerId] : [room.host.playerId, room.guest.playerId];
}

function requestPath(url: string | undefined): string | null {
  try {
    return new URL(url ?? '/', 'http://localhost').pathname;
  } catch {
    return null;
  }
}

function sendJson(
  req: IncomingMessage,
  res: ServerResponse,
  status: number,
  body: unknown,
  headers: Record<string, string> = {},
): void {
  const text = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(text),
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
    ...headers,
  });
  res.end(req.method === 'HEAD' ? undefined : text);
}

function rejectUpgrade(socket: Duplex, status: number): void {
  if (!socket.writable) {
    socket.destroy();
    return;
  }
  const text = STATUS_CODES[status] ?? 'Error';
  socket.once('finish', () => socket.destroy());
  socket.end(
    `HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\n` +
      `Content-Length: ${Buffer.byteLength(text)}\r\n\r\n${text}`,
  );
}

function rawDataToString(data: WebSocket.RawData): string {
  if (Buffer.isBuffer(data)) return data.toString('utf8');
  if (Array.isArray(data)) return Buffer.concat(data).toString('utf8');
  return Buffer.from(data).toString('utf8');
}
