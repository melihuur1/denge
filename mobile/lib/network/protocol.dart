// Denge protokolü sürüm 1 — istemci tarafı sabitler, adres doğrulaması ve
// istemci mesajları. Sözleşmenin kaynağı sunucudaki
// `server/src/network/protocol.ts` ve `messageValidator.ts` dosyalarıdır.

import 'dart:convert';

/// Sunucunun desteklediği tek protokol sürümü.
const int kProtocolVersion = 1;

/// Emülatörden bilgisayardaki geliştirme sunucusuna varsayılan adres.
const String kDefaultServerAddress = 'ws://10.0.2.2:8080/ws';

/// JavaScript'in güvenli tam sayı üst sınırı (`Number.MAX_SAFE_INTEGER`).
const int kMaxSafeInteger = 9007199254740991;

/// Sunucuyla aynı: 1–64 karakter, yalnızca harf, rakam, `_` ve `-`.
final RegExp kRequestIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Sunucuyla aynı tur kimliği biçimi.
final RegExp kRoundIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Sunucunun `payload.roomCode` alan sınırı.
const int kMaxRoomCodeFieldLength = 16;

/// Sunucunun `payload.levelId` alan sınırı.
const int kMaxLevelIdFieldLength = 32;

/// Sunucunun ürettiği oda kodu uzunluğu.
const int kRoomCodeLength = 6;

/// Sunucunun resume token biçimi: 32 bayt base64url (dolgusuz) = 43 karakter.
final RegExp kResumeTokenPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

/// Oda oturumunu kurtarma anahtarı (Aşama 3.4B).
///
/// Yalnızca bellekte tutulur; diske, günlüğe veya arayüze yazılmaz. Değer
/// yalnızca `resume_room` isteği kodlanırken okunur. [toString] ve hata
/// mesajları değeri **içermez**.
final class ResumeToken {
  ResumeToken(String value) : _value = value {
    if (!kResumeTokenPattern.hasMatch(value)) {
      throw ArgumentError('resume token biçimi geçersiz');
    }
  }

  final String _value;

  @override
  bool operator ==(Object other) => other is ResumeToken && other._value == _value;

  @override
  int get hashCode => _value.hashCode;

  @override
  String toString() => 'ResumeToken(<gizli>)';
}

/// Kabul edilen en uzun sunucu adresi.
const int kMaxServerAddressLength = 512;

// ---------------------------------------------------------------------------
// Sunucu adresi
// ---------------------------------------------------------------------------

/// Sunucu adresi doğrulamasının sonucu: [uri] veya [error] doludur.
class ServerAddressResult {
  const ServerAddressResult._(this.uri, this.error);

  final Uri? uri;

  /// Kullanıcıya gösterilecek Türkçe hata.
  final String? error;

  bool get isValid => uri != null;
}

