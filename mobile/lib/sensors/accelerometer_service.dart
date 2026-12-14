import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'accelerometer_reading.dart';
import 'tilt_processor.dart';

/// Ham ivmeölçer örnekleri sağlayan veri kaynağı.
///
/// Uygulamada [SensorsPlusAccelerometerSource], testlerde sahte bir kaynak
/// kullanılır.
abstract interface class AccelerometerSource {
  /// [samplingPeriod] yalnızca bir istektir; platform verileri daha seyrek
  /// veya daha sık gönderebilir.
  Stream<AccelerometerReading> readings(Duration samplingPeriod);
}

/// sensors_plus `accelerometerEventStream` API'sini kullanan gerçek kaynak.
///
/// Yer çekimi bileşenini içeren ham ivmeölçer verisini okur.
class SensorsPlusAccelerometerSource implements AccelerometerSource {
  const SensorsPlusAccelerometerSource();

  @override
  Stream<AccelerometerReading> readings(Duration samplingPeriod) {
    return accelerometerEventStream(samplingPeriod: samplingPeriod).map(
      (AccelerometerEvent event) => AccelerometerReading(
        x: event.x,
        y: event.y,
        z: event.z,
        sensorTimestamp: event.timestamp,
      ),
    );
  }
}

/// Ekranda gösterilen ölçüm durumu.
enum AccelerometerStatus {
  /// Ölçüm istendi ancak güncel veri yok: ilk veri bekleniyor ya da akış
  /// kesildi.
  waiting,

  /// Güncel veri alınıyor.
  active,

  /// Ölçüm kullanıcı tarafından durduruldu veya uygulama arka planda.
  stopped,

  /// Sensör veya akış hatası nedeniyle ölçüm durdu.
  error,
}

/// Servisin belirli bir andaki değişmez görüntüsü. Arayüz bu nesneyi kendi
/// yenileme aralığında okur.
@immutable
class AccelerometerSnapshot {
  const AccelerometerSnapshot({
    required this.status,
    required this.reading,
    required this.isReadingCurrent,
    required this.hasDataSinceListen,
    required this.sampleCount,
    required this.invalidSampleCount,
    required this.measuredHz,
    required this.lastSampleAge,
    required this.errorMessage,
    required this.isRunRequested,
    required this.isPausedInBackground,
    required this.tilt,
  });

  final AccelerometerStatus status;

  /// Son geçerli örnek. Yoksa `null`; güncel olup olmadığı
  /// [isReadingCurrent] ile belirtilir.
  final AccelerometerReading? reading;

  /// [reading] güncel bir ölçüm mü (akış açık ve veri zaman aşımına
  /// uğramamış).
  final bool isReadingCurrent;

  /// Son abonelik açıldığından beri en az bir geçerli örnek alındı mı.
  final bool hasDataSinceListen;

  /// Bu ölçüm oturumunda alınan geçerli örnek sayısı.
  final int sampleCount;

  /// Sonlu olmayan değer içerdiği için yok sayılan örnek sayısı.
  final int invalidSampleCount;

  /// Uygulamaya ulaşan örneklerden hesaplanan frekans. Güncel veri yoksa
  /// `null`.
  final double? measuredHz;

  /// Son geçerli örnekten bu yana geçen süre. Akış açık değilse `null`.
  final Duration? lastSampleAge;

  final String? errorMessage;
  final bool isRunRequested;
  final bool isPausedInBackground;

  /// Kalibrasyon durumu ve kontrol çıktısı. Ölçüm çalışmıyorsa veya veri
  /// güncel değilse kontrol çıktısı sıfır ve geçersizdir.
  final TiltSnapshot tilt;

  @override
  bool operator ==(Object other) =>
      other is AccelerometerSnapshot &&
      other.status == status &&
      other.reading == reading &&
      other.isReadingCurrent == isReadingCurrent &&
      other.hasDataSinceListen == hasDataSinceListen &&
      other.sampleCount == sampleCount &&
      other.invalidSampleCount == invalidSampleCount &&
      other.measuredHz == measuredHz &&
      other.lastSampleAge == lastSampleAge &&
      other.errorMessage == errorMessage &&
      other.isRunRequested == isRunRequested &&
      other.isPausedInBackground == isPausedInBackground &&
      other.tilt == tilt;

