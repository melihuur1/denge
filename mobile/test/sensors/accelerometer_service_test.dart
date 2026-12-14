import 'dart:math' as math;

import 'package:denge/sensors/accelerometer_service.dart';
import 'package:denge/sensors/tilt_processor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_accelerometer_source.dart';

/// Akış olaylarının (mikro görevlerin) teslim edilmesini bekler.
Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeAccelerometerSource source;
  late FakeClock clock;
  late AccelerometerService service;

  setUp(() {
    source = FakeAccelerometerSource();
    clock = FakeClock();
    service = AccelerometerService(
      source: source,
      clock: clock.call,
      log: (_) {},
    );
  });

  tearDown(() => service.dispose());

  group('ilk açılış', () {
    test('başlatılmadan önce abonelik yoktur', () {
      expect(service.snapshot().status, AccelerometerStatus.stopped);
      expect(source.activeListeners, 0);
    });

    test('veri gelene kadar Bekleniyor durumundadır ve sıfır üretmez', () async {
      service.start();
      await flush();

      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.waiting);
      expect(s.reading, isNull);
      expect(s.isReadingCurrent, isFalse);
      expect(s.measuredHz, isNull);
      expect(s.sampleCount, 0);
      expect(source.activeListeners, 1);
      expect(source.lastSamplingPeriod, const Duration(milliseconds: 20));
    });
  });

  group('veri', () {
    test('ham değerler değiştirilmeden yansır ve durum Aktif olur', () async {
      service.start();
      source.emit(1.5, -9.81, 0.25);
      await flush();

      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.active);
      expect(s.reading!.x, 1.5);
      expect(s.reading!.y, -9.81);
      expect(s.reading!.z, 0.25);
      expect(s.isReadingCurrent, isTrue);
      expect(s.sampleCount, 1);
    });

    test('sonlu olmayan değerler yok sayılır ve sayılır', () async {
      service.start();
      source.emit(double.nan, 0, 0);
      source.emit(0, double.infinity, 0);
      source.emit(0, 0, double.negativeInfinity);
      await flush();

      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.waiting);
      expect(s.reading, isNull);
      expect(s.sampleCount, 0);
      expect(s.invalidSampleCount, 3);
    });

    test('veri akışı kesilince son değer güncel sayılmaz', () async {
      service.start();
      source.emit(1, 2, 3);
      await flush();
      expect(service.snapshot().status, AccelerometerStatus.active);

      clock.advance(const Duration(milliseconds: 600));
      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.waiting);
      expect(s.isReadingCurrent, isFalse);
      expect(s.hasDataSinceListen, isTrue);
      expect(s.reading, isNotNull, reason: 'son bilinen değer saklanır');
      expect(s.measuredHz, isNull);
    });
  });

  group('frekans', () {
    Future<void> emitEvery(Duration interval, int count) async {
      for (var i = 0; i < count; i++) {
        source.emit(0, 9.8, 0);
        await flush();
        clock.advance(interval);
      }
    }

    test('20 ms aralıklı örneklerden 50 Hz hesaplanır', () async {
      service.start();
      await emitEvery(const Duration(milliseconds: 20), 11);
      expect(service.snapshot().measuredHz, closeTo(50.0, 1e-9));
    });

    test('40 ms aralıklı örneklerden 25 Hz hesaplanır', () async {
      service.start();
      await emitEvery(const Duration(milliseconds: 40), 6);
      expect(service.snapshot().measuredHz, closeTo(25.0, 1e-9));
    });

    test('tek örnekle frekans hesaplanmaz', () async {
      service.start();
      await emitEvery(const Duration(milliseconds: 20), 1);
      expect(service.snapshot().measuredHz, isNull);
    });
  });

  group('başlatma ve durdurma', () {
    test('durdurma aboneliği kapatır, yeniden başlatma yeni oturum açar',
        () async {
      service.start();
      source.emit(1, 2, 3);
      await flush();

      service.stop();
      var s = service.snapshot();
      expect(source.activeListeners, 0);
      expect(s.status, AccelerometerStatus.stopped);
      expect(s.isReadingCurrent, isFalse);

      service.start();
      await flush();
      s = service.snapshot();
      expect(source.activeListeners, 1);
      expect(source.totalListens, 2);
      expect(s.status, AccelerometerStatus.waiting);
      expect(s.reading, isNull);
      expect(s.sampleCount, 0);
    });

    test('tekrarlanan başlatma çift abonelik oluşturmaz', () async {
      service.start();
      service.start();
      service.start();
      await flush();

      expect(source.readingsCalls, 1);
      expect(source.totalListens, 1);
      expect(source.activeListeners, 1);
    });

    test('hızlı başlat/durdur dizisinde en fazla bir abonelik açık kalır',
        () async {
      for (var i = 0; i < 6; i++) {
        service.toggle();
        expect(source.activeListeners, lessThanOrEqualTo(1));
      }
      await flush();
      expect(source.activeListeners, 0);
      expect(service.isRunRequested, isFalse);
    });
  });

  group('hatalar', () {
    test('NO_SENSOR hatası güvenli şekilde Hata durumuna geçer', () async {
      service.start();
      source.emitError(
        PlatformException(code: 'NO_SENSOR', message: 'Sensor not found'),
      );
      await flush();

      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.error);
      expect(s.errorMessage, 'Bu cihazda ivmeölçer bulunamadı.');
      expect(s.isRunRequested, isFalse);
      expect(source.activeListeners, 0);

      service.start();
      await flush();
      expect(service.snapshot().status, AccelerometerStatus.waiting);
      expect(service.snapshot().errorMessage, isNull);
      expect(source.activeListeners, 1);
    });

    test('abone olurken oluşan senkron hata yakalanır', () {
      source.throwOnReadings = MissingPluginException('yok');
      service.start();

      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.error);
      expect(s.errorMessage, 'Sensör eklentisi bu platformda kullanılamıyor.');
      expect(service.isListening, isFalse);
    });

    test('akışın beklenmedik kapanması hata olarak raporlanır', () async {
      service.start();
      await flush();
      source.closeAll();
      await flush();

      final s = service.snapshot();
      expect(s.status, AccelerometerStatus.error);
      expect(s.errorMessage, 'Sensör veri akışı beklenmedik şekilde kapandı.');
    });

    test('hata sonrası ön plana dönüş ölçümü kendiliğinden başlatmaz',
        () async {
      service.start();
      source.emitError(PlatformException(code: 'X'));
      await flush();

      service.pauseForBackground();
      service.resumeFromBackground();
      expect(source.activeListeners, 0);
      expect(service.snapshot().status, AccelerometerStatus.error);
    });
  });

  group('yaşam döngüsü', () {
    test('arka plan aboneliği kapatır, ön plan yeniden açar', () async {
      service.start();
      source.emit(1, 2, 3);
      await flush();

      service.pauseForBackground();
      var s = service.snapshot();
      expect(source.activeListeners, 0);
      expect(s.status, AccelerometerStatus.stopped);
      expect(s.isPausedInBackground, isTrue);
      expect(s.isRunRequested, isTrue);

      service.resumeFromBackground();
      await flush();
      s = service.snapshot();
      expect(source.activeListeners, 1);
      expect(source.totalListens, 2);
      expect(s.status, AccelerometerStatus.waiting,
          reason: 'arka plandan önceki değer güncel ölçüm sayılmaz');
      expect(s.isReadingCurrent, isFalse);

      source.emit(4, 5, 6);
      await flush();
      expect(service.snapshot().status, AccelerometerStatus.active);
    });

    test('kullanıcı durdurduysa ön plana dönünce yeniden başlamaz', () async {
      service.start();
      service.stop();
      service.pauseForBackground();
      service.resumeFromBackground();
      await flush();

      expect(source.activeListeners, 0);
      expect(service.snapshot().status, AccelerometerStatus.stopped);
    });

    test('tekrarlanan arka plan/ön plan olayları çift abonelik açmaz',
        () async {
      service.start();
      service.pauseForBackground();
      service.pauseForBackground();
      service.resumeFromBackground();
      service.resumeFromBackground();
      await flush();

      expect(source.activeListeners, 1);
      expect(source.totalListens, 2);
    });
  });

  group('temizlik', () {
    test('dispose aboneliği kapatır ve sonrasında başlatmaya izin vermez',
        () async {
      service.start();
      await flush();
      expect(source.activeListeners, 1);

      service.dispose();
      expect(source.activeListeners, 0);
      expect(source.totalCancels, 1);

      service.start();
      await flush();
      expect(source.totalListens, 1);
    });
  });

  group('eğim kontrolü', () {
    const g = 9.81;

    /// [count] örneği 20 ms arayla gönderir (her örnek kendi zamanında
    /// işlenir).
    Future<void> emitSamples(
      double x,
      double y,
      double z, {
      int count = 1,
    }) async {
      for (var i = 0; i < count; i++) {
        source.emit(x, y, z);
        await flush();
        clock.advance(const Duration(milliseconds: 20));
      }
    }

    Future<void> startAndCalibrateFlat() async {
      service.start();
      await emitSamples(0, 0, g, count: 3);
      expect(service.calibrate(), isTrue);
      await emitSamples(0, 0, g, count: 51);
      expect(
        service.snapshot().tilt.calibrationStatus,
        TiltCalibrationStatus.calibrated,
      );
    }

    TiltReading control() => service.snapshot().tilt.control;

    test('kalibrasyon mevcut aboneliği kullanır, ikinci abonelik açılmaz',
        () async {
      await startAndCalibrateFlat();
      service.calibrate();
      await emitSamples(0, 0, g, count: 51);

      expect(source.readingsCalls, 1);
      expect(source.totalListens, 1);
      expect(source.activeListeners, 1);
      expect(control().isValid, isTrue);
      expect(control().x, 0);
    });

    test('ölçüm çalışmıyorken kalibrasyon başlatılamaz', () async {
      expect(service.calibrate(), isFalse);
      service.start();
      service.stop();
      expect(service.calibrate(), isFalse);
      expect(
        service.snapshot().tilt.calibrationStatus,
        TiltCalibrationStatus.uncalibrated,
      );
      expect(source.activeListeners, 0);
    });

    test('kalibrasyon öncesi ve sırasında çıktı sıfır ve geçersizdir',
        () async {
      service.start();
      await emitSamples(1, 1, g, count: 5);
      expect(control().isValid, isFalse);
      expect(control().invalidReason, TiltInvalidReason.notCalibrated);

      service.calibrate();
      await emitSamples(1, 1, g, count: 10);
      expect(control().invalidReason, TiltInvalidReason.calibrating);
      expect(control().x, 0);
      expect(control().y, 0);
    });

    test('her geçerli örnek işlenir (ekran yenilemesinden bağımsız)',
        () async {
      await startAndCalibrateFlat();
      // Arada snapshot okunmadan beş örnek: 2, 0, 2, 0, 2 m/s².
      const deltas = [2.0, 0.0, 2.0, 0.0, 2.0];
      for (final d in deltas) {
        await emitSamples(d, 0, math.sqrt(g * g - d * d));
      }
      final alpha = 1 - math.exp(-0.02 / 0.1);
      var expected = 0.0;
      for (final d in deltas) {
        expected += alpha * (d - expected);
      }
      expect(control().filteredX, closeTo(expected, 1e-9));
    });

    test('durdurma kontrolü geçersiz kılar; yeniden başlatmada kalibrasyon '
        'gerekir', () async {
      await startAndCalibrateFlat();
      service.stop();
      var tilt = service.snapshot().tilt;
      expect(tilt.control.invalidReason, TiltInvalidReason.stopped);
      expect(tilt.control.x, 0);
      expect(tilt.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expect(tilt.resetReason, TiltInvalidReason.stopped);

      service.start();
      await emitSamples(3, 0, 9.3, count: 10);
      tilt = service.snapshot().tilt;
      expect(tilt.control.invalidReason, TiltInvalidReason.notCalibrated);
      expect(tilt.control.x, 0);
    });

    test('arka plan kontrolü geçersiz kılar; ön planda yeniden kalibrasyon '
        'gerekir', () async {
      await startAndCalibrateFlat();
      service.pauseForBackground();
      expect(control().invalidReason, TiltInvalidReason.background);
      expect(
        service.snapshot().tilt.resetReason,
        TiltInvalidReason.background,
      );

      service.resumeFromBackground();
      await emitSamples(3, 0, 9.3, count: 10);
      expect(control().invalidReason, TiltInvalidReason.notCalibrated);
      expect(source.activeListeners, 1);
    });

    test('sensör hatası kontrolü geçersiz kılar', () async {
      await startAndCalibrateFlat();
      source.emitError(PlatformException(code: 'X'));
      await flush();
      final tilt = service.snapshot().tilt;
      expect(tilt.control.invalidReason, TiltInvalidReason.sensorError);
      expect(tilt.control.x, 0);
      expect(tilt.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expect(tilt.resetReason, TiltInvalidReason.sensorError);
    });

    test('yeni örnek gelmese de 500 ms sonra kontrol geçersiz olur', () async {
      await startAndCalibrateFlat();
      await emitSamples(3, 0, 9.3, count: 5);
      expect(control().isValid, isTrue);

      clock.advance(const Duration(milliseconds: 481)); // son örnekten 501 ms
      var tilt = service.snapshot().tilt;
      expect(tilt.control.isValid, isFalse);
      expect(tilt.control.invalidReason, TiltInvalidReason.noCurrentData);
      expect(tilt.control.x, 0);
      expect(tilt.calibrationStatus, TiltCalibrationStatus.uncalibrated);
      expect(tilt.resetReason, TiltInvalidReason.noCurrentData);

      await emitSamples(3, 0, 9.3, count: 5);
      tilt = service.snapshot().tilt;
      expect(tilt.control.invalidReason, TiltInvalidReason.notCalibrated);
    });

    test('geçersiz sensör örnekleri kontrol durumunu bozmaz', () async {
      await startAndCalibrateFlat();
      await emitSamples(3, 0, 9.3, count: 5);
      final before = control();

      source.emit(double.nan, 0, g);
      source.emit(0, double.infinity, g);
      source.emit(0, 0, double.negativeInfinity);
      await flush();

      final s = service.snapshot();
      expect(s.invalidSampleCount, 3);
      expect(s.tilt.control, before);
      expect(s.tilt.control.x.isFinite, isTrue);
    });
  });
}
