# Denge protokolü — sürüm 1

Bu belge `src/network/` ve `src/game/` altında **uygulanan** davranışı anlatır.
Aşama 3.1: lobi (oda oluşturma, katılma, ayrılma, bölüm seçimi, bölüm listesi).
Aşama 3.2: hazır olma, yetkili sunucu oyun döngüsü, eksen girdileri, snapshot,
sonuç ve iptal. Aşama 3.4A: oda oturumu kurtarma ve yeniden bağlanma (bkz. §15).

## 1. Taşıma

| Öğe | Değer |
| --- | --- |
| WebSocket adresi | `ws://<HOST>:<PORT>/ws` — varsayılan `ws://127.0.0.1:8080/ws` |
| Sağlık | `GET /health` → `200 {"status":"ok","protocolVersion":1}` |
| Diğer HTTP yolları | `404 {"error":"not_found"}`; `/health` için GET/HEAD dışı yöntem `405`; `/ws` yükseltmesiz istek `426` |
| Yanlış yoldaki yükseltme | `404` ile reddedilir |
| Çerçeve | Yalnızca **metin** çerçeve, UTF-8 JSON. İkili çerçeve reddedilir. |
| Sıkıştırma | `permessage-deflate` kapalı |
| TLS | Sunucunun kendisinde **yok**. Aşama 6.2: üretimde TLS önündeki Caddy'de sonlanır (`wss://<alan-adı>/ws`, `https://<alan-adı>/health`; bkz. `docs/deployment.md`). |