  @override
  int get hashCode => Object.hash(
    status,
    reading,
    isReadingCurrent,
    hasDataSinceListen,
    sampleCount,
    invalidSampleCount,
    measuredHz,
    lastSampleAge,
    errorMessage,
    isRunRequested,
    isPausedInBackground,
    tilt,
  );
}

/// İvmeölçer aboneliğini, ölçüm oturumunu ve istatistikleri yönetir.
///
/// Her geçerli örnek aynı abonelik üzerinden [TiltProcessor]'a verilir
/// (kalibrasyon, filtre, normalizasyon). Her örnekte dinleyicileri
/// bilgilendirmez; yalnızca başlatma, durdurma, kalibrasyon, arka plan ve
/// hata gibi durum geçişlerinde bildirim yapar. Anlık değerler [snapshot] ile
/// okunur.
class AccelerometerService extends ChangeNotifier {
  AccelerometerService({
    required this.source,
    this.samplingPeriod = defaultSamplingPeriod,
    this.staleAfter = defaultStaleAfter,
    this.frequencyWindowSize = 50,
    TiltConfig tiltConfig = const TiltConfig(),
    Duration Function()? clock,
    void Function(String message)? log,
  }) : assert(frequencyWindowSize >= 2),
       _tilt = TiltProcessor(config: tiltConfig),
       _clock = clock ?? _startMonotonicClock(),
       _log = log ?? _debugLog;

  /// İstenen örnekleme aralığı: 20 ms (yaklaşık 50 Hz). Garanti edilmez.
  static const Duration defaultSamplingPeriod = Duration(milliseconds: 20);

  /// Bu süreden uzun süre veri gelmezse son değer güncel sayılmaz.
  static const Duration defaultStaleAfter = Duration(milliseconds: 500);

  /// Frekans hesabına katılan örneklerin en fazla yaşı.
  static const Duration _maxFrequencySpan = Duration(seconds: 2);

  /// Ham ivmeölçer verisinin kaynağı (testlerde sahte kaynak verilebilir).
  final AccelerometerSource source;
  final Duration samplingPeriod;
  final Duration staleAfter;
  final int frequencyWindowSize;

  final TiltProcessor _tilt;
  final Duration Function() _clock;
  final void Function(String message) _log;
  TiltCalibrationStatus _loggedTiltStatus = TiltCalibrationStatus.uncalibrated;

  StreamSubscription<AccelerometerReading>? _subscription;
  int _generation = 0;
  bool _runRequested = false;
  bool _pausedInBackground = false;
  bool _disposed = false;

  AccelerometerReading? _latest;
  Duration? _lastSampleAt;
  int _sampleCount = 0;
  int _invalidSampleCount = 0;
  int _samplesSinceListen = 0;
  final ListQueue<Duration> _arrivals = ListQueue<Duration>();
  String? _errorMessage;

  /// Şu anda açık bir sensör aboneliği var mı.
  bool get isListening => _subscription != null;

  /// Kullanıcı ölçümün çalışmasını istiyor mu.
  bool get isRunRequested => _runRequested;

  bool get isPausedInBackground => _pausedInBackground;

  /// Eğim işleme ayarları ve eşikleri.
  TiltConfig get tiltConfig => _tilt.config;

  /// Ölçümü başlatır. Zaten çalışıyorsa ikinci abonelik açmaz.
  void start() {
    if (_disposed) return;
    if (_runRequested) {
      if (!_pausedInBackground) _subscribe();
      return;
    }
    _resetSession();
    _runRequested = true;
    if (!_pausedInBackground) _subscribe();
    _notify();
  }

  /// Ölçümü kullanıcı isteğiyle durdurur ve aboneliği kapatır.
  void stop() {
    if (_disposed || !_runRequested) return;
    _runRequested = false;
    _unsubscribe('kullanıcı durdurdu');
    _invalidateTilt(TiltInvalidReason.stopped);
    _notify();
  }

