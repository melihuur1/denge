import 'package:flutter/foundation.dart';

/// Tek bir ham ivmeölçer örneği.
///
/// Değerler m/s² cinsindendir ve yer çekimi bileşenini içerir. Eksenler
/// Android sensör koordinat sistemindedir (cihazın doğal yönüne göre); ekran
/// veya oyun eksenine eşleme, kalibrasyon ya da filtre uygulanmamıştır.
@immutable
class AccelerometerReading {
  const AccelerometerReading({
    required this.x,
    required this.y,
    required this.z,
    required this.sensorTimestamp,
  });

  final double x;
  final double y;
  final double z;

  /// Platformun bildirdiği olay zamanı (Android'de `SensorEvent.timestamp`
  /// tabanlıdır).
  final DateTime sensorTimestamp;

  /// Üç eksenin de sonlu (NaN veya sonsuz olmayan) bir değer taşıyıp
  /// taşımadığı.
  bool get isFinite => x.isFinite && y.isFinite && z.isFinite;

  @override
  bool operator ==(Object other) =>
      other is AccelerometerReading &&
      other.x == x &&
      other.y == y &&
      other.z == z &&
      other.sensorTimestamp == sensorTimestamp;

  @override
  int get hashCode => Object.hash(x, y, z, sensorTimestamp);

  @override
  String toString() =>
      'AccelerometerReading(x: $x, y: $y, z: $z, t: $sensorTimestamp)';
}
