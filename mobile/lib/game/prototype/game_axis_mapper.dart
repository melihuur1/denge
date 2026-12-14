// Sensör kontrol ekseninden oyun eksenine eşleme. Saf Dart'tır.
//
// Android ivmeölçeri (yer çekimi dahil) cihaz eksenlerinde ölçer:
//   +X ekranın sağı, +Y ekranın üstü, +Z ekrandan dışarı.
// Durağan cihazda okunan değer, yukarıyı gösteren vektörün o eksendeki
// bileşenidir (düz masada Z = +9.81).
//   * Sağ kenar aşağı eğilirse +X ekseni aşağı bakar → X negatif okunur;
//     top sağa (+oyunX) yuvarlanmalıdır → oyunX = −kontrolX.
//   * Üst kenar aşağı eğilirse +Y ekseni aşağı bakar → Y negatif okunur;
//     top ekranın üstüne (−oyunY) yuvarlanmalıdır → oyunY = +kontrolY.
// sensors_plus 7.1.1 Android'de SensorEvent.values değerlerini işaret
// değiştirmeden iletir. Uygulama portreye kilitli olduğundan ekran
// dönüşüne göre yeniden eşleme gerekmez (doğal yönü portre olan cihazlar
// için). Bu eşleme fiziksel telefonla henüz doğrulanmadı.

import '../../sensors/tilt_reading.dart';
import 'ball_simulation.dart';

/// Kontrol çıktısını ([TiltReading]) oyun girdisine ([GameControl]) çevirir.
/// Ham sensör işlemcisinin işaretlerini değiştirmez; yalnızca oyun
/// eksenini belirler.
class GameAxisMapper {
  const GameAxisMapper();

  GameControl map(TiltReading control) {
    if (!control.isValid) return const GameControl.invalid();
    return GameControl(x: _negate(control.x), y: control.y);
  }

  /// −0.0 üretmemek için.
  static double _negate(double value) => value == 0 ? 0 : -value;
}
