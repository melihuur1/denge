# syntax=docker/dockerfile:1
#
# Denge oyun sunucusu — çok aşamalı imaj (Aşama 6.0).
#
#   docker build -t denge-server:local .          # çalışma zamanı imajı
#   docker build --target test .                  # backend testleri Linux'ta
#   docker compose up -d --build                  # bkz. compose.yaml, docs/docker.md
#
# Yapılandırma ortam değişkenleriyle (src/network/config.ts): HOST, PORT,
# ALLOWED_ORIGINS, TRUSTED_PROXIES (Aşama 6.1; varsayılan boş, bkz. docs/docker.md).
# Kapsayıcıda HOST=0.0.0.0 olmalıdır; aksi hâlde sunucu
# yalnızca kapsayıcının kendi loopback adresini dinler ve dışarıdan erişilemez.
# Oda ve oyun durumu bellek içidir: yeniden başlatma tüm odaları siler.

ARG NODE_VERSION=26.13.0

# --- 1) Derleme: tüm bağımlılıklar (TypeScript dahil) lockfile'dan -------------
FROM node:${NODE_VERSION}-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY tsconfig.json ./
COPY src ./src
COPY test ./test
COPY levels ./levels
RUN npm run build

# --- 2) İsteğe bağlı: testler (varsayılan derlemede çalışmaz) -----------------
FROM build AS test
RUN node --test "dist/test/**/*.test.js"

# --- 3) Yalnızca üretim bağımlılıkları (ws) -----------------------------------
FROM node:${NODE_VERSION}-alpine AS prod-deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
 && npm cache clean --force

# --- 4) Çalışma zamanı ----------------------------------------------------------
FROM node:${NODE_VERSION}-alpine AS runtime
ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=8080
WORKDIR /app
# Dosyalar root'a ait ve salt okunur kalır; süreç ayrıcalıksız "node" (uid 1000) kullanıcısıyla çalışır.
# package.json gerekli: "type": "module" ve bölüm dizinini bulan serverRoot() araması.
COPY package.json ./
COPY --from=prod-deps /app/node_modules ./node_modules
COPY --from=build /app/dist/src ./dist/src
COPY levels ./levels
COPY docker/healthcheck.mjs ./docker/healthcheck.mjs
USER node
EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=5s --start-period=10s --retries=3 \
  CMD ["node", "docker/healthcheck.mjs"]
# npm yerine doğrudan node: SIGTERM/SIGINT sunucunun kendi kontrollü kapanışına ulaşır.
CMD ["node", "dist/src/index.js"]