/// Kullanıcının girdiği sunucu adresini doğrular.
///
/// Yalnızca `ws://` ve `wss://`; ana makine zorunlu; kullanıcı adı/parola ve
/// `#` parçası kabul edilmez (RFC 6455). [allowInsecure] `false` iken (release
/// derleme, Aşama 8.5) şifresiz `ws://` de reddedilir; yalnızca `wss://`.
ServerAddressResult parseServerAddress(String input, {bool allowInsecure = true}) {
  ServerAddressResult fail(String message) =>
      ServerAddressResult._(null, message);
  final text = input.trim();
  if (text.isEmpty) return fail('Sunucu adresi boş olamaz.');
  if (text.length > kMaxServerAddressLength) {
    return fail('Sunucu adresi çok uzun.');
  }
  if (text.contains(RegExp(r'\s'))) {
    return fail('Sunucu adresi boşluk içeremez.');
  }
  final Uri uri;
  try {
    uri = Uri.parse(text);
  } on FormatException {
    return fail('Sunucu adresi çözümlenemedi.');
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'ws' && scheme != 'wss') {
    return fail('Adres ws:// veya wss:// ile başlamalı.');
  }
  if (scheme == 'ws' && !allowInsecure) {
    return fail('Bu sürümde yalnızca güvenli (wss://) sunucu adresleri kullanılabilir.');
  }
  // Yetki bölümü (`://` ile ilk `/`, `?` veya `#` arası) `@` içeriyorsa adres
  // kullanıcı bilgisi taşır; boş kullanıcı bilgisi (`ws://@host`) de reddedilir.
  final afterScheme = text.substring(text.indexOf(':') + 1);
  final authority = afterScheme.startsWith('//')
      ? afterScheme.substring(2).split(RegExp(r'[/?#]')).first
      : '';
  if (uri.userInfo.isNotEmpty || authority.contains('@')) {
    return fail('Kullanıcı adı veya parola içeren adresler kabul edilmez.');
  }
  if (uri.host.isEmpty) return fail('Adreste sunucu ana makinesi eksik.');
  if (uri.hasFragment) return fail('Adres # parçası içeremez.');
  // Port ham metinden denetlenir: Dart, `ws` gibi şemalarda `:0`'ı varsayılan
  // port sayıp sessizce siler (adres 80'e yönelirdi).
  final hostPort = authority.replaceFirst(RegExp(r'^\[[^\]]*\]'), '');
  final portMatch = RegExp(r':([^:]*)$').firstMatch(hostPort);
  if (portMatch != null) {
    final port = int.tryParse(portMatch.group(1)!);
    if (port == null || port < 1 || port > 65535) {
      return fail('Port 1–65535 arasında olmalı.');
    }
  }
  return ServerAddressResult._(uri.replace(scheme: scheme), null);
}

// ---------------------------------------------------------------------------
// Oda kodu
// ---------------------------------------------------------------------------

/// Oda kodunu sunucuyla aynı biçimde normalleştirir (kırpma + büyük harf) ve
/// biçimini denetler. Geçersizse `null`.
String? normalizeRoomCode(String input) {
  final code = input.trim().toUpperCase();
  return RegExp('^[A-Z0-9]{$kRoomCodeLength}\$').hasMatch(code) ? code : null;
}

// ---------------------------------------------------------------------------
// İstemci mesajları
// ---------------------------------------------------------------------------

/// İstemci → sunucu mesaj türleri (sunucudaki `CLIENT_MESSAGE_TYPES`).
enum ClientMessageType {
  createRoom('create_room'),
  joinRoom('join_room'),
  leaveRoom('leave_room'),
  selectLevel('select_level'),
  listLevels('list_levels'),
  setReady('set_ready'),
  startGame('start_game'),
  input('input'),
  returnToLobby('return_to_lobby'),
  resumeRoom('resume_room');

  const ClientMessageType(this.wire);

  /// Mesajdaki `type` değeri.
  final String wire;
}

/// Doğrulanmış istemci isteği. Yalnızca sunucunun izin verdiği alanları içerir;
/// oyuncu kimliği, rol, top durumu veya fizik alanı **eklenemez**.
///
/// Alanlar oluşturma sırasında sunucu kurallarıyla doğrulanır; geçersizse
/// [ArgumentError] fırlatılır.
class ClientRequest {
  ClientRequest._(this.type, Map<String, Object?> payload)
      : payload = Map<String, Object?>.unmodifiable(payload);

  factory ClientRequest.createRoom({String? levelId}) =>
      ClientRequest._(ClientMessageType.createRoom, {
        if (levelId != null) 'levelId': _levelId(levelId),
      });

  factory ClientRequest.joinRoom(String roomCode) => ClientRequest._(
        ClientMessageType.joinRoom,
        {'roomCode': _roomCode(roomCode)},
      );

  factory ClientRequest.leaveRoom(String roomCode) => ClientRequest._(
        ClientMessageType.leaveRoom,
        {'roomCode': _roomCode(roomCode)},
      );

  factory ClientRequest.selectLevel(String roomCode, String levelId) =>
      ClientRequest._(ClientMessageType.selectLevel, {
        'roomCode': _roomCode(roomCode),
        'levelId': _levelId(levelId),
      });

