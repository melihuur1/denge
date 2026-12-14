// Eğim kontrol hattının değer türleri. Saf Dart'tır; Flutter'a bağımlı değildir.

/// Kalibrasyonun durumu.
enum TiltCalibrationStatus {
  /// Geçerli bir nötr referans yok (hiç kalibre edilmedi veya geçersiz
  /// kılındı).
  uncalibrated,

  /// Nötr referans için örnek toplanıyor.
  calibrating,

  /// Nötr referans kaydedildi; kontrol çıktısı üretilebilir.
  calibrated,

  /// Son kalibrasyon denemesi reddedildi.
  failed,
}

/// Kontrol çıktısının geçersiz olma nedeni. Ayrıca kalibrasyonun neden
/// geçersiz kılındığını belirtmek için de kullanılır.
enum TiltInvalidReason {
  /// Kalibrasyon yapılmadı veya yeniden yapılması gerekiyor.
  notCalibrated,

  /// Kalibrasyon sürüyor.
  calibrating,

  /// Son kalibrasyon denemesi başarısız oldu.
  calibrationFailed,

  /// Ölçüm kullanıcı tarafından durduruldu.
  stopped,

  /// Uygulama arka planda.
  background,

  /// Sensör veya akış hatası.
  sensorError,

  /// Belirlenen süre boyunca geçerli sensör verisi alınmadı.
  noCurrentData,
}

/// Kalibrasyonun reddedilme nedeni.
enum TiltCalibrationFailureReason {
  /// İzin verilen en uzun süre içinde yeterli geçerli örnek toplanamadı.
  insufficientData,

  /// Kalibrasyon sırasında veri akışı zaman aşımı süresinden uzun kesildi
  /// (veya hiç veri gelmedi).
  dataInterrupted,

  /// Örneklerin değişkenliği eşiği aştı: telefon hareketli.
  moving,

  /// Ortalama ivme büyüklüğü yer çekiminden çok farklı.
  gravityMismatch,

  /// Ekran aşağı bakıyor (ortalama Z negatif).
  upsideDown,

  /// Telefon yataydan izin verilenden fazla eğik (aşırı dik).
  tooSteep,
}

/// Kalibrasyon penceresinde toplanan örneklerin istatistikleri.
///
/// Başarılı kalibrasyonda [neutralX] ve [neutralY] nötr referanstır. Tüm
/// ivme değerleri m/s² cinsindendir.
class TiltCalibrationStats {
  const TiltCalibrationStats({
    required this.sampleCount,
    required this.duration,
    required this.meanX,
    required this.meanY,
    required this.meanZ,
    required this.magnitude,
    required this.tiltDegrees,
    required this.maxStdDev,
    required this.maxRange,
  });

  final int sampleCount;

  /// Kalibrasyonun başlangıcından değerlendirildiği ana kadar geçen süre.
  final Duration duration;

  final double meanX;
  final double meanY;
  final double meanZ;

  /// Ortalama ivme vektörünün büyüklüğü.
  final double magnitude;

  /// Ortalama vektörün +Z ekseniyle (ekran yukarı, yatay) yaptığı açı.
  /// 0° yatay, 90° dik, 180° ters.
  final double tiltDegrees;

  /// X, Y, Z eksenlerinin standart sapmalarının en büyüğü.
  final double maxStdDev;

  /// X, Y, Z eksenlerindeki (en büyük − en küçük) aralıkların en büyüğü.
  final double maxRange;

  /// Nötr X referansı.
  double get neutralX => meanX;

  /// Nötr Y referansı.
  double get neutralY => meanY;

  @override
  bool operator ==(Object other) =>
      other is TiltCalibrationStats &&
      other.sampleCount == sampleCount &&
      other.duration == duration &&
      other.meanX == meanX &&
      other.meanY == meanY &&
      other.meanZ == meanZ &&
      other.magnitude == magnitude &&
      other.tiltDegrees == tiltDegrees &&
      other.maxStdDev == maxStdDev &&
      other.maxRange == maxRange;

  @override
  int get hashCode => Object.hash(
    sampleCount,
    duration,
    meanX,
    meanY,
    meanZ,
    magnitude,
    tiltDegrees,
    maxStdDev,
    maxRange,
  );

  @override
  String toString() =>
      'TiltCalibrationStats(n: $sampleCount, x: $meanX, y: $meanY, '
      'z: $meanZ, |a|: $magnitude, tilt: $tiltDegrees°, '
      'std: $maxStdDev, range: $maxRange)';
}

/// Reddedilen kalibrasyon denemesi.
class TiltCalibrationFailure {
  const TiltCalibrationFailure({
    required this.reason,
    required this.sampleCount,
    this.stats,
  });

  final TiltCalibrationFailureReason reason;

  /// Reddedilene kadar toplanan geçerli örnek sayısı.
  final int sampleCount;

