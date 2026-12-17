// WebSocket taşıma soyutlaması ve web_socket_channel ile gerçek uygulaması.
//
// Bağlantı servisi ([DengeConnection]) yalnızca bu arayüzü kullanır; testler
// sahte bir taşıma enjekte eder.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/status.dart' as ws_status;

/// Tek bir WebSocket bağlantısı.
abstract interface class SocketTransport {
  /// Bağlantı (HTTP yükseltmesi) tamamlanınca biter; kurulamazsa hata verir.
  Future<void> get ready;

  /// Gelen çerçeveler (metin: `String`). **Tek abonelikli** akıştır.
  Stream<Object?> get stream;

  /// Metin çerçevesi gönderir. Kapalı bağlantıda sessizce yok sayılabilir.
  void send(String text);

  /// Bağlantıyı kapatır (tekrar çağrılabilir). Bağlantı henüz kurulmadıysa
  /// bekleyen bağlantı denemesi iptal edilir.
  void close(int code, String reason);

  /// Karşı tarafın kapanış kodu (biliniyorsa).
  int? get closeCode;
}

/// Bağlantı fabrikası: adres ve TCP bağlantı zaman aşımı alır.
typedef TransportConnector = SocketTransport Function(
  Uri uri,
  Duration connectTimeout,
);

/// Normal kapanış kodu (dart:io yalnızca 1000 ve 3000–4999 aralığını kabul eder).
const int kNormalClosure = ws_status.normalClosure;

/// İstemci canlılık yoklaması aralığı (Aşama 3.4B).
///
/// dart:io `WebSocket.pingInterval`: son pong'dan bu süre sonra ping gönderilir;
/// bir aralık daha pong gelmezse bağlantı `1001` ile kapatılır ve akış biter.
/// Sessiz bağlantı kaybı (ağ gidip TCP kapanışı gelmediğinde) böylece en geç
/// 2 × 4 = 8 sn'de tespit edilir. Snapshot akışının durması kopma sayılmaz:
/// sunucu duraklamada snapshot göndermez, ping/pong ise sürer.
const Duration kClientPingInterval = Duration(seconds: 4);

/// web_socket_channel (dart:io) üzerinde gerçek taşıma.
///
/// Heartbeat: dart:io `WebSocket`, sunucunun ping çerçevelerine otomatik pong
/// ile yanıt verir. Ayrıca istemci [kClientPingInterval] ile kendi ping'ini
/// gönderir (sunucunun `ws` kitaplığı otomatik pong verir).
class WebSocketChannelTransport implements SocketTransport {
  WebSocketChannelTransport._(this._channel, this._client) {
    ready = _channel.ready.then((_) {
      _opened = true;
      // Yükseltmeden sonra soket istemciden ayrılır; yeni bağlantı açılmaz.
      _client.close();
    });
    // Çağıran `ready`'yi dinlemese bile hata yakalanmamış sayılmasın.
    ready.catchError((Object _) {});
  }

  /// [uri] adresine bağlanır. TCP bağlantısı [connectTimeout] ile sınırlıdır.
  ///
  /// TLS: `HttpClient` varsayılanı kullanılır; sertifika zinciri ve ana makine
  /// adı sistemin güvenilen kök sertifikalarıyla doğrulanır. Doğrulamayı
  /// atlayan `badCertificateCallback` bilerek tanımlanmaz (Aşama 8.5).
  /// Release derlemede yalnızca `wss://` açılır (ikinci savunma hattı; asıl
  /// denetim adres doğrulamasındadır).
  factory WebSocketChannelTransport.connect(
    Uri uri,
    Duration connectTimeout, {
    Duration? pingInterval = kClientPingInterval,
  }) {
    if (kReleaseMode && uri.scheme != 'wss') {
      throw ArgumentError('Release derlemede yalnızca wss:// bağlantısına izin verilir.');
    }
    final client = HttpClient()..connectionTimeout = connectTimeout;
    final channel = IOWebSocketChannel.connect(
      uri,
      customClient: client,
      pingInterval: pingInterval,
    );
    return WebSocketChannelTransport._(channel, client);
  }

  final IOWebSocketChannel _channel;
  final HttpClient _client;
  bool _opened = false;
  bool _closed = false;

  @override
  late final Future<void> ready;

  @override
  Stream<Object?> get stream => _channel.stream;

  @override
  int? get closeCode => _channel.closeCode;

  @override
  void send(String text) {
    if (_closed) return;
    _channel.sink.add(text);
  }

  @override
  void close(int code, String reason) {
    if (_closed) return;
    _closed = true;
    // Kurulmakta olan bağlantı zorla iptal edilir (soket sızıntısı olmaz).
    if (!_opened) _client.close(force: true);
    unawaited(_channel.sink.close(code, reason).catchError((Object _) {}));
  }
}
