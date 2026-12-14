import 'dart:math' as math;

import 'package:denge/game/prototype/ball_simulation.dart';
import 'package:denge/game/prototype/game_axis_mapper.dart';
import 'package:denge/sensors/tilt_processor.dart';
import 'package:flutter_test/flutter_test.dart';

TiltReading valid(double x, double y) => TiltReading.valid(
  x: x,
  y: y,
  filteredX: 0,
  filteredY: 0,
  normalizedX: 0,
  normalizedY: 0,
);

void main() {
  const mapper = GameAxisMapper();

  test('oyun X = −kontrol X, oyun Y = +kontrol Y', () {
    expect(mapper.map(valid(0.5, -0.25)), const GameControl(x: -0.5, y: -0.25));
    expect(mapper.map(valid(-1, 1)), const GameControl(x: 1, y: 1));
  });

  test('geçerli nötr kontrol geçerli (0, 0) olarak kalır; −0.0 üretilmez', () {
    final g = mapper.map(valid(0, 0));
    expect(g.isValid, isTrue);
    expect(g, GameControl.neutral);
    expect(g.x.isNegative, isFalse);
  });

  test('geçersiz kontrol geçersiz oyun girdisine dönüşür', () {
    for (final reason in TiltInvalidReason.values) {
      final g = mapper.map(TiltReading.invalid(reason));
      expect(g.isValid, isFalse);
      expect(g.x, 0);
      expect(g.y, 0);
    }
  });

  group('Android ivmeölçer işaretleriyle uçtan uca', () {
    const g = 9.81;

    /// Yatay kalibre edip [raw] pozunda 1 sn bekletir; oyun girdisini döndürür.
    GameControl settle(List<double> raw) {
      final p = TiltProcessor();
      var now = Duration.zero;
      p.beginCalibration(now);
      for (var i = 0; i < 50; i++) {
        now += const Duration(milliseconds: 20);
        p.addSample(0, 0, g, now);
      }
      for (var i = 0; i < 50; i++) {
        now += const Duration(milliseconds: 20);
        p.addSample(raw[0], raw[1], raw[2], now);
      }
      return mapper.map(p.snapshot(now).control);
    }

    List<double> tilt(double sx, double sy) {
      final z = math.sqrt(g * g - sx * sx - sy * sy);
      return [sx, sy, z];
    }

    test('sağ kenar aşağı (ham X negatif) → top sağa (+oyun X)', () {
      final c = settle(tilt(-2.539, 0));
      expect(c.x, greaterThan(0));
      expect(c.y, 0);
    });

    test('sol kenar aşağı (ham X pozitif) → top sola (−oyun X)', () {
      expect(settle(tilt(2.539, 0)).x, lessThan(0));
    });

    test('üst kenar aşağı (ham Y negatif) → top yukarı (−oyun Y)', () {
      final c = settle(tilt(0, -3.355));
      expect(c.y, lessThan(0));
      expect(c.x, 0);
    });

    test('alt kenar aşağı (ham Y pozitif) → top aşağı (+oyun Y)', () {
      expect(settle(tilt(0, 3.355)).y, greaterThan(0));
    });

    test('ham sensör işlemcisinin işaretleri değişmez', () {
      // Eşleme yalnızca oyun girdisinde uygulanır; işlemci çıktısı ham
      // eksenin işaretini taşır.
      final p = TiltProcessor();
      var now = Duration.zero;
      p.beginCalibration(now);
      for (var i = 0; i < 50; i++) {
        now += const Duration(milliseconds: 20);
        p.addSample(0, 0, g, now);
      }
      for (var i = 0; i < 50; i++) {
        now += const Duration(milliseconds: 20);
        p.addSample(-2.539, 0, 9.4757, now);
      }
      expect(p.snapshot(now).control.x, lessThan(0));
    });
  });
}
