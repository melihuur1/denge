// Bağlantı kaydı ve gönderim (backpressure) politikası — sahte soketle.

import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ConnectionManager, SOCKET_OPEN, type ClientSocket, type Connection } from '../../src/network/connectionManager.js';
import { SlidingWindowCounter, TokenBucket } from '../../src/network/rateLimiter.js';

class FakeSocket implements ClientSocket {
  readyState = SOCKET_OPEN;
  bufferedAmount = 0;
  readonly sent: string[] = [];
  terminated = 0;
  send(data: string): void {
    this.sent.push(data);
    this.bufferedAmount += data.length;
  }
  ping(): void {}
  close(): void {}
  terminate(): void {
    this.terminated++;
  }
}

function connection(playerId: string, socket: FakeSocket): Connection {
  return {
    playerId,
    socket,
    ip: '127.0.0.1',
    allMessages: new TokenBucket(80, 80, 0),
    messages: new TokenBucket(20, 20, 0),
    inputs: new TokenBucket(15, 45, 0),
    errorBudget: new TokenBucket(10, 5, 0),
    roomActions: new SlidingWindowCounter(5, 10_000),
    alive: true,
    rateViolations: 0,
    detached: false,
  };
}

const welcome = { v: 1, type: 'welcome', payload: { playerId: 'p', protocolVersion: 1 } } as const;

test('gönderim JSON metindir; açık olmayan sokete gönderilmez', () => {
  const manager = new ConnectionManager(1024);
  const socket = new FakeSocket();
  const c = connection('p', socket);
  manager.add(c);
  assert.equal(manager.send(c, welcome), true);
  assert.deepEqual(JSON.parse(socket.sent[0] ?? ''), welcome);
  socket.readyState = 2; // CLOSING
  assert.equal(manager.send(c, welcome), false);
  assert.equal(socket.sent.length, 1);
});

test('yavaş istemci: tampon sınırı aşılınca gönderilmez ve bağlantı sonlandırılır', () => {
  const manager = new ConnectionManager(100);
  const socket = new FakeSocket();
  const c = connection('p', socket);
  manager.add(c);
  let sent = 0;
  while (manager.send(c, welcome)) sent++;
  assert.ok(sent >= 1 && socket.bufferedAmount > 100);
  assert.equal(socket.terminated, 1);
  assert.equal(socket.sent.length, sent, 'sınır aşıldıktan sonra yazılmadı');
  // Tampon hiçbir zaman sınır + tek mesaj boyutunu aşmaz.
  assert.ok(socket.bufferedAmount <= 100 + JSON.stringify(welcome).length);
});

test('kayıttan çıkarma bir kez yapılır (çift temizlik yok)', () => {
  const manager = new ConnectionManager(1024);
  const c = connection('p', new FakeSocket());
  manager.add(c);
  assert.equal(manager.size, 1);
  assert.equal(manager.remove(c), true);
  assert.equal(manager.remove(c), false);
  assert.equal(manager.size, 0);
  assert.equal(manager.get('p'), undefined);
  assert.equal(manager.send(c, welcome), false, 'çıkarılmış bağlantıya gönderilmez');
  assert.throws(() => {
    const other = connection('q', new FakeSocket());
    manager.add(other);
    manager.add(other);
  });
});

// Aşama 3.4A: yeniden bağlanmada bağlantı önceki kimliği devralır; etkin kimlik devralınamaz.
test('rebind: yeni bağlantı kopuk oyuncunun kimliğini alır; etkin bağlantısı olan kimlik reddedilir', () => {
  const manager = new ConnectionManager(1024);
  const active = connection('etkin', new FakeSocket());
  const fresh = connection('gecici', new FakeSocket());
  manager.add(active);
  manager.add(fresh);
  assert.throws(() => manager.rebind(fresh, 'etkin'), /etkin bağlantısı var/);
  assert.equal(fresh.playerId, 'gecici');
  manager.rebind(fresh, 'kopuk');
  assert.equal(fresh.playerId, 'kopuk');
  assert.equal(manager.get('kopuk'), fresh);
  assert.equal(manager.get('gecici'), undefined);
  assert.equal(manager.size, 2);
  manager.remove(fresh);
  assert.throws(() => manager.rebind(fresh, 'baska'), /kapanmış/);
});