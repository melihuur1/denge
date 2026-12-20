# Denge — Android uygulaması (Flutter)

Denge'nin iki telefonlu, işbirlikçi eğim labirenti istemcisi. Her oyuncu telefonunu
eğerek ortak topun yalnızca bir eksenini yönetir: odayı kuran (ev sahibi) X'i, katılan
(misafir) Y'yi. Topun fiziği sunucuda çalışır; uygulama sensör girdisini gönderir,
sunucu snapshot'larını interpolasyonla çizer ve bağlantı koparsa odaya geri döner.

Proje genel bakışı, mimari, test dağılımı ve sınırlamalar için kök
[README](../README.md) dosyasına (İngilizce), sunucu protokolü için
[`../server/docs/protocol.md`](../server/docs/protocol.md) dosyasına bakın.

## Hızlı başlangıç

Gereksinimler: Flutter 3.50.1 (stable, Dart 3.14), Android SDK, emülatör veya
Android 7.0+ telefon. Sunucunun çalıştırılması kök README'de anlatılır.

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test                 # 404 test
flutter run                  # debug; emülatörde yerel sunucu: ws://10.0.2.2:8080/ws
```

Dağıtılacak APK (yalnızca üretim anahtarıyla imzalanır; ayrıntı:
[docs/android-release-signing.md](docs/android-release-signing.md)):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tool\build_release_apk.ps1
```

- Release derleme canlı sunucuya (`wss://denge.melihugur.com/ws`) kendiliğinden
  bağlanır; adres alanı yoktur, yalnızca `wss://` kabul edilir (Aşama 8.5).
- Debug derlemede fiziksel telefon da canlı sunucuya bağlanır. Yerel sunucu için
  bağlantı ekranındaki "Sunucu ayarları"ndan `ws://<bilgisayar-IP>:<port>/ws`
  girilir (aynı Wi-Fi).
- Derlemeye başka bir sabit adres: `--dart-define=DENGE_SERVER_URL=wss://…/ws`
  (release derleme `ws://` adresi yok sayar).
- Release derlemede geliştirici araçları gizlidir; gerekirse
  `--dart-define=DENGE_DEV_TOOLS=true`. Bu durumda da release derlemede sunucu
  ayarları gösterilmez ve `ws://` açılmaz.

## Kod yapısı

| Klasör | İçerik |
| --- | --- |
| `lib/design/` | Tema belirteçleri, ortak bileşenler, kodla çizilen logo |
| `lib/screens/` | Ana menü, bağlantı, bekleme odası, oyun ve geliştirici ekranları |
| `lib/multiplayer/` | Oda/tur durumu ve yeniden bağlanma (`MultiplayerController`), girdi gönderimi, sensör köprüsü |
| `lib/network/` | Protokol modelleri, sunucu mesajı ayrıştırma, bağlantı ve WebSocket taşıması |
| `lib/sensors/` | İvmeölçer servisi ve eğim işleme (kalibrasyon, filtre, ölü bölge) |
| `lib/game/` | Labirent çizimi, snapshot interpolasyonu, yerel fizik prototipi |
| `test/` | Birim, widget ve gerçek sunucudan yakalanmış protokol fixture testleri |

## Aşama notları

Aşağıdaki bölümler geliştirme aşamalarında alınan kararları ve davranış ayrıntılarını
kaydeder; her başlıkta ilgili aşama numarası yazar.

## Canlı sunucu bağlantısı (Aşama 8.5)

- **Bağlantı politikası** (`lib/network/server_endpoint.dart`):
  - Release derlemede varsayılan adres canlı sunucudur
    (`kProductionServerAddress = wss://denge.melihugur.com/ws`). Yalnızca `wss://` kabul
    edilir; derleme yapılandırmasındaki `ws://` adres de yok sayılır. "Sunucu ayarları"
    gösterilmez.
  - Debug/profile derlemede öncelik şöyledir: (1) oturumdaki son başarılı adres,
    (2) `DENGE_SERVER_URL`, (3) emülatörde `ws://10.0.2.2:8080/ws`, (4) diğer cihazlarda
    canlı sunucu.
  - `ws://` yasağı iki yerde uygulanır: adres doğrulamasında (`parseServerAddress(…,
    allowInsecure: false)`) ve gerçek taşımada (`WebSocketChannelTransport.connect`).
    dart:io soketleri Android'in cleartext politikasına tabi olmadığı için denetim uygulama
    içindedir.
