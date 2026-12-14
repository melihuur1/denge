import 'dart:convert';
import 'dart:io';

/// Derlenmiş Denge sunucusundan gerçek WebSocket ile yakalanan ham mesajlar
/// (`test/fixtures/server_messages.json`). Elle yazılmamıştır.
class ServerFixtures {
  ServerFixtures._(this._messages);

  static ServerFixtures? _cached;
  static ServerFixtures? _cachedReconnect;

  static ServerFixtures load() =>
      _cached ??= ServerFixtures._(_read('test/fixtures/server_messages.json'));

  /// Aşama 3.4B: yeniden bağlanma mesajları
  /// (`test/fixtures/server_messages_reconnect.json`). Gerçek sunucudan
  /// yakalanmıştır; yalnızca resumeToken değerleri sabit yer tutucudur.
  static ServerFixtures loadReconnect() => _cachedReconnect ??=
      ServerFixtures._(_read('test/fixtures/server_messages_reconnect.json'));

  static Map<String, String> _read(String path) => Map<String, String>.from(
        (jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>)['messages']!
            as Map<String, Object?>,
      );

  final Map<String, String> _messages;

  Iterable<String> get names => _messages.keys;

  /// Sunucunun gönderdiği ham metin.
  String raw(String name) {
    final text = _messages[name];
    if (text == null) throw ArgumentError('fixture yok: $name');
    return text;
  }

  Map<String, Object?> json(String name) =>
      jsonDecode(raw(name)) as Map<String, Object?>;

  Map<String, Object?> payload(String name) =>
      json(name)['payload']! as Map<String, Object?>;

  /// Gerçek mesajı istemcinin bu bağlantıdaki istek kimliğiyle verir.
  /// Yalnızca zarftaki `requestId` değişir (kimliği istemci seçer).
  String withRequestId(String name, String requestId) {
    final message = json(name);
    message['requestId'] = requestId;
    return jsonEncode(message);
  }

  /// Gerçek mesajın zarfından `requestId` çıkarılmış hâli (olay biçimi).
  String withoutRequestId(String name) {
    final message = json(name)..remove('requestId');
    return jsonEncode(message);
  }

  /// Test amaçlı alan değişikliği (yalnızca istemci korumalarını sınamak için;
  /// sunucunun ürettiği bir mesaj değildir).
  String mutated(String name, void Function(Map<String, Object?> message) change) {
    final message = json(name);
    change(message);
    return jsonEncode(message);
  }
}
