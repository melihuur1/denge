// Sunucu yapılandırması — Aşama 3.1.

import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ConfigError, DEFAULT_SERVER_CONFIG, loadServerConfig, resolveServerConfig } from '../../src/network/config.js';

test('varsayılanlar: 127.0.0.1:8080/ws ve önerilen güvenlik sınırları', () => {
  const c = loadServerConfig({});
  assert.equal(c.host, '127.0.0.1');
  assert.equal(c.port, 8080);
  assert.equal(c.path, '/ws');
  assert.deepEqual(c.allowedOrigins, []);
  assert.equal(c.maxMessageBytes, 8192);
  assert.equal(c.maxConnections, 250);
  assert.equal(c.messagesPerSecond, 20);
  assert.equal(c.roomActionLimit, 5);
  assert.equal(c.roomActionWindowMs, 10_000);
  // Aşama 3.4A: 30 sn → 10 sn; Aşama 4.4: 10 sn → 4 sn (fiziksel testte sessiz kopma ~13 sn'de fark edilmişti).
  assert.equal(c.heartbeatIntervalMs, 4_000);
  // Aşama 4.4'te korunanlar: yeniden bağlanma süresi, yoklama ve girdi zaman aşımı.
  assert.equal(c.reconnectGraceMs, 30_000);
  assert.equal(c.resumeProbeTimeoutMs, 3_000);
  assert.equal(c.inputTimeoutMs, 300);
  assert.deepEqual(c, resolveServerConfig());
  assert.ok(Object.isFrozen(c) && Object.isFrozen(DEFAULT_SERVER_CONFIG));
});

test('HOST, PORT ve ALLOWED_ORIGINS ortam değişkenleri', () => {
  const c = loadServerConfig({ HOST: ' localhost ', PORT: '0', ALLOWED_ORIGINS: 'https://A.example, http://b.example:3000 ,' });
  assert.equal(c.host, 'localhost');
  assert.equal(c.port, 0);
  assert.deepEqual(c.allowedOrigins, ['https://a.example', 'http://b.example:3000']);
  assert.equal(loadServerConfig({ HOST: '::1', PORT: '65535' }).port, 65535);
});

test('geçersiz yapılandırmalar açıklayıcı ConfigError üretir', () => {
  const cases: ReadonlyArray<[Record<string, string>, RegExp]> = [
    [{ PORT: 'abc' }, /PORT 0–65535 arasında bir tam sayı olmalı: "abc"/],
    [{ PORT: '-1' }, /PORT/],
    [{ PORT: '70000' }, /port 0–65535/],
    [{ PORT: '80.5' }, /PORT/],
    [{ HOST: 'bad host' }, /host geçerli bir IP adresi veya ana makine adı olmalı/],
    [{ HOST: 'http://x' }, /host/],
    [{ ALLOWED_ORIGINS: 'example.com' }, /allowedOrigins/],
    [{ ALLOWED_ORIGINS: 'https://ok.example/path' }, /allowedOrigins/],
  ];
  for (const [env, message] of cases) {
    assert.throws(() => loadServerConfig(env), (error: unknown) => {
      assert.ok(error instanceof ConfigError, String(error));
      assert.match(error.message, message);
      return true;
    }, JSON.stringify(env));
  }
  assert.throws(() => resolveServerConfig({ maxConnections: 0 }), /maxConnections pozitif bir tam sayı olmalı/);
  assert.throws(() => resolveServerConfig({ heartbeatIntervalMs: 1.5 }), /heartbeatIntervalMs/);
  assert.throws(() => resolveServerConfig({ path: 'ws' }), /path/);
});

test('TRUSTED_PROXIES: varsayılan boş; tam IP listesi kanonik, tekrarsız ve dondurulmuş', () => {
  assert.deepEqual(loadServerConfig({}).trustedProxies, []);
  assert.deepEqual(loadServerConfig({ TRUSTED_PROXIES: '' }).trustedProxies, []);
  assert.deepEqual(loadServerConfig({ TRUSTED_PROXIES: ' , ' }).trustedProxies, []);
  const c = loadServerConfig({ TRUSTED_PROXIES: ' 172.23.0.1 , ::FFFF:172.23.0.1, 0:0:0:0:0:0:0:1,2001:DB8::10 ,' });
  assert.deepEqual(c.trustedProxies, ['172.23.0.1', '::1', '2001:db8::10']);
  assert.ok(Object.isFrozen(c.trustedProxies));
  // Diğer sınırlar değişmez (Aşama 6.1 hız sınırlarını gevşetmez).
  const d = DEFAULT_SERVER_CONFIG;
  assert.equal(c.ipConnectionLimit, d.ipConnectionLimit);
  assert.equal(c.ipRoomActionLimit, d.ipRoomActionLimit);
  assert.deepEqual({ ...c, trustedProxies: [] }, { ...loadServerConfig({}), trustedProxies: [] });
});

test('TRUSTED_PROXIES: CIDR, port, ana makine adı, bölge kimliği ve belirsiz adres reddedilir', () => {
  for (const value of ['10.0.0.0/8', '172.23.0.1:8080', '[::1]', 'proxy.local', 'fe80::1%eth0', '0.0.0.0', '::', '*', '172.23.0.1 172.23.0.2']) {
    assert.throws(() => loadServerConfig({ TRUSTED_PROXIES: value }), (error: unknown) => {
      assert.ok(error instanceof ConfigError, String(error));
      assert.match(error.message, /trustedProxies yalnızca tam IPv4\/IPv6 adreslerinden oluşmalı/);
      return true;
    }, value);
  }
  assert.throws(() => resolveServerConfig({ trustedProxies: '10.0.0.1' as unknown as string[] }), /trustedProxies bir IP adresi listesi olmalı/);
  assert.throws(() => resolveServerConfig({ trustedProxies: [7 as unknown as string] }), /trustedProxies/);
});
