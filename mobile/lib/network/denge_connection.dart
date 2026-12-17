// Denge sunucusuna tek WebSocket bağlantısı: bağlantı yaşam döngüsü,
// `welcome` el sıkışması ve istek/yanıt eşleştirmesi.
//
// Kurallar:
// - Aynı anda yalnızca bir bağlantı ve tek akış aboneliği.
// - Bağlantı, `welcome` alınana kadar hazır (connected) sayılmaz.
// - Her bağlantı denemesinin bir "dönemi" (epoch) vardır; eski bağlantıdan
//   gecikmeli gelen olaylar (veri, hata, kapanış, zamanlayıcı) yok sayılır.
// - Kapanışta abonelik, zamanlayıcılar ve bekleyen istekler temizlenir.
// - Bu sınıf kendiliğinden yeniden bağlanmaz; mutasyon istekleri tekrar
//   gönderilmez. Oda oturumunu kurtarma (Aşama 3.4B) MultiplayerController'da,
//   her denemede yeni bir `connect` çağrısıyla yapılır.
// - Sessiz kopma, gerçek taşımadaki istemci ping'iyle (kClientPingInterval)
//   akış kapanışına dönüşür ve `error` durumu olarak bildirilir.

import 'dart:async';
import 'dart:io';

import 'package:web_socket_channel/web_socket_channel.dart' show WebSocketChannelException;

import 'protocol.dart';
import 'server_message.dart';
import 'socket_transport.dart';

enum DengeConnectionStatus { disconnected, connecting, connected, error }

/// Zamanlayıcı fabrikası (testlerde sahte saat enjekte edilir).
typedef TimerFactory = Timer Function(Duration duration, void Function() callback);

Timer _realTimer(Duration duration, void Function() callback) =>
    Timer(duration, callback);

SocketTransport _realConnector(Uri uri, Duration connectTimeout) =>
    WebSocketChannelTransport.connect(uri, connectTimeout);

enum ConnectionFailureKind {
  /// Bağlantı veya `welcome` süresinde tamamlanmadı.
  timeout,

  /// Cihazın internet bağlantısı yok gibi görünüyor (ad çözümlenemedi, ağ
  /// erişilemez). Aşama 8.5.
  offline,

  /// İnternet var ama sunucuya ulaşılamadı (ret, sıfırlama, yol yok).
  unreachable,

  /// Güvenli bağlantı kurulamadı (TLS el sıkışması / sertifika doğrulaması).
  /// Doğrulama hiçbir koşulda atlanmaz. Aşama 8.5.
  tls,

  /// Sunucu WebSocket yükseltmesini HTTP durumuyla reddetti (503 dolu,
  /// 429 hız sınırı…). Aşama 8.5.
  rejected,

  /// Sunucu bağlantıyı kapattı veya bağlantı koptu.
  closed,

  /// Sunucu protokole uymayan ilk mesaj gönderdi.
  protocol,
}

/// Son bağlantı hatası; [message] kullanıcıya gösterilecek Türkçe metindir.
class ConnectionFailure {
  const ConnectionFailure(this.kind, this.message, {this.closeCode, this.httpStatus});

  final ConnectionFailureKind kind;
  final String message;
  final int? closeCode;

  /// [ConnectionFailureKind.rejected] için sunucunun HTTP durum kodu.
  final int? httpStatus;
}

const String _timeoutMessage =
    'Sunucu zamanında yanıt vermedi. İnternet bağlantını kontrol edip tekrar dene.';

/// Bağlantı kurulurken oluşan hatayı kullanıcıya gösterilecek nedene çevirir
/// (Aşama 8.5). `WebSocketChannelException` içindeki asıl hata açılır.
ConnectionFailure describeConnectError(Object error) {
  var e = error;
  if (e is WebSocketChannelException && e.inner != null) e = e.inner!;
  if (e is TimeoutException) {
    return const ConnectionFailure(ConnectionFailureKind.timeout, _timeoutMessage);
  }
  // HandshakeException ve CertificateException de TlsException'dır.
  if (e is TlsException) {
    return const ConnectionFailure(
      ConnectionFailureKind.tls,
      'Güvenli bağlantı kurulamadı: sunucunun sertifikası doğrulanamadı. '
      'Cihazın tarih ve saatinin doğru olduğunu kontrol et.',
    );
  }
  if (e is WebSocketException) {
    final status = e.httpStatusCode;
    final message = switch (status) {
      503 => 'Sunucu şu anda dolu. Biraz sonra tekrar dene.',
      429 => 'Kısa sürede çok fazla bağlantı denendi. Bir dakika bekleyip tekrar dene.',
      null => 'Sunucu bağlantıyı kabul etmedi.',
      _ => 'Sunucu bağlantıyı kabul etmedi (HTTP $status).',
    };
    return ConnectionFailure(ConnectionFailureKind.rejected, message, httpStatus: status);
  }
  if (e is SocketException && _looksOffline(e)) {
    return const ConnectionFailure(
      ConnectionFailureKind.offline,
      'İnternete bağlanılamıyor. Wi‑Fi veya mobil verinin açık olduğunu kontrol edip tekrar dene.',
    );
  }
  return const ConnectionFailure(
    ConnectionFailureKind.unreachable,
    'Oyun sunucusuna ulaşılamıyor. Sunucu geçici olarak kapalı olabilir; biraz sonra tekrar dene.',
  );
}

