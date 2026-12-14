# Denge sunucusu — Docker (Aşama 6.0)

Sunucu tek bir Linux kapsayıcısında çalışır. Oda ve oyun durumu **bellek içidir**
(PostgreSQL/Redis yok): kapsayıcı yeniden başlarsa tüm odalar ve yeniden bağlanma
token'ları silinir.

## Dosyalar

| Dosya | Görev |
| --- | --- |
| `Dockerfile` | Çok aşamalı imaj: `build` (npm ci + tsc), `test` (isteğe bağlı), `prod-deps` (npm ci --omit=dev), `runtime` |
| `.dockerignore` | İzin listesi: yalnızca `package*.json`, `tsconfig.json`, `src/`, `test/`, `levels/`, `docker/healthcheck.mjs` gönderilir |
| `compose.yaml` | Tek servis; port yalnızca `127.0.0.1`'de yayınlanır |
| `docker/healthcheck.mjs` | `HEALTHCHECK`: kapsayıcı içinden `GET /health` (ek paket yok) |

## Kullanım

```sh
docker compose up -d --build          # ws://127.0.0.1:18080/ws  ·  http://127.0.0.1:18080/health
docker compose ps                     # STATUS: Up … (healthy)
docker compose logs -f
docker compose down                   # SIGTERM → kontrollü kapanış

docker build --target test .          # 419 backend testini Linux kapsayıcısında çalıştırır
```

Ana makine portu `DENGE_HOST_PORT` ile değişir (varsayılan 18080). Windows, Hyper-V/WSL için
port aralıklarını her açılışta farklı ayırabilir; `bind: An attempt was made to access a socket
in a way forbidden by its access permissions` hatasında `netsh interface ipv4 show
excludedportrange protocol=tcp` ile kontrol edip boş bir port seçin
(`DENGE_HOST_PORT=28080 docker compose up -d`).

Emülatörden: `ws://10.0.2.2:<DENGE_HOST_PORT>/ws`. Port yalnızca loopback'te yayınlandığı
için aynı Wi-Fi'daki fiziksel telefon bu kapsayıcıya **erişemez** (bilinçli).

## Yapılandırma

Sunucu yine yalnızca ortam değişkenlerini okur (`src/network/config.ts`):

| Değişken | İmaj varsayılanı | Not |
| --- | --- | --- |
| `HOST` | `0.0.0.0` | Kapsayıcıda tüm arayüzler olmalı. `127.0.0.1` verilirse sunucu sağlıklı görünür ama dışarıdan erişilemez (sağlık kontrolü kapsayıcı içinden yapılır). |
| `PORT` | `8080` | Kapsayıcı içi port; sağlık kontrolü aynı değeri kullanır. Değiştirilirse yayın eşlemesi de değişmeli. |
| `ALLOWED_ORIGINS` | boş | Yalnızca tarayıcı istemcileri için; mobil uygulama Origin göndermez. |
| `TRUSTED_PROXIES` | boş | Aşama 6.1: güvenilen ters vekilin tam IP'leri (virgülle). Boşken IP başlıkları hiç okunmaz. Aşağıdaki bölüme bakın. |
| `NODE_ENV` | `production` | Sunucu kodu okumaz; araçlar için. |

Geçersiz değer (ör. `PORT=abc`) kapsayıcıyı `Yapılandırma hatası: …` ile çıkış kodu 1'de durdurur.

## Çalışma zamanı imajı

- Taban `node:26.13.0-alpine` (yerel Node sürümüyle aynı). İçerik: `package.json`,
  `node_modules/ws`, `dist/src` (+ kaynak haritaları), `levels/*.json`, `docker/healthcheck.mjs`.
  TypeScript, testler, `tools/`, `docs/` imajda yoktur.
- Süreç `node` kullanıcısıyla (uid 1000) çalışır; uygulama dosyaları root'a aittir ve salt okunurdur.
- `compose.yaml` ek olarak: `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges`.
- PID 1 doğrudan `node` (npm yok): `SIGTERM`/`SIGINT` sunucunun kendi kapanışını çalıştırır.
  Aktif oyunlara `game_aborted (server_shutdown)` gider, bağlantılar `1001` ile kapanır, çıkış kodu 0.
- `restart: unless-stopped` yalnızca süreç **çıkarsa** yeniden başlatır; Docker `unhealthy`
  kapsayıcıyı kendiliğinden yeniden başlatmaz (dış izleme gerekir).
- npm/npx taban imaj katmanlarında durur ama çalışma zamanında kullanılmaz.

## Ters vekil (reverse proxy) ve `TRUSTED_PROXIES` (Aşama 6.1)

IP'ye bağlı iki sınır vardır (değerleri Aşama 6.1'de değişmedi):

| Sınır | Varsayılan | Aşılınca |
| --- | --- | --- |
| Yeni WebSocket bağlantısı | uzak IP başına 60 sn'de 30 | yükseltme `429` |
| Oda kurma + katılma + `resume_room` | uzak IP başına 10 sn'de 20 | `RATE_LIMITED` |

