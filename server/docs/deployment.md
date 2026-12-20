# Denge — üretim dağıtımı: Caddy, HTTPS/WSS ve Docker (Aşama 6.2, 8.3.1)

Bu belge, Denge sunucusunu bir Linux sunucuda `wss://<alan-adı>/ws` adresiyle yayınlama
adımlarını anlatır. Yerel geliştirme yapılandırması (`compose.yaml`, TLS yok, yalnızca
loopback) değişmedi; ayrıntıları `docs/docker.md`'de.

## İki dağıtım biçimi

| | A) Tek proje | B) Merkezi Caddy |
| --- | --- | --- |
| Ne zaman | Sunucuda yalnızca Denge çalışıyor | Aynı sunucuda başka projeler de farklı alt alan adlarıyla yayınlanacak |
| 80/443'ü yayınlayan | `compose.prod.yaml`'daki Caddy | Sunucudaki tüm projeler için tek Caddy (`deploy/central-caddy/edge/` şablonu, sunucuda ör. `/opt/edge`) |
| Denge'nin backend ağı | Compose'un oluşturduğu `denge-prod_backend` | Önceden oluşturulan dış ağ `denge-backend` |
| Compose dosyaları | `compose.prod.yaml` | `compose.prod.yaml` + `deploy/central-caddy/compose.central.yaml` |
| Site kuralları | `deploy/caddy/denge-site.caddy` | Aynı dosya (merkezi Caddy depodan salt okunur bağlar) |