/// Ad çözümlenemedi veya ağ erişilemez: cihazın internet bağlantısı yok.
/// Android errno: 101 ENETUNREACH; getaddrinfo: 7 EAI_NODATA, 8 EAI_NONAME.
bool _looksOffline(SocketException e) {
  final text = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
  if (text.contains('failed host lookup') ||
      text.contains('no address associated with hostname') ||
      text.contains('network is unreachable')) {
    return true;
  }
  final code = e.osError?.errorCode;
  return code == 101 || code == 7 || code == 8;
}

enum RequestFailureKind {
  /// Bağlantı hazır değil (welcome alınmadı veya kapalı).
  notConnected,

  /// Yanıt süresinde gelmedi. Sunucuda işlem yine de gerçekleşmiş olabilir.
  timeout,

  /// Yanıt beklenirken bağlantı kapandı.
  disconnected,

  /// Bekleyen istek sınırı dolu.
  tooManyPending,

  /// Sunucu `error` yanıtı verdi ([DengeRequestException.code]).
  serverError,

  /// Sunucu bu istek kimliğine beklenmeyen türde yanıt verdi.
  unexpectedResponse,
}

class DengeRequestException implements Exception {
  const DengeRequestException(this.kind, {this.code, this.serverMessage});

  final RequestFailureKind kind;

  /// Sunucu hata kodu ([RequestFailureKind.serverError] için).
  final String? code;
  final String? serverMessage;

  @override
  String toString() => 'DengeRequestException($kind${code == null ? '' : ', $code'})';
}

/// Bağlantı tanılama sayaçları.
class ConnectionStats {
  int framesReceived = 0;
  int invalidMessages = 0;
  int binaryFrames = 0;
  int unknownMessages = 0;

  /// `requestId` taşıyan ama bekleyen isteği olmayan yanıtlar (ör. zaman
  /// aşımından sonra gelen geç yanıt veya girdi hatası).
  int unmatchedResponses = 0;
  int inputsSent = 0;
}

class _PendingRequest {
  _PendingRequest(this.request, this.completer, this.timer);

  final ClientRequest request;
  final Completer<ServerMessage> completer;
  final Timer timer;
}

class DengeConnection {
  DengeConnection({
    TransportConnector? connector,
    TimerFactory? timerFactory,
    this.connectTimeout = const Duration(seconds: 8),
    this.requestTimeout = const Duration(seconds: 5),
    this.maxPendingRequests = 8,
    this.onStatusChanged,
    this.onMessage,
  })  : _connector = connector ?? _realConnector,
        _timers = timerFactory ?? _realTimer;

  final TransportConnector _connector;
  final TimerFactory _timers;

  /// Bağlantı + `welcome` için toplam süre.
  final Duration connectTimeout;

  /// İstek başına yanıt süresi.
  final Duration requestTimeout;
  final int maxPendingRequests;

  /// Durum değiştiğinde (senkron) çağrılır.
  void Function()? onStatusChanged;

  /// `welcome` sonrası her geçerli sunucu mesajı için (senkron) çağrılır.
  /// İstek yanıtları da iletilir: oda/oyun durumu her zaman sunucu
  /// mesajlarından güncellenir; istek future'ı yalnızca işlemin bittiğini
  /// bildirir.
  void Function(ServerMessage message)? onMessage;

  final ConnectionStats stats = ConnectionStats();

  DengeConnectionStatus _status = DengeConnectionStatus.disconnected;
  ConnectionFailure? _failure;
  String? _playerId;
  Uri? _uri;
  SocketTransport? _transport;
  StreamSubscription<Object?>? _subscription;
  Timer? _connectTimer;
  final Map<String, _PendingRequest> _pending = <String, _PendingRequest>{};
  int _epoch = 0;
  int _requestCounter = 0;
  int _inputCounter = 0;
  int _connectAttempts = 0;
  bool _disposed = false;

  DengeConnectionStatus get status => _status;

