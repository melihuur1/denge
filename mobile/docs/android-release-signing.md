# Android üretim imzası ve release APK (Aşama 8.6)

Denge'nin dağıtılan APK'ları yalnızca **Denge üretim anahtarıyla** imzalanır.
Android, bir uygulamanın güncellemesini yalnızca aynı anahtarla imzalanmışsa
mevcut kurulumun üzerine kurar; bu yüzden bu anahtar uygulamanın kalıcı
kimliğidir. Google Play kullanılmadığı için (Play App Signing yok) anahtarın
kaybı veya sızması geri alınamaz.

## Koruma kuralları

| Kural | Nasıl uygulanıyor |
| --- | --- |
| Release asla debug anahtarıyla imzalanmaz | `app/build.gradle.kts` debug'a geri düşmez; `verifyReleaseSigning` görevi paketlemeden önce keystore'u açar ve `CN=Android Debug` sertifikasını reddeder. Ayar eksikse release derlemesi durur. |
| Parola düz metin olarak diske, argümana, günlüğe yazılmaz | Parola yalnızca `DENGE_SIGNING_PASSWORD` ortam değişkeninden okunur; `tool/build_release_apk.ps1` onu gizli girişle sorar ve derleme bitince siler. `key.properties` içinde `storePassword`/`keyPassword` satırı varsa derleme reddedilir. Android Gradle eklentisi güncellik denetimi için parolanın yalnızca özetini (`storePasswordHash`, `keyPasswordHash`) Git'e girmeyen `android/.gradle/` klasöründe tutar; güçlü parola bu yüzden de önemlidir. |
| Sırlar Git'e girmez | Keystore depo dışında (`%USERPROFILE%\.denge-signing\`). `key.properties`, `*.p12`, `*.jks`, `*.keystore`, `*.pem` `.gitignore`'da. Depoda yalnızca `key.properties.example` ve (sabitlendikten sonra) herkese açık sertifika parmak izi bulunur. |
| Yanlış anahtarla güncelleme çıkmaz | `android/release-certificate.sha256` varsa imzalayan sertifika onunla aynı olmak zorundadır (Gradle ve betik ayrı ayrı denetler). |
| CI anahtarsız çalışır | GitHub Actions yalnızca `flutter analyze` ve `flutter test` çalıştırır; APK derlemez, imza ayarına ihtiyaç duymaz. |

Debug ve profile derlemeleri (`flutter run`, `flutter run --profile`,
`flutter build apk --debug`) bu ayarlardan etkilenmez. `flutter run --release`
ve `flutter build apk --release` artık üretim anahtarı ister.

## 1. Tek seferlik: anahtarı oluşturma

Komutları **kendi PowerShell pencerende** çalıştır; parolayı yalnızca orada
yaz. Parola hiçbir komut argümanında yer almaz, `keytool` kendisi sorar ve
yazarken ekranda görünmez.

1. Parolayı önce parola yöneticinde üret ve kaydet: en az 20 karakter ya da
   5–6 rastgele kelime. (PKCS12 keystore'da depo ve anahtar parolası aynıdır;
   tek parola yeterli.)
2. Anahtarı oluştur:

   ```powershell
   $keytool = 'C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe'
   $dir = "$env:USERPROFILE\.denge-signing"
   New-Item -ItemType Directory -Force $dir | Out-Null
   & $keytool -genkeypair -v -keystore "$dir\denge-release.p12" -storetype PKCS12 `
     -alias denge -keyalg RSA -keysize 4096 -sigalg SHA256withRSA -validity 10000 `
     -dname "CN=Denge, O=melihuur1"
   ```

   `Enter keystore password` ve `Re-enter new password` sorularına parolayı
   yaz. RSA 4096 anahtar üretimi birkaç saniye sürebilir. Sertifika
   ~27 yıl (10000 gün) geçerlidir. `-dname` APK'yı inceleyen herkes
   tarafından görülebilir; kişisel bilgi içermemesi için yalnızca uygulama
   adı ve GitHub kullanıcı adı kullanıldı.
3. Sertifikanın parmak izini not al (herkese açık bilgidir):

   ```powershell
   & $keytool -list -v -keystore "$dir\denge-release.p12" -alias denge |
     Select-String 'Owner:|Valid from|SHA256:'
   ```

