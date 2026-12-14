// Ham ivmeölçer verisini kalibre edilmiş, filtrelenmiş ve −1…+1 aralığında
// kontrol değerlerine dönüştürür. Saf Dart'tır; Flutter'a bağımlı değildir.
//
// İşlem sırası:
//   ham veri → nötr referansın çıkarılması → low-pass filtre →
//   normalizasyon (÷ hassasiyet, −1…+1) → ölü bölge → kontrol çıktısı

import 'dart:math' as math;

import 'tilt_reading.dart';

export 'tilt_reading.dart';

/// Eğim işleme ayarları ve kalibrasyon eşikleri.
///
/// Varsayılanlar Aşama 1.2 başlangıç değerleridir; testlerde farklı değerler
/// verilebilir.
class TiltConfig {
  const TiltConfig({
    this.calibrationWindow = const Duration(seconds: 1),
    this.calibrationTimeout = const Duration(seconds: 3),
    this.minCalibrationSamples = 20,
    this.maxCalibrationStdDev = 0.3,
    this.maxCalibrationRange = 1.5,
    this.gravity = 9.80665,
    this.maxGravityDeviation = 1.5,
    this.maxNeutralTiltDegrees = 25,
    this.filterTimeConstantSeconds = 0.1,
    this.sensitivity = 4.9,
    this.deadZone = 0.08,
    this.dataTimeout = const Duration(milliseconds: 500),
  }) : assert(minCalibrationSamples >= 2),
       assert(maxCalibrationStdDev > 0),
       assert(maxCalibrationRange > 0),
       assert(gravity > 0),
       assert(maxGravityDeviation > 0),
       assert(maxNeutralTiltDegrees > 0 && maxNeutralTiltDegrees < 90),
       assert(filterTimeConstantSeconds > 0),
       assert(sensitivity > 0),
       assert(deadZone >= 0 && deadZone < 1);

  /// Kalibrasyonda örnek toplanan en kısa süre (~1 sn).
  final Duration calibrationWindow;

  /// Yeterli örnek toplanamazsa kalibrasyonun en geç reddedildiği süre.
  final Duration calibrationTimeout;

  /// Kalibrasyonun kabul edilmesi için gereken en az geçerli örnek sayısı.
  final int minCalibrationSamples;

  /// Herhangi bir eksenin standart sapması bunu aşarsa telefon hareketli
  /// sayılır (m/s²). Elde sabit tutulan telefonda titreşim tipik olarak
  /// 0.02–0.15 m/s² arasındadır; 0.3 belirgin hareketi reddeder.
  final double maxCalibrationStdDev;

  /// Herhangi bir eksende (en büyük − en küçük) bunu aşarsa telefon hareketli
  /// sayılır (m/s²). Standart sapmayı fazla artırmayan tek seferlik
  /// sarsıntıları yakalar.
  final double maxCalibrationRange;

  /// Standart yer çekimi (m/s²).
  final double gravity;

  /// Ortalama ivme büyüklüğünün [gravity] değerinden en fazla sapması
  /// (m/s²). Sabit telefonda büyüklük ≈ g olmalıdır; sensör ofset hataları
  /// için pay bırakılır, sürekli ivmelenme veya bozuk veri reddedilir.
  final double maxGravityDeviation;

  /// Nötr konumun yataydan en fazla eğimi (derece). Ortalama Z negatifse
  /// (ekran aşağı) telefon ters, eğim bunu aşarsa aşırı dik sayılır.
  final double maxNeutralTiltDegrees;

  /// Low-pass filtre zaman sabiti tau (saniye).
  final double filterTimeConstantSeconds;

  /// Tam (±1.0) çıktıya karşılık gelen filtrelenmiş sapma (m/s²).
  /// 4.9 m/s² ≈ g·sin(30°).
  final double sensitivity;

  /// Normalize değerin mutlak değeri bunu aşmadıkça çıktı sıfırdır.
  final double deadZone;

  /// Bu süreden uzun geçerli veri gelmezse kontrol geçersiz olur ve
  /// kalibrasyon/filtre durumu geçersiz kılınır.
  final Duration dataTimeout;
}

/// `alpha = 1 - exp(-dt / tau)`; dt ve tau saniye cinsindendir.
///
/// Sıfır, negatif veya sonlu olmayan dt için 0 döner (filtre değişmez).
double lowPassAlpha(double dtSeconds, double tauSeconds) {
  if (!(dtSeconds > 0) || !dtSeconds.isFinite) return 0;
  final alpha = 1 - math.exp(-dtSeconds / tauSeconds);
  if (!alpha.isFinite) return 0;
  return alpha.clamp(0.0, 1.0);
}