Bağlantı başına sınırlar (mesaj kovaları, 10 sn'de 5 oda işlemi) ve toplam 250 bağlantı
sınırı IP'den bağımsızdır.

**Sorun (Aşama 6.0 gözlemi):** vekil arkasında sunucu tüm oyuncuları vekilin adresinden görür
(Docker Desktop'ta ana makineden gelen her bağlantı ağ geçidi `172.23.0.1`'den göründü). IP
sınırları o zaman sunucu geneline yayılır: tüm oyuncular için toplam dakikada 30 yeni bağlantı
ve 10 sn'de 20 oda işlemi.

### Nasıl çalışır (`src/network/clientAddress.ts`)

- **Varsayılan (`TRUSTED_PROXIES` boş):** hız sınırı anahtarı doğrudan TCP uzak adresidir.
  `X-Real-IP`, `X-Forwarded-For`, `Forwarded` hiçbir zaman okunmaz (Aşama 6.0 davranışı).
- Bağlantının TCP uzak adresi listedeyse anahtar, vekilin yazdığı **`X-Real-IP`** olur:

  | Güvenilen vekilden gelen `X-Real-IP` | Sonuç |
  | --- | --- |
  | Tek ve geçerli IPv4/IPv6 | Anahtar o IP (kanonik biçimde) |
  | Yok | Anahtar vekilin kendi adresi (en sıkı, ortak kota); tek seferlik günlük uyarısı |
  | Birden fazla başlık satırı veya virgüllü liste | Yükseltme `400`, kota tüketilmez, tek seferlik uyarı |
  | Boş, IP değil, port/köşeli parantez/bölge kimliği içeriyor, `0.0.0.0` veya `::` | Yükseltme `400`, kota tüketilmez, tek seferlik uyarı |

- Listede olmayan kaynaktan gelen IP başlıkları **yok sayılır** (bağlantı reddedilmez; anahtar
  soket adresidir).
- Tüm karşılaştırmalar kanonik biçimdedir: IPv4-mapped IPv6 → IPv4, IPv6 → küçük harf RFC 5952.
  `TRUSTED_PROXIES=172.23.0.1`, çift yığınlı dinlemedeki `::ffff:172.23.0.1` soket adresiyle de
  eşleşir. `2001:DB8::1` ile `2001:db8:0:0:0:0:0:1` ve `::ffff:203.0.113.7` ile `203.0.113.7`
  aynı istemci sayılır.
- Liste yalnızca **tam IP** kabul eder. CIDR, ana makine adı, port, bölge kimliği, `0.0.0.0` veya
  `::` verilirse sunucu `Yapılandırma hatası` ile başlamaz. Tek vekil katmanı desteklenir; zincir
  ve `X-Forwarded-For` yoktur.
- Sınır değerleri değişmedi. `/health` IP kullanmaz.

### Güvenlik kuralları

1. Listeye yalnızca **vekil dışında kimsenin bağlanamadığı** adresi yazın: o adresten
   bağlanabilen herkes istediği IP'yi beyan edebilir.
2. Vekil başlığı **üzerine yazmalı**, istemcinin gönderdiğini korumamalı veya eklememeli
   (aşağıdaki örnekler bu aşamada dağıtılmadı ve gerçek nginx/Caddy ile denenmedi):
   - nginx: `proxy_set_header X-Real-IP $remote_addr;`, ayrıca WebSocket için
     `proxy_http_version 1.1;`, `proxy_set_header Upgrade $http_upgrade;` ve
     `proxy_set_header Connection "upgrade";`
   - Caddy: `reverse_proxy 127.0.0.1:18080 { header_up X-Real-IP {remote_host} }`
3. Docker'da sunucunun gördüğü vekil adresi topolojiye bağlıdır:
   - **Vekil ana makinede** (→ `127.0.0.1:18080`): kapsayıcı compose ağının geçidini görür
     (`docker network inspect denge_default --format "{{(index .IPAM.Config 0).Gateway}}"`).
     Bu durumda ana makinedeki **her süreç** vekil sayılır. Port yalnızca loopback'te
     yayınlanmalıdır (compose varsayılanı); `0.0.0.0`'da **asla** yayınlanmamalıdır, çünkü
     `docker-proxy` üzerinden gelen dış bağlantılar da geçit adresiyle görünebilir. Ağ yeniden
     oluşturulursa geçit değişebilir: başlıklar o zaman yok sayılır (güvenli yönde bozulur).
     Sabit tutmak için compose'da `networks.default.ipam.config` ile alt ağ tanımlanabilir.
   - **Vekil aynı Docker ağında bir kapsayıcı:** vekile sabit IP (`ipv4_address`) verip yalnızca
     onu listeleyin; sunucu portunu ana makineye hiç yayınlamayın.
4. Vekilde ayrıca hız sınırı (nginx `limit_conn`/`limit_req`) kullanmak isteğe bağlı ek bir
   katmandır; uygulamadaki sınırların yerine geçmez.

### Bilinen sınırlamalar

- Mobil operatörlerin CGNAT'ı aynı genel IP'deki birçok oyuncuyu tek kotada toplar (vekilden
  bağımsız).
- IPv6 istemciler tam adres (/128) başına sayılır; /64 içinde adres değiştiren istemci ayrı
  kotalar alabilir (doğrudan bağlantıda da Aşama 6.0'dan beri böyle).
- PROXY protocol ve çok katmanlı vekil zinciri desteklenmez.
- Tanılama sayaçları (`diagnostics().clientAddresses`) yalnızca süreç içinde okunabilir; dışarıya
  açılmadı.

## Üretim dağıtımı

Aşama 6.2: Caddy (HTTPS/WSS), iç ağ, `TRUSTED_PROXIES` ve adım adım dağıtım için
**`docs/deployment.md`** ile `compose.prod.yaml`'a bakın. Bu belgedeki yerel `compose.yaml`
değişmedi. Hâlâ açık kalanlar:

1. Gerçek bir Linux sunucu, alan adı ve Let's Encrypt ile uçtan uca deneme (yalnızca yerelde,
   Caddy'nin yerel CA'sıyla doğrulandı).
2. arm64 sunucu seçilirse imajın o mimaride derlenmesi.
3. Dış sağlık izleme: Docker `unhealthy` kapsayıcıyı kendiliğinden yeniden başlatmaz.
4. Tek örnek: odalar bellek içi olduğu için her sunucu güncellemesi aktif oyunları bitirir.
