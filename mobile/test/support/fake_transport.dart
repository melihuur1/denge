import 'dart:async';
import 'dart:convert';

import 'package:denge/network/socket_transport.dart';

/// Elle yönetilen sahte WebSocket taşıması.
///
/// [stream] tek abonelikli bir akıştır: ikinci kez dinlenirse hata verir;
/// böylece "tek stream aboneliği" kuralı doğrudan sınanır.
class FakeTransport implements SocketTransport {
  FakeTransport(this.uri, this.connectTimeout) {
    _controller = StreamController<Object?>(
      onListen: () => listenCount++,
      onCancel: () => cancelCount++,
    );
  }

  final Uri uri;
  final Duration connectTimeout;
  late final StreamController<Object?> _controller;
  final Completer<void> _ready = Completer<void>();
  final List<String> sent = <String>[];
  int listenCount = 0;
  int cancelCount = 0;
  int closeCalls = 0;
  int? localCloseCode;
  int? _remoteCloseCode;

  bool get closed => closeCalls > 0;

  /// Gönderilen mesajlar JSON olarak.
  List<Map<String, Object?>> get sentJson => [
        for (final text in sent) jsonDecode(text) as Map<String, Object?>,
      ];

  Map<String, Object?> get lastSent => sentJson.last;

  /// Son gönderilen mesajın requestId'si.
  String get lastRequestId => lastSent['requestId']! as String;

  /// Türüne göre son gönderilen mesaj.
  Map<String, Object?> lastOfType(String type) =>
      sentJson.lastWhere((m) => m['type'] == type);

  @override
  Future<void> get ready => _ready.future;

  @override
  Stream<Object?> get stream => _controller.stream;

  @override
  int? get closeCode => _remoteCloseCode;

  @override
  void send(String text) {
    if (closed) return;
    sent.add(text);
  }

  @override
  void close(int code, String reason) {
    closeCalls++;
    localCloseCode ??= code;
  }

  // --- Sunucu tarafı ---

  void open() {
    if (!_ready.isCompleted) _ready.complete();
  }

  /// Bağlantı kurulamadı (ör. reddedildi).
  void failToConnect(Object error) {
    if (!_ready.isCompleted) _ready.completeError(error);
    if (!_controller.isClosed) {
      _controller.addError(error);
      unawaited(_controller.close());
    }
  }

  void serverSend(String text) {
    if (!_controller.isClosed) _controller.add(text);
  }

  void serverSendBinary(List<int> bytes) {
    if (!_controller.isClosed) _controller.add(bytes);
  }

  void serverClose([int? code]) {
    _remoteCloseCode = code;
    if (!_controller.isClosed) unawaited(_controller.close());
  }
}

/// [TransportConnector] olarak kullanılan sahte fabrika.
class FakeConnector {
  final List<FakeTransport> created = <FakeTransport>[];

  /// Ayarlanırsa bağlantı oluşturulurken senkron olarak fırlatılır.
  Object? throwOnConnect;

  FakeTransport get last => created.last;

  SocketTransport call(Uri uri, Duration connectTimeout) {
    final error = throwOnConnect;
    if (error != null) throw error;
    final transport = FakeTransport(uri, connectTimeout);
    created.add(transport);
    return transport;
  }
}