/// Filtrelenmiş sapmayı [sensitivity] ile böler ve −1…+1 aralığına
/// sınırlandırır. Sonlu olmayan girdi için 0 döner.
double normalizeTilt(double filtered, double sensitivity) {
  final n = filtered / sensitivity;
  if (!n.isFinite) return 0;
  return n.clamp(-1.0, 1.0);
}

/// Ölü bölge: `|n| <= deadZone` ise 0, değilse
/// `sign(n) * (|n| - deadZone) / (1 - deadZone)`.
///
/// Sınırda süreklidir (deadZone'da 0), ±1'de ±1 verir ve simetriktir.
double applyDeadZone(double normalized, double deadZone) {
  if (!normalized.isFinite) return 0;
  final n = normalized.clamp(-1.0, 1.0);
  final magnitude = n.abs();
  if (magnitude <= deadZone) return 0;
  final scaled = ((magnitude - deadZone) / (1 - deadZone)).clamp(0.0, 1.0);
  return n < 0 ? -scaled : scaled;
}

/// Kalibrasyon, low-pass filtre, normalizasyon ve ölü bölgeyi uygulayan
/// durum makinesi.
///
/// Zaman her çağrıda dışarıdan monoton bir saat değeri olarak verilir; bu
/// yüzden tamamen deterministik ve test edilebilirdir. Zaman aşımları
/// [tick] ile değerlendirilir; [snapshot] ve [addSample] de önce [tick]
/// çağırır. Bu sayede yeni örnek hiç gelmese bile, çıktı okunduğu anda veri
/// kesintisi ve kalibrasyon süresi dikkate alınır.
class TiltProcessor {
  TiltProcessor({this.config = const TiltConfig()});

  final TiltConfig config;

  TiltCalibrationStatus _status = TiltCalibrationStatus.uncalibrated;
  TiltCalibrationStats? _calibration;
  TiltCalibrationFailure? _failure;
  TiltInvalidReason? _resetReason;
  Duration? _lastValidAt;

  Duration? _calibrationStartedAt;
  final _CalibrationAccumulator _accumulator = _CalibrationAccumulator();

  double _filteredX = 0;
  double _filteredY = 0;
  Duration? _filterAt;

  TiltCalibrationStatus get status => _status;
  TiltCalibrationStats? get calibration => _calibration;
  TiltCalibrationFailure? get failure => _failure;
  TiltInvalidReason? get resetReason => _resetReason;

  /// Yeni kalibrasyon başlatır. Önceki kalibrasyon ve filtre durumu silinir;
  /// kalibrasyon bitene kadar çıktı sıfır ve geçersizdir.
  void beginCalibration(Duration now) {
    _status = TiltCalibrationStatus.calibrating;
    _calibrationStartedAt = now;
    _accumulator.reset();
    _calibration = null;
    _failure = null;
    _resetReason = null;
    _resetFilter();
  }

  /// Yeni bir ham örnek işler. [at] örneğin uygulamaya ulaştığı monoton
  /// zamandır.
  ///
  /// Sonlu olmayan değerler veya geriye giden zaman damgaları reddedilir ve
  /// hiçbir durumu değiştirmez; bu durumda `false` döner.
  bool addSample(double x, double y, double z, Duration at) {
    if (!x.isFinite || !y.isFinite || !z.isFinite) return false;
    final last = _lastValidAt;
    if (last != null && at < last) return false;

    // Kalibrasyonda örnek, önceki kesinti kontrolünden sonra ve tamamlanma
    // kontrolünden önce pencereye eklenir (pencere sonundaki örnek dahil).
    if (_status == TiltCalibrationStatus.calibrating &&
        !_calibrationGapExceeded(at)) {
      _accumulator.add(x, y, z);
    }
    // Kesinti ve süre kontrolleri bu örnekten önceki son geçerli zamana göre
    // yapılır.
    tick(at);
    _lastValidAt = at;
    if (_status == TiltCalibrationStatus.calibrated) _updateFilter(x, y, at);
    return true;
  }