  factory ClientRequest.listLevels() =>
      ClientRequest._(ClientMessageType.listLevels, const {});

  factory ClientRequest.setReady(String roomCode, {required bool ready}) =>
      ClientRequest._(ClientMessageType.setReady, {
        'roomCode': _roomCode(roomCode),
        'ready': ready,
      });

  factory ClientRequest.startGame(String roomCode) => ClientRequest._(
        ClientMessageType.startGame,
        {'roomCode': _roomCode(roomCode)},
      );

  factory ClientRequest.returnToLobby(String roomCode) => ClientRequest._(
        ClientMessageType.returnToLobby,
        {'roomCode': _roomCode(roomCode)},
      );

  /// Oda oturumunu kurtarma (Aşama 3.4B). Token sunucunun verdiği değerdir;
  /// oda kodu tek başına yetmez.
  factory ClientRequest.resumeRoom(String roomCode, ResumeToken token) =>
      ClientRequest._(ClientMessageType.resumeRoom, {
        'roomCode': _roomCode(roomCode),
        'resumeToken': token._value,
      });

  /// Tek eksenli kontrol girdisi. [value] oyun ekseninde −1…+1 veya `null`
  /// (sensör geçersiz). Sunucu başarılı girdiye yanıt (ACK) göndermez.
  factory ClientRequest.input({
    required String roomCode,
    required String roundId,
    required int seq,
    required double? value,
  }) {
    if (!kRoundIdPattern.hasMatch(roundId)) {
      throw ArgumentError.value(roundId, 'roundId', 'geçersiz tur kimliği');
    }
    if (seq < 0 || seq > kMaxSafeInteger) {
      throw ArgumentError.value(seq, 'seq', 'güvenli, negatif olmayan tam sayı olmalı');
    }
    if (value != null && (!value.isFinite || value < -1 || value > 1)) {
      throw ArgumentError.value(value, 'value', '−1…+1 arası sonlu sayı olmalı');
    }
    return ClientRequest._(ClientMessageType.input, {
      'roomCode': _roomCode(roomCode),
      'roundId': roundId,
      'seq': seq,
      'value': value,
    });
  }

  final ClientMessageType type;
  final Map<String, Object?> payload;

  /// Başarılı yanıtın sunucu mesaj türleri (`error` her istekte olasıdır).
  /// `input` için boştur: başarılı girdiye yanıt gelmez.
  Set<String> get successResponseTypes => switch (type) {
        ClientMessageType.createRoom => const {'room_created'},
        ClientMessageType.joinRoom => const {'room_joined'},
        ClientMessageType.leaveRoom => const {'room_left'},
        ClientMessageType.selectLevel ||
        ClientMessageType.setReady ||
        ClientMessageType.returnToLobby =>
          const {'room_state'},
        ClientMessageType.listLevels => const {'level_list'},
        ClientMessageType.startGame => const {'game_started'},
        ClientMessageType.input => const <String>{},
        ClientMessageType.resumeRoom => const {'room_resumed'},
      };

  /// Zarfı tam olarak `{v, type, requestId, payload}` alanlarıyla kodlar.
  String encode(String requestId) {
    if (!kRequestIdPattern.hasMatch(requestId)) {
      throw ArgumentError.value(requestId, 'requestId', 'geçersiz istek kimliği');
    }
    return jsonEncode(<String, Object?>{
      'v': kProtocolVersion,
      'type': type.wire,
      'requestId': requestId,
      'payload': payload,
    });
  }

  static String _roomCode(String value) {
    if (value.isEmpty || value.length > kMaxRoomCodeFieldLength) {
      throw ArgumentError.value(value, 'roomCode', '1–$kMaxRoomCodeFieldLength karakter olmalı');
    }
    return value;
  }

  static String _levelId(String value) {
    if (value.isEmpty || value.length > kMaxLevelIdFieldLength) {
      throw ArgumentError.value(value, 'levelId', '1–$kMaxLevelIdFieldLength karakter olmalı');
    }
    return value;
  }
}