- **TLS:** varsayılan `HttpClient`; sertifika zinciri ve ana makine adı sistemin
  güvenilen kökleriyle doğrulanır. `badCertificateCallback` ve benzeri atlatmalar
  kullanılmaz; `test/network/tls_policy_test.dart` bunu kaynak düzeyinde denetler.
- **Bağlantı ekranı:**
  - Ekran açılınca kendiliğinden bağlanır (`MultiplayerController.autoConnect`); kullanıcı
    yalnızca oda kurar ya da koduyla katılır.
  - Bir bildirim gösteriliyorsa (ör. arka plan kapanışı, yeniden bağlanmadan vazgeçme)
    kendiliğinden bağlanmaz; kullanıcı "Bağlan"a basar.
  - Oda dışındayken bağlantı koparsa "Tekrar Dene" gösterilir; otomatik yeniden
    bağlanma yalnızca odadayken çalışır.
  - Geliştirici derlemesinde "Sunucu ayarları"nda "Canlı sunucu" ve (emülatörde) "Bu
    bilgisayar" kısayolları vardır. Bağlanırken seçim yapılırsa deneme iptal edilip yenisi
    başlar.
- **Hata mesajları** (`describeConnectError`):
  - internet yok (ad çözümlenemedi, ağ erişilemez);
  - sunucuya ulaşılamıyor;
  - zaman aşımı;
  - güvenli bağlantı kurulamadı (tarih/saat ipucuyla);
  - sunucu dolu (HTTP 503);
  - çok sık deneme (HTTP 429).

  Yeniden bağlanma bandı internet yokken nedenini de yazar.
- **Emülatörde doğrulama** (Android 16, release APK, ikinci oyuncu canlı sunucuya bağlanan
  bir Node.js betiği):
  - kendiliğinden TLS bağlantısı;
  - misafir olarak koda katılma, kalibrasyon, hazır ve oyun (sunucu uygulamanın girdisini
    geçerli gördü);
  - ev sahibi olarak oda kurma ve başlatma;
  - oyun sırasında ağ kesilince "İnternet bağlantısı yok" bandı ve aynı tura dönüş;
  - açılışta internet yokken anlaşılır mesaj.

  Aşama 8.7'de üretim imzalı APK iki fiziksel telefonda canlı sunucuda birbirine karşı
  denendi: POCO X8 Pro (Android 16, mobil veri) ve Redmi Note 12 (Android 13, Wi-Fi). Üç
  bölüm, iki rol, kazanma/kaybetme ve iki ağda yeniden bağlanma doğrulandı. Ayrıntılar kök
  README'nin "Physical device testing" bölümünde. İki telefonu tek kişi tuttu. İki ayrı
  kişiyle oynanabilirlik testi, Android 7–12 fiziksel cihaz testi ve dosyadan APK kurulumu
  henüz yapılmadı.
- **Bilinen risk:** en düşük sürüm Android 7.0 (API 24), ancak canlı sunucunun Let's Encrypt
  zinciri ISRG Root X1'e dayanır; Android bu kökü 7.1.1'den itibaren içerir. Android 7.0'da
  güvenli bağlantı sertifika hatasıyla kurulamayabilir. Bu durum test edilmedi; doğrulama
  atlanmaz.

## Android görsel kimliği ve yayın hazırlığı (Aşama 5.0)

- **Uygulama adı:** Android'de "Denge" (`AndroidManifest.xml`). Application ID
  `com.melihuur1.denge` değişmedi; sürüm `pubspec.yaml` (1.0.0+1).
