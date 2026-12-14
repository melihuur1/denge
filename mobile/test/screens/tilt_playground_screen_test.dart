import 'package:denge/screens/tilt_playground_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';

// Ham ivmeölçer pozları (büyüklük ≈ 9.81 m/s²). Android işaretleri:
// sağ kenar aşağı → ham X negatif; alt kenar aşağı → ham Y pozitif.
const flat = [0.0, 0.0, 9.81];
const tiltRight = [-2.539, 0.0, 9.4757];
const tiltLeft = [2.539, 0.0, 9.4757];
const tiltDown = [0.0, 3.3552, 9.2184];
const tiltUp = [0.0, -3.3552, 9.2184];
const tiltRightDown = [-2.539, 3.3552, 8.8618];

void main() {
  late FakeAccelerometerSource source;
  late FakeClock clock;

  setUp(() {
    source = FakeAccelerometerSource();
    clock = FakeClock();
  });

  Future<void> pumpPlayground(
    WidgetTester tester, {
    Size physicalSize = const Size(1080, 2400),
    double devicePixelRatio = 2.625,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = physicalSize;
    tester.view.devicePixelRatio = devicePixelRatio;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: TiltPlaygroundScreen(
          source: source,
          clock: clock.call,
          log: (_) {},
        ),
      ),
    );
  }

  /// [duration] boyunca 20 ms'lik kareler çalıştırır; [sample] verilirse her
  /// karede bir sensör örneği gönderir.
  Future<void> run(
    WidgetTester tester,
    Duration duration, {
    List<double>? sample,
  }) async {
    final frames = duration.inMilliseconds ~/ 20;
    for (var i = 0; i < frames; i++) {
      if (sample != null) source.emit(sample[0], sample[1], sample[2]);
      clock.advance(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  String textOf(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  Offset ballPos(WidgetTester tester) {
    final m = RegExp(
      r'Konum \(([-\d.]+), ([-\d.]+)\)',
    ).firstMatch(textOf(tester, 'pg-ball-position'))!;
    return Offset(double.parse(m[1]!), double.parse(m[2]!));
  }

  double ballSpeed(WidgetTester tester) => double.parse(
    RegExp(r'Hız ([\d.]+)').firstMatch(textOf(tester, 'pg-ball-speed'))![1]!,
  );

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pump();
  }

  Future<void> calibrateFlat(WidgetTester tester) async {
    await run(tester, const Duration(milliseconds: 100), sample: flat);
    await tapKey(tester, 'pg-calibrate-button');
    await run(tester, const Duration(milliseconds: 1200), sample: flat);
    expect(textOf(tester, 'pg-calibration-status'), startsWith('Kalibre edildi'));
    expect(textOf(tester, 'pg-validity'), 'GEÇERLİ');
  }

  void setLifecycle(WidgetTester tester, List<AppLifecycleState> states) {
    for (final s in states) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
  }

  testWidgets('açılışta başlık, merkezde duran top, uyarı ve tek abonelik', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await tester.pump();

    expect(find.text('DENGE'), findsOneWidget);
    expect(find.text('Yerel Kontrol Prototipi'), findsOneWidget);
    expect(textOf(tester, 'pg-ball-position'), 'Konum (160.0, 160.0)');
    expect(textOf(tester, 'pg-ball-speed'), 'Hız 0.0 birim/sn');
    expect(textOf(tester, 'pg-validity'), 'GEÇERSİZ');
    expect(textOf(tester, 'pg-warning'), contains('Güncel sensör verisi yok'));
    expect(textOf(tester, 'pg-control-x'), '—');
    expect(source.activeListeners, 1);
    expect(source.lastSamplingPeriod, const Duration(milliseconds: 20));
  });

  testWidgets('kalibrasyon öncesinde eğim olsa da top hareket etmez', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await run(tester, const Duration(seconds: 1), sample: tiltRight);

    expect(textOf(tester, 'pg-warning'), startsWith('Kalibrasyon gerekli'));
    expect(textOf(tester, 'pg-ball-position'), 'Konum (160.0, 160.0)');
    expect(ballSpeed(tester), 0);
  });

  testWidgets('kalibrasyondan sonra top dört temel yönde hareket eder', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);

    final cases = <String, (List<double>, Offset)>{
      'sağ': (tiltRight, const Offset(1, 0)),
      'sol': (tiltLeft, const Offset(-1, 0)),
      'aşağı': (tiltDown, const Offset(0, 1)),
      'yukarı': (tiltUp, const Offset(0, -1)),
    };
    for (final MapEntry(key: name, value: (pose, dir)) in cases.entries) {
      // Önceki eğimin filtrede sönümlenmesi için nötr bekle, sonra sıfırla.
      await run(tester, const Duration(milliseconds: 600), sample: flat);
      await tapKey(tester, 'pg-reset-button');
      expect(ballPos(tester), const Offset(160, 160), reason: name);

      await run(tester, const Duration(milliseconds: 500), sample: pose);
      final d = ballPos(tester) - const Offset(160, 160);
      expect(d.dx.sign, dir.dx.sign, reason: '$name: X yönü');
      expect(d.dy.sign, dir.dy.sign, reason: '$name: Y yönü');
      expect(d.distance, greaterThan(10), reason: name);
      expect(ballSpeed(tester), greaterThan(0), reason: name);
    }
  });

  testWidgets('çapraz eğimde top iki eksende birlikte hareket eder', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 600), sample: tiltRightDown);

    final p = ballPos(tester);
    expect(p.dx, greaterThan(170));
    expect(p.dy, greaterThan(170));
    expect(textOf(tester, 'pg-control-x'), startsWith('+'));
    expect(textOf(tester, 'pg-control-y'), startsWith('+'));
    expect(ballSpeed(tester), lessThanOrEqualTo(260));
  });

  testWidgets('nötr konuma dönünce top anında durmaz, sürtünmeyle yavaşlar', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 500), sample: tiltRight);
    final moving = ballSpeed(tester);
    expect(moving, greaterThan(30));

    await run(tester, const Duration(milliseconds: 200), sample: flat);
    final after200 = ballSpeed(tester);
    expect(textOf(tester, 'pg-validity'), 'GEÇERLİ');
    expect(after200, greaterThan(0), reason: 'geçerli nötrde anında durmaz');
    expect(after200, lessThan(moving));

    final x1 = ballPos(tester).dx;
    await run(tester, const Duration(milliseconds: 200), sample: flat);
    expect(ballPos(tester).dx, greaterThan(x1), reason: 'kaymaya devam eder');

    await run(tester, const Duration(seconds: 2), sample: flat);
    expect(ballSpeed(tester), lessThan(moving * 0.05));
  });

  testWidgets('top dört duvarda durur ve duvar boyunca kayar', (tester) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);

    await run(tester, const Duration(seconds: 3), sample: tiltRight);
    expect(textOf(tester, 'pg-ball-position'), 'Konum (304.0, 160.0)');
    await run(tester, const Duration(seconds: 3), sample: tiltUp);
    expect(textOf(tester, 'pg-ball-position'), 'Konum (304.0, 16.0)');
    // Alanı baştan sona geçen bacaklar (288 birim, 15° eğimde limit hız
    // ~110 birim/sn) için daha uzun süre.
    await run(tester, const Duration(milliseconds: 4500), sample: tiltLeft);
    expect(textOf(tester, 'pg-ball-position'), 'Konum (16.0, 16.0)');
    await run(tester, const Duration(milliseconds: 4500), sample: tiltDown);
    expect(textOf(tester, 'pg-ball-position'), 'Konum (16.0, 304.0)');
    expect(ballSpeed(tester), 0);
  });

  testWidgets('Topu Sıfırla konumu ve hızı sıfırlar, kalibrasyonu korur', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 600), sample: tiltDown);
    expect(ballPos(tester).dy, greaterThan(170));

    await tapKey(tester, 'pg-reset-button');
    expect(textOf(tester, 'pg-ball-position'), 'Konum (160.0, 160.0)');
    expect(textOf(tester, 'pg-ball-speed'), 'Hız 0.0 birim/sn');
    expect(textOf(tester, 'pg-calibration-status'), startsWith('Kalibre edildi'));
    expect(textOf(tester, 'pg-validity'), 'GEÇERLİ');
  });

  testWidgets('veri zaman aşımında top bulunduğu yerde anında durur', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 400), sample: tiltRight);
    expect(ballSpeed(tester), greaterThan(0));

    // Veri kesilir; 500 ms dolana kadar kontrol geçerlidir.
    await run(tester, const Duration(milliseconds: 400));
    expect(textOf(tester, 'pg-validity'), 'GEÇERLİ');

    await run(tester, const Duration(milliseconds: 200));
    expect(textOf(tester, 'pg-validity'), 'GEÇERSİZ');
    expect(textOf(tester, 'pg-warning'), contains('Güncel sensör verisi yok'));
    expect(ballSpeed(tester), 0);
    final stopped = ballPos(tester);

    await run(tester, const Duration(seconds: 1));
    expect(ballPos(tester), stopped);
  });

  testWidgets('kalibrasyon sırasında top durur ve hareket etmez', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 400), sample: tiltRight);
    expect(ballSpeed(tester), greaterThan(0));

    await tapKey(tester, 'pg-calibrate-button'); // eğik pozda yeniden kalibre
    await run(tester, const Duration(milliseconds: 40), sample: tiltRight);
    expect(textOf(tester, 'pg-warning'), startsWith('Kalibre ediliyor'));
    expect(ballSpeed(tester), 0);
    final held = ballPos(tester);

    await run(tester, const Duration(milliseconds: 600), sample: tiltRight);
    expect(ballPos(tester), held, reason: 'kalibrasyon sürerken hareket yok');

    await run(tester, const Duration(milliseconds: 800), sample: tiltRight);
    // Ham X negatif olduğu için nötr X referansı da negatiftir.
    expect(textOf(tester, 'pg-calibration-status'), contains('nötr X -2.54'));
    expect(textOf(tester, 'pg-control-x'), '0.00');
    expect(ballPos(tester), held, reason: 'yeni nötrde kontrol 0, hız 0');
  });

  testWidgets('arka planda abonelik ve döngü durur; ön planda kalibrasyon '
      'olmadan hareket başlamaz', (tester) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 400), sample: tiltRight);
    final before = ballPos(tester);
    expect(ballSpeed(tester), greaterThan(0));

    setLifecycle(tester, [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await tester.pump();
    expect(source.activeListeners, 0);
    source.emit(-2.539, 0, 9.4757); // arka planda işlenmez
    await tester.pump(const Duration(seconds: 1));

    setLifecycle(tester, [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await run(tester, const Duration(seconds: 1), sample: tiltRight);

    expect(source.activeListeners, 1);
    expect(source.totalListens, 2);
    expect(textOf(tester, 'pg-loop-state'), startsWith('Fizik döngüsü'));
    expect(textOf(tester, 'pg-warning'), startsWith('Kalibrasyon gerekli'));
    expect(ballPos(tester), before, reason: 'top yerinde kaldı');
    expect(ballSpeed(tester), 0);
  });

  testWidgets('inactive durumunda prototip duraklar, abonelik ve kalibrasyon '
      'korunur', (tester) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 300), sample: tiltDown);

    setLifecycle(tester, [AppLifecycleState.inactive]);
    await tester.pump();
    final held = ballPos(tester);
    await run(tester, const Duration(milliseconds: 500), sample: tiltDown);
    expect(textOf(tester, 'pg-loop-state'), contains('etkin değil'));
    expect(ballPos(tester), held);
    expect(ballSpeed(tester), 0);
    expect(source.activeListeners, 1);

    setLifecycle(tester, [AppLifecycleState.resumed]);
    await run(tester, const Duration(milliseconds: 400), sample: tiltDown);
    expect(textOf(tester, 'pg-calibration-status'), startsWith('Kalibre edildi'));
    expect(ballPos(tester).dy, greaterThan(held.dy));
  });

  testWidgets('sensör ekranına geçiş ve dönüşte ikinci abonelik açılmaz, '
      'kalibrasyon korunur', (tester) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);
    await run(tester, const Duration(milliseconds: 300), sample: tiltRight);
    final left = ballPos(tester);

    await tapKey(tester, 'pg-open-sensor-screen');
    await run(tester, const Duration(seconds: 1), sample: tiltRight);
    expect(find.text('Hareket Sensörü Prototipi'), findsOneWidget);
    expect(textOf(tester, 'status-label'), 'Aktif');
    expect(textOf(tester, 'calibration-status'), 'Kalibre edildi');
    expect(source.activeListeners, 1);
    expect(source.totalListens, 1);

    await tester.pageBack();
    await tester.pump();
    // Sensör ekranı açıkken top yerinde tutuldu; dönüşte sıçrama yok.
    expect(ballPos(tester), left);
    expect(ballSpeed(tester), 0);

    await run(tester, const Duration(seconds: 1), sample: flat);
    expect(find.text('Hareket Sensörü Prototipi'), findsNothing);
    expect(source.activeListeners, 1);
    expect(source.totalListens, 1);
    expect(textOf(tester, 'pg-calibration-status'), startsWith('Kalibre edildi'));
    expect(textOf(tester, 'pg-loop-state'), startsWith('Fizik döngüsü'));
  });

  testWidgets('sensör ekranında ölçüm durdurulursa dönüşte tek abonelikle '
      'yeniden başlar ve kalibrasyon istenir', (tester) async {
    await pumpPlayground(tester);
    await calibrateFlat(tester);

    await tapKey(tester, 'pg-open-sensor-screen');
    await run(tester, const Duration(seconds: 1), sample: flat);
    await tapKey(tester, 'toggle-button'); // Ölçümü Durdur
    expect(source.activeListeners, 0);

    await tester.pageBack();
    await run(tester, const Duration(seconds: 1), sample: flat);
    expect(source.activeListeners, 1);
    expect(source.totalListens, 2);
    expect(textOf(tester, 'pg-warning'), startsWith('Kalibrasyon gerekli'));
  });

  testWidgets('ekran kaldırıldığında abonelik ve ticker temizlenir', (
    tester,
  ) async {
    await pumpPlayground(tester);
    await run(tester, const Duration(milliseconds: 100), sample: flat);
    expect(source.activeListeners, 1);

    // Ticker etkinken kapatılsaydı TickerProvider bir hata fırlatırdı.
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
    expect(source.activeListeners, 0);
    expect(source.totalCancels, 1);
  });

  testWidgets('küçük ekranda ve büyük yazıda taşma olmaz', (tester) async {
    await pumpPlayground(
      tester,
      physicalSize: const Size(640, 1136),
      devicePixelRatio: 2,
      textScale: 1.3,
    );
    await run(tester, const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull, reason: 'açılış');

    await calibrateFlat(tester);
    await run(tester, const Duration(seconds: 2), sample: tiltRightDown);
    expect(tester.takeException(), isNull, reason: 'hareket ve duvar');

    await run(tester, const Duration(milliseconds: 700));
    expect(textOf(tester, 'pg-validity'), 'GEÇERSİZ');
    expect(tester.takeException(), isNull, reason: 'uyarı');
  });
}
