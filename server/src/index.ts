// Sunucu giriş noktası: `npm run build` sonrasında `npm start`.
// Yapılandırma: HOST (varsayılan 127.0.0.1), PORT (varsayılan 8080),
// ALLOWED_ORIGINS (virgülle ayrılmış; varsayılan boş), TRUSTED_PROXIES (virgülle
// ayrılmış tam IP'ler; varsayılan boş = X-Real-IP okunmaz; bkz. docs/docker.md).

import { ConfigError, loadServerConfig } from './network/config.js';
import { DengeServer } from './network/webSocketServer.js';

let config;
try {
  config = loadServerConfig(process.env);
} catch (error) {
  if (error instanceof ConfigError) {
    console.error(`Yapılandırma hatası: ${error.message}`);
    process.exit(1);
  }
  throw error;
}

const server = new DengeServer(config);
const address = await server.start();
console.log(`Denge lobi sunucusu dinliyor: ${address.url} (sağlık: ${address.healthUrl})`);

let stopping = false;
const shutdown = (signal: string): void => {
  if (stopping) return;
  stopping = true;
  console.log(`${signal} alındı; sunucu durduruluyor…`);
  server.stop().then(
    () => process.exit(0),
    (error: unknown) => {
      console.error('Durdurma hatası:', error);
      process.exit(1);
    },
  );
};
process.once('SIGINT', () => shutdown('SIGINT'));
process.once('SIGTERM', () => shutdown('SIGTERM'));
