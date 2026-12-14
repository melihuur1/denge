# Denge — üretim dağıtımı: Caddy, HTTPS/WSS ve Docker (Aşama 6.2)

Bu belge, Denge sunucusunu bir Linux sunucuda `wss://<alan-adı>/ws` adresiyle yayınlama
adımlarını anlatır. Yerel geliştirme yapılandırması (`compose.yaml`, TLS yok, yalnızca
loopback) değişmedi; ayrıntıları `docs/docker.md`'de.

## Mimari

```
İnternet ──80/443──▶ caddy ──(backend: internal ağ)──▶ server:8080
                    │  TLS (Let's Encrypt), HTTP→HTTPS 308       │  portu yayınlanmaz
                    │  yalnızca /ws ve /health → arka uç          │  dışarı çıkışı yok
                    │  X-Real-IP = gerçek bağlantı IP'si          │  TRUSTED_PROXIES = Caddy'nin sabit IP'si
                    edge ağı + backend'de sabit 172.30.42.2
```

| Öğe | Değer |
| --- | --- |
| Caddy imajı | `caddy:2.11.9-alpine@sha256:003a9780…` (resmi; sürüm ve içerik özeti sabit) |
| Yayınlanan portlar | Yalnızca Caddy: `80/tcp` (ACME ve HTTPS'e yönlendirme), `443/tcp` |
| `backend` ağı | `internal: true`, `172.30.42.0/24`; dinamik adresler yalnızca `172.30.42.128/25`'ten |
| Caddy'nin backend adresi | `172.30.42.2`: dinamik aralığın dışında, başka kapsayıcı alamaz |
| Sunucunun güvendiği vekil | `TRUSTED_PROXIES=172.30.42.2` (yalnızca bu adres) |
| Sertifika verileri | `denge-prod_caddy_data` birimi (`/data`): sertifikalar, özel anahtarlar, ACME hesabı |
| Kapsayıcı sertleştirme | İkisinde de salt okunur kök dosya sistemi, `cap_drop: ALL` (Caddy'ye yalnızca `NET_BIND_SERVICE`), `no-new-privileges`, bellek sınırı (Caddy 256M, sunucu 512M), günlük döndürme (10 MB × 3) |

### Caddy kuralları (`deploy/caddy/denge-site.caddy`)

- `/ws` ve `/health` → `server:8080`; diğer tüm yollar `404` (arka uca hiç ulaşmaz).
- `header_up X-Real-IP {remote_host}`: istemcinin gönderdiği `X-Real-IP` (tek ya da çok
  satırlı) Caddy'nin gördüğü gerçek bağlantı IP'siyle **değiştirilir**.
- `stream_close_delay 5m`: Caddyfile yeniden yüklenirken açık oyun bağlantıları hemen kesilmez.
- Yanıt başlıkları: `Strict-Transport-Security: max-age=31536000` (alt alan adlarını kapsamaz),
  `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`; `Server` başlığı kaldırılır.
- Yalnızca HTTP/1.1 ve HTTP/2 kullanılır; UDP 443 yayınlanmadığı için HTTP/3 duyurulmaz.
- Erişim günlükleri kapalıdır (IP adresleri kişisel veridir). Gerekirse `log` yönergesiyle,
  KVKK/GDPR saklama kuralları düşünülerek açılabilir.
- Caddy yönetim API'si yalnızca kapsayıcının içinde (`localhost:2019`) dinler; yayınlanmaz.
- `/health` herkese açıktır ve yalnızca `{"status":"ok","protocolVersion":1}` döndürür. Dış
  izlemeyle sınırlamak isterseniz `remote_ip` eşleştiricisi eklenebilir.

## Dosyalar

| Dosya | Görev |
| --- | --- |
| `compose.prod.yaml` | Üretim yığını (proje adı `denge-prod`) |
| `deploy/caddy/Caddyfile` | Üretim Caddyfile'ı: ACME e-postası, protokoller, `{$DENGE_DOMAIN}` sitesi |
| `deploy/caddy/denge-site.caddy` | Site kuralları (üretim ve yerel test aynı dosyayı kullanır) |
| `deploy/.env.example` | Sunucuda `.env` olarak kopyalanacak örnek |
| `deploy/local-test/` | Yerel doğrulama katmanı ve test istemcisi (üretimde kullanılmaz) |

## Ön koşullar

1. Linux sunucu (x86_64 veya arm64), Docker Engine ve Compose eklentisi (`docker compose version`).
2. Alan adı: DNS **A** kaydı sunucunun genel IPv4 adresini göstermeli.
   **AAAA kaydı ekleyecekseniz:** Docker, IPv6 bağlantıları varsayılan olarak `docker-proxy`
   üzerinden IPv4 kapsayıcıya aktarır. Bu durumda Caddy tüm IPv6 istemcilerini edge ağının
   geçit adresinden görür ve bu istemciler tek hız kotasını paylaşır (güvenli ama ortak).
   Docker'da IPv6 yapılandırılana kadar yalnızca A kaydı önerilir.
3. Güvenlik duvarı: gelen `80/tcp`, `443/tcp` ve yönetim için SSH. Bu aşamada hiçbir güvenlik
   duvarı ayarı değiştirilmedi. Not: Docker'ın yayınladığı portlar ufw'nin INPUT kurallarını
   atlar; burada yalnızca 80/443 yayınlandığı için bilinçli olarak açık olan portlar bunlardır.
4. Sunucuda 80 ve 443 portlarını başka bir süreç kullanmamalı.

## İlk kurulum

```sh
# 1) Kaynakları kopyalayın (node_modules ve dist gerekmez; imaj kendi içinde derlenir)
rsync -a --exclude node_modules --exclude dist --exclude deploy/local-test/out \
  server/ kullanici@sunucu:/opt/denge/server/

# 2) Ortam dosyası
cd /opt/denge/server
cp deploy/.env.example .env
chmod 600 .env
#    .env içinde DENGE_DOMAIN ve ACME_EMAIL değerlerini doldurun

# 3) Yapılandırmayı doğrulayın (eksik değişken varsa açıklayıcı hata verir)
docker compose -f compose.prod.yaml config --quiet

# 4) Başlatın
docker compose -f compose.prod.yaml up -d --build
docker compose -f compose.prod.yaml ps          # server: (healthy), caddy: Up
docker compose -f compose.prod.yaml logs caddy | grep -i "certificate obtained"
```

İlk denemede Let's Encrypt oran sınırlarına takılmamak için Caddyfile'ın genel bloğuna geçici
olarak `acme_ca https://acme-staging-v02.api.letsencrypt.org/directory` eklenebilir. Deneme
bitince bu satır kaldırılır ve Caddyfile yeniden yüklenir (aşağıya bakın).

## Doğrulama

```sh
curl -sS https://oyun.example.com/health                       # {"status":"ok","protocolVersion":1}
curl -sS -o /dev/null -w '%{http_code}\n' http://oyun.example.com/health   # 308
curl -sS -o /dev/null -w '%{http_code}\n' https://oyun.example.com/        # 404
```

WSS oyun akışı (geliştirme makinesinde `server/` içinde, `npm ci` sonrası; genel CA kullanıldığı
için `--ca` verilmez):

```sh
node deploy/local-test/check-stack.mjs --domain oyun.example.com --connect oyun.example.com \
  --https-port 443 --scenarios game
```

Mobil uygulama: `--dart-define=DENGE_SERVER_URL=wss://oyun.example.com/ws` ile derlenir.
Uygulama `wss://` adresini zaten kabul ediyor; bu aşamada mobil kod değişmedi.

## Güncelleme

| Ne | Komut | Etki |
| --- | --- | --- |
| Sunucu kodu | Kaynakları kopyalayın, `docker compose -f compose.prod.yaml up -d --build server` | Sunucu yeniden başlar: aktif oyunlar `server_shutdown` ile biter, odalar silinir |
| Caddyfile | `docker compose -f compose.prod.yaml exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile` | Açık oyunlar sürer (yerelde doğrulandı); `stream_close_delay` sonrası kapanır |
| Caddy sürümü | `compose.prod.yaml`'da etiketi ve içerik özetini değiştirin (`docker buildx imagetools inspect caddy:<sürüm>-alpine`), `up -d caddy` | Caddy yeniden başlar; WSS bağlantıları kopar, istemciler yeniden bağlanır |
| Node tabanı | `Dockerfile` → `ARG NODE_VERSION`, `up -d --build server` | Sunucu güncellemesiyle aynı |

Odalar bellek içi olduğu için tek örnek çalışır; yatay ölçekleme yapılamaz. Güncellemeleri
oyuncu trafiğinin düşük olduğu saatlere planlayın.

## Yedekleme ve kalıcılık

- `denge-prod_caddy_data` sertifikaları, özel anahtarları ve ACME hesabını tutar.
  **`docker compose down -v` kullanmayın**: birim silinirse sertifikalar yeniden alınır ve
  oran sınırlarına takılabilirsiniz.
- Yedek (özel anahtar içerir; güvenli saklayın):
  `docker run --rm -v denge-prod_caddy_data:/data:ro -v "$PWD":/yedek alpine tar czf /yedek/caddy_data.tgz -C /data .`
- Oyun durumu bellek içidir; yedeklenecek başka veri yoktur.

## Sorun giderme

- **`required variable DENGE_DOMAIN is missing`:** `.env` yok veya eksik.
- **`Pool overlaps with other one` / `Address already in use`:** `172.30.42.0/24` başka bir ağla
  çakışıyor. `.env`'de `DENGE_BACKEND_SUBNET`, `DENGE_BACKEND_IP_RANGE` ve `DENGE_CADDY_IP`
  birlikte değiştirilmeli; Caddy IP'si alt ağın içinde ama dinamik aralığın dışında olmalı.
- **Sertifika alınamıyor:** DNS kaydını, 80/443 portlarının internetten erişilebilir olduğunu ve
  `docker compose -f compose.prod.yaml logs caddy` çıktısını kontrol edin.
- **Tüm oyuncular `429` alıyor:** sunucu günlüğünde "X-Real-IP başlığı gelmedi" uyarısı varsa
  Caddy IP'si ile `TRUSTED_PROXIES` uyuşmuyor. Karşılaştırmak için:
  `docker inspect denge-prod-caddy-1 --format '{{json .NetworkSettings.Networks}}'`.

## Yerel doğrulama (Aşama 6.2'de yapılan)

Üretim dosyaları değiştirilmeden, üzerine yerel bir katman uygulanır. Bu katman Caddy portlarını
yalnızca `127.0.0.1:28480/28443`'te yayınlar ve ACME yerine Caddy'nin yerel CA'sını kullanır.
Test kök sertifikası yalnızca test istemcisine `--ca` ile verilir; TLS doğrulaması hiçbir yerde
kapatılmaz; sistem güven deposu ve hosts dosyası değişmez.

```sh
C="docker compose -p denge-localtest -f compose.prod.yaml -f deploy/local-test/compose.localtest.yaml --env-file deploy/local-test/localtest.env"
$C up -d --build
mkdir -p deploy/local-test/out
docker cp denge-localtest-caddy-1:/data/caddy/pki/authorities/local/root.crt deploy/local-test/out/caddy-local-root.crt
node deploy/local-test/check-stack.mjs --ca deploy/local-test/out/caddy-local-root.crt \
  --connect 127.0.0.1 --https-port 28443 --http-port 28480 --scenarios tls,game,spoof
# Farklı IP'li istemci ve doğrudan erişim denemeleri: edge veya backend ağına bağlanan
# node:26.13.0-alpine kapsayıcılarında aynı betik (own-burst, direct-blocked, direct-spoof).
$C down -v
```

Gerçek Let's Encrypt, gerçek alan adı ve gerçek Linux sunucusu bu aşamada **denenmedi**. ACME
yapılandırması yalnızca `caddy validate` ve `caddy adapt` ile doğrulandı.