- **Simge:** uygulama logosundan (`DengeLogoPainter`) birebir türetilmiş özgün
  simge. Android 8+ adaptive icon (`mipmap-anydpi-v26/ic_launcher.xml`):
  lacivert arka plan (`@color/denge_background`), vektör ön katman
  (`drawable/ic_launcher_foreground.xml`, işaret 66 dp güvenli alanda) ve
  Android 13+ temalı simge için tek renkli katman. Android 7.x için PNG'ler
  `tool/generate_launcher_png.ps1` ile aynı geometriden üretilir (ek paket yok;
  vektör dosyası asıl kaynaktır).
- **Açılış ekranı:** lacivert zemin ve ortada logo; Android 12+ için sistem
  açılış ekranı öznitelikleri (`values-v31/styles.xml`). Flutter başlarken de
  pencere zemini lacivert (beyaz an yok). Uygulama hep koyu olduğundan
  `values-night` yok.
- **Geliştirici araçları:** ana menüde release derlemede gizli, debug/profile'da
  görünür (`kShowDeveloperTools`). Release'te gerekirse
  `--dart-define=DENGE_DEV_TOOLS=true`.
- **İmzalama:** Aşama 8.6'dan beri release derleme yalnızca Denge üretim
  anahtarıyla imzalanır; debug anahtarına geri düşme yoktur
  ([docs/android-release-signing.md](docs/android-release-signing.md)).

## Görsel kimlik ve ana menü (Aşama 4.0)

- **Tasarım sistemi** (`lib/design/`): `denge_theme.dart` renk (`DengeColors`),
  aralık (`DengeSpacing`) ve köşe (`DengeRadii`) belirteçleri, tipografi ve
  uygulama teması (`DengeTheme.dark()`, tüm ekranlar kullanır);
  `denge_components.dart` kart, ana eylem butonu ve bölüm başlıkları;
  `denge_logo.dart` kodla çizilen geometrik logo ve yazı markası. Harici
  font veya görsel varlık yoktur.
- **Renk anlamları:** zemin #0B1224; X oyuncusu camgöbeği #36D9F5; Y oyuncusu
  turuncu #FFB85C; başarı/hedef ve ana eylem yeşil #43D9A0.
