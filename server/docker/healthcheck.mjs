// Docker HEALTHCHECK (Aşama 6.0): kapsayıcı içinden GET /health.
// 200 ve {"status":"ok"} → çıkış 0; zaman aşımı, bağlantı hatası veya başka yanıt → 1.
// Sunucuyla aynı HOST/PORT ortam değişkenlerini okur; HOST tüm arayüzleri
// dinliyorsa (0.0.0.0 / ::) loopback üzerinden sorar. Ek paket gerektirmez.

const port = (process.env.PORT ?? '').trim() || '8080';
const host = (process.env.HOST ?? '').trim();
const target =
  host === '' || host === '0.0.0.0' || host === '::'
    ? '127.0.0.1'
    : host.includes(':')
      ? `[${host}]`
      : host;

try {
  const response = await fetch(`http://${target}:${port}/health`, {
    signal: AbortSignal.timeout(2000),
  });
  const body = await response.json();
  process.exit(response.status === 200 && body?.status === 'ok' ? 0 : 1);
} catch {
  process.exit(1);
}