  /// Son bağlantı hatası (yalnızca [DengeConnectionStatus.error] durumunda).
  ConnectionFailure? get failure => _failure;

  /// Sunucunun `welcome` ile verdiği oyuncu kimliği (yalnızca bağlıyken).
  String? get playerId => _playerId;

  Uri? get uri => _uri;
  bool get isConnected => _status == DengeConnectionStatus.connected;
  bool get isActive =>
      _status == DengeConnectionStatus.connecting ||
      _status == DengeConnectionStatus.connected;
  int get pendingRequestCount => _pending.length;

  /// Bu nesnenin başlattığı bağlantı denemesi sayısı.
  int get connectAttempts => _connectAttempts;

  /// [uri] adresine bağlanmayı başlatır. Zaten bağlanıyor veya bağlıysa
  /// hiçbir şey yapmaz ve `false` döner (ikinci bağlantı açılmaz).
  bool connect(Uri uri) {
    if (_disposed) throw StateError('DengeConnection kapatıldı (dispose).');
    if (isActive) return false;
    _teardown();
    final epoch = _epoch;
    _connectAttempts++;
    _uri = uri;
    _failure = null;
    _playerId = null;
    _setStatus(DengeConnectionStatus.connecting);

    final SocketTransport transport;
    try {
      transport = _connector(uri, connectTimeout);
    } catch (error) {
      _fail(epoch, _failureFor(error));
      return true;
    }
    _transport = transport;
    _subscription = transport.stream.listen(
      (data) => _onData(epoch, data),
      onError: (Object error) => _onError(epoch, error),
      onDone: () => _onDone(epoch),
    );
    transport.ready.then(
      (_) {},
      onError: (Object error) => _onError(epoch, error),
    );
    _connectTimer = _timers(connectTimeout, () {
      if (epoch != _epoch || _status != DengeConnectionStatus.connecting) return;
      _fail(
        epoch,
        const ConnectionFailure(
          ConnectionFailureKind.timeout,
          _timeoutMessage,
        ),
      );
    });
    return true;
  }

  /// Bağlantıyı kullanıcı isteğiyle kapatır; durum `disconnected` olur.
  void close() {
    if (_disposed) return;
    final wasIdle = _status == DengeConnectionStatus.disconnected;
    _teardown();
    _failure = null;
    _playerId = null;
    if (!wasIdle) _setStatus(DengeConnectionStatus.disconnected);
  }