  /// Toplanan örneklerin istatistikleri (örnek yoksa `null`).
  final TiltCalibrationStats? stats;

  @override
  bool operator ==(Object other) =>
      other is TiltCalibrationFailure &&
      other.reason == reason &&
      other.sampleCount == sampleCount &&
      other.stats == stats;

  @override
  int get hashCode => Object.hash(reason, sampleCount, stats);

  @override
  String toString() =>
      'TiltCalibrationFailure(${reason.name}, n: $sampleCount, $stats)';
}

/// Tek bir kontrol çıktısı.
///
/// [x] ve [y] −1.0 ile +1.0 arasındadır ve ham sensör eksenlerinin işaretini
/// korur (oyun eksenine eşleme yapılmaz). Geçersiz çıktı her zaman 0'dır.
class TiltReading {
  /// Geçersiz (sıfır) çıktı.
  const TiltReading.invalid(TiltInvalidReason this.invalidReason)
    : x = 0,
      y = 0,
      filteredX = null,
      filteredY = null,
      normalizedX = null,
      normalizedY = null;

  /// Geçerli çıktı.
  const TiltReading.valid({
    required this.x,
    required this.y,
    required double this.filteredX,
    required double this.filteredY,
    required double this.normalizedX,
    required double this.normalizedY,
  }) : invalidReason = null,
       assert(x >= -1 && x <= 1),
       assert(y >= -1 && y <= 1);

  /// Kontrol çıktısı (ölü bölge sonrası), −1…+1.
  final double x;

  /// Kontrol çıktısı (ölü bölge sonrası), −1…+1.
  final double y;

  /// Geçersizse nedeni; geçerliyse `null`.
  final TiltInvalidReason? invalidReason;

  /// Nötr referansa göre low-pass filtrelenmiş değer (m/s²).
  final double? filteredX;
  final double? filteredY;

  /// Ölçeklenip −1…+1 aralığına sınırlandırılmış, ölü bölge öncesi değer.
  final double? normalizedX;
  final double? normalizedY;

  bool get isValid => invalidReason == null;

  @override
  bool operator ==(Object other) =>
      other is TiltReading &&
      other.x == x &&
      other.y == y &&
      other.invalidReason == invalidReason &&
      other.filteredX == filteredX &&
      other.filteredY == filteredY &&
      other.normalizedX == normalizedX &&
      other.normalizedY == normalizedY;

  @override
  int get hashCode => Object.hash(
    x,
    y,
    invalidReason,
    filteredX,
    filteredY,
    normalizedX,
    normalizedY,
  );

  @override
  String toString() => isValid
      ? 'TiltReading(x: $x, y: $y, filtered: ($filteredX, $filteredY), '
            'normalized: ($normalizedX, $normalizedY))'
      : 'TiltReading.invalid(${invalidReason!.name})';
}

/// Eğim işleyicisinin belirli bir andaki görüntüsü.
class TiltSnapshot {
  const TiltSnapshot({
    required this.calibrationStatus,
    required this.calibrationProgress,
    required this.calibrationSampleCount,
    required this.calibration,
    required this.failure,
    required this.resetReason,
    required this.control,
  });

  final TiltCalibrationStatus calibrationStatus;

  /// Kalibrasyon ilerlemesi, 0.0…1.0 (süre ve örnek sayısının küçüğü).
  final double calibrationProgress;

  /// Devam eden kalibrasyonda toplanan geçerli örnek sayısı.
  final int calibrationSampleCount;

  /// Geçerli kalibrasyon (yalnızca [TiltCalibrationStatus.calibrated]).
  final TiltCalibrationStats? calibration;

  /// Son reddedilen deneme (yalnızca [TiltCalibrationStatus.failed]).
  final TiltCalibrationFailure? failure;

  /// Önceki kalibrasyon geçersiz kılındıysa nedeni.
  final TiltInvalidReason? resetReason;

  final TiltReading control;

  /// Kontrol çıktısı değiştirilmiş kopya (örneğin servis düzeyinde bir
  /// engel varsa).
  TiltSnapshot withControl(TiltReading control) => TiltSnapshot(
    calibrationStatus: calibrationStatus,
    calibrationProgress: calibrationProgress,
    calibrationSampleCount: calibrationSampleCount,
    calibration: calibration,
    failure: failure,
    resetReason: resetReason,
    control: control,
  );

  @override
  bool operator ==(Object other) =>
      other is TiltSnapshot &&
      other.calibrationStatus == calibrationStatus &&
      other.calibrationProgress == calibrationProgress &&
      other.calibrationSampleCount == calibrationSampleCount &&
      other.calibration == calibration &&
      other.failure == failure &&
      other.resetReason == resetReason &&
      other.control == control;

  @override
  int get hashCode => Object.hash(
    calibrationStatus,
    calibrationProgress,
    calibrationSampleCount,
    calibration,
    failure,
    resetReason,
    control,
  );
}
