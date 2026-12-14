import 'package:material_ui/material_ui.dart';

import '../design/denge_theme.dart';
import '../multiplayer/multiplayer_sensor_bridge.dart';
import '../sensors/tilt_reading.dart';

/// Kalibrasyon başarısızlığının Türkçe nedeni.
String calibrationFailureText(TiltCalibrationFailureReason? reason) => switch (reason) {
      TiltCalibrationFailureReason.moving => 'telefon hareket etti',
      TiltCalibrationFailureReason.tooSteep => 'telefon fazla eğik',
      TiltCalibrationFailureReason.upsideDown => 'telefon ters duruyor',
      TiltCalibrationFailureReason.dataInterrupted => 'sensör verisi kesildi',
      TiltCalibrationFailureReason.insufficientData => 'yeterli sensör verisi gelmedi',
      TiltCalibrationFailureReason.gravityMismatch => 'sensör ölçümü tutarsız',
      null => 'bilinmeyen neden',
    };

/// Kalibrasyon durumu: metin, renk, simge (lobi ve oyun ekranı ortak). "Kalibre
/// edildi." metni hazır olma kuralıyla (kalibre + güncel geçerli kontrol) aynı
/// koşula bağlıdır.
({String text, Color color, IconData icon, bool busy}) calibrationStateOf(SensorControlView view) {
  if (!view.listening) {
    return (text: 'Sensör kapalı.', color: DengeColors.textMuted, icon: Icons.sensors_off_rounded, busy: false);
  }
  return switch (view.calibrationStatus) {
    TiltCalibrationStatus.calibrated => view.control.isValid
        ? (text: 'Kalibre edildi.', color: DengeColors.goal, icon: Icons.check_circle_rounded, busy: false)
        : (
            text: 'Kalibre edildi; sensör verisi bekleniyor.',
            color: DengeColors.warning,
            icon: Icons.sensors_rounded,
            busy: false,
          ),
    TiltCalibrationStatus.calibrating => (
        text: 'Kalibre ediliyor… %${(view.calibrationProgress * 100).round()} · telefonu kıpırdatma',
        color: DengeColors.warning,
        icon: Icons.sync_rounded,
        busy: true,
      ),
    TiltCalibrationStatus.failed => (
        text: 'Kalibrasyon başarısız: ${calibrationFailureText(view.failure?.reason)}. Yeniden dene.',
        color: DengeColors.danger,
        icon: Icons.error_outline_rounded,
        busy: false,
      ),
    TiltCalibrationStatus.uncalibrated => view.invalidReason == TiltInvalidReason.notCalibrated
        ? (text: 'Henüz kalibre edilmedi.', color: DengeColors.warning, icon: Icons.explore_rounded, busy: false)
        : (
            text: 'Kalibrasyon geçersiz; yeniden kalibre et.',
            color: DengeColors.warning,
            icon: Icons.explore_rounded,
            busy: false,
          ),
  };
}