İki biçimde de Caddy arka uca **`denge-server:8080`** adıyla ulaşır. Bu ad sunucunun backend
ağındaki takma adıdır ve `compose.prod.yaml`'da tanımlıdır. Canlı sunucu
(`denge.melihugur.com`) **B** düzeniyle çalışır (bkz. [Canlı dağıtım](#canlı-dağıtım-aşama-8283)).

İki biçim aynı backend alt ağını (`172.30.42.0/24`) kullandığı için aynı sunucuda aynı anda
çalıştırılamaz.

## Mimari (A: tek proje)

```
İnternet ──80/443──▶ caddy ──(backend: internal ağ)──▶ denge-server:8080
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
| Sunucunun backend adı | `denge-server` (takma ad; servis adı `server` de çözülür ama Caddy onu kullanmaz) |
| Caddy'nin backend adresi | `172.30.42.2`: dinamik aralığın dışında, başka kapsayıcı alamaz |
| Sunucunun güvendiği vekil | `TRUSTED_PROXIES=172.30.42.2` (yalnızca bu adres) |
| Sertifika sağlayıcısı | Yalnızca Let's Encrypt (`cert_issuer acme`; Caddy'nin varsayılan ZeroSSL yedeği kapalı). A ve B'de aynı |
| Sertifika verileri | `denge-prod_caddy_data` birimi (`/data`): sertifikalar, özel anahtarlar, ACME hesabı |
| Kapsayıcı sertleştirme | İkisinde de salt okunur kök dosya sistemi, `cap_drop: ALL` (Caddy'ye yalnızca `NET_BIND_SERVICE`), `no-new-privileges`, bellek sınırı (Caddy 256M, sunucu 512M), günlük döndürme (10 MB × 3) |

### Caddy kuralları (`deploy/caddy/denge-site.caddy`)

- `/ws` ve `/health` → `denge-server:8080`; diğer tüm yollar `404` (arka uca hiç ulaşmaz).
- `header_up X-Real-IP {remote_host}`: istemcinin gönderdiği `X-Real-IP` (tek ya da çok
  satırlı) Caddy'nin gördüğü gerçek bağlantı IP'siyle **değiştirilir**.
- `stream_close_delay 5m`: Caddyfile yeniden yüklenirken açık oyun bağlantıları hemen kesilmez.
- Yanıt başlıkları: `Strict-Transport-Security: max-age=31536000` (alt alan adlarını kapsamaz),
  `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`; `Server` başlığı kaldırılır
  (yalnızca HTTPS sitesinde; 80 numaralı porttaki otomatik yönlendirme yanıtı `Server: Caddy`
  taşır, sürüm bilgisi içermez).
- Yalnızca HTTP/1.1 ve HTTP/2 kullanılır; UDP 443 yayınlanmadığı için HTTP/3 duyurulmaz.
- Erişim günlükleri kapalıdır (IP adresleri kişisel veridir). Gerekirse `log` yönergesiyle,
  KVKK/GDPR saklama kuralları düşünülerek açılabilir.
- Caddy yönetim API'si yalnızca kapsayıcının içinde (`localhost:2019`) dinler; yayınlanmaz.
- `/health` herkese açıktır ve yalnızca `{"status":"ok","protocolVersion":1}` döndürür. Dış
  izlemeyle sınırlamak isterseniz `remote_ip` eşleştiricisi eklenebilir.

## Merkezi Caddy düzeni (B)

```
İnternet ──80/443──▶ edge Caddy (tek; 80/443'ü yalnızca o yayınlar)
                      │  sites/denge.caddy   → import denge-site.caddy (Denge deposundan)
                      │  sites/<proje>.caddy → reverse_proxy <proje-adı>:<port>
                      │
                      ├─ 172.30.42.2 ──(denge-backend, internal)───▶ denge-server:8080
                      │                                               TRUSTED_PROXIES=172.30.42.2
                      └─ 172.30.43.2 ──(<proje>-backend, internal)─▶ <proje-adı>:<port>
```

### Proje başına izole ağ

- Her proje kendi `internal` Docker ağında çalışır. Bu ağdan internete çıkış yoktur ve
  projeler birbirinin ağına bağlanmaz. Yalnızca merkezi Caddy her proje ağına katılır.
- Proje ağını proje compose'u oluşturmaz: `docker network create --internal` ile bir kez
  oluşturulur. Hem proje compose'u hem edge compose'u onu `external: true` olarak kullanır.
  Böylece biri `down` edildiğinde ağ silinmeye çalışılmaz.
- Caddy her proje ağında **sabit** bir IP alır. Bu IP ağın dinamik aralığının (`--ip-range`)
  dışındadır, bu yüzden başka bir kapsayıcı o adresi alamaz. Proje sunucusu proxy
  başlıklarına (Denge: `X-Real-IP`) yalnızca bu adresten güvenir.
- Projeler hiçbir port yayınlamaz. Docker'ın yayınladığı portlar ufw'yi atladığı için
  dışarıya açık olan portları yalnızca bu kural belirler.

Ağ ve IP kaydı (çakışma olmasın diye sunucuda da tutulmalıdır, ör. `/opt/edge/README.md`):

| Ağ | Alt ağ | Dinamik aralık | Caddy IP | Proje |
| --- | --- | --- | --- | --- |
| `denge-backend` | `172.30.42.0/24` | `172.30.42.128/25` | `172.30.42.2` (= `TRUSTED_PROXIES`) | Denge |
| (sonraki) | ör. `172.30.43.0/24` | `172.30.43.128/25` | `172.30.43.2` | — |

### Benzersiz servis adları

Merkezi Caddy birden çok proje ağına bağlı olduğunda, bu ağların hepsindeki adları çözer.
İki projede de aynı ad (ör. `server`, `app`, `web`) varsa Docker yalnızca **birini** döndürür
ve diğer projenin trafiği sessizce yanlış arka uca gider.

Aşama 8.3.1'de yerelde ölçüldü: merkezi Caddy'ye, servis adı `server` olan ikinci bir proje ağı
bağlandı. O projenin kendi ağında `server` kendi kapsayıcısına (`172.30.43.128`) çözülürken,
Caddy'den bakınca aynı ad Denge'ye (`172.30.42.128`) çözüldü. Bu yüzden:

- Caddy her projeye projeye özgü bir takma adla ulaşır. Denge'de bu ad `denge-server`'dır
  (`compose.prod.yaml` → `networks.backend.aliases`).
- Yeni projelerin servislerine de benzersiz takma adlar verin (ör. `foo-app`) ve site
  dosyalarında yalnızca bu adları kullanın.

### Kurulum (B)

Ön koşullar aşağıdaki [Ön koşullar](#ön-koşullar) bölümüyle aynıdır. Komutlar sunucuda çalışır;
yollar örnektir.

```sh
# 1) Depo (Denge kaynakları; imaj sunucuda derlenir)
sudo git clone --branch main https://github.com/melihuur1/denge.git /opt/denge
sudo git -C /opt/denge rev-parse HEAD        # GitHub'daki main ile karşılaştırın

# 2) Denge'nin izole ağı (bir kez)
sudo docker network create --driver bridge --internal \
  --subnet 172.30.42.0/24 --ip-range 172.30.42.128/25 --gateway 172.30.42.1 denge-backend

# 3) Denge ortam dosyası (depo dışında, yalnızca root okur)
sudo install -d -m 700 /opt/denge-deploy
sudo install -m 600 /opt/denge/server/deploy/.env.example /opt/denge-deploy/.env
sudoedit /opt/denge-deploy/.env              # DENGE_DOMAIN, ACME_EMAIL

# 4) Denge sunucusu (Caddy'siz)
cd /opt/denge/server
DC="sudo docker compose -p denge-prod -f compose.prod.yaml -f deploy/central-caddy/compose.central.yaml --env-file /opt/denge-deploy/.env"
$DC config --quiet
$DC up -d --build
$DC ps                                       # yalnızca server, (healthy)

# 5) Merkezi Caddy (bir kez; sonraki projeler aynı Caddy'yi kullanır)
sudo install -d /opt/edge
sudo cp -r /opt/denge/server/deploy/central-caddy/edge/. /opt/edge/
sudoedit /opt/edge/.env                      # ACME_EMAIL=…, DENGE_DOMAIN=…  (chmod 600 önerilir)
cd /opt/edge && sudo docker compose config --quiet && sudo docker compose up -d
sudo docker compose -f /opt/edge/compose.yaml logs caddy | grep -i "certificate obtained"

# 6) Güvenlik duvarı (ufw kullanılıyorsa)
sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
```

Edge `.env` değişkenleri: `ACME_EMAIL`, `DENGE_DOMAIN` (zorunlu); `DENGE_SITE_DIR` (varsayılan
`/opt/denge/server/deploy/caddy`), `DENGE_BACKEND_NETWORK` (varsayılan `denge-backend`),
`DENGE_CADDY_IP` (varsayılan `172.30.42.2`; Denge `.env`'indeki değerle aynı olmalı).

- Edge şablonu, Denge'nin site kurallarını depodaki **dizini** bağlayarak okur (tek dosya
  değil). `git pull` dosyaları yeniden adlandırarak değiştirdiği için tek dosya bağlamak
  eski içeriği gösterirdi.
- Edge, Denge deposunun klonundan doğrudan çalıştırılmaz, ayrı bir dizine kopyalanır. Böylece
  Denge güncellemeleri diğer projelerin vekil ayarlarını değiştirmez.
- İlk denemede Let's Encrypt oran sınırlarına takılmamak için edge Caddyfile'ının genel bloğuna
  geçici olarak `acme_ca https://acme-staging-v02.api.letsencrypt.org/directory` eklenebilir.

### Yeni proje ekleme (B)

1. DNS: yeni alt alan adı için A kaydı (sunucunun IPv4 adresi). IPv6 yapılandırılmadıysa AAAA
   eklemeyin (bkz. [Ön koşullar](#ön-koşullar)).
2. Ağ: kayıttaki tabloya göre çakışmayan bir alt ağ seçin:
   `sudo docker network create --driver bridge --internal --subnet 172.30.43.0/24 --ip-range 172.30.43.128/25 --gateway 172.30.43.1 foo-backend`
3. Projenin compose dosyası bu ağı `external: true` olarak kullanır, **port yayınlamaz** ve
   servisine benzersiz bir takma ad verir (ör. `foo-app`).
4. `/opt/edge/compose.yaml`: `caddy.networks` altına `foo-backend: { ipv4_address: 172.30.43.2 }`,
   en alttaki `networks` altına `foo-backend: { external: true }`. Proje proxy başlıklarına
   güveniyorsa yalnızca `172.30.43.2`'ye güvensin.
5. `/opt/edge/caddy/sites/foo.caddy`: `foo.example.com { reverse_proxy foo-app:PORT }`.
6. `cd /opt/edge && sudo docker compose up -d`. Ağ eklendiği için Caddy kapsayıcısı yeniden
   oluşturulur; açık WSS bağlantıları kopar ve istemciler yeniden bağlanır. Yalnızca site dosyası
   değiştiyse kesintisiz yeniden yükleme yeterlidir (aşağıya bakın).

### Güncelleme (B)

```sh
cd /opt/denge/server
DC="sudo docker compose -p denge-prod -f compose.prod.yaml -f deploy/central-caddy/compose.central.yaml --env-file /opt/denge-deploy/.env"

sudo git -C /opt/denge rev-parse HEAD        # geri dönüş için not edin
sudo docker tag denge-server:prod denge-server:onceki
sudo git -C /opt/denge pull --ff-only
sudo git -C /opt/denge rev-parse HEAD        # GitHub'daki main ile karşılaştırın
$DC up -d --build                            # sunucu yeniden başlar: odalar kapanır
$DC ps                                       # (healthy) bekleyin

# denge-site.caddy değiştiyse merkezi Caddy'yi kesintisiz yeniden yükleyin:
sudo docker compose -f /opt/edge/compose.yaml exec caddy \
  caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

- `caddy reload` yeni yapılandırmayı önce doğrular. Geçersizse hata verir ve eski yapılandırma
  çalışmaya devam eder.
- Site kuralı yeni bir arka uç adı kullanıyorsa, önce sunucu kapsayıcısının o ada sahip
  olduğunu doğrulayın, sonra yeniden yükleyin:
  `sudo docker inspect denge-prod-server-1 --format '{{json .NetworkSettings.Networks}}'`
  (`DNSNames` içinde `denge-server` olmalı).
- Caddy sürümü: edge `compose.yaml`'da etiketi ve içerik özetini değiştirip `sudo docker compose up -d`.
  Caddy yeniden başlar; tüm projelerin açık bağlantıları kopar.

### Geri dönüş (B)

| Durum | Adımlar |
| --- | --- |
| Yeni Denge sürümü sorunlu | `sudo git -C /opt/denge checkout <önceki-hash>` → `sudo docker tag denge-server:onceki denge-server:prod` → `$DC up -d --no-build` → site kuralı değiştiyse `caddy reload`. Düzeltme `main`'e gelince `sudo git -C /opt/denge checkout main && sudo git -C /opt/denge pull --ff-only` ile normal güncellemeye dönün. |
| Edge yapılandırması sorunlu | Değişiklikten önce `sudo cp -a /opt/edge /opt/edge.yedek-$(date +%F)` alın. Geri almak için yedeği geri kopyalayın, ardından `caddy reload` (yalnızca site/Caddyfile) ya da `sudo docker compose up -d` (compose.yaml). |
| B'den A'ya dönüş (sunucuda yalnızca Denge kaldıysa) | `cd /opt/edge && sudo docker compose down` (birimleri silmez; `-v` kullanmayın) → `$DC down` → `sudo docker network rm denge-backend` (A aynı alt ağı kendi ağıyla kullanır) → `cd /opt/denge/server && sudo docker compose -p denge-prod -f compose.prod.yaml --env-file /opt/denge-deploy/.env up -d --build`. A'nın Caddy'si ayrı bir birim (`denge-prod_caddy_data`) kullandığı için sertifikayı yeniden alır. |

Sunucu yeniden başlatıldığında iki biçimde de kapsayıcılar `restart: unless-stopped` ile
kendiliğinden kalkar. Elle `stop` edilen kapsayıcı kalkmaz. Dış ağlar kalıcıdır.

## Dosyalar

| Dosya | Görev |
| --- | --- |
| `compose.prod.yaml` | Üretim yığını (proje adı `denge-prod`); A'da tek başına, B'de temel dosya |
| `deploy/caddy/Caddyfile` | A'nın Caddyfile'ı: ACME e-postası, protokoller, `{$DENGE_DOMAIN}` sitesi |
| `deploy/caddy/denge-site.caddy` | Site kuralları (A, B ve yerel testler aynı dosyayı kullanır) |
| `deploy/.env.example` | Sunucuda `.env` olarak kopyalanacak örnek |
| `deploy/central-caddy/compose.central.yaml` | B: paket Caddy'yi kapatır, backend'i dış `denge-backend` ağı yapar |
| `deploy/central-caddy/edge/` | B: merkezi Caddy şablonu (`compose.yaml`, `caddy/Caddyfile`, `caddy/sites/denge.caddy`) |
| `deploy/local-test/` | Yerel doğrulama katmanları ve test istemcisi (üretimde kullanılmaz) |

## Ön koşullar

1. Linux sunucu (x86_64 veya arm64), Docker Engine ve Compose eklentisi (`docker compose version`).
2. Alan adı: DNS **A** kaydı sunucunun genel IPv4 adresini göstermeli. Cloudflare kullanılıyorsa
   kayıt **DNS only** (proxy kapalı) olmalıdır; aksi hâlde Caddy istemcileri Cloudflare'in
   adreslerinden görür.
   **AAAA kaydı ekleyecekseniz:** Docker, IPv6 bağlantıları varsayılan olarak `docker-proxy`
   üzerinden IPv4 kapsayıcıya aktarır. Bu durumda Caddy tüm IPv6 istemcilerini edge ağının
   geçit adresinden görür ve bu istemciler tek hız kotasını paylaşır (güvenli ama ortak).
   Docker'da IPv6 yapılandırılana kadar yalnızca A kaydı önerilir.
3. Güvenlik duvarı: gelen `80/tcp`, `443/tcp` ve yönetim için SSH. Docker'ın yayınladığı
   portlar ufw'nin INPUT kurallarını atlar; burada yalnızca 80/443 yayınlandığı için bilinçli
   olarak açık olan portlar bunlardır.
4. Sunucuda 80 ve 443 portlarını başka bir süreç kullanmamalı.

## İlk kurulum (A)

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

Mobil uygulama: release derlemenin varsayılan adresi canlı sunucudur
(`wss://denge.melihugur.com/ws`, Aşama 8.5). Başka bir sunucu için
`--dart-define=DENGE_SERVER_URL=wss://oyun.example.com/ws` ile derlenir; release derleme
yalnızca `wss://` kabul eder.

## Güncelleme (A)

| Ne | Komut | Etki |
| --- | --- | --- |
| Sunucu kodu | Kaynakları kopyalayın, `docker compose -f compose.prod.yaml up -d --build server` | Sunucu yeniden başlar: aktif oyunlar `server_shutdown` ile biter, odalar silinir |
| Caddyfile | `docker compose -f compose.prod.yaml exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile` | Açık oyunlar sürer (yerelde doğrulandı); `stream_close_delay` sonrası kapanır |
| Caddy sürümü | `compose.prod.yaml`'da etiketi ve içerik özetini değiştirin (`docker buildx imagetools inspect caddy:<sürüm>-alpine`), `up -d caddy` | Caddy yeniden başlar; WSS bağlantıları kopar, istemciler yeniden bağlanır |
| Node tabanı | `Dockerfile` → `ARG NODE_VERSION`, `up -d --build server` | Sunucu güncellemesiyle aynı |

Geri dönüş (A): güncellemeden önce `docker tag denge-server:prod denge-server:onceki`. Sorun
çıkarsa önceki kaynakları geri kopyalayın, `docker tag denge-server:onceki denge-server:prod`
ve `docker compose -f compose.prod.yaml up -d --no-build`.

Odalar bellek içi olduğu için tek örnek çalışır; yatay ölçekleme yapılamaz. Güncellemeleri
oyuncu trafiğinin düşük olduğu saatlere planlayın.

## Yedekleme ve kalıcılık

- Caddy birimi sertifikaları, özel anahtarları ve ACME hesabını tutar: A'da
  `denge-prod_caddy_data`, B'de `edge_caddy_data`. **`docker compose down -v` kullanmayın**:
  birim silinirse sertifikalar yeniden alınır ve oran sınırlarına takılabilirsiniz.
- Yedek (özel anahtar içerir; güvenli saklayın):
  `docker run --rm -v denge-prod_caddy_data:/data:ro -v "$PWD":/yedek alpine tar czf /yedek/caddy_data.tgz -C /data .`
  (B'de birim adı `edge_caddy_data`.)
- B'de `/opt/edge` ve `/opt/denge-deploy/.env` de yedeklenmelidir (ikincisi gizli değer
  içerebilir).
- Oyun durumu bellek içidir; yedeklenecek başka veri yoktur.

## Sorun giderme

- **`required variable DENGE_DOMAIN is missing`:** `.env` yok veya eksik. B'de de
  `compose.prod.yaml` bu değişkenleri ister (Compose değişkenleri profil seçiminden önce
  yerleştirir).
- **`network denge-backend declared as external, but could not be found`:** B'de dış ağ
  oluşturulmamış: [Kurulum (B)](#kurulum-b), adım 2.
- **`Pool overlaps with other one` / `Address already in use`:** `172.30.42.0/24` başka bir ağla
  çakışıyor ya da A ile B aynı anda çalıştırılmaya çalışılıyor. `.env`'de `DENGE_BACKEND_SUBNET`,
  `DENGE_BACKEND_IP_RANGE` ve `DENGE_CADDY_IP` birlikte değiştirilmeli; Caddy IP'si alt ağın
  içinde ama dinamik aralığın dışında olmalı.
- **Sertifika alınamıyor:** DNS kaydını, 80/443 portlarının internetten erişilebilir olduğunu ve
  Caddy günlüklerini kontrol edin.
- **`502` (Caddy arka uca ulaşamıyor):** Caddy'nin içinden ad çözümünü deneyin:
  `docker exec <caddy-kapsayıcısı> nslookup denge-server`. Sunucu kapsayıcısı backend ağında
  olmalı ve `DNSNames` içinde `denge-server` bulunmalı.
- **Tüm oyuncular `429` alıyor:** sunucu günlüğünde "X-Real-IP başlığı gelmedi" uyarısı varsa
  Caddy IP'si ile `TRUSTED_PROXIES` uyuşmuyor. Karşılaştırmak için:
  `docker inspect denge-prod-caddy-1 --format '{{json .NetworkSettings.Networks}}'` (B'de
  `edge-caddy-1`).

## Yerel doğrulama

Üretim dosyaları değiştirilmeden, üzerine yerel bir katman uygulanır. Bu katman Caddy portlarını
yalnızca `127.0.0.1:28480/28443`'te yayınlar ve ACME yerine Caddy'nin yerel CA'sını kullanır.
Test kök sertifikası yalnızca test istemcisine `--ca` ile verilir; TLS doğrulaması hiçbir yerde
kapatılmaz; sistem güven deposu ve hosts dosyası değişmez. A ve B aynı alt ağı ve portları
kullandığı için sırayla çalıştırılır.

A (tek proje):

```sh
C="docker compose -p denge-localtest -f compose.prod.yaml -f deploy/local-test/compose.localtest.yaml --env-file deploy/local-test/localtest.env"
$C up -d --build
mkdir -p deploy/local-test/out
docker cp denge-localtest-caddy-1:/data/caddy/pki/authorities/local/root.crt deploy/local-test/out/caddy-local-root.crt
node deploy/local-test/check-stack.mjs --ca deploy/local-test/out/caddy-local-root.crt \
  --connect 127.0.0.1 --https-port 28443 --http-port 28480 --scenarios tls,game,spoof
$C down -v
```

B (merkezi Caddy; edge şablonu + `deploy/local-test/compose.edge-localtest.yaml`):

```sh
E=deploy/local-test/localtest.env
docker network create --driver bridge --internal --subnet 172.30.42.0/24 \
  --ip-range 172.30.42.128/25 --gateway 172.30.42.1 denge-localtest-backend
D="docker compose -p denge-central-localtest -f compose.prod.yaml -f deploy/central-caddy/compose.central.yaml --env-file $E"
X="docker compose -p denge-edge-localtest -f deploy/central-caddy/edge/compose.yaml -f deploy/local-test/compose.edge-localtest.yaml --env-file $E"
$D up -d --build && $X up -d
mkdir -p deploy/local-test/out
docker cp denge-edge-localtest-caddy-1:/data/caddy/pki/authorities/local/root.crt deploy/local-test/out/caddy-edge-local-root.crt
node deploy/local-test/check-stack.mjs --ca deploy/local-test/out/caddy-edge-local-root.crt \
  --connect 127.0.0.1 --https-port 28443 --http-port 28480 --scenarios tls,game,spoof
$X down -v && $D down && docker network rm denge-localtest-backend
```

Farklı IP'li istemci ve doğrudan erişim denemeleri, edge/public veya backend ağına bağlanan
kapsayıcılarda aynı betikle yapılır (`own-burst`, `direct-blocked`, `direct-spoof`;
`--direct-host` varsayılanı `denge-server`).

Aşama 8.3.1 sonuçları (Docker Desktop, Windows), iki biçimde de:

- `tls,game,spoof` senaryoları tümüyle geçti: ~30 Hz snapshot; sahte başlıklara rağmen bu
  istemci için 30 bağlantıdan sonra `429`.
- Başka IP'li bir istemci, Caddy üzerinden kendi 30 bağlantılık kotasını aldı.
- Dış ağdan `denge-server` adı çözülmedi, IP ile ulaşılamadı.
- Backend ağı içinden Caddy'siz gönderilen sahte `X-Real-IP`'ye güvenilmedi.

B'de ayrıca:

- Arka ucun internete çıkışı yoktu (`ENETUNREACH`).
- Caddy'nin `.2` adresi başka kapsayıcıya verilmedi.
- İkinci bir proje ağı (`server` adlı servisle) bağlıyken Denge oyun akışı değişmeden çalıştı
  (bkz. [Benzersiz servis adları](#benzersiz-servis-adları)).

## Canlı dağıtım (Aşama 8.2/8.3)

| | |
| --- | --- |
| Sağlık | https://denge.melihugur.com/health |
| Oyun WebSocket'i | `wss://denge.melihugur.com/ws` |
| Düzen | B (merkezi Caddy), Ubuntu 24.04, Docker Engine 29.10 / Compose 5.8 |
| DNS | Yalnızca A kaydı (Cloudflare, DNS only); AAAA yok |
| Sertifika | Let's Encrypt (HTTP-01), Caddy tarafından otomatik yönetilir; yalnızca Let's Encrypt kullanılır |

16 Aralık 2026'da canlı sunucuda, internet üzerinden gerçek istemcilerle doğrulandı:

- HTTPS `/health`; sertifika zinciri üç bağımsız istemcide doğrulandı.
- HTTP → HTTPS `308` yönlendirmesi. Yalnızca TLS 1.2/1.3 kabul ediliyor; başka alt alan adı
  ya da çıplak IP için sertifika verilmiyor.
- İki istemciyle tam oyun akışı (~30 Hz).
- Resume token ile yeniden bağlanma ve 30 sn bekleme süresinin dolması.
- Sahte IP başlıkları: kota gerçek istemci IP'sine göre işledi; iki farklı kaynak IP ile
  doğrulandı.
- Dışarıdan yalnızca 22, 80 ve 443 portlarına erişilebiliyor.
- Sunucu yeniden başlatıldığında iki kapsayıcı kendiliğinden kalktı; sertifika yeniden
  alınmadı.

İlk kurulumda (Aşama 8.2/8.3) merkezi Caddy'nin Denge katmanı sunucuda elle yazılmıştı. Bu
katman `deploy/central-caddy/compose.central.yaml`'ın eşdeğeriydi ve `denge-server` takma adını
kendisi ekliyordu; site kuralı ise o sırada `server:8080` idi. Takma ad artık
`compose.prod.yaml`'da olduğu için iki katman birlikte de çakışmasız birleşir (yerelde
`docker compose config` ile doğrulandı). Bu yüzden sunucu, arka uç yeniden başlatılmadan
depodaki katmana geçirilebilir; site kuralı ise yalnızca `caddy reload` ile güncellenir.

Mobil uygulamanın canlı bağlantısı önce emülatörde doğrulandı: Aşama 8.5'te test
derlemesiyle, Aşama 8.6'da üretim imzalı APK ile. Aşama 8.7'de (21 Aralık 2026) üretim
imzalı APK iki fiziksel telefonda canlı sunucuda birbirine karşı oynandı. Telefonlardan biri
mobil veriyle, diğeri Wi-Fi ile bağlıydı. İki ağda da oyun ortasında yeniden bağlanma aynı
turla sürdü. Ayrıntılar kök README'nin "Physical device testing" bölümünde.

**Henüz yapılmadı (Aşama 8.8 itibarıyla):**
- İki ayrı kişiyle oynanabilirlik testi (Aşama 8.7'de iki telefonu tek kişi tuttu).
- Android 7–12 fiziksel cihaz testi (gerçek cihazda yalnızca Android 13 ve 16 denendi).
- Dosyadan APK kurulumu (bilinmeyen kaynak izni, Play Protect); test telefonlarına
  `adb install` ile kuruldu.
- Mağaza (Google Play) yayını. Üretim imzalı APK yalnızca GitHub Release
  [v1.0.0](https://github.com/melihuur1/denge/releases/tag/v1.0.0) olarak yayımlandı.
