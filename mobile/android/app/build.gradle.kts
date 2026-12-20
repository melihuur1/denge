import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ---------------------------------------------------------------------------
// Üretim imzası (Aşama 8.6) — ayrıntı: mobile/docs/android-release-signing.md
//
// * Release derlemesi YALNIZCA Denge'nin üretim anahtarıyla imzalanır; debug
//   anahtarına geri düşme yoktur. Ayar eksikse release paketleme anlaşılır bir
//   hatayla durur. Debug/profile derlemeleri, `flutter analyze` ve
//   `flutter test` (CI dahil) bu ayarlara hiç ihtiyaç duymaz.
// * Gizli olmayan ayarlar (keystore yolu, anahtar takma adı) Git'e girmeyen
//   android/key.properties dosyasından ya da DENGE_KEYSTORE / DENGE_KEY_ALIAS
//   ortam değişkenlerinden okunur.
// * Parola YALNIZCA DENGE_SIGNING_PASSWORD ortam değişkeninden okunur
//   (tool/build_release_apk.ps1 gizli girişle sorar). Dosyaya, komut
//   argümanına veya günlüğe yazılmaz; key.properties'te parola satırı varsa
//   derleme reddedilir.
// * android/release-certificate.sha256 varsa imzalayan sertifikanın SHA-256
//   parmak izi onunla aynı olmak zorundadır (başka bir anahtarla imzalanmış
//   güncelleme telefonlarda mevcut kurulumun üzerine kurulamaz).
// ---------------------------------------------------------------------------
val signingProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.isFile) file.inputStream().use { load(it) }
}

fun signingSetting(envName: String, propertyName: String): String? =
    providers.environmentVariable(envName).orNull?.trim()?.takeIf { it.isNotEmpty() }
        ?: signingProperties.getProperty(propertyName)?.trim()?.takeIf { it.isNotEmpty() }

val releaseStoreFile: File? =
    signingSetting("DENGE_KEYSTORE", "storeFile")?.let { rootProject.file(it) }
val releaseKeyAlias: String? = signingSetting("DENGE_KEY_ALIAS", "keyAlias")
val releasePassword: String? =
    providers.environmentVariable("DENGE_SIGNING_PASSWORD").orNull?.takeIf { it.isNotEmpty() }

val releaseSigningProblem: String? = when {
    signingProperties.stringPropertyNames().any {
        it.equals("storePassword", ignoreCase = true) || it.equals("keyPassword", ignoreCase = true)
    } ->
        "android/key.properties parola içermemeli: storePassword/keyPassword satırlarını silin. " +
            "Parola yalnızca DENGE_SIGNING_PASSWORD ortam değişkeninden okunur."
    releaseStoreFile == null ->
        "Üretim keystore yolu tanımlı değil: android/key.properties içine storeFile=... yazın " +
            "(ya da DENGE_KEYSTORE ortam değişkeni)."
    releaseStoreFile.isFile != true ->
        "Üretim keystore dosyası bulunamadı: ${releaseStoreFile.path}"
    releaseKeyAlias == null ->
        "Anahtar takma adı tanımlı değil: android/key.properties içine keyAlias=... yazın " +
            "(ya da DENGE_KEY_ALIAS ortam değişkeni)."
    releasePassword == null ->
        "DENGE_SIGNING_PASSWORD ortam değişkeni yok. Release APK'yı mobile/tool/build_release_apk.ps1 " +
            "ile derleyin; parola gizli girişle sorulur."
    else -> null
}

fun sha256Fingerprint(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(":") { "%02X".format(it) }

// Paketlemeden önce çalışır: keystore'u açar, anahtarı doğrular, debug
// sertifikasını ve (sabitlenmişse) farklı bir sertifikayı reddeder.
val verifyReleaseSigning by tasks.registering {
    group = "verification"
    description = "Release imzasının Denge üretim anahtarıyla yapılacağını doğrular."
    doLast {
        releaseSigningProblem?.let { throw GradleException(it) }
        val storeFile = releaseStoreFile!!
        val alias = releaseKeyAlias!!
        val password = releasePassword!!.toCharArray()
        val keyStore = try {
            KeyStore.getInstance(storeFile, password)
        } catch (e: Exception) {
            throw GradleException("Üretim keystore'u açılamadı: parola yanlış ya da dosya bozuk.")
        }
        if (!keyStore.isKeyEntry(alias)) {
            throw GradleException("Keystore'da '$alias' adlı özel anahtar yok.")
        }
        try {
            keyStore.getKey(alias, password)
        } catch (e: Exception) {
            throw GradleException("'$alias' anahtarı bu parolayla açılamadı.")
        }
        val certificate = keyStore.getCertificate(alias) as X509Certificate
        val subject = certificate.subjectX500Principal.name
        if (subject.contains("CN=Android Debug", ignoreCase = true)) {
            throw GradleException("Release APK debug anahtarıyla imzalanamaz ($subject).")
        }
        val fingerprint = sha256Fingerprint(certificate.encoded)
        val pinFile = rootProject.file("release-certificate.sha256")
        if (pinFile.isFile) {
            val pinned = pinFile.readLines().map { it.trim() }
                .firstOrNull { it.isNotEmpty() && !it.startsWith("#") }
                ?.replace(":", "")?.uppercase()
            if (pinned != fingerprint.replace(":", "")) {
                throw GradleException(
                    "İmzalayan sertifika sabitlenmiş Denge üretim sertifikası değil.\n" +
                        "  Beklenen: ${pinned ?: "(dosya boş)"}\n  Bulunan:  $fingerprint",
                )
            }
            logger.lifecycle("Denge üretim imzası doğrulandı (sabitlenmiş sertifika): $subject")
        } else {
            logger.lifecycle("Denge üretim imzası: $subject")
            logger.warn("Uyarı: android/release-certificate.sha256 yok; sertifika henüz sabitlenmedi.")
        }
        logger.lifecycle("İmza sertifikası SHA-256: $fingerprint")
    }
}

// Dart AOT derlemesi uzun sürdüğü için denetim ondan da önce çalışır.
tasks.matching { it.name == "preReleaseBuild" || it.name == "compileFlutterBuildRelease" }
    .configureEach { dependsOn(verifyReleaseSigning) }

android {
    namespace = "com.melihuur1.denge"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.melihuur1.denge"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningProblem == null) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = releasePassword
                keyAlias = releaseKeyAlias
                // PKCS12 keystore'da anahtar parolası depo parolasıyla aynıdır.
                keyPassword = releasePassword
            }
        }
    }

    buildTypes {
        release {
            // Debug anahtarına geri düşme YOK: ayar eksikse imza yapılandırması
            // boş kalır ve verifyReleaseSigning paketlemeyi durdurur.
            signingConfig =
                if (releaseSigningProblem == null) signingConfigs.getByName("release") else null
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
