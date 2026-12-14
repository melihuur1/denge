import 'dart:async';

import 'package:denge/sensors/accelerometer_reading.dart';
import 'package:denge/sensors/accelerometer_service.dart';

/// Gerçek sensör yerine kullanılan sahte kaynak.
///
/// Her `readings` çağrısı ayrı bir akış döndürür; böylece açık abonelik
/// sayısı ([activeListeners]) doğrudan ölçülebilir.
class FakeAccelerometerSource implements AccelerometerSource {
  final List<StreamController<AccelerometerReading>> _active =
      <StreamController<AccelerometerReading>>[];

  int readingsCalls = 0;
  int totalListens = 0;
  int totalCancels = 0;
  Duration? lastSamplingPeriod;

  /// Ayarlanırsa `readings` çağrısı bu hatayı senkron olarak fırlatır.
  Object? throwOnReadings;

  int get activeListeners => _active.length;

  @override
  Stream<AccelerometerReading> readings(Duration samplingPeriod) {
    readingsCalls++;
    lastSamplingPeriod = samplingPeriod;
    final error = throwOnReadings;
    if (error != null) throw error;
    late final StreamController<AccelerometerReading> controller;
    controller = StreamController<AccelerometerReading>(
      onListen: () {
        totalListens++;
        _active.add(controller);
      },
      onCancel: () {
        totalCancels++;
        _active.remove(controller);
      },
    );
    return controller.stream;
  }

  void emit(double x, double y, double z) {
    final reading = AccelerometerReading(
      x: x,
      y: y,
      z: z,
      sensorTimestamp: DateTime.fromMicrosecondsSinceEpoch(0),
    );
    for (final controller in List.of(_active)) {
      controller.add(reading);
    }
  }

  void emitError(Object error) {
    for (final controller in List.of(_active)) {
      controller.addError(error);
    }
  }

  /// Açık akışları hata vermeden kapatır.
  void closeAll() {
    for (final controller in List.of(_active)) {
      unawaited(controller.close());
    }
  }
}

/// Elle ilerletilen monoton saat.
class FakeClock {
  Duration now = Duration.zero;

  Duration call() => now;

  void advance(Duration duration) => now += duration;
}
