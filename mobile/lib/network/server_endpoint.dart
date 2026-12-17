// Aşama 4.1 + 8.5: sunucu adresinin kaynağı, derleme türüne göre bağlantı
// politikası ve uygulama açık kaldığı sürece son başarılı adresin hatırlanması
// (yalnızca bellek; disk kullanılmaz).
//
// Release derleme (Aşama 8.5):
//   - Varsayılan adres canlı sunucudur: wss://denge.melihugur.com/ws. Kullanıcı
//     adres veya IP girmez; "Sunucu ayarları" bölümü gösterilmez.
//   - Yalnızca şifreli `wss://` kabul edilir. Derleme yapılandırmasıyla verilen
//     `ws://` adres de yok sayılır. TLS sertifika doğrulaması hiçbir yerde
//     kapatılmaz (dart:io varsayılanı: sistemin güvenilen kök sertifikaları).
//
// Debug/profile derleme (geliştirici araçları korunur), öncelik:
//   1. Bu uygulama oturumunda son başarılı bağlantının adresi.
//   2. Derleme yapılandırması: --dart-define=DENGE_SERVER_URL=wss://…/ws
//   3. Emülatörde: bilgisayardaki yerel sunucu (10.0.2.2).
//   4. Fiziksel/bilinmeyen cihazda: canlı sunucu.
//   Geliştirici, "Sunucu ayarları" bölümünden yerel ağ adresi (ws://) girebilir.

import 'package:flutter/foundation.dart' show kReleaseMode;

import '../platform/device_kind.dart';
import 'protocol.dart';

/// Canlı (üretim) Denge sunucusu (Aşama 8.2/8.3'te yayına alındı).
const String kProductionServerAddress = 'wss://denge.melihugur.com/ws';

/// Derleme yapılandırmasıyla verilen sunucu adresi (boş = tanımsız).
const String kConfiguredServerAddress = String.fromEnvironment('DENGE_SERVER_URL');

/// Android emülatöründen bilgisayardaki sunucuya varsayılan adres.
const String kEmulatorServerAddress = kDefaultServerAddress;

enum ServerAddressSource {
  /// Bu oturumda son başarılı bağlantı.
  remembered,

  /// Derleme yapılandırması (DENGE_SERVER_URL).
  configured,

  /// Emülatör → bilgisayardaki sunucu (10.0.2.2); yalnızca debug/profile.
  emulator,

  /// Canlı sunucu ([kProductionServerAddress]).
  production,
}

typedef InitialServerAddress = ({String address, ServerAddressSource source});

class ServerAddressBook {
  ServerAddressBook({
    required this.deviceKind,
    String configuredAddress = kConfiguredServerAddress,
    this.releaseMode = kReleaseMode,
  })  : _configured = _validOrNull(configuredAddress, allowInsecure: !releaseMode),
        configuredAddressInvalid = configuredAddress.trim().isNotEmpty &&
            _validOrNull(configuredAddress, allowInsecure: !releaseMode) == null;

  final DeviceKind deviceKind;

  /// Release derleme: yalnızca `wss://`, adres alanı yok (testlerde verilir).
  final bool releaseMode;

  final String? _configured;

  /// Derleme yapılandırmasında adres verildi ama geçersiz veya bu derlemede
  /// izinsiz (release'te `ws://`); yok sayıldı.
  final bool configuredAddressInvalid;

  String? _lastSuccessful;

  /// Şifresiz `ws://` bağlantısına izin var mı (yalnızca debug/profile).
  bool get allowsInsecure => !releaseMode;

  /// Kullanıcı sunucu adresini değiştirebilir mi (geliştirici ayarları).
  bool get allowsCustomAddress => !releaseMode;

  static String? _validOrNull(String address, {required bool allowInsecure}) {
    final text = address.trim();
    if (text.isEmpty) return null;
    return parseServerAddress(text, allowInsecure: allowInsecure).isValid ? text : null;
  }

  String? get configuredAddress => _configured;
  String? get lastSuccessful => _lastSuccessful;

  /// Bağlantının açılıştaki adresi ve kaynağı. Her zaman bir adres vardır.
  InitialServerAddress get initial {
    final remembered = _lastSuccessful;
    if (remembered != null) return (address: remembered, source: ServerAddressSource.remembered);
    final configured = _configured;
    if (configured != null) return (address: configured, source: ServerAddressSource.configured);
    if (!releaseMode && deviceKind.isEmulator) {
      return (address: kEmulatorServerAddress, source: ServerAddressSource.emulator);
    }
    return (address: kProductionServerAddress, source: ServerAddressSource.production);
  }

  /// Sunucu `welcome` gönderdiğinde (bağlantı hazır) çağrılır.
  void rememberSuccess(String address) {
    final valid = _validOrNull(address, allowInsecure: allowsInsecure);
    if (valid != null) _lastSuccessful = valid;
  }
}
