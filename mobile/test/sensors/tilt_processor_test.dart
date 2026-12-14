import 'dart:math' as math;

import 'package:denge/sensors/tilt_processor.dart';
import 'package:flutter_test/flutter_test.dart';

const double g = 9.81;
const Duration step20 = Duration(milliseconds: 20);

Duration ms(int value) => Duration(milliseconds: value);

/// Toplam büyüklüğü [g] olan, X yönünde [degrees] eğik vektör.
List<double> tiltX(double degrees) {
  final r = degrees * math.pi / 180;
  return [g * math.sin(r), 0, g * math.cos(r)];
}

/// Toplam büyüklüğü [g] olan, Y yönünde [degrees] eğik vektör.
List<double> tiltY(double degrees) {
  final r = degrees * math.pi / 180;
  return [0, g * math.sin(r), g * math.cos(r)];
}

const List<double> flat = [0, 0, g];

/// Varsayılan ayarlarla beklenen kontrol çıktısı (filtre oturmuş).
double expectedControl(double delta) =>
    applyDeadZone(normalizeTilt(delta, 4.9), 0.08);

/// Örnekleri deterministik zamanlarla besleyen yardımcı.
class Feeder {
  Feeder(this.processor);

  final TiltProcessor processor;
  Duration now = Duration.zero;

  /// [count] örnek gönderir; her biri bir öncekinden [interval] sonra.
  void feed(List<double> v, {int count = 1, Duration interval = step20}) {
    for (var i = 0; i < count; i++) {
      now += interval;
      processor.addSample(v[0], v[1], v[2], now);
    }
  }

  /// [duration] boyunca [interval] aralıkla örnek gönderir.
  void feedFor(
    List<double> v,
    Duration duration, {
    Duration interval = step20,
  }) => feed(
    v,
    count: duration.inMicroseconds ~/ interval.inMicroseconds,
    interval: interval,
  );

  void advance(Duration duration) => now += duration;

  TiltSnapshot snap() => processor.snapshot(now);

  /// Kalibrasyonu başlatır ve 1 sn boyunca (50 örnek) [v] gönderir.
  TiltSnapshot calibrate(List<double> v) {
    processor.beginCalibration(now);
    feed(v, count: 50);
    return snap();
  }
}

