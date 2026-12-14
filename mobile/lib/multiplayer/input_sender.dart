// Multiplayer kontrol girdisi gönderim döngüsü (nominal 30 Hz).
//
// Kurallar:
// - Yalnızca çalıştırıldığında (playing evresi) gönderir; geri sayımda kapalı.
// - Her turda güncel değer okunur (UI önbelleği değil); değişmeyen değer de
//   düzenli gönderilir.
// - `seq` tur içinde kesin artar; yeni roundId'de 0'dan başlar, aynı turda
//   durdurup yeniden başlatmak (geçici duruş, yeniden kalibrasyon) sıfırlamaz.
// - Gecikmeden sonra birikmiş girdiler toplu gönderilmez: takvim kaçırılan
//   aralıkları atlar ve bir sonraki gönderim şimdiden bir aralık sonra olur.
// - Ardışık iki gönderim arası en az [minSpacing] (varsayılan 25 ms → en fazla
//   40 mesaj/sn; sunucu sınırı 45/sn).
// - Başarılı girdiye ACK beklenmez; mesajlar bekleyen istek tablosuna girmez.

import 'dart:async';
import 'dart:collection';

import '../network/denge_connection.dart';
import '../network/protocol.dart';

/// Gönderim tanılama sayaçları.
class InputSenderStats {
  int sent = 0;
  int sentNull = 0;
  int sentThisRound = 0;

  /// En az aralık nedeniyle atlanan anlık gönderimler.
  int skippedForSpacing = 0;

  /// Bağlantı hazır olmadığı için gönderilemeyenler.
  int transmitFailures = 0;

  /// Son gönderilen değer (null = geçersiz).
  double? lastValue;
  int lastSeq = -1;
}

class InputSender {
  InputSender({
    required this.transmit,
    required this.readValue,
    required this.clock,
    TimerFactory? timerFactory,
    this.interval = const Duration(microseconds: 33333),
    this.minSpacing = const Duration(milliseconds: 25),
    this.rateWindow = const Duration(seconds: 2),
  }) : _timers = timerFactory ?? ((d, cb) => Timer(d, cb));

  /// Girdiyi bağlantıya iletir (ACK yok); iletilemezse alse.
  final bool Function(ClientRequest request) transmit;

  /// Kendi ekseninin güncel değeri (geçersizse null).
  final double? Function() readValue;

  /// Monoton saat.
  final Duration Function() clock;
  final TimerFactory _timers;

  /// Nominal gönderim aralığı (30 Hz).
  final Duration interval;

  /// İki gönderim arasındaki en kısa süre.
  final Duration minSpacing;

  /// Ölçülen frekansın hesaplandığı pencere.
  final Duration rateWindow;

  final InputSenderStats stats = InputSenderStats();
  final ListQueue<Duration> _sendTimes = ListQueue<Duration>();

  String? _roomCode;
  String? _roundId;
  int _seq = 0;
  bool _running = false;
  Timer? _timer;
  Duration? _nextDue;
  Duration? _lastSentAt;

  bool get isRunning => _running;
  String? get roundId => _roundId;

  /// Bir sonraki gönderilecek sıra numarası.
  int get nextSeq => _seq;

  /// Son [rateWindow] içindeki gönderimlerden ölçülen frekans (Hz).
  double? get measuredHz {
    _trimRate(clock());
    if (_sendTimes.length < 2) return null;
    final span = _sendTimes.last - _sendTimes.first;
    if (span <= Duration.zero) return null;
    return (_sendTimes.length - 1) * Duration.microsecondsPerSecond / span.inMicroseconds;
  }

  /// Tur için döngüyü başlatır. Aynı tur zaten çalışıyorsa hiçbir şey yapmaz.
  /// Yeni roundId'de seq 0'dan başlar; aynı turda korunur.
  void start({required String roomCode, required String roundId}) {
    if (_running && _roundId == roundId && _roomCode == roomCode) return;
    if (_roundId != roundId) {
      _seq = 0;
      stats.sentThisRound = 0;
    }
    _roundId = roundId;
    _roomCode = roomCode;
    _running = true;
    _timer?.cancel();
    final now = clock();
    _nextDue = now;
    _tick();
  }

  /// Döngüyü durdurur (zamanlayıcı iptal). Tur kimliği ve seq korunur.
  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
    _nextDue = null;
  }

  /// Güncel değeri hemen gönderir (ör. yeniden kalibrasyon başladığında null).
  /// En az aralık dolmadıysa gönderilmez; değer bir sonraki düzenli turda
  /// zaten gider. Gönderildiyse `true`.
  bool sendNow() {
    if (!_running) return false;
    return _sendCurrent(clock());
  }

  void dispose() => stop();

  void _tick() {
    if (!_running) return;
    final now = clock();
    _sendCurrent(now);
    var next = (_nextDue ?? now) + interval;
    // Kaçırılan aralıklar telafi edilmez (toplu gönderim yok).
    if (next <= now) next = now + interval;
    _nextDue = next;
    _timer = _timers(next - now, _tick);
  }

  bool _sendCurrent(Duration now) {
    final last = _lastSentAt;
    if (last != null && now - last < minSpacing) {
      stats.skippedForSpacing++;
      return false;
    }
    final roomCode = _roomCode;
    final roundId = _roundId;
    if (roomCode == null || roundId == null) return false;
    final value = _sanitize(readValue());
    final request = ClientRequest.input(
      roomCode: roomCode,
      roundId: roundId,
      seq: _seq,
      value: value,
    );
    if (!transmit(request)) {
      stats.transmitFailures++;
      return false;
    }
    stats.lastSeq = _seq;
    _seq++;
    stats.sent++;
    stats.sentThisRound++;
    if (value == null) stats.sentNull++;
    stats.lastValue = value;
    _lastSentAt = now;
    _sendTimes.addLast(now);
    _trimRate(now);
    return true;
  }

  void _trimRate(Duration now) {
    while (_sendTimes.isNotEmpty && now - _sendTimes.first > rateWindow) {
      _sendTimes.removeFirst();
    }
  }

  /// Sonlu olmayan değer null, aralık dışı değer ±1 olur; −0.0 → 0.
  static double? _sanitize(double? value) {
    if (value == null || !value.isFinite) return null;
    final clamped = value.clamp(-1.0, 1.0).toDouble();
    return clamped == 0 ? 0.0 : clamped;
  }
}