  /// Mevcut sensör aboneliği üzerinden kalibrasyon başlatır; yeni abonelik
  /// açmaz. Ölçüm çalışmıyorsa hiçbir şey yapmaz ve alse döner.
  bool calibrate() {
    if (_disposed || !isListening) return false;
    _tilt.beginCalibration(_clock());
    _logTiltTransition();
    _notify();
    return true;
  }

  void toggle() {
    if (_runRequested) {
      stop();
    } else {
      start();
    }
  }

  /// Uygulama arka plana alındığında aboneliği kapatır; kullanıcının
  /// ölçüm isteği korunur.
  void pauseForBackground() {
    if (_disposed || _pausedInBackground) return;
    _pausedInBackground = true;
    _unsubscribe('uygulama arka plana alındı');
    _invalidateTilt(TiltInvalidReason.background);
    _notify();
  }

  /// Uygulama ön plana döndüğünde, kullanıcı ölçümü durdurmamışsa aboneliği
  /// yeniden açar.
  void resumeFromBackground() {
    if (_disposed || !_pausedInBackground) return;
    _pausedInBackground = false;
    if (_runRequested) _subscribe();
    _notify();
  }

  /// Anlık durumu hesaplar.
  AccelerometerSnapshot snapshot() {
    final now = _clock();
    final lastAt = _lastSampleAt;
    final listening = isListening;
    final age = (listening && lastAt != null) ? now - lastAt : null;
    final current =
        listening &&
        _samplesSinceListen > 0 &&
        age != null &&
        age <= staleAfter;

    final AccelerometerStatus status;
    if (_errorMessage != null) {
      status = AccelerometerStatus.error;
    } else if (!_runRequested || !listening) {
      status = AccelerometerStatus.stopped;
    } else if (current) {
      status = AccelerometerStatus.active;
    } else {
      status = AccelerometerStatus.waiting;
    }

    // Zaman aşımları burada da değerlendirilir: yeni örnek gelmese bile
    // okunan kontrol çıktısı eski veriye dayanmaz.
    var tilt = _tilt.snapshot(now);
    _logTiltTransition();
    final TiltInvalidReason? blocked;
    if (_errorMessage != null) {
      blocked = TiltInvalidReason.sensorError;
    } else if (!_runRequested) {
      blocked = TiltInvalidReason.stopped;
    } else if (_pausedInBackground) {
      blocked = TiltInvalidReason.background;
    } else if (!current) {
      blocked = TiltInvalidReason.noCurrentData;
    } else {
      blocked = null;
    }
    if (blocked != null) tilt = tilt.withControl(TiltReading.invalid(blocked));

    return AccelerometerSnapshot(
      status: status,
      reading: _latest,
      isReadingCurrent: current,
      hasDataSinceListen: listening && _samplesSinceListen > 0,
      sampleCount: _sampleCount,
      invalidSampleCount: _invalidSampleCount,
      measuredHz: current ? _measuredHz() : null,
      lastSampleAge: age,
      errorMessage: _errorMessage,
      isRunRequested: _runRequested,
      isPausedInBackground: _pausedInBackground,
      tilt: tilt,
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unsubscribe('dispose');
    super.dispose();
  }

  /// Hata nesnesini kullanıcıya gösterilecek Türkçe mesaja çevirir.
  static String describeError(Object error) {
    if (error is PlatformException && error.code == 'NO_SENSOR') {
      return 'Bu cihazda ivmeölçer bulunamadı.';
    }
    if (error is MissingPluginException) {
      return 'Sensör eklentisi bu platformda kullanılamıyor.';
    }
    if (error is _StreamClosedUnexpectedly) {
      return 'Sensör veri akışı beklenmedik şekilde kapandı.';
    }
    if (error is PlatformException) {
      return 'Sensör hatası (${error.code}): ${error.message ?? 'ayrıntı yok'}';
    }
    return 'Sensör verisi okunamadı: $error';
  }

  void _resetSession() {
    _latest = null;
    _lastSampleAt = null;
    _sampleCount = 0;
    _invalidSampleCount = 0;
    _samplesSinceListen = 0;
    _arrivals.clear();
    _errorMessage = null;
  }

  void _subscribe() {
    if (_subscription != null || _disposed) return;
    final generation = ++_generation;
    _samplesSinceListen = 0;
    _arrivals.clear();
    try {
      _subscription = source
          .readings(samplingPeriod)
          .listen(
            (AccelerometerReading reading) {
              if (generation == _generation) _onReading(reading);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (generation == _generation) _fail(error);
            },
            onDone: () {
              if (generation == _generation) {
                _fail(const _StreamClosedUnexpectedly());
              }
            },
          );
      _log(
        'abone olundu (istenen örnekleme aralığı '
        '${samplingPeriod.inMilliseconds} ms)',
      );
    } catch (error) {
      _subscription = null;
      _fail(error);
    }
  }

  void _unsubscribe(String reason) {
    final subscription = _subscription;
    if (subscription == null) return;
    _subscription = null;
    _generation++;
    unawaited(subscription.cancel().catchError((Object _) {}));
    _log('abonelik kapatıldı ($reason)');
  }

  void _onReading(AccelerometerReading reading) {
    if (!reading.isFinite) {
      _invalidSampleCount++;
      return;
    }
    final now = _clock();
    _latest = reading;
    _lastSampleAt = now;
    _sampleCount++;
    _samplesSinceListen++;
    _arrivals.addLast(now);
    while (_arrivals.length > frequencyWindowSize) {
      _arrivals.removeFirst();
    }
    while (_arrivals.isNotEmpty &&
        now - _arrivals.first > _maxFrequencySpan) {
      _arrivals.removeFirst();
    }
    // Her geçerli örnek işlenir (ekran yenileme aralığından bağımsız).
    _tilt.addSample(reading.x, reading.y, reading.z, now);
    _logTiltTransition();
  }

  void _fail(Object error) {
    final message = describeError(error);
    _errorMessage = message;
    _runRequested = false;
    _unsubscribe('hata');
    _invalidateTilt(TiltInvalidReason.sensorError);
    _log('hata: $message');
    _notify();
  }

  void _invalidateTilt(TiltInvalidReason reason) {
    _tilt.invalidate(reason);
    _logTiltTransition();
  }

  /// Kalibrasyon durum geçişlerini (yalnızca değiştiğinde) loglar.
  void _logTiltTransition() {
    final status = _tilt.status;
    if (status == _loggedTiltStatus) return;
    _loggedTiltStatus = status;
    switch (status) {
      case TiltCalibrationStatus.calibrating:
        _log('kalibrasyon başladı');
      case TiltCalibrationStatus.calibrated:
        _log('kalibrasyon tamamlandı: ${_describeStats(_tilt.calibration!)}');
      case TiltCalibrationStatus.failed:
        final failure = _tilt.failure!;
        final stats = failure.stats;
        _log(
          'kalibrasyon reddedildi (${failure.reason.name}): '
          '${stats == null ? '0 örnek' : _describeStats(stats)}',
        );
      case TiltCalibrationStatus.uncalibrated:
        _log(
          'kalibrasyon geçersiz kılındı '
          '(${_tilt.resetReason?.name ?? 'kalibrasyon yoktu'})',
        );
    }
  }

  static String _describeStats(TiltCalibrationStats s) =>
      'nötr X=${s.neutralX.toStringAsFixed(3)} '
      'Y=${s.neutralY.toStringAsFixed(3)} '
      'Z=${s.meanZ.toStringAsFixed(3)} m/s², '
      '|a|=${s.magnitude.toStringAsFixed(3)}, '
      'eğim=${s.tiltDegrees.toStringAsFixed(1)}°, '
      'std=${s.maxStdDev.toStringAsFixed(3)}, '
      'aralık=${s.maxRange.toStringAsFixed(3)}, '
      '${s.sampleCount} örnek/${s.duration.inMilliseconds} ms';

  double? _measuredHz() {
    if (_arrivals.length < 2) return null;
    final span = _arrivals.last - _arrivals.first;
    if (span <= Duration.zero) return null;
    return (_arrivals.length - 1) *
        Duration.microsecondsPerSecond /
        span.inMicroseconds;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static Duration Function() _startMonotonicClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  static void _debugLog(String message) =>
      debugPrint('[DengeSensor] $message');
}

/// Sensör akışının hata vermeden kapandığını belirtir.
class _StreamClosedUnexpectedly {
  const _StreamClosedUnexpectedly();
}