4. `mobile/android/key.properties` dosyasını oluştur
   (`key.properties.example`'dan kopyala, yolu düzelt; parola yazma):

   ```properties
   storeFile=C:/Users/<kullanici>/.denge-signing/denge-release.p12
   keyAlias=denge
   ```

## 2. Yedekleme (anahtarı oluşturduktan hemen sonra)

- **Parola:** parola yöneticisinde (ör. Bitwarden veya KeePassXC; ücretsiz
  sürümleri yeterli). Parola ile keystore aynı korumasız yerde durmasın.
- **Keystore dosyası:** en az iki ayrı yerde, ikisi de şifreli olarak:
  - parola yöneticisinin aynı kaydına ek dosya olarak (destekliyorsa, ör.
    KeePassXC) ya da
  - BitLocker To Go ile şifrelenmiş, çevrimdışı tutulan bir USB belleğe.
  `.p12` dosyası parolayla şifrelidir; güçlü parolayla kişisel bulut
  depolamasına üçüncü bir kopya koymak da mümkündür, ama parola asla aynı yerde
  olmamalı.
- **Yedeği dene:** yedek kopyayı `keytool -list -keystore <yedek>` ile açıp
  aynı SHA-256 parmak izini gördüğünü doğrula.
- **Kayıp:** keystore veya parola kaybolursa Denge güncellemeleri mevcut
  kurulumların üzerine kurulamaz; herkes uygulamayı silip yeniden kurmak
  zorunda kalır.
- **Sızma:** sızarsa başkası "Denge güncellemesi" gibi görünen APK
  imzalayabilir. Dağıtımı durdur, yeni anahtar oluştur ve kullanıcılara
  bildir.

## 3. Release APK derleme

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mobile\tool\build_release_apk.ps1
```

Betik parolayı sorar, `flutter build apk --release` ile **tek universal APK**
(arm64-v8a, armeabi-v7a, x86_64) derler ve şunları doğrular:

- `apksigner`: imza geçerli, tek imzalayan, v2/v3 şeması (Android 7.0+),
  debug sertifikası değil, sabitlenmiş sertifikayla aynı;
- `aapt2`: paket `com.melihuur1.denge`, sürüm `pubspec.yaml` ile aynı,
  min/target SDK, ABI'ler;
- uygulama kodunda üretim sunucusu `wss://denge.melihugur.com/ws` var.

Çıktı: `mobile/build/dist/denge-<sürüm>.apk` ve yanında
`denge-<sürüm>.apk.sha256` (`sha256sum` biçimi). Yalnızca mevcut APK'yı
yeniden doğrulamak için: `-VerifyOnly`.

Sürüm `pubspec.yaml`'daki `version:` satırından gelir (`1.0.0+1` →
versionName 1.0.0, versionCode 1). Her yeni dağıtımda versionCode artmalıdır;
Android daha düşük versionCode'u güncelleme olarak kabul etmez.

## 4. Sertifikayı sabitleme

İlk üretim derlemesinden sonra imzalayan sertifikanın SHA-256 parmak izi
`mobile/android/release-certificate.sha256` dosyasına yazılır ve depoya
eklenir. Bu değer gizli değildir (APK'yı alan herkes görebilir) ve APK'nın
gerçekten Denge anahtarıyla imzalandığını doğrulamak için yayınlanabilir.

Denge üretim sertifikası (Aşama 8.6'da sabitlendi):

```text
Konu:     CN=Denge, O=melihuur1 (kendinden imzalı, RSA 4096)
Geçerli:  2026-12-18 → 2054-05-05
SHA-256:  B5:98:13:10:21:59:49:A0:6D:E3:69:5C:D7:CA:74:9E:
          4A:1B:62:4B:4B:52:BB:86:64:E7:75:C8:D4:48:B6:1E
```
Dosya varken başka bir anahtarla release derlemesi yapılamaz.

## 5. Elle doğrulama

```powershell
$bt = "$env:LOCALAPPDATA\Android\Sdk\build-tools\36.1.0"
& "$bt\apksigner.bat" verify --verbose --print-certs mobile\build\dist\denge-1.0.0.apk
& "$bt\aapt2.exe" dump badging mobile\build\dist\denge-1.0.0.apk | Select-String 'package:|SdkVersion|native-code'
certutil -hashfile mobile\build\dist\denge-1.0.0.apk SHA256
```

## 6. Telefona kurulum

1. **Eski Denge varsa:** geliştirme sırasında kurulan Denge debug anahtarıyla
   imzalıdır; imzalar farklı olduğu için üretim APK'sı onun üzerine kurulamaz
   ("Uygulama yüklenmedi" / "paket mevcut paketle çakışıyor"). Önce eski
   uygulamayı kaldır (Ayarlar → Uygulamalar → Denge → Kaldır ya da
   `adb uninstall com.melihuur1.denge`). Denge cihazda kalıcı veri tutmaz
   (kalibrasyon her oturumda yeniden yapılır), bu yüzden kaldırmak veri
   kaybettirmez.
2. **APK'yı aktar:** USB ile `adb install mobile\build\dist\denge-1.0.0.apk`
   ya da dosyayı telefona kopyala/gönder.
3. **Özeti karşılaştır (arkadaşlar için):** `.sha256` dosyasındaki değer ile
   indirilen dosyanın SHA-256 özeti aynı olmalı.
4. **Bilinmeyen kaynak izni:** Android 8+ dosyayı açan uygulama için "Bu
   kaynaktan izin ver" ister; Android 7'de Ayarlar → Güvenlik → Bilinmeyen
   kaynaklar.
5. **Play Protect** "tanınmayan uygulama" uyarısı gösterebilir: Play'de
   yayınlanmamış her APK için normaldir; "Yine de yükle".
6. Xiaomi/Redmi (MIUI/HyperOS) ek güvenlik taraması veya USB üzerinden kurulum
   için geliştirici seçeneklerinde "USB üzerinden yükle" izni isteyebilir.

**Doğrulanan (Aşama 8.7):**
- İki Xiaomi telefonda (HyperOS 3 / Android 16 ve MIUI 14 / Android 13) eski debug
  sürümü kaldırıldı ve `adb install` ile kurulum yapıldı.
- Telefondan geri okunan APK'nın SHA-256 özeti dağıtım dosyasıyla aynıydı.
- Güvenlik uyarısı çıkmadı.

Dosyadan kurulum akışı (4. ve 5. adımlar) henüz denenmedi.
