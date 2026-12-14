// Aşama 4.1: sunucu adresinin kaynağı ve uygulama açık kaldığı sürece son
// başarılı adresin hatırlanması (yalnızca bellek; disk kullanılmaz).
//
// Öncelik:
//   1. Bu uygulama oturumunda son başarılı bağlantının adresi.
//   2. Derleme yapılandırması: --dart-define=DENGE_SERVER_URL=wss://…/ws
//      (üretim sunucusu için; henüz tanımlı değildir).
//   3. Yalnızca emülatörde: bilgisayardaki sunucu (10.0.2.2).
//   4. Fiziksel/bilinmeyen cihaz: adres yok; kullanıcı girer.

import '../platform/device_kind.dart';
import 'protocol.dart';

/// Derleme yapılandırmasıyla verilen sunucu adresi (boş = tanımsız).
const String kConfiguredServerAddress = String.fromEnvironment('DENGE_SERVER_URL');

/// Android emülatöründen bilgisayardaki sunucuya varsayılan adres.
const String kEmulatorServerAddress = kDefaultServerAddress;

enum ServerAddressSource {
  /// Bu oturumda son başarılı bağlantı.
  remembered,

  /// Derleme yapılandırması (DENGE_SERVER_URL).
  configured,

  /// Emülatör → bilgisayardaki sunucu (10.0.2.2).
  emulator,

  /// Bilinen adres yok.
  none,
}

typedef InitialServerAddress = ({String address, ServerAddressSource source});

class ServerAddressBook {
  ServerAddressBook({
    required this.deviceKind,
    String configuredAddress = kConfiguredServerAddress,
  }) : _configured = _validOrNull(configuredAddress),
       configuredAddressInvalid =
           configuredAddress.trim().isNotEmpty && _validOrNull(configuredAddress) == null;

  final DeviceKind deviceKind;
  final String? _configured;

  /// Derleme yapılandırmasında adres verildi ama geçersiz (yok sayıldı).
  final bool configuredAddressInvalid;

  String? _lastSuccessful;

  static String? _validOrNull(String address) {
    final text = address.trim();
    if (text.isEmpty) return null;
    return parseServerAddress(text).isValid ? text : null;
  }

  String? get configuredAddress => _configured;
  String? get lastSuccessful => _lastSuccessful;

  /// Bağlantı ekranının açılıştaki adresi ve kaynağı.
  InitialServerAddress get initial {
    final remembered = _lastSuccessful;
    if (remembered != null) return (address: remembered, source: ServerAddressSource.remembered);
    final configured = _configured;
    if (configured != null) return (address: configured, source: ServerAddressSource.configured);
    if (deviceKind.isEmulator) {
      return (address: kEmulatorServerAddress, source: ServerAddressSource.emulator);
    }
    return (address: '', source: ServerAddressSource.none);
  }

  /// Sunucu `welcome` gönderdiğinde (bağlantı hazır) çağrılır.
  void rememberSuccess(String address) {
    final valid = _validOrNull(address);
    if (valid != null) _lastSuccessful = valid;
  }
}