  /// Zamana bağlı geçişleri uygular: kalibrasyonun tamamlanması veya zaman
  /// aşımı ve kalibre durumdayken veri kesintisi.
  void tick(Duration now) {
    switch (_status) {
      case TiltCalibrationStatus.calibrating:
        if (_calibrationGapExceeded(now)) {
          _failCalibration(TiltCalibrationFailureReason.dataInterrupted, now);
        } else if (_isCalibrationReady(now)) {
          _finishCalibration(now);
        } else if (now - _calibrationStartedAt! >= config.calibrationTimeout) {
          _failCalibration(TiltCalibrationFailureReason.insufficientData, now);
        }
      case TiltCalibrationStatus.calibrated:
        final last = _lastValidAt;
        if (last == null || now - last > config.dataTimeout) {
          _invalidate(TiltInvalidReason.noCurrentData);
        }
      case TiltCalibrationStatus.uncalibrated:
      case TiltCalibrationStatus.failed:
        break;
    }
  }

  /// Kalibrasyonu ve filtre durumunu geçersiz kılar (durdurma, arka plan,
  /// sensör hatası). Yeniden kalibrasyon gerekir.
  void invalidate(TiltInvalidReason reason) => _invalidate(reason);

  /// [now] anındaki durumu döndürür (önce [tick] uygulanır).
  TiltSnapshot snapshot(Duration now) {
    tick(now);
    return TiltSnapshot(
      calibrationStatus: _status,
      calibrationProgress: _progress(now),
      calibrationSampleCount: _status == TiltCalibrationStatus.calibrating
          ? _accumulator.count
          : 0,
      calibration: _calibration,
      failure: _failure,
      resetReason: _resetReason,
      control: _control(),
    );
  }

  /// Kalibrasyon başladığından (veya son geçerli örnekten) bu yana veri
  /// kesintisi zaman aşımını aştı mı.
  bool _calibrationGapExceeded(Duration now) {
    final start = _calibrationStartedAt!;
    final last = _lastValidAt;
    final gapFrom = (last != null && last > start) ? last : start;
    return now - gapFrom > config.dataTimeout;
  }

  bool _isCalibrationReady(Duration now) =>
      now - _calibrationStartedAt! >= config.calibrationWindow &&
      _accumulator.count >= config.minCalibrationSamples;

  void _finishCalibration(Duration now) {
    final stats = _accumulator.stats(now - _calibrationStartedAt!);
    final rejection = _evaluate(stats);
    if (rejection != null) {
      _failCalibration(rejection, now, stats: stats);
      return;
    }
    _status = TiltCalibrationStatus.calibrated;
    _calibration = stats;
    _failure = null;
    _calibrationStartedAt = null;
    // Filtre nötr durumdan (sapma 0) başlar.
    _filteredX = 0;
    _filteredY = 0;
    _filterAt = now;
  }

  TiltCalibrationFailureReason? _evaluate(TiltCalibrationStats stats) {
    if (stats.maxStdDev > config.maxCalibrationStdDev ||
        stats.maxRange > config.maxCalibrationRange) {
      return TiltCalibrationFailureReason.moving;
    }
    if ((stats.magnitude - config.gravity).abs() > config.maxGravityDeviation) {
      return TiltCalibrationFailureReason.gravityMismatch;
    }
    if (stats.meanZ < 0) return TiltCalibrationFailureReason.upsideDown;
    if (stats.tiltDegrees > config.maxNeutralTiltDegrees) {
      return TiltCalibrationFailureReason.tooSteep;
    }
    return null;
  }

  void _failCalibration(
    TiltCalibrationFailureReason reason,
    Duration now, {
    TiltCalibrationStats? stats,
  }) {
    final start = _calibrationStartedAt ?? now;
    _failure = TiltCalibrationFailure(
      reason: reason,
      sampleCount: _accumulator.count,
      stats:
          stats ??
          (_accumulator.count > 0 ? _accumulator.stats(now - start) : null),
    );
    _status = TiltCalibrationStatus.failed;
    _calibration = null;
    _calibrationStartedAt = null;
    _resetFilter();
  }

  void _invalidate(TiltInvalidReason reason) {
    if (_status == TiltCalibrationStatus.calibrated ||
        _status == TiltCalibrationStatus.calibrating) {
      _resetReason = reason;
    }
    _status = TiltCalibrationStatus.uncalibrated;
    _calibration = null;
    _failure = null;
    _calibrationStartedAt = null;
    _accumulator.reset();
    _lastValidAt = null;
    _resetFilter();
  }