  /// Kaynakları serbest bırakır; sonrasında bildirim yapılmaz.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    onStatusChanged = null;
    onMessage = null;
    _teardown();
    _status = DengeConnectionStatus.disconnected;
  }

  /// Yanıt beklenen bir istek gönderir. Yanıt (başarı) mesajıyla tamamlanır
  /// veya [DengeRequestException] ile hata verir. `input` bu yolla
  /// gönderilemez ([sendInput]).
  Future<ServerMessage> request(ClientRequest request) {
    if (request.type == ClientMessageType.input) {
      throw ArgumentError('input istekleri sendInput ile gönderilir');
    }
    if (!isConnected) {
      return Future.error(const DengeRequestException(RequestFailureKind.notConnected));
    }
    if (_pending.length >= maxPendingRequests) {
      return Future.error(const DengeRequestException(RequestFailureKind.tooManyPending));
    }
    final requestId = 'r${++_requestCounter}';
    final completer = Completer<ServerMessage>();
    final timer = _timers(requestTimeout, () {
      final pending = _pending.remove(requestId);
      if (pending == null) return;
      pending.completer.completeError(
        const DengeRequestException(RequestFailureKind.timeout),
      );
    });
    _pending[requestId] = _PendingRequest(request, completer, timer);
    _transport!.send(request.encode(requestId));
    return completer.future;
  }

  /// Yanıt beklemeden gönderir (ör. arka plana geçerken odadan ayrılma).
  /// Bekleyen istek tablosuna eklenmez. Bağlı değilse `false`.
  bool sendWithoutResponse(ClientRequest request) {
    if (!isConnected) return false;
    _transport!.send(request.encode('n${++_requestCounter}'));
    return true;
  }

  /// Kontrol girdisini gönderir. Başarılı girdiye sunucu yanıt vermez; bu
  /// nedenle bekleyen istek tablosuna eklenmez. Hata yanıtları
  /// [ConnectionStats.unmatchedResponses] sayacına düşer.
  ///
  /// Bu aşamada otomatik gönderim döngüsü yoktur.
  bool sendInput(ClientRequest input) {
    if (input.type != ClientMessageType.input) {
      throw ArgumentError('sendInput yalnızca input kabul eder');
    }
    if (!isConnected) return false;
    _transport!.send(input.encode('i${++_inputCounter}'));
    stats.inputsSent++;
    return true;
  }

  // -------------------------------------------------------------------------

  void _onData(int epoch, Object? data) {
    if (epoch != _epoch) return;
    stats.framesReceived++;
    if (data is! String) {
      stats.binaryFrames++;
      return;
    }
    final parsed = parseServerMessage(data);
    final message = parsed.message;
    if (message == null) {
      stats.invalidMessages++;
      if (_status == DengeConnectionStatus.connecting) {
        _fail(
          epoch,
          const ConnectionFailure(
            ConnectionFailureKind.protocol,
            'Sunucu Denge protokolüne uygun yanıt vermedi.',
          ),
        );
      }
      return;
    }

    if (_status == DengeConnectionStatus.connecting) {
      if (message is! WelcomeMessage) {
        _fail(
          epoch,
          const ConnectionFailure(
            ConnectionFailureKind.protocol,
            'Sunucu beklenen karşılama (welcome) mesajını göndermedi.',
          ),
        );
        return;
      }
      _connectTimer?.cancel();
      _connectTimer = null;
      _playerId = message.playerId;
      _setStatus(DengeConnectionStatus.connected);
      return;
    }
    if (_status != DengeConnectionStatus.connected) return;

    if (message is WelcomeMessage) {
      stats.unknownMessages++; // ikinci welcome beklenmez; yok sayılır
      return;
    }
    if (message is UnknownServerMessage) stats.unknownMessages++;

    // Önce durum güncellenir (senkron), sonra istek tamamlanır (mikro görev).
    onMessage?.call(message);
    if (epoch != _epoch) return; // dinleyici bağlantıyı kapatmış olabilir

    final requestId = message.requestId;
    if (requestId == null) return;
    final pending = _pending.remove(requestId);
    if (pending == null) {
      stats.unmatchedResponses++;
      return;
    }
    pending.timer.cancel();
    if (message is ErrorMessage) {
      pending.completer.completeError(DengeRequestException(
        RequestFailureKind.serverError,
        code: message.code,
        serverMessage: message.message,
      ));
    } else if (pending.request.successResponseTypes.contains(message.type)) {
      pending.completer.complete(message);
    } else {
      pending.completer.completeError(
        const DengeRequestException(RequestFailureKind.unexpectedResponse),
      );
    }
  }

  void _onError(int epoch, Object error) {
    if (epoch != _epoch) return;
    _fail(epoch, _failureFor(error));
  }

  void _onDone(int epoch) {
    if (epoch != _epoch) return;
    final code = _transport?.closeCode;
    final connecting = _status == DengeConnectionStatus.connecting;
    _fail(
      epoch,
      ConnectionFailure(
        ConnectionFailureKind.closed,
        connecting ? 'Sunucu bağlantıyı kabul etmedi.' : _closeMessage(code),
        closeCode: code,
      ),
    );
  }

  void _fail(int epoch, ConnectionFailure failure) {
    if (epoch != _epoch || _disposed) return;
    _teardown();
    _failure = failure;
    _playerId = null;
    _setStatus(DengeConnectionStatus.error);
  }

  /// Geçerli bağlantıyı tamamen söker ve dönemi ilerletir; eski bağlantının
  /// tüm geri çağrıları bundan sonra etkisizdir.
  void _teardown() {
    _epoch++;
    _connectTimer?.cancel();
    _connectTimer = null;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel().catchError((Object _) {}));
    }
    final transport = _transport;
    _transport = null;
    transport?.close(kNormalClosure, 'client_close');
    final pending = List<_PendingRequest>.of(_pending.values);
    _pending.clear();
    for (final request in pending) {
      request.timer.cancel();
      request.completer.completeError(
        const DengeRequestException(RequestFailureKind.disconnected),
      );
    }
  }

  void _setStatus(DengeConnectionStatus status) {
    if (_status == status) return;
    _status = status;
    onStatusChanged?.call();
  }

  static ConnectionFailure _failureFor(Object error) => describeConnectError(error);

  static String _closeMessage(int? code) => switch (code) {
        // 1001: sunucu kapanışı veya istemci ping'inin yanıtsız kalması (sessiz ağ kopması).
        1001 => 'Bağlantı kesildi: sunucu yeniden başlıyor olabilir ya da ağ bağlantısı koptu.',
        1008 => 'Sunucu bağlantıyı kapattı: çok fazla mesaj gönderildi.',
        1009 => 'Sunucu bağlantıyı kapattı: mesaj çok büyük.',
        1013 => 'Sunucu dolu; daha sonra yeniden deneyin.',
        _ => 'Sunucu bağlantısı koptu.',
      };
}