Yapılandırma: `HOST` (varsayılan `127.0.0.1`), `PORT` (varsayılan `8080`, `0` = boş port),
`ALLOWED_ORIGINS` (virgülle ayrılmış origin listesi; varsayılan boş), `TRUSTED_PROXIES`
(Aşama 6.1; güvenilen ters vekilin tam IP'leri, virgülle; varsayılan boş — bkz. §11).
Başlatma: `npm run build` ardından `npm start`. Docker ile (Aşama 6.0): `docker compose up -d --build`,
ayrıntılar ve ters vekil arkasındaki IP sınırları için `docs/docker.md`.

## 2. Bağlantı, kimlik ve yetki

1. Bağlantı açılınca sunucu ilk mesaj olarak `welcome` gönderir; içinde sunucunun
   bu bağlantıya verdiği `playerId` (UUID v4) vardır.
2. Oyuncu kimliği **yalnızca sunucuda** bağlantıya bağlıdır; her işlem kimliği
   bağlantı kaydından alır. İstemci mesajlarında `playerId`, `role`, `isHost`,
   top konumu/hızı (`x`, `y`, `vx`, `vy`), eksen adı veya başka tanımsız alan
   bulunursa mesaj `INVALID_MESSAGE` ile reddedilir.
3. Roller sunucuda atanır: odayı oluşturan **ev sahibi = X**, katılan ikinci oyuncu
   **misafir = Y**. Rol her işlemde sunucudaki oda kaydından (RoomManager) türetilir.
4. `playerId` ve oda kodu **kimlik doğrulama veya yeniden bağlanma token'ı değildir**.
   Yeni bağlantı her zaman yeni bir `playerId` alır; önceki kimlik yalnızca geçerli bir
   **resume token** ile `resume_room` isteğiyle geri alınabilir (§15). Oda kodu tek başına yetmez.
5. Origin: `Origin` başlığı gönderen (tarayıcı) istemciler yalnızca `ALLOWED_ORIGINS`
   listesindeyse kabul edilir (varsayılan: hiçbiri → `403`). `Origin` göndermeyen
   yerel/native istemciler (Flutter mobil) kabul edilir. Bu **kimlik doğrulama değildir**.

## 3. Mesaj zarfı ve requestId

İstemci → sunucu (alanlar **tam olarak** bunlardır):

```json
{ "v": 1, "type": "<tür>", "requestId": "<kimlik>", "payload": { } }
```

Sunucu → istemci: `{ "v": 1, "type": "<tür>", "requestId": "<yalnızca doğrudan yanıtlarda>", "payload": { } }`

- `requestId` zorunludur; 1–64 karakter, yalnızca `A–Z a–z 0–9 _ -`.
- Doğrudan yanıtlar (başarı veya hata) aynı `requestId`'yi taşır; olaylarda
  (`welcome`, başkasının işleminden doğan `room_state`, `room_closed`, misafire giden
  `game_started`, `game_snapshot`, `game_result`, `game_aborted`) `requestId` yoktur.
- **`input` başarılıysa yanıt (ACK) gönderilmez**; yalnızca hata varsa `error` döner.
- Doğrulama hatasında `requestId` yalnızca geçerli biçimdeyse yanıta eklenir.
  Ayrıştırma öncesi genel hız sınırına takılan mesajların hatasında `requestId` yoktur.
- Sunucu tekrar önleme (deduplication) yapmaz; aynı istek yeniden gelirse oda ve oyun
  kuralları geçerlidir (örn. odadayken `create_room` → `ALREADY_IN_ROOM`).

## 4. İstemci mesajları

| type | payload | Başarılı doğrudan yanıt | Diğer üyeye olay |
| --- | --- | --- | --- |
| `create_room` | `{ "levelId"?: string(1–32) }` (yoksa `level-01`) | `room_created { room, game, presence, resumeToken }` | — |
| `join_room` | `{ "roomCode": string(1–16) }` (kırpılır, büyük harfe çevrilir) | `room_joined { room, game, presence, resumeToken }` | ev sahibine `room_state` (yeni katılımda) |
| `leave_room` | `{ "roomCode" }` | `room_left { roomCode, closed }` | bkz. §9 |
| `select_level` | `{ "roomCode", "levelId": string(1–32) }` — yalnızca ev sahibi, yalnızca lobide | `room_state { room, game }` | `room_state` |
| `list_levels` | `{}` | `level_list { levels }` | — |
| `set_ready` | `{ "roomCode", "ready": boolean }` — oyuncu yalnızca **kendi** durumunu değiştirir; yalnızca lobide | `room_state { room, game }` | `room_state` |
| `start_game` | `{ "roomCode" }` — yalnızca ev sahibi; oda dolu, lobide ve iki oyuncu hazır | `game_started` | misafire `game_started` |
| `input` | `{ "roomCode", "roundId": string(1–64), "seq": güvenli tamsayı ≥ 0, "value": [-1, +1] sonlu sayı veya null }` | **yok** | — |
| `return_to_lobby` | `{ "roomCode" }` — yalnızca ev sahibi, yalnızca biten turdan (won/lost) | `room_state { room, game }` | `room_state` |
| `resume_room` | `{ "roomCode", "resumeToken": 43 karakter base64url }` — yalnızca odası olmayan bağlantıdan (§15) | `room_resumed` | `player_reconnected`, `room_state` (+ devam ettiyse `game_snapshot`) |

Başarısız işlem `error` yanıtı üretir ve **hiçbir yayın oluşturmaz**, durumu değiştirmez.

### Lobi ve oyun durumu: `room` + `game` + `presence`

`room` (kapasite, RoomManager): `{ roomCode, levelId, host, guest, playerCount, status: "waiting" | "full" }`.
`game` (oyun evresi, ayrı kavram): `{ phase, roundId, ready: { X, Y } }`.
`presence` (Aşama 3.4A, bağlantı durumu): `{ X: "online" | "reconnecting", Y: "online" | "reconnecting" | null }` (boş rol `null`).
`resumeToken` yalnızca ilgili oyuncuya özel `room_created`/`room_joined`/`room_resumed` yanıtlarında bulunur; `room_state` yayınlarında **yoktur**.

```json
{"room":{"roomCode":"KGDQGP","levelId":"level-01","host":{"playerId":"03c3…","role":"X","isHost":true},"guest":{"playerId":"293e…","role":"Y","isHost":false},"playerCount":2,"status":"full"},
 "game":{"phase":"lobby","roundId":null,"ready":{"X":true,"Y":true}}}
```

## 5. Oyun evreleri ve yaşam döngüsü

```
lobby ──start_game (ev sahibi; iki oyuncu hazır)──▶ countdown (180 adım = 3 sn)
countdown ──180. fizik adımı──▶ playing
playing ──top hedefin tamamen içinde──▶ won
playing ──top merkezi deliğe düştü──▶ lost
won|lost ──return_to_lobby (ev sahibi)──▶ lobby (hazır olma sıfırlanır)
countdown|playing ──oyuncu ayrıldı / bağlantısı koptu / sunucu kapanıyor──▶ lobby (game_aborted)
```

- Her oyuncu başlangıçta hazır değildir. İki oyuncunun hazır olması oyunu **başlatmaz**.
- Bölüm değiştiğinde, misafir katıldığında veya ayrıldığında hazır olma durumları sıfırlanır.
- Oyun lobide değilken (`countdown`, `playing`, `won`, `lost`) `set_ready`, `select_level`
  ve `start_game` → `NOT_IN_LOBBY`. `return_to_lobby` yalnızca `won`/`lost`'ta (aksi `GAME_NOT_FINISHED`).
- Başarılı her başlangıç, seçili bölümden **yeni** bir GameRound ve yeni bir `roundId` (UUID) oluşturur.
- Sonuç bir kez oluşur; sonrasında fizik durur, yeni girdiler sonucu değiştirmez.
- Otomatik bölüm ilerlemesi yoktur.

## 6. Kontrol girdisi (`input`)

- **Eksen:** X oyuncusunun `value` değeri yalnızca yatay, Y oyuncusununki yalnızca dikey
  kontroldür. Oyun koordinatları: **+X sağ, +Y aşağı**. Değer oyun ekseninde gönderilir;
  sensör işaret dönüşümleri **istemcide** yapılır, sunucu tekrar uygulamaz.
- **value:** −1…+1 arası sonlu sayı. `0` = geçerli nötr (top sürtünmeyle yavaşlar).
  `null` = sensör girdisi geçersiz/kullanılamaz (top güvenle durur). Sınır dışı, sayı
  olmayan veya sonlu olmayan değer → `INVALID_MESSAGE`.
- **roundId:** `game_started` ile gelen tur kimliği. Başka tura ait → `ROUND_MISMATCH`;
  aktif tur yoksa → `GAME_NOT_ACTIVE`.
- **seq:** oyuncu ve tur başına **kesin artan** güvenli tam sayı (boşluk olabilir; her
  turda yeniden 0'dan başlanabilir). Tekrarlanan veya küçük `seq` → `STALE_INPUT`.
- **Gönderim frekansı:** önerilen **30 Hz**, sürekli akış (değer değişmese de).
  Sunucu sınırı bağlantı başına 45 mesaj/sn (§11).
- **Geçerlilik:** bir girdi, sunucunun **alma zamanından** itibaren **300 ms** geçerlidir
  (sunucunun monoton saati; istemci zaman damgası kullanılmaz ve kabul edilmez).
- **Güvenli duruş:** her fizik adımında iki oyuncunun da güncel geçerli (null olmayan,
  süresi dolmamış) girdisi yoksa top bulunduğu yerde durur ve **iki hız bileşeni sıfırlanır**;
  eski girdiyle sürüklenmez. İki oyuncudan da güncel geçerli girdi gelince hareket sürer.
- **Geri sayım:** geri sayımdaki girdiler kabul edilir ama fizik başlarken **silinir**;
  ilk hareket için iki oyuncudan da `playing` evresinde yeni girdi gerekir.
- **Bitmiş tur:** `won`/`lost`'ta güncel tura ait girdiler sessizce yok sayılır.
- **Girdi fizik adımı çalıştırmaz**; yalnızca kaydı günceller. Fizik yalnızca sunucu döngüsünde ilerler.

Örnek (gerçek çalıştırmadan):

```json
{"v":1,"type":"input","requestId":"Ai","payload":{"roomCode":"KGDQGP","roundId":"5b7d142b-4328-4ca2-a383-7a53a254d89e","seq":42,"value":0.5}}
```

## 7. Sunucu oyun mesajları

### `game_started` (ev sahibine requestId ile, misafire olay olarak; yük aynı)

Örnek gerçek senaryo çalıştırmasından; okunabilirlik için duvar listesi ve kimlikler kısaltıldı.

```json
{"v":1,"type":"game_started","requestId":"A3","payload":{
 "roomCode":"KGDQGP","roundId":"5b7d142b-4328-4ca2-a383-7a53a254d89e",
 "roles":{"X":"03c35496-8cac-4e42-abf1-9fa88157ea0b","Y":"293e8337-602e-4227-89d5-7ec0460ec08b"},
 "level":{"id":"level-01","name":"İlk Denge","difficulty":"easy","fieldSize":320,"spawn":{"x":40,"y":34},
          "walls":[{"x":0,"y":68,"width":240,"height":16},"…"],"holes":[],"goal":{"x":64,"y":286,"radius":32}},
 "physics":{"fieldSize":320,"ballRadius":16,"maxAcceleration":650,"maxSpeed":260,"friction":2.8,"timeStep":0.016666666666666666},
 "timing":{"physicsHz":60,"snapshotHz":30,"countdownSteps":180,"countdownMs":3000,"inputTimeoutMs":300,"recommendedInputHz":30,"maxInputHz":45},
 "snapshot":{"roomCode":"KGDQGP","roundId":"5b7d…","seq":1,"tick":0,"phase":"countdown","countdownRemainingMs":3000,
             "ball":{"x":40,"y":34,"vx":0,"vy":0},"controls":{"x":{"valid":false,"value":null},"y":{"valid":false,"value":null}},"result":null}}}
```

Bölüm geometrisi yalnızca burada gönderilir; snapshot'larda tekrarlanmaz.

### `game_snapshot` (olay; iki oyuncuya aynı metin)

| Alan | Anlam |
| --- | --- |
| `roomCode`, `roundId` | Hangi oda ve tur |
| `seq` | Tur içinde monoton artan snapshot sıra numarası (aynı yayın iki oyuncuda aynı `seq`) |
| `tick` | Turun başından beri fizik adımı (geri sayım dahil; oyun adımı = `tick − 180`) |
| `phase` | `countdown` \| `playing` \| `won` \| `lost` |
| `countdownRemainingMs` | Geri sayımda kalan süre, diğer evrelerde 0 |
| `ball` | `{ x, y, vx, vy }` oyun birimi ve birim/sn |
| `controls` | `{ x: { valid, value }, y: { valid, value } }` — geçersizse `value: null` |
| `result` | `null` veya sonuç (§`game_result`) |
| `paused` | Aşama 3.4A: bir oyuncunun bağlantısı koptuğu için fizik ve geri sayım donduruldu mu (evre değişmez) |

Örnek (gerçek senaryo çalıştırmasından):

```json
{"v":1,"type":"game_snapshot","payload":{"roomCode":"KGDQGP","roundId":"5b7d142b-4328-4ca2-a383-7a53a254d89e","seq":93,"tick":184,"phase":"playing","countdownRemainingMs":0,"ball":{"x":40.50911264069122,"y":34,"vx":20.20736574435864,"vy":0},"controls":{"x":{"valid":true,"value":1},"y":{"valid":true,"value":0}},"result":null}}
```

### `game_result` (olay, tur başına bir kez; hemen öncesinde son snapshot gönderilir)

`step`, sonucun oluştuğu oyun adımıdır (playing evresinde, 1'den başlar). `holeIndex` yalnızca kayıpta dolu.
Örnek, level-01 çözüm fixture'ının derlenmiş sunucuda ağ üzerinden oynatılmasından (gerçek mesajlar):

```json
{"v":1,"type":"game_snapshot","payload":{"roomCode":"BJB6J7","roundId":"c40f1415-4508-4046-99ca-c45deba2dfac","seq":429,"tick":856,"phase":"won","countdownRemainingMs":0,"ball":{"x":79.64901938027268,"y":285.47139890938485,"vx":0,"vy":0},"controls":{"x":{"valid":true,"value":0.05},"y":{"valid":true,"value":0}},"result":{"status":"won","reason":"goal","holeIndex":null,"step":676}}}
{"v":1,"type":"game_result","payload":{"roomCode":"BJB6J7","roundId":"c40f1415-4508-4046-99ca-c45deba2dfac","status":"won","reason":"goal","holeIndex":null,"step":676,"ball":{"x":79.64901938027268,"y":285.47139890938485,"vx":0,"vy":0}}}
```

Kayıp örneği biçimi: `{"status":"lost","reason":"hole","holeIndex":2,"step":563,…}`.

### `game_aborted` (olay)

`reason`: `player_left` (normal ayrılma), `player_disconnected` (bağlantı koptu), `server_shutdown`.
Örnek (gerçek senaryo çalıştırmasından):

```json
{"v":1,"type":"game_aborted","payload":{"roomCode":"KGDQGP","roundId":"5b7d142b-4328-4ca2-a383-7a53a254d89e","reason":"player_disconnected"}}
```

## 8. Fizik döngüsü ve snapshot zamanlaması

- **Tek merkezi döngü** (oda başına zamanlayıcı yok). Zamanlayıcı yalnızca aktif oyun
  (`countdown`/`playing`) varken çalışır; varsayılan periyot 8 ms (işletim sistemi zamanlayıcı
  çözünürlüğüne bağlıdır; Windows'ta ~15,6 ms gözlendi).
- **Sabit fizik adımı 1/60 sn** ve monoton saat; biriktirici (accumulator): her turda gerçek
  geçen süre kadar adım çalışır. Zamanlayıcının tam 60 Hz olduğu varsayılmaz.
- **Yakalama sınırı:** bir turda en fazla 5 adım (≈83 ms). Daha fazla birikmiş zaman atılır
  (`droppedMs` olarak ölçülür); oyun bu durumda gerçek zamandan geride kalır, sonsuz yakalama yapılmaz.
- **Geri sayım** döngü tarafından fizik adımı olarak sayılır (180 adım).
- **Snapshot:** aktif oturumlar için zamana göre en fazla ~33,3 ms'de bir (nominal 30 Hz),
  turda en fazla bir kez. Gecikmede birikmiş eski snapshot'lar **arka arkaya gönderilmez**;
  güncel durum gönderilir ve takvim yeniden hizalanır. Evre değişince (geri sayım bitti) ve
  sonuç oluşunca ilgili oturumun snapshot'ı hemen gönderilir. Bitmiş/iptal edilmiş tur için
  snapshot üretilmez. Aynı snapshot bir kez serileştirilir ve iki oyuncuya aynı metin gider.

## 9. Gönderim sırası

- Sunucu, bir bağlantıdan gelen mesajları **geldikleri sırayla** tek tek işler.
- Başarılı istekte önce isteği gönderene **doğrudan yanıt** (`requestId`'li), sonra diğer üyeye
  **olaylar** (`requestId`'siz). İsteği gönderen kendi işlemi için ayrıca olay almaz.
- `start_game`: ev sahibine `game_started` (yanıt) → misafire `game_started` (olay) → snapshot'lar.
- Sonuç: son `game_snapshot` (phase `won`/`lost`) → `game_result`.
- Aktif oyunda açıkça ayrılma veya yeniden bağlanma süresinin dolması: ayrılan istemciye (varsa)
  `room_left`; kalan oyuncuya önce `game_aborted`, sonra `room_state` (misafir → `waiting`) veya
  `room_closed` (ev sahibi).
- Beklenmedik kopma (§15): kalan oyuncuya `player_disconnected` → `room_state` (presence) → aktif
  turda `paused: true` olan son `game_snapshot`.
- Yeniden bağlanma: dönen istemciye `room_resumed` (yanıt); diğer oyuncuya `player_reconnected` →
  `room_state` → tur devam ettiyse `paused: false` olan `game_snapshot`.
- Sunucu kapanışı: aktif oyunlara `game_aborted` (`server_shutdown`) → bağlantılar `1001` ile kapanır.
- Tek bağlantıya giden mesajların sırası korunur; farklı bağlantılar arasındaki varış sırası garanti edilmez.

## 10. Ayrılma ve bağlantı kopması

- **Açıkça ayrılma (`leave_room`):** beklenmez. Aktif tur iptal edilir (`game_aborted`,
  `player_left`), misafir ayrıldıysa oda `waiting` olur, ev sahibi ayrıldıysa oda kapanır. Ayrılanın
  resume token'ı geçersiz olur.
- **Beklenmedik kopma (Aşama 3.4A):** üyelik ve rol **30 sn** korunur, aktif tur duraklatılır (§15);
  süre dolarsa açıkça ayrılma kuralları `player_disconnected`/`host_disconnected` nedenleriyle uygulanır.
- Bağlantı temizliği bağlantı başına bir kez yapılır (çift iptal/sonuç yok).
- **Heartbeat:** **4 sn**'de bir `ping` (Aşama 3.4A: 30 → 10 sn; Aşama 4.4: 10 → 4 sn); bir sonraki
  tura kadar `pong` gelmeyen bağlantı sonlandırılır ve aynı kopma temizliğinden geçer. Sessiz ağ
  kopması (FIN/RST gelmeyen, ör. telefonun Wi-Fi'ı kapanınca) 1–2 aralıkta, yani **~4–8 sn**'de
  tespit edilir (Aşama 4.4 ölçümü, gerçek `ws` istemcisi + veriyi yutan TCP vekili, 16 deneme:
  4,3–7,7 sn, medyan 5,9 sn; 10 sn aralıkla 11,2–20,0 sn, medyan 16,5 sn). Gidiş-dönüş süresi bir
  aralığı (4 sn) aşan bağlantı da kopmuş sayılır. Normal TCP kapanışı anında (ölçüm: 1–2 ms) tespit
  edilir. Yeniden bağlanma süresi (30 sn) tespit anından başlar.

## 11. Hız sınırları ve güvenlik

| Sınır (bağlantı başına, aksi belirtilmedikçe) | Varsayılan | Aşıldığında |
| --- | --- | --- |
| Tüm mesajlar, ayrıştırma öncesi genel üst sınır | 80/sn, 80 patlama | `RATE_LIMITED` (requestId yok) |
| Sensör `input` mesajları | 45/sn, 40 patlama (Aşama 3.5C; önce 15) | `RATE_LIMITED` (requestId ile); girdi kabul edilmez. Anlık kapasite, ~1 sn ağ takılmasından sonra toplu ulaşan girdilerin (en güncel değer dahil) kaybolmaması içindir; sürekli üst sınır 45/sn'dir ve ağ gecikmesini gidermez |
| Lobi/kontrol istekleri (input dışı her şey; **hatalı, bilinmeyen ve ikili mesajlar dahil**) | 20/sn, 20 patlama | `RATE_LIMITED` (requestId ile) |
| Hata yanıtı bütçesi | 5/sn, 10 patlama | fazlası **gönderilmez** (sayılır) |
| Art arda sınıra takılan mesaj | 50 | bağlantı `1008` ile kapanır (kabul edilen her mesaj sayacı sıfırlar) |
| Oda oluşturma + katılma + `resume_room` | 10 sn'de 5 (bağlantı), 10 sn'de 20 (uzak IP) | `RATE_LIMITED` |
| Yeni bağlantı (uzak IP) | 60 sn'de 30 | yükseltme `429` |
| Eşzamanlı bağlantı | 250 | yükseltme `503` |
| Mesaj boyutu | 8 KiB | bağlantı `1009` ile kapanır |
| Gönderim tamponu (yavaş istemci) | 64 KiB | bağlantı sonlandırılır |
| İzlenen IP kaydı | en fazla 10.000; süresi dolanlar heartbeat'te silinir | sınırda en eski atılır |

- Sensör ve lobi kovaları bağımsızdır: girdiler lobi kotasını tüketmez/artırmaz; lobi
  kovası tükense de girdiler kabul edilir (ve tersi). Normal 30 Hz akış (patlama payıyla)
  girdi kovasına takılmaz.
- Hata bütçesi nedeniyle aşırı hızda bazı isteklerin hata yanıtı gönderilmeyebilir;
  istemciler istek zaman aşımı uygulamalıdır. Normal kullanımda bu sınıra ulaşılmaz.
- IP varsayılan olarak doğrudan TCP uzak adresidir; `X-Forwarded-For`, `Forwarded` gibi başlıklara
  güvenilmez. Aşama 6.1: yalnızca TCP uzak adresi `TRUSTED_PROXIES` listesindeyse, o vekilin
  yazdığı tek `X-Real-IP` değeri IP sayılır. Bu durumda başlık eksikse vekilin kendi adresi
  kullanılır; bozuk veya çok adresli başlıkta yükseltme `400` ile reddedilir. Adresler kanonik
  biçimde karşılaştırılır (IPv4-mapped IPv6 → IPv4). Ayrıntılar: `docs/docker.md`.
- Gelen mesajlar için uygulama düzeyinde kuyruk yoktur; her mesaj geldiğinde eşzamanlı işlenir.
- Kimlik doğrulama **yoktur**. TLS ve internete açık dağıtım yalnızca önündeki Caddy ile yapılır
  (Aşama 6.2, `docs/deployment.md`); sunucu portu dışarıya yayınlanmaz.

## 12. Hata kodları

| Kod | Anlam |
| --- | --- |
| `INVALID_JSON` | Geçerli JSON değil |
| `INVALID_MESSAGE` | Zarf/payload biçimi yanlış (eksik, yanlış tipli, sınır dışı, beklenmeyen alan; ikili mesaj) |
| `UNSUPPORTED_VERSION` | `v` 1 değil |
| `UNKNOWN_MESSAGE_TYPE` | Bilinmeyen `type` |
| `RATE_LIMITED` | Hız veya oda işlemi sınırı aşıldı |
| `INTERNAL_ERROR` | Beklenmeyen sunucu hatası (ayrıntı gönderilmez) |
| `INVALID_ROOM_CODE`, `ROOM_NOT_FOUND`, `ROOM_FULL`, `ALREADY_IN_ROOM`, `NOT_ROOM_MEMBER`, `NOT_HOST`, `INVALID_LEVEL`, `ROOM_LIMIT_REACHED`, `ROOM_CODE_UNAVAILABLE`, `INVALID_PLAYER_ID` | Oda kuralları (Aşama 3.0/3.1) |
| `NOT_IN_LOBBY` | İşlem yalnızca lobide yapılabilir (oyun sürüyor veya bitti) |
| `NOT_ENOUGH_PLAYERS` | Oyun için iki oyuncu gerekir |
| `PLAYERS_NOT_READY` | İki oyuncu da hazır değil |
| `GAME_NOT_ACTIVE` | Aktif tur yok (girdi) |
| `GAME_NOT_FINISHED` | Lobiye yalnızca biten turdan dönülebilir |
| `ROUND_MISMATCH` | Girdi başka bir tura ait |
| `STALE_INPUT` | Girdi `seq` değeri artmıyor |
| `PLAYER_OFFLINE` | Misafirin bağlantısı kopuk; oyun başlatılamaz (Aşama 3.4A) |
| `RESUME_FAILED` | Token geçersiz, iptal edilmiş, süresi dolmuş veya başka odaya ait (ayrım yapılmaz) |
| `SESSION_ACTIVE` | Oyuncunun etkin bir bağlantısı var; devralınamaz (eski bağlantı yoklanır, §15) |

`message` sabit, kısa ve iç ayrıntı içermeyen bir açıklamadır. İstemci mantığı `code`'a dayanmalıdır.

## 13. Gelecekteki Flutter istemcisi için kurallar

1. Bağlanınca `welcome`'ı bekleyin, `playerId`'yi saklayın; rolünüzü `room.host`/`room.guest`
   ile veya `game_started.roles` ile belirleyin (X: ev sahibi, Y: misafir).
2. Lobi: `set_ready` ile yalnızca kendi durumunuzu bildirin; `start_game`'i yalnızca ev sahibi gönderir.
3. `game_started` gelince bölüm geometrisini ve fizik sabitlerini saklayın; `roundId`'yi girdilerde kullanın.
4. Girdi: rolünüze göre **tek bir eksen değeri** gönderin (X → yatay, Y → dikey), oyun
   koordinatlarında (+X sağ, +Y aşağı; mevcut mobil eşleme `oyunX = −kontrolX`, `oyunY = +kontrolY`
   istemcide uygulanır). Önerilen 30 Hz sürekli akış; sensör geçersizse `null` gönderin; nötr için `0`.
   `seq` her turda kesin artmalı. Başarılı girdiye ACK beklemeyin.
5. Ekranı yalnızca `game_snapshot` verisinden çizin (sunucu yetkilidir). Bu aşamada interpolasyon
   veya tahmin yoktur; snapshot'lar nominal 30 Hz gelir. `seq`'i eski snapshot'ları atmak için kullanın.
6. `game_result` ve `game_aborted`'ı işleyin; `return_to_lobby` yalnızca ev sahibinde gösterilmelidir.
7. İsteklere zaman aşımı uygulayın (hata bütçesi aşırı hızda bazı hata yanıtlarını bastırabilir).
8. Android emülatöründen bilgisayardaki sunucuya `10.0.2.2` ile erişilir. Fiziksel telefon için
   LAN dinleme ve güvenlik duvarı ayarı gerekir (yapılmadı). `ws://` şifresizdir; üretimde `wss://` gerekir.
9. Bağlantı koparsa yeni bağlantı önce **yeni kimlik** alır (`welcome`); oda oturumunu kurtarmak için
   saklanan resume token ile `resume_room` gönderin (§15). Token oda üyeliği boyunca değişmez;
   `room_resumed` yanıtı kaybolsa bile aynı token ile yeniden deneyin.

## 14. Henüz desteklenmeyenler

- Flutter tarafında yeniden bağlanma (Aşama 3.4B)
- Sunucu yeniden başlatılınca oturum kurtarma (tüm durum bellektedir)
- İstemci interpolasyonu ve client-side prediction
- Otomatik bölüm ilerlemesi, puanlama, süre sınırı
- Kimlik doğrulama (TLS ve dağıtım yapılandırması Aşama 6.2'de Caddy ile eklendi; gerçek sunucuda henüz denenmedi)

## 15. Oda oturumu kurtarma ve yeniden bağlanma (Aşama 3.4A, 3.4A.1)

### Resume token

- Oda oluşturma/katılmada sunucu **kriptografik olarak güvenli 32 bayt (256 bit)** rastgele bir token
  üretir (base64url, dolgusuz, **43 karakter**) ve yalnızca o oyuncuya özel yanıtta (`room_created`,
  `room_joined`) gönderir. Yayınlarda (`room_state`, `player_*`, snapshot) ve günlüklerde yoktur.
- Sunucu bellekte yalnızca tokenin **SHA-256 özetini** tutar. Oyuncu başına tek geçerli token vardır;
  ayrılıp yeniden `create_room`/`join_room` yapan oyuncu yeni token alır (eskisi zaten iptal edilmiştir).
- **Token oda üyeliği boyunca sabittir (Aşama 3.4A.1).** Başarılı `resume_room` tokeni yenilemez;
  `room_resumed.resumeToken`, istemcinin gönderdiği ve hâlâ geçerli olan aynı tokendir. Böylece
  `room_resumed` yanıtı istemciye ulaşmadan bağlantı yeniden koparsa istemci elindeki token ile
  tekrar dönebilir. İstemci yanıttaki değeri yine saklayabilir; değer değişmez.
- Token yalnızca şu durumlarda geçersiz olur: açıkça ayrılma (`leave_room`), oda kapanışı ve yeniden
  bağlanma süresinin dolması.
- Token geçersizse, süresi dolmuşsa veya başka odaya aitse yanıt hep aynıdır: `RESUME_FAILED`.
- Aynı token ile eşzamanlı iki `resume_room` gelirse yalnızca ilki devralır; diğeri (oyuncu artık
  çevrimiçi olduğundan) `SESSION_ACTIVE` alır.

### Durum geçişleri

```
online ──beklenmedik kopma (TCP kapanışı / heartbeat / yoklama)──▶ reconnecting (30 sn, monoton saat)
reconnecting ──resume_room (geçerli token, süre dolmadan)──▶ online (aynı playerId, rol, oda)
reconnecting ──süre doldu──▶ ayrılmış (ev sahibi: oda kapanır; misafir: tur iptal, oda waiting)
online ──leave_room──▶ ayrılmış (beklemeden)
```

Tur evreleri (`lobby/countdown/playing/won/lost`) değişmez; bağlantı kaynaklı duraklama ayrı bir
bayraktır (`game_snapshot.paused`).

**Kopma anında** (süre bu tespit anında başlar):
- Üyelik ve rol silinmez; yeri **üçüncü bir oyuncu dolduramaz** (`join_room` → `ROOM_FULL`).
- Kopan rolün hazır durumu sıfırlanır; misafir kopukken `start_game` → `PLAYER_OFFLINE`.
- Aktif turda (countdown/playing): top bulunduğu yerde durdurulur (**hız 0**), iki rolün girdileri
  geçersiz kılınır, **fizik adımı ve geri sayım donar** (oturum döngüden çıkar; snapshot yayını durur).
  Duraklamada gelen girdiler yok sayılır (hata dönmez). Bitmiş turda (won/lost) sonuç ve konum değişmez.
- Kalan oyuncuya: `player_disconnected` → `room_state` (presence) → aktif turdaysa `paused: true` snapshot.

**Başarılı yeniden bağlanma** (`resume_room`):
- Yalnızca odası olmayan bir bağlantıdan (`ALREADY_IN_ROOM`), yalnızca kopuk durumdaki oyuncu için.
- Bağlantı önceki `playerId`'yi devralır (`welcome`'daki geçici kimlik bırakılır).
- Aynı oda kodu, oyuncu kimliği, rol, bölüm ve `roundId` korunur.
- Yanıt (`room_resumed`) güncel oda/oyun durumunu, mevcut (değişmeyen) tokeni ve tur varsa
  `round` (= `game_started` yüküyle aynı biçim: geometri, fizik, zamanlama, güncel snapshot;
  bitmiş turda sonuç dahil) içerir.
- **Girdi seq sürekliliği:** dönen rolün seq kaydı sıfırlanır, yeni bağlantı 0'dan başlayabilir.
  Diğer rolün seq kaydı korunur. Eski bağlantının mesajları gelemez: bağlantı kapanmış ve kayıttan
  çıkmıştır; devralma yalnızca kopuk oyuncu için yapılır.
- İki oyuncu da çevrimiçi değilse duraklama sürer. Duraklama bitince **iki rolün girdileri yeniden
  temizlenir**: iki oyuncudan da yeni ve geçerli girdi gelene kadar top hareket etmez. Geri sayım
  kaldığı yerden sürer.
- Lobide dönen oyuncunun hazır durumu sıfırlanır.
- Diğer oyuncuya: `player_reconnected` → `room_state` → tur devam ettiyse `paused: false` snapshot.

**Etkin bağlantı devralınamaz:**
- Oyuncunun etkin bağlantısı varken `resume_room` → `SESSION_ACTIVE`.
- Sunucu eski bağlantıya bir canlılık yoklaması (ping) yapar: **3 sn** içinde pong gelmezse eski
  bağlantıyı kapatır. Böylece istemci yeniden denediğinde devralır (gerçek ölçüm: 3,1 sn).
- Sağlıklı (pong veren) bağlantı kapatılmaz.

**Süre aşımı ve iki taraflı kopma:**
- Ev sahibinin süresi dolarsa oda kapanır (`room_closed`, `host_disconnected`).
- Misafirin süresi dolarsa aktif tur iptal edilir (`game_aborted`, `player_disconnected`) ve ev sahibi
  `waiting` lobiye döner.
- İki oyuncu da koparsa kayıtlar ayrı ayrı işler; ikisi de dönmezse oda kapanır.
- Oda kapanınca odaya ait tüm token ve kopma kayıtları silinir. Bakım zamanlayıcısı (250 ms) yalnızca
  bekleyen kayıt varken çalışır.

### Mesajlar

```json
→ {"v":1,"type":"resume_room","requestId":"r9","payload":{"roomCode":"8WVAFL","resumeToken":"<43 karakter, gizli>"}}
← {"v":1,"type":"room_resumed","requestId":"r9","payload":{"playerId":"8a974af8-…","role":"Y","resumeToken":"<aynı token, gizli>",
    "room":{…},"game":{"phase":"playing","roundId":"…","ready":{"X":false,"Y":false}},"presence":{"X":"online","Y":"online"},
    "round":{ …game_started yükü…, "snapshot":{…,"paused":false} }}}
← {"v":1,"type":"player_disconnected","payload":{"roomCode":"8WVAFL","playerId":"8a974af8-…","role":"Y","reconnectWindowMs":30000}}
← {"v":1,"type":"player_reconnected","payload":{"roomCode":"8WVAFL","playerId":"8a974af8-…","role":"Y"}}
```

### Hız sınırı ve yeniden deneme

`resume_room` oda işlemi sayılır: bağlantı başına 10 sn'de 5, IP başına 10 sn'de 20.
`SESSION_ACTIVE` sonrası yeniden deneme aralığı **en az 2 sn** olmalıdır (daha sık denemeler
`RATE_LIMITED` alır).