  void _updateFilter(double x, double y, Duration at) {
    final calibration = _calibration!;
    final dx = x - calibration.neutralX;
    final dy = y - calibration.neutralY;
    if (!dx.isFinite || !dy.isFinite) return;
    final previousAt = _filterAt ?? at;
    final dtSeconds =
        (at - previousAt).inMicroseconds / Duration.microsecondsPerSecond;
    // dt <= 0 için alpha = 0: filtre değişmez, zaman geri alınmaz.
    final alpha = lowPassAlpha(dtSeconds, config.filterTimeConstantSeconds);
    final nextX = _filteredX + alpha * (dx - _filteredX);
    final nextY = _filteredY + alpha * (dy - _filteredY);
    // Aşırı büyük (fiziksel olmayan) değerlerde ara sonuç taşabilir; filtre
    // durumu bozulmasın diye böyle bir örnek uygulanmaz.
    if (!nextX.isFinite || !nextY.isFinite) return;
    _filteredX = nextX;
    _filteredY = nextY;
    if (at > previousAt) _filterAt = at;
  }

  void _resetFilter() {
    _filteredX = 0;
    _filteredY = 0;
    _filterAt = null;
  }

  double _progress(Duration now) {
    switch (_status) {
      case TiltCalibrationStatus.calibrating:
        final elapsed = now - _calibrationStartedAt!;
        final byTime =
            elapsed.inMicroseconds / config.calibrationWindow.inMicroseconds;
        final byCount = _accumulator.count / config.minCalibrationSamples;
        return math.min(byTime, byCount).clamp(0.0, 1.0);
      case TiltCalibrationStatus.calibrated:
        return 1;
      case TiltCalibrationStatus.uncalibrated:
      case TiltCalibrationStatus.failed:
        return 0;
    }
  }

  TiltReading _control() {
    switch (_status) {
      case TiltCalibrationStatus.uncalibrated:
        return const TiltReading.invalid(TiltInvalidReason.notCalibrated);
      case TiltCalibrationStatus.calibrating:
        return const TiltReading.invalid(TiltInvalidReason.calibrating);
      case TiltCalibrationStatus.failed:
        return const TiltReading.invalid(TiltInvalidReason.calibrationFailed);
      case TiltCalibrationStatus.calibrated:
        final nx = normalizeTilt(_filteredX, config.sensitivity);
        final ny = normalizeTilt(_filteredY, config.sensitivity);
        return TiltReading.valid(
          x: applyDeadZone(nx, config.deadZone),
          y: applyDeadZone(ny, config.deadZone),
          filteredX: _filteredX,
          filteredY: _filteredY,
          normalizedX: nx,
          normalizedY: ny,
        );
    }
  }
}

/// Kalibrasyon örneklerinin akan istatistikleri (Welford yöntemi; örnekler
/// saklanmaz).
class _CalibrationAccumulator {
  final _AxisStats _x = _AxisStats();
  final _AxisStats _y = _AxisStats();
  final _AxisStats _z = _AxisStats();

  int get count => _x.count;

  void add(double x, double y, double z) {
    _x.add(x);
    _y.add(y);
    _z.add(z);
  }

  void reset() {
    _x.reset();
    _y.reset();
    _z.reset();
  }

  TiltCalibrationStats stats(Duration duration) {
    final mx = _x.mean;
    final my = _y.mean;
    final mz = _z.mean;
    final magnitude = math.sqrt(mx * mx + my * my + mz * mz);
    final tiltDegrees = magnitude > 0
        ? math.acos((mz / magnitude).clamp(-1.0, 1.0)) * 180 / math.pi
        : 90.0;
    return TiltCalibrationStats(
      sampleCount: count,
      duration: duration,
      meanX: mx,
      meanY: my,
      meanZ: mz,
      magnitude: magnitude,
      tiltDegrees: tiltDegrees,
      maxStdDev: math.max(_x.stdDev, math.max(_y.stdDev, _z.stdDev)),
      maxRange: math.max(_x.range, math.max(_y.range, _z.range)),
    );
  }
}

class _AxisStats {
  int count = 0;
  double mean = 0;
  double _m2 = 0;
  double _min = double.infinity;
  double _max = double.negativeInfinity;

  void add(double value) {
    count++;
    final delta = value - mean;
    mean += delta / count;
    _m2 += delta * (value - mean);
    if (value < _min) _min = value;
    if (value > _max) _max = value;
  }

  /// Popülasyon standart sapması.
  double get stdDev => count > 0 ? math.sqrt(math.max(0.0, _m2 / count)) : 0;

  double get range => count > 0 ? _max - _min : 0;

  void reset() {
    count = 0;
    mean = 0;
    _m2 = 0;
    _min = double.infinity;
    _max = double.negativeInfinity;
  }
}