- **Ana menü** (`lib/screens/home_screen.dart`): logo, "İki telefon. Tek
  oyun.", "Oyna" (mevcut multiplayer akışını açar), "Nasıl Oynanır?" ve
  ikincil "Geliştirici araçları" (yerel kontrol prototipi; sensör ekranı
  oradan açılır). 320×568 dp ve büyütülmüş metin (2,0×'e kadar) desteklenir.
- Bağlantı ve bekleme odası Aşama 4.1'de, oyun ekranı Aşama 4.2'de yeniden
  tasarlandı (aşağıya bakın). Yerel prototip ekranı henüz eski görünümdedir.

## Bağlantı durumu iyileştirmeleri (Aşama 4.4)

Fiziksel cihaz testinde (Aşama 4.3) bulunan sorunlar:

- **Bağlantı çipi:** dar çipte "Yeniden bağlanılıyor…" kırpılıyordu. Çipte kısa
  etiket ("Bağlı" / "Bağlanıyor…" / "Bağlantı yok"); etiket kısaltılmaz, sığmazsa
  bütünüyle küçülür (`DengeStatusLabel.scaleDown`). Ekran okuyucu tam durumu okur
  ("Bağlantı durumu: yeniden bağlanılıyor"); uzun metin bantta.
- **Labirent sabit:** bağlantı bandı veya bildirim açılınca labirent küçülmez ve
  yerinden oynamaz. Normal yerleşim önceki gibidir; geçici içerik görünürken
  labirent son normal geometride kalır, alt panel labirentin altındaki alanı alıp
  gerekirse kendi içinde kayar; bant gelince panel başa kaydırılır.
- **Bayat kontrol durumu yok:** kendi bağlantın kopukken iki kontrol göstergesinin
  yerine "Bağlantın yok; kontrol durumu bilinmiyor." satırı gösterilir ve top etkin
  çizilmez (son snapshot bayattır). Bağlantı henüz kopmuş görünmese de duraklatılmamış
  etkin turda 1,5 sn snapshot gelmezse (sessiz yol kaybı; istemci ping'i kopmayı
  4–8 sn'de fark eder) "Sunucudan veri gelmiyor; kontrol durumu bilinmiyor." gösterilir.
  Sunucu duraklamada snapshot göndermediği için duraklama bu kurala girmez.
- Sunucu tarafında heartbeat 10 sn → 4 sn: sessiz kopma ~4–8 sn'de algılanır
  (ayrıntı: `server/docs/protocol.md` §10).

## Oyun ekranı ve labirent (Aşama 4.2)

- **Yerleşim:** üstte bölüm adı/zorluk, rol çipi (X camgöbeği, Y turuncu) ve
  bağlantı durumu; ortada kalan alanın tamamını kullanan kare labirent
  (kaydırma yok; 320×568 dp'de de tamamen görünür); altta kontrol göstergeleri
  (iki oyuncu, metin + simge), kendi eğim göstergesi, kalibrasyon ve varsayılan
  kapalı "Teknik bilgiler" (mevcut tüm ölçümler: evre, snapshot, yetkili/çizilen
  top, kare süreleri, girdi/snapshot/sensör Hz, yeniden bağlanma sayaçları).
  Alt panel büyürse kendi içinde kayar; labirent en az yarı yüksekliği korur.
- **Labirent çizimi** (`lib/game/multiplayer/maze_painter.dart`): durağan katman
  (`MazeBoardPainter`: lacivert zemin, ince ızgara dokusu, iç pahlı duvarlar,
  tehlike kenarlı delikler, yeşil hedef halkası, çerçeve) ayrı RepaintBoundary
  içinde yalnızca boyut değişince çizilir; her karede yalnızca top (`MazePainter`,
  ucuz tek daire gölge) çizilir. Tüm efektler sunucu geometrisinin sınırları
  içindedir (duvar dikdörtgeni, delik/hedef yarıçapı); çerçeve alanın dışındaki
  paydadır. 67 ms interpolasyon ve ticker davranışı değişmedi.
- **Durumlar:** 3–2–1 geri sayım (sunucu süresinden), duraklama katmanı (labirent
  ve top görünür kalır; ayrıntı ve "Vazgeç/Tekrar Dene" alt paneldeki bantta),
  yeniden kalibrasyon ipucu, "Başardınız!" / "Kaybettiniz" kartı (süre = sunucu
  adımı / physicsHz; kart topun karşı yarısında). Ev sahibine "Lobiye Dön",
  misafire bekleme metni; anında yeniden başlatma gibi desteklenmeyen düğme yoktur.
- **Bildirimler:** kısa ömürlü olumlu bildirimler kendi bağlantım ya da diğer
  oyuncu koptuğunda ve tur bitince kalkar.

## Bağlantı ve bekleme odası (Aşama 4.1)

- **Bağlantı ekranı:** bağlantı durumu kartı (Bağlı değil / Bağlanıyor… /
  Bağlı / Bağlantı hatası / Yeniden deneniyor…) ve tek ana eylem; belirgin
  "Oda Oluştur" ve altı hücreli oda kodu girişi (yalnızca harf/rakam, otomatik
  büyük harf, klavyenin "git" eylemiyle katılma). Sunucu adresi ikincil,
  katlanır "Sunucu ayarları" bölümündedir.
- **Sunucu adresi kaynağı** (`lib/network/server_endpoint.dart`), öncelik
  sırasıyla: (1) bu uygulama oturumunda son başarılı adres (yalnızca bellek;
  ekrandan çıkıp girince korunur, uygulama kapanınca silinir), (2) derleme
  yapılandırması, (3) yalnızca emülatörde `ws://10.0.2.2:8080/ws`, (4) fiziksel
  veya bilinmeyen cihazda boş alan ve yerel ağ adresi açıklaması. Aşama 8.5'ten
  beri (4) canlı sunucudur ve release derlemede yalnızca canlı/`wss://` adres
  kullanılır (yukarıya bakın).
- **Üretim sunucusu:** Aşama 8.5'ten beri varsayılan `wss://denge.melihugur.com/ws`;
  `--dart-define=DENGE_SERVER_URL=wss://…/ws` ile başka bir adres verilebilir,
  geçersiz değer yok sayılır.
- **Emülatör algılama:** `MainActivity.kt` içindeki `denge/device` kanalı
  (yalnızca `android.os.Build` alanları; izin ve paket gerekmez). Algılanamazsa
  fiziksel cihaz gibi davranılır.
- **Bekleme odası:** büyük ve dokununca kopyalanan oda kodu; X (camgöbeği) ve
  Y (turuncu) oyuncu kartları; durumlar renk + simge + metinle (Bekleniyor,
  Çevrimiçi, Kalibrasyon gerekli, Hazır, Yeniden bağlanıyor, Bağlantı yok);
  kısa kalibrasyon adımları ve eksen göstergesi; zorluk bilgili bölüm kartları
  (yalnızca ev sahibi seçer); "Hazırım" ve (yalnızca ev sahibinde) "Oyunu
  Başlat". Başlatma yetkisi ve kalibrasyon kuralları değişmedi.
- **Bildirimler:** türü (başarı/bilgi/uyarı) ve ait olduğu oda tutulur. Başka
  odaya girilince eski odanın bildirimleri, bilinçli ayrılmada eski başarı
  bildirimleri temizlenir; başarı bildirimleri sonraki kullanıcı işleminde
  veya tur başlayınca kalkar. Hatalar ve bağlantı durumu etkilenmez; bildirim
  kullanıcı tarafından kapatılabilir.

## Çok oyunculu geliştirme istemcisi (Aşama 3.3A)

- ~~Açılışta geçici geliştirme menüsü~~: Aşama 4.0'da ana menüyle değişti
  (yukarıya bakın). Yerel prototip ve multiplayer ekranı yine ayrı rotalardır;
  yerel prototipten çıkınca sensör aboneliği ve fizik ticker'ı kapanır,
  multiplayer ekranı sensör aboneliğini yalnızca odadayken açar.
- Varsayılan sunucu adresi `ws://10.0.2.2:8080/ws` (Android emülatöründen
  bilgisayardaki sunucu; Aşama 4.1'den beri yalnızca emülatörde önerilir).
  Adres ekrandan değiştirilebilir; yalnızca `ws://` ve
  `wss://` kabul edilir, kullanıcı adı/parola içeren adresler reddedilir.
  Port 8080 Windows'un ayrılmış aralığındaysa sunucu başka portla başlatılır
  (`PORT=18080`) ve adres buna göre girilir.
- Protokol sözleşmesi: `../server/docs/protocol.md` (sürüm 1). İstemci
  modelleri sunucu mesajlarını çalışma zamanında doğrular; test fixture'ları
  (`test/fixtures/server_messages.json`) derlenmiş sunucudan yakalanmıştır.
- ~~Geçici MVP politikası (3.3A/3.3B)~~: arka planda odadan ayrılma politikası
  Aşama 3.4B'de değişti (aşağıya bakın). Sunucu `resumeToken` vermezse (Aşama
  3.4A öncesi sunucu) eski davranış sürer: arka planda `leave_room` + kapanış.

## Multiplayer oyun (Aşama 3.3B)

- **Sensör:** Lobiye girilince tek ivmeölçer aboneliği açılır (yerel
  prototiple aynı anda çalışmaz; odadan çıkınca/bağlantı kapanınca kapanır).
  Mevcut `AccelerometerService` → `TiltProcessor` → `GameAxisMapper` hattı ve
  parametreleri (100 ms low-pass, 4,9 m/s² ölçek, 0,08 ölü bölge, 500 ms veri
  süresi) değişmeden kullanılır.
- **Kalibrasyon:** Lobide "Kalibre Et" (telefon yatay ve sabit, ~1 sn).
  Kalibrasyon olmadan "Hazırım" etkin olmaz; lobide hazırken kalibrasyon
  düşerse hazır olma otomatik iptal edilir. Oyunda "Yeniden Kalibre Et"
  kullanılabilir; bu sırada sunucuya `null` (geçersiz) gider ve top durur.
- **Roller:** Rol yalnızca sunucunun oda kaydından gelir. X oyuncusu yalnızca
  oyunX (= −kontrolX), Y oyuncusu yalnızca oyunY (= +kontrolY) gönderir.
- **Girdi:** Yalnızca `playing` evresinde ~30 Hz; değer değişmese de
  gönderilir; geçersizse `null`, geçerli nötr `0`. Gecikme sonrası toplu
  gönderim yoktur; iki gönderim arası en az 25 ms (≤40/sn, sunucu sınırı 45/sn).
- **Çizim:** Labirent `game_started` geometrisinden `CustomPaint` ile çizilir.
  Top, sunucu snapshot'ları arasında ~67 ms gecikmeli doğrusal interpolasyonla
  gösterilir (yalnızca görsel; prediction/extrapolation yok; sonuçta kesin
  sunucu konumu).
- **Emülatörde test:** `adb -s emulator-5554 emu sensor set acceleration x:y:z`
  ile ivme değiştirilebilir (düz: `0:0:9.80665`). Port 8080 Windows'un ayrılmış
  aralığındaysa sunucu `PORT=18080` ile başlatılır; adres
  `ws://10.0.2.2:18080/ws`.
- Debug derlemede oyun sırasında 5 sn'de bir tek satırlık ölçüm özeti
  `[DengeMP]` etiketiyle loglanır (her örnek loglanmaz).

## Otomatik yeniden bağlanma (Aşama 3.4B)

- **Token:** `room_created`/`room_joined` yanıtındaki `resumeToken` yalnızca
  bellekte tutulur (`ResumeToken`, `toString` değeri göstermez); diske, günlüğe
  veya arayüze yazılmaz. Oda üyeliği boyunca sabittir (sunucu Aşama 3.4A.1).
- **Beklenmedik kopma:** oda, rol, bölüm ve tur ekranı korunur; top sunucunun
  son yetkili konumunda durur ("Oyun duraklatıldı."). Yeni WebSocket açılır,
  `welcome` beklenir, `resume_room` gönderilir; başarıda kurtarılan oyuncu
  kimliği kullanılır ve interpolasyon tamponu yetkili snapshot'tan yeniden
  başlar. Aynı anda tek bağlantı ve tek kurtarma işlemi vardır.
- **Yanıtlar:** `SESSION_ACTIVE` → 2,5 sn sonra aynı bağlantıdan yeniden;
  `RATE_LIMITED` → 4/7/10 sn; `RESUME_FAILED` → denemeler durur, "Yeniden
  bağlanma süresi doldu."; ağ hatası/yanıt zaman aşımı → token korunur, 1-2-3-5 sn
  geri çekilmeyle yeni bağlantı. Yerel deneme bütçesi 45 sn / 20 denemedir
  (sunucunun 30 sn'lik süresi değildir); dolunca "Tekrar Dene" / "Vazgeç".
- **Sessiz kopma:** istemci 4 sn'de bir WebSocket ping gönderir; pong gelmezse
  bağlantı en geç ~8 sn'de kapatılır. Snapshot gelmemesi (sunucu duraklaması)
  kopma sayılmaz.
- **Girdi:** kurtarma bitmeden, duraklamada (`paused`, diğer oyuncu kopuk) ve
  lobi/geri sayımda gönderilmez. Aynı turda `seq` sıfırlanmadan sürer. Sensör
  aboneliği kısa ağ kesintisinde korunur (kalibrasyon kaybolmaz).
- **Yaşam döngüsü:** `inactive` → null; `hidden/paused` → `leave_room`
  göndermeden kapanış, arka planda deneme yok; `resumed` → kurtarma. Arka plandan
  dönünce kalibrasyon geçersizdir; yeniden kalibre edilene kadar `null` gider.
- **Bilinçli ayrılma / Vazgeç:** otomatik yeniden bağlanma yapılmaz; çevrimdışı
  vazgeçmede sunucudaki üyelik süre dolunca sunucuda sonlanır.
- Test fixture'ları: `test/fixtures/server_messages_reconnect.json` (gerçek
  sunucudan yakalanmış; yalnızca token değerleri yer tutucudur).