void main() {
  late TiltProcessor processor;
  late Feeder f;

  setUp(() {
    processor = TiltProcessor();
    f = Feeder(processor);
  });

  void expectInvalidZero(TiltReading c, [TiltInvalidReason? reason]) {
    expect(c.isValid, isFalse);
    expect(c.x, 0);
    expect(c.y, 0);
    expect(c.filteredX, isNull);
    expect(c.normalizedX, isNull);
    if (reason != null) expect(c.invalidReason, reason);
  }

  group('kalibrasyon öncesi', () {
    test('başlangıçta kalibre edilmemiştir; veri gelse de çıktı sıfır ve '
        'geçersizdir', () {
      var s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expect(s.calibration, isNull);
      expect(s.resetReason, isNull);
      expectInvalidZero(s.control, TiltInvalidReason.notCalibrated);

      f.feedFor(tiltX(20), ms(1000));
      s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expectInvalidZero(s.control, TiltInvalidReason.notCalibrated);
    });
  });

  group('kalibrasyon', () {
    test('yatay ve sabit telefonla başarılı olur', () {
      final s = f.calibrate(flat);

      expect(s.calibrationStatus, TiltCalibrationStatus.calibrated);
      final c = s.calibration!;
      expect(c.neutralX, closeTo(0, 1e-12));
      expect(c.neutralY, closeTo(0, 1e-12));
      expect(c.sampleCount, 50);
      expect(c.duration, ms(1000));
      expect(c.tiltDegrees, closeTo(0, 1e-9));
      expect(c.magnitude, closeTo(g, 1e-9));
      expect(s.calibrationProgress, 1);
      expect(s.control.isValid, isTrue);
      expect(s.control.x, 0);
      expect(s.control.y, 0);
    });

    test('nötr referans X/Y ortalamasıdır (hafif eğik tutuş)', () {
      final pose = tiltX(10);
      processor.beginCalibration(f.now);
      for (var i = 0; i < 50; i++) {
        final noise = i.isEven ? 0.05 : -0.05;
        f.feed([pose[0] + noise, pose[1] - noise, pose[2]]);
      }
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.calibrated);
      expect(s.calibration!.neutralX, closeTo(pose[0], 1e-9));
      expect(s.calibration!.neutralY, closeTo(0, 1e-9));
      expect(s.calibration!.tiltDegrees, closeTo(10, 0.01));

      f.feedFor(pose, ms(1000));
      expect(f.snap().control.x, 0, reason: 'nötr pozda çıktı sıfır');
    });

    test('sürerken çıktı sıfır ve geçersizdir; ilerleme artar', () {
      processor.beginCalibration(f.now);
      f.feed(flat, count: 10); // 200 ms, 10 örnek
      var s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.calibrating);
      expect(s.calibrationSampleCount, 10);
      expect(s.calibrationProgress, closeTo(0.2, 1e-9));
      expectInvalidZero(s.control, TiltInvalidReason.calibrating);

      f.feed(flat, count: 30); // 800 ms
      s = f.snap();
      expect(s.calibrationProgress, closeTo(0.8, 1e-9));
      expectInvalidZero(s.control, TiltInvalidReason.calibrating);
    });

    test('1 sn dolsa da en az 20 örnek gelene kadar beklenir', () {
      processor.beginCalibration(f.now);
      f.feed(flat, count: 10, interval: ms(100)); // 1 sn, 10 örnek
      var s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.calibrating);
      expect(s.calibrationProgress, closeTo(0.5, 1e-9));

      f.feed(flat, count: 10, interval: ms(100)); // 2 sn, 20 örnek
      s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.calibrated);
      expect(s.calibration!.sampleCount, 20);
    });

    test('yetersiz veri en geç 3 sn sonunda yeni örnek gelmeden reddedilir',
        () {
      processor.beginCalibration(f.now);
      f.feed(flat, count: 14, interval: ms(200)); // 2.8 sn, 14 örnek
      f.advance(ms(199));
      expect(f.snap().calibrationStatus, TiltCalibrationStatus.calibrating);

      f.advance(ms(1)); // tam 3 sn; yeni örnek yok
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.failed);
      expect(s.failure!.reason, TiltCalibrationFailureReason.insufficientData);
      expect(s.failure!.sampleCount, 14);
      expectInvalidZero(s.control, TiltInvalidReason.calibrationFailed);
    });

    test('hiç veri gelmezse zaman aşımıyla reddedilir', () {
      processor.beginCalibration(f.now);
      f.advance(ms(500));
      expect(f.snap().calibrationStatus, TiltCalibrationStatus.calibrating);

      f.advance(ms(1));
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.failed);
      expect(s.failure!.reason, TiltCalibrationFailureReason.dataInterrupted);
      expect(s.failure!.sampleCount, 0);
      expect(s.failure!.stats, isNull);
    });

    test('sırasında veri kesilirse reddedilir', () {
      processor.beginCalibration(f.now);
      f.feed(flat, count: 15); // 300 ms
      f.advance(ms(501));
      final s = f.snap();
      expect(s.failure!.reason, TiltCalibrationFailureReason.dataInterrupted);
      expect(s.failure!.sampleCount, 15);
    });

    test('hareketli telefon (yüksek değişkenlik) reddedilir', () {
      processor.beginCalibration(f.now);
      for (var i = 0; i < 50; i++) {
        f.feed([i.isEven ? 0.6 : -0.6, 0, g]);
      }
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.failed);
      expect(s.failure!.reason, TiltCalibrationFailureReason.moving);
      expect(s.failure!.stats!.maxStdDev, closeTo(0.6, 1e-9));
    });

    test('tek seferlik sarsıntı aralık eşiğiyle reddedilir', () {
      processor.beginCalibration(f.now);
      f.feed(flat, count: 25);
      f.feed([2.0, 0, g]);
      f.feed(flat, count: 24);
      final s = f.snap();
      expect(s.failure!.reason, TiltCalibrationFailureReason.moving);
      // Standart sapma eşiğin altında kalır; sarsıntıyı aralık yakalar.
      expect(s.failure!.stats!.maxStdDev, lessThan(0.3));
      expect(s.failure!.stats!.maxRange, closeTo(2.0, 1e-12));
    });

    test('ters (ekran aşağı) telefon reddedilir', () {
      final s = f.calibrate([0, 0, -g]);
      expect(s.failure!.reason, TiltCalibrationFailureReason.upsideDown);
      expect(s.failure!.stats!.tiltDegrees, closeTo(180, 1e-9));
    });

    test('dik telefon reddedilir', () {
      var s = f.calibrate([0, g, 0]); // portre, dik
      expect(s.failure!.reason, TiltCalibrationFailureReason.tooSteep);
      expect(s.failure!.stats!.tiltDegrees, closeTo(90, 1e-9));

      s = f.calibrate(tiltX(40));
      expect(s.failure!.reason, TiltCalibrationFailureReason.tooSteep);
    });

    test('eğim sınırı açıklanabilir: 24° kabul, 26° ret', () {
      expect(
        f.calibrate(tiltY(24)).calibrationStatus,
        TiltCalibrationStatus.calibrated,
      );
      expect(
        f.calibrate(tiltY(26)).failure!.reason,
        TiltCalibrationFailureReason.tooSteep,
      );
    });

    test('yer çekimiyle uyuşmayan ivme büyüklüğü reddedilir', () {
      expect(
        f.calibrate([0, 0, 7.5]).failure!.reason,
        TiltCalibrationFailureReason.gravityMismatch,
      );
      expect(
        f.calibrate([0, 0, 12]).failure!.reason,
        TiltCalibrationFailureReason.gravityMismatch,
      );
      expect(
        f.calibrate([0, 0, 9.0]).calibrationStatus,
        TiltCalibrationStatus.calibrated,
      );
    });

    test('yeniden kalibrasyon yeni referansı kullanır, eski filtre durumu '
        'taşınmaz', () {
      f.calibrate(flat);
      f.feedFor(tiltX(15), ms(1000));
      expect(f.snap().control.x, closeTo(expectedControl(tiltX(15)[0]), 1e-3));

      processor.beginCalibration(f.now);
      expectInvalidZero(f.snap().control, TiltInvalidReason.calibrating);

      f.feed(tiltX(15), count: 50);
      var s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.calibrated);
      expect(s.calibration!.neutralX, closeTo(tiltX(15)[0], 1e-9));
      expect(s.control.filteredX, 0, reason: 'filtre nötrden başlar');
      expect(s.control.x, 0);

      f.feedFor(flat, ms(1000));
      s = f.snap();
      expect(s.control.x, closeTo(expectedControl(-tiltX(15)[0]), 1e-3));
      expect(s.control.x, lessThan(0));
    });

    test('başarısız kalibrasyondan sonra yeniden denenebilir', () {
      expect(
        f.calibrate([0, g, 0]).calibrationStatus,
        TiltCalibrationStatus.failed,
      );
      final s = f.calibrate(flat);
      expect(s.calibrationStatus, TiltCalibrationStatus.calibrated);
      expect(s.failure, isNull);
      expect(s.control.isValid, isTrue);
    });
  });

  group('low-pass filtre', () {
    test('nötr konumda çıktı tam sıfırdır', () {
      f.calibrate(flat);
      f.feedFor(flat, ms(2000));
      final c = f.snap().control;
      expect(c.isValid, isTrue);
      expect(c.x, 0);
      expect(c.y, 0);
      expect(c.filteredX, closeTo(0, 1e-12));
    });

    test('kalibrasyondan sonra nötrden başlar ve ani değişime üstel tepki '
        'verir', () {
      f.calibrate(flat);
      const delta = 2.0;
      final step = [delta, 0.0, math.sqrt(g * g - delta * delta)];

      f.feed(step); // 20 ms
      expect(
        f.snap().control.filteredX,
        closeTo(delta * (1 - math.exp(-0.02 / 0.1)), 1e-12),
      );

      var previous = f.snap().control.filteredX!;
      for (var i = 0; i < 4; i++) {
        f.feed(step);
        final current = f.snap().control.filteredX!;
        expect(current, greaterThan(previous), reason: 'monoton artar');
        expect(current, lessThan(delta), reason: 'aşma yok');
        previous = current;
      }
      // Toplam 100 ms = tau: yaklaşık %63.2.
      expect(previous, closeTo(delta * (1 - math.exp(-1)), 1e-12));

      f.feed(step, count: 20); // toplam 500 ms = 5 tau
      expect(f.snap().control.filteredX, greaterThan(0.99 * delta));
      expect(f.snap().control.filteredX, lessThanOrEqualTo(delta));
    });

    test('farklı örnekleme aralıklarında aynı sürede aynı değeri verir', () {
      const delta = 3.0;
      final step = [delta, 0.0, math.sqrt(g * g - delta * delta)];
      final expected = delta * (1 - math.exp(-1)); // 100 ms = tau

      final schedules = <List<int>>[
        List.filled(20, 5),
        List.filled(10, 10),
        List.filled(5, 20),
        List.filled(4, 25),
        List.filled(2, 50),
        [100],
        [7, 13, 30, 50], // düzensiz
      ];
      for (final schedule in schedules) {
        final p = TiltProcessor();
        final feeder = Feeder(p)..calibrate(flat);
        for (final interval in schedule) {
          feeder.feed(step, interval: ms(interval));
        }
        expect(
          feeder.snap().control.filteredX,
          closeTo(expected, 1e-9),
          reason: 'aralıklar: $schedule',
        );
      }
    });

    test('sıfır ve negatif zaman farkı filtreyi bozmaz', () {
      f.calibrate(flat);
      f.feed(tiltX(15), count: 3);
      final before = f.snap().control;

      // Aynı zaman damgası: alpha = 0, değer değişmez.
      expect(processor.addSample(5, 5, 7, f.now), isTrue);
      expect(f.snap().control, before);

      // Geriye giden zaman: örnek reddedilir.
      expect(processor.addSample(5, 5, 7, f.now - ms(10)), isFalse);
      expect(f.snap().control, before);

      expect(lowPassAlpha(0, 0.1), 0);
      expect(lowPassAlpha(-0.02, 0.1), 0);
      expect(lowPassAlpha(double.nan, 0.1), 0);
      expect(lowPassAlpha(0.02, 0.1), closeTo(1 - math.exp(-0.2), 1e-15));
    });

    test('geçersiz (NaN/sonsuz) örnekler reddedilir ve durumu değiştirmez',
        () {
      f.calibrate(flat);
      f.feed(tiltX(15), count: 5);
      final before = f.snap().control;

      expect(processor.addSample(double.nan, 0, g, f.now + ms(20)), isFalse);
      expect(processor.addSample(0, double.infinity, g, f.now + ms(40)),
          isFalse);
      expect(
        processor.addSample(0, 0, double.negativeInfinity, f.now + ms(60)),
        isFalse,
      );
      expect(f.snap().control, before);

      // Yalnızca geçersiz veri gelirse süre dolunca çıktı geçersiz olur.
      f.advance(ms(501));
      expectInvalidZero(f.snap().control, TiltInvalidReason.notCalibrated);
    });
  });

  group('normalizasyon ve ölü bölge', () {
    test('pozitif ve negatif eğimler simetrik çıktı verir', () {
      f.calibrate(flat);
      final cases = <List<double>, double Function(TiltReading)>{
        tiltX(15): (c) => c.x,
        tiltX(-15): (c) => c.x,
        tiltY(20): (c) => c.y,
        tiltY(-20): (c) => c.y,
      };
      final results = <double>[];
      cases.forEach((pose, axis) {
        f.feedFor(pose, ms(1000));
        final c = f.snap().control;
        final delta = pose[0] != 0 ? pose[0] : pose[1];
        expect(axis(c), closeTo(expectedControl(delta), 1e-3));
        results.add(axis(c));
      });
      expect(results[0], greaterThan(0));
      expect(results[1], closeTo(-results[0], 1e-3));
      expect(results[2], greaterThan(0));
      expect(results[3], closeTo(-results[2], 1e-3));
      // 15° X: 2.539 m/s² → normalize 0.518 → ölü bölge sonrası 0.476.
      expect(results[0], closeTo(0.4763, 1e-3));
    });

    test('ölü bölge içindeki küçük eğimde çıktı sıfırdır', () {
      f.calibrate(flat);
      f.feedFor(tiltX(2), ms(1000)); // 0.342 m/s² → 0.0698
      final c = f.snap().control;
      expect(c.isValid, isTrue);
      expect(c.normalizedX, closeTo(0.0698, 1e-3));
      expect(c.x, 0);

      expect(applyDeadZone(0.08, 0.08), 0);
      expect(applyDeadZone(-0.08, 0.08), 0);
      expect(applyDeadZone(0.0799, 0.08), 0);
    });

    test('ölü bölge sınırında süreklidir ve uçlarda ±1 verir', () {
      for (final eps in [1e-3, 1e-6, 1e-9]) {
        expect(applyDeadZone(0.08 + eps, 0.08), closeTo(eps / 0.92, 1e-12));
        expect(applyDeadZone(-0.08 - eps, 0.08), closeTo(-eps / 0.92, 1e-12));
      }
      expect(applyDeadZone(0.54, 0.08), closeTo(0.5, 1e-12));
      expect(applyDeadZone(-0.54, 0.08), closeTo(-0.5, 1e-12));
      expect(applyDeadZone(1, 0.08), 1);
      expect(applyDeadZone(-1, 0.08), -1);
      // Simetri ve monotonluk.
      var previous = -1.0;
      for (var n = -1.0; n <= 1.0; n += 0.01) {
        final out = applyDeadZone(n, 0.08);
        expect(out, closeTo(-applyDeadZone(-n, 0.08), 1e-12));
        expect(out, greaterThanOrEqualTo(previous));
        previous = out;
      }
    });

    test('çıktı +1 ve −1 ile sınırlandırılır', () {
      f.calibrate(flat);
      f.feedFor(tiltX(45), ms(1000)); // 6.94 m/s² → 1.42 → 1
      var c = f.snap().control;
      expect(c.normalizedX, 1);
      expect(c.x, 1);

      f.feedFor([-g, 0, 0], ms(1000)); // 90° ters yöne
      c = f.snap().control;
      expect(c.normalizedX, -1);
      expect(c.x, -1);

      expect(normalizeTilt(1e6, 4.9), 1);
      expect(normalizeTilt(-1e6, 4.9), -1);
      expect(applyDeadZone(5, 0.08), 1);
      expect(applyDeadZone(-5, 0.08), -1);
    });

    test('aşırı değerlerde bile NaN, sonsuz veya aralık dışı çıktı yoktur',
        () {
      expect(normalizeTilt(double.nan, 4.9), 0);
      expect(normalizeTilt(double.infinity, 4.9), 0);
      expect(applyDeadZone(double.nan, 0.08), 0);
      expect(applyDeadZone(double.negativeInfinity, 0.08), 0);

      f.calibrate(flat);
      final extremes = [
        double.maxFinite,
        -double.maxFinite,
        1e300,
        -1e300,
        0.0,
        double.minPositive,
      ];
      for (var i = 0; i < 60; i++) {
        final v = extremes[i % extremes.length];
        f.feed([v, -v, g]);
        final c = f.snap().control;
        for (final value in [c.x, c.y, c.normalizedX!, c.normalizedY!]) {
          expect(value.isFinite, isTrue);
          expect(value, inInclusiveRange(-1, 1));
        }
        expect(c.filteredX!.isFinite, isTrue);
        expect(c.filteredY!.isFinite, isTrue);
      }
    });
  });

  group('güvenli sıfırlama ve zaman aşımı', () {
    test('veri kesintisi yeni örnek gelmeden çıktıyı geçersiz kılar', () {
      f.calibrate(flat);
      f.feed(tiltX(20), count: 10);
      f.advance(ms(500));
      expect(f.snap().control.isValid, isTrue, reason: 'tam 500 ms geçerli');

      f.advance(ms(1)); // yeni örnek yok
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expect(s.resetReason, TiltInvalidReason.noCurrentData);
      expect(s.calibration, isNull);
      expectInvalidZero(s.control, TiltInvalidReason.notCalibrated);
    });

    test('kesintiden sonra gelen veri yeniden kalibrasyon olmadan çıktı '
        'üretmez', () {
      f.calibrate(flat);
      f.advance(ms(600));
      f.feedFor(tiltX(20), ms(2000));
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expectInvalidZero(s.control, TiltInvalidReason.notCalibrated);
    });

    test('kesintiden sonra gelen ilk örnek eski filtre durumunu kullanmaz', () {
      f.calibrate(flat);
      f.feedFor(tiltX(20), ms(500));
      f.advance(ms(600));
      // Arada snapshot okunmadan doğrudan yeni örnek gelir.
      processor.addSample(0, 0, g, f.now);
      expect(processor.status, TiltCalibrationStatus.uncalibrated);
      expectInvalidZero(f.snap().control);
    });

    for (final reason in [
      TiltInvalidReason.stopped,
      TiltInvalidReason.background,
      TiltInvalidReason.sensorError,
    ]) {
      test('${reason.name}: kalibrasyon ve filtre geçersiz kılınır, yeniden '
          'kalibrasyon gerekir', () {
        f.calibrate(flat);
        f.feedFor(tiltX(20), ms(500));
        expect(f.snap().control.x, greaterThan(0));

        processor.invalidate(reason);
        var s = f.snap();
        expect(s.calibrationStatus, TiltCalibrationStatus.uncalibrated);
        expect(s.resetReason, reason);
        expectInvalidZero(s.control, TiltInvalidReason.notCalibrated);

        f.feedFor(tiltX(20), ms(1000));
        expectInvalidZero(f.snap().control, TiltInvalidReason.notCalibrated);

        f.calibrate(flat);
        f.feed(tiltX(20));
        s = f.snap();
        expect(s.resetReason, isNull);
        expect(
          s.control.filteredX,
          closeTo(tiltX(20)[0] * (1 - math.exp(-0.2)), 1e-9),
          reason: 'eski filtre değeri kullanılmaz',
        );
      });
    }

    test('kalibrasyon sırasında geçersiz kılma kalibrasyonu iptal eder', () {
      processor.beginCalibration(f.now);
      f.feed(flat, count: 10);
      processor.invalidate(TiltInvalidReason.background);
      f.feed(flat, count: 60);
      final s = f.snap();
      expect(s.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expect(s.resetReason, TiltInvalidReason.background);
      expectInvalidZero(s.control);
    });
  });
}
