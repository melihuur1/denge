import 'package:denge/screens/sensor_debug_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';

void main() {
  late FakeAccelerometerSource source;
  late FakeClock clock;

  setUp(() {
    source = FakeAccelerometerSource();
    clock = FakeClock();
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: SensorDebugScreen(
          source: source,
          clock: clock.call,
          log: (_) {},
        ),
      ),
    );
  }

  /// Saati ve test zamanını birlikte ilerletir (ekran yenilemesi tetiklenir).
  Future<void> advance(WidgetTester tester, Duration duration) async {
    clock.advance(duration);
    await tester.pump(duration);
  }

  String textOf(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('ilk açılışta başlık ve Bekleniyor durumu gösterilir, '
      'veri yokken sıfır gösterilmez', (tester) async {
    await pumpScreen(tester);

    expect(find.text('DENGE'), findsOneWidget);
    expect(find.text('Hareket Sensörü Prototipi'), findsOneWidget);
    expect(textOf(tester, 'status-label'), 'Bekleniyor');
    expect(textOf(tester, 'status-detail'), 'İlk sensör verisi bekleniyor…');
    for (final axis in ['x', 'y', 'z']) {
      expect(textOf(tester, 'axis-$axis-value'), '—');
    }
    expect(find.text('0.00'), findsNothing);
    expect(textOf(tester, 'frequency-value'), '—');
    expect(textOf(tester, 'sample-count-value'), '0');
    expect(textOf(tester, 'last-sample-value'), '—');
    expect(source.activeListeners, 1);
  });

  testWidgets('sahte sensör verisi iki ondalıkla ekrana yansır', (
    tester,
  ) async {
    await pumpScreen(tester);

    source.emit(1.234, -9.876, 0.5);
    await tester.pump();
    await advance(tester, const Duration(milliseconds: 100));

    expect(textOf(tester, 'status-label'), 'Aktif');
    expect(textOf(tester, 'axis-x-value'), '1.23');
    expect(textOf(tester, 'axis-y-value'), '-9.88');
    expect(textOf(tester, 'axis-z-value'), '0.50');
    expect(textOf(tester, 'sample-count-value'), '1');
    expect(textOf(tester, 'last-sample-value'), '100 ms önce');
    expect(find.byKey(const Key('stale-note')), findsNothing);
  });

  testWidgets('ölçülen örnekleme frekansı ekranda gösterilir', (tester) async {
    await pumpScreen(tester);

    for (var i = 0; i < 11; i++) {
      source.emit(0, 9.81, 0);
      await tester.pump();
      await advance(tester, const Duration(milliseconds: 20));
    }
    await advance(tester, const Duration(milliseconds: 100));

    expect(textOf(tester, 'frequency-value'), '50.0 Hz');
    expect(textOf(tester, 'sample-count-value'), '11');
  });

  testWidgets('veri akışı kesilince eski değerler güncel gösterilmez', (
    tester,
  ) async {
    await pumpScreen(tester);
    source.emit(3, 4, 5);
    await tester.pump();
    await advance(tester, const Duration(milliseconds: 100));
    expect(textOf(tester, 'status-label'), 'Aktif');

    await advance(tester, const Duration(milliseconds: 600));

    expect(textOf(tester, 'status-label'), 'Bekleniyor');
    expect(textOf(tester, 'status-detail'), startsWith('Veri akışı kesildi'));
    expect(find.byKey(const Key('stale-note')), findsOneWidget);
    expect(textOf(tester, 'frequency-value'), '—');
  });

  testWidgets('ölçüm durdurulup yeniden başlatılabilir', (tester) async {
    await pumpScreen(tester);
    source.emit(1, 1, 1);
    await tester.pump();
    await advance(tester, const Duration(milliseconds: 100));

    await tester.tap(find.byKey(const Key('toggle-button')));
    await tester.pump();
    expect(textOf(tester, 'status-label'), 'Durduruldu');
    expect(find.text('Ölçümü Başlat'), findsOneWidget);
    expect(source.activeListeners, 0);

    await tester.tap(find.byKey(const Key('toggle-button')));
    await tester.pump();
    expect(textOf(tester, 'status-label'), 'Bekleniyor');
    expect(find.text('Ölçümü Durdur'), findsOneWidget);
    expect(textOf(tester, 'axis-x-value'), '—');
    expect(textOf(tester, 'sample-count-value'), '0');
    expect(source.activeListeners, 1);
    expect(source.totalListens, 2);
  });

  testWidgets('tekrarlanan başlat/durdur dokunuşları çift abonelik açmaz', (
    tester,
  ) async {
    await pumpScreen(tester);

    for (var i = 0; i < 7; i++) {
      await tester.tap(find.byKey(const Key('toggle-button')));
      await tester.pump();
      expect(source.activeListeners, lessThanOrEqualTo(1));
    }
    // 7 dokunuş: çalışırken başladı, tek sayıda dokunuşla durdu.
    expect(source.activeListeners, 0);
    expect(source.totalListens, source.totalCancels);
  });

  testWidgets('sensör hatası uygulamayı çökertmeden gösterilir', (
    tester,
  ) async {
    await pumpScreen(tester);

    source.emitError(
      PlatformException(code: 'NO_SENSOR', message: 'Sensor not found'),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(textOf(tester, 'status-label'), 'Hata');
    expect(textOf(tester, 'error-message'), 'Bu cihazda ivmeölçer bulunamadı.');
    expect(find.text('Ölçümü Başlat'), findsOneWidget);
    expect(source.activeListeners, 0);

    await tester.tap(find.byKey(const Key('toggle-button')));
    await tester.pump();
    expect(textOf(tester, 'status-label'), 'Bekleniyor');
    expect(find.byKey(const Key('error-message')), findsNothing);
  });

  testWidgets('arka planda abonelik durur, ön planda yeniden başlar', (
    tester,
  ) async {
    await pumpScreen(tester);
    source.emit(1, 2, 3);
    await tester.pump();
    expect(source.activeListeners, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    // Flutter arka planda kare çizmez; bu yüzden burada yalnızca aboneliğin
    // kapandığı doğrulanır. Arka plandaki durum bilgisi servis testinde
    // ayrıca doğrulanır.
    expect(source.activeListeners, 0);
    expect(source.totalCancels, 1);

    source.emit(9, 9, 9); // Arka plandayken gelen veri işlenmemeli.
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(source.activeListeners, 1);
    expect(source.totalListens, 2);
    expect(textOf(tester, 'status-label'), 'Bekleniyor');
    // Arka plandan önceki değer güncel ölçüm gibi sunulmaz.
    expect(textOf(tester, 'axis-x-value'), '1.00');
    expect(find.byKey(const Key('stale-note')), findsOneWidget);
  });

  testWidgets('kullanıcı durdurduysa ön plana dönüşte başlamaz', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('toggle-button')));
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(source.activeListeners, 0);
    expect(textOf(tester, 'status-label'), 'Durduruldu');
  });

  testWidgets('ekran kaldırıldığında abonelik ve zamanlayıcı temizlenir', (
    tester,
  ) async {
    await pumpScreen(tester);
    source.emit(1, 2, 3);
    await tester.pump();
    expect(source.activeListeners, 1);

    await tester.pumpWidget(const SizedBox());

    expect(source.activeListeners, 0);
    expect(source.totalCancels, 1);
    // Bekleyen periyodik zamanlayıcı kalsaydı flutter_test testi
    // "A Timer is still pending" hatasıyla başarısız sayardı.
  });

  group('kalibrasyon ve kontrol çıktısı', () {
    /// [count] örneği 20 ms arayla gönderir ve ekranı yeniler.
    Future<void> emitSamples(
      WidgetTester tester,
      List<double> v, {
      int count = 1,
    }) async {
      for (var i = 0; i < count; i++) {
        source.emit(v[0], v[1], v[2]);
        await tester.pump();
        await advance(tester, const Duration(milliseconds: 20));
      }
      await advance(tester, const Duration(milliseconds: 100));
    }

    bool calibrateEnabled(WidgetTester tester) => tester
        .widget<ButtonStyleButton>(find.byKey(const Key('calibrate-button')))
        .enabled;

    Future<void> calibrate(WidgetTester tester, List<double> v) async {
      await tester.tap(find.byKey(const Key('calibrate-button')));
      await tester.pump();
      await emitSamples(tester, v, count: 55);
    }

    const flat = [0.0, 0.0, 9.81];
    // 15° X eğimi: 2.539 m/s² → normalize 0.518 → kontrol 0.476.
    const tilt15X = [2.5390, 0.0, 9.4757];

    testWidgets('kalibrasyon öncesinde kontrol geçersizdir ve sıfır yerine — '
        'gösterilir', (tester) async {
      await pumpScreen(tester);
      expect(textOf(tester, 'calibration-status'), 'Kalibre edilmedi');
      expect(textOf(tester, 'control-validity'), 'GEÇERSİZ');
      expect(textOf(tester, 'control-reason'), 'Güncel sensör verisi yok');

      await emitSamples(tester, flat, count: 3);
      expect(textOf(tester, 'control-reason'), 'Kalibrasyon gerekli');
      expect(textOf(tester, 'control-validity'), 'GEÇERSİZ');
      for (final key in [
        'control-x-value',
        'control-y-value',
        'filtered-x-value',
        'normalized-x-value',
        'neutral-x-value',
        'neutral-y-value',
      ]) {
        expect(textOf(tester, key), '—', reason: key);
      }
      expect(calibrateEnabled(tester), isTrue);
      expect(find.text('Kalibre Et'), findsOneWidget);
    });

    testWidgets('Kalibre Et ile kalibrasyon tamamlanır; geçerli nötr çıktı '
        '0.00 gösterilir', (tester) async {
      await pumpScreen(tester);
      await emitSamples(tester, flat, count: 3);

      await tester.tap(find.byKey(const Key('calibrate-button')));
      await tester.pump();
      await emitSamples(tester, flat, count: 10);
      expect(textOf(tester, 'calibration-status'), startsWith('Kalibre ediliyor'));
      expect(find.byKey(const Key('calibration-progress')), findsOneWidget);
      expect(textOf(tester, 'control-reason'), 'Kalibrasyon sürüyor');
      expect(textOf(tester, 'control-x-value'), '—');
      expect(calibrateEnabled(tester), isFalse);
      expect(source.totalListens, 1, reason: 'aynı abonelik kullanılır');

      await emitSamples(tester, flat, count: 45);
      expect(textOf(tester, 'calibration-status'), 'Kalibre edildi');
      expect(textOf(tester, 'neutral-x-value'), '0.00');
      expect(textOf(tester, 'neutral-y-value'), '0.00');
      expect(textOf(tester, 'control-validity'), 'GEÇERLİ');
      expect(textOf(tester, 'control-x-value'), '0.00');
      expect(textOf(tester, 'control-y-value'), '0.00');
      expect(find.text('Yeniden Kalibre Et'), findsOneWidget);
      expect(source.activeListeners, 1);
    });

    testWidgets('eğim filtrelenip normalize edilmiş kontrol değerine dönüşür',
        (tester) async {
      await pumpScreen(tester);
      await emitSamples(tester, flat, count: 3);
      await calibrate(tester, flat);

      await emitSamples(tester, tilt15X, count: 50); // 1 sn: filtre oturur
      expect(textOf(tester, 'control-validity'), 'GEÇERLİ');
      expect(textOf(tester, 'filtered-x-value'), '+2.54');
      expect(textOf(tester, 'normalized-x-value'), '+0.52');
      expect(textOf(tester, 'control-x-value'), '+0.48');
      expect(textOf(tester, 'control-y-value'), '0.00');

      await emitSamples(tester, [-2.5390, 0, 9.4757], count: 50);
      expect(textOf(tester, 'control-x-value'), '-0.48');
    });

    testWidgets('reddedilen kalibrasyonun nedeni gösterilir', (tester) async {
      await pumpScreen(tester);
      await emitSamples(tester, [0, 9.81, 0], count: 3); // dik portre
      await calibrate(tester, [0, 9.81, 0]);

      expect(textOf(tester, 'calibration-status'), 'Kalibrasyon başarısız');
      expect(textOf(tester, 'calibration-error'), contains('çok dik'));
      expect(textOf(tester, 'calibration-error'), contains('90°'));
      expect(textOf(tester, 'control-validity'), 'GEÇERSİZ');
      expect(textOf(tester, 'control-reason'), 'Kalibrasyon başarısız');
      expect(calibrateEnabled(tester), isTrue, reason: 'tekrar denenebilir');
    });

    testWidgets('durdurma kontrolü geçersiz kılar; yeniden başlatınca '
        'kalibrasyon gerekir', (tester) async {
      await pumpScreen(tester);
      await emitSamples(tester, flat, count: 3);
      await calibrate(tester, flat);
      await emitSamples(tester, tilt15X, count: 20);
      expect(textOf(tester, 'control-validity'), 'GEÇERLİ');

      await tester.tap(find.byKey(const Key('toggle-button')));
      await tester.pump();
      expect(textOf(tester, 'control-validity'), 'GEÇERSİZ');
      expect(textOf(tester, 'control-reason'), 'Ölçüm durduruldu');
      expect(textOf(tester, 'control-x-value'), '—');
      expect(textOf(tester, 'calibration-status'), 'Kalibre edilmedi');
      expect(
        textOf(tester, 'calibration-detail'),
        startsWith('Önceki kalibrasyon geçersiz kılındı (ölçüm durduruldu)'),
      );
      expect(calibrateEnabled(tester), isFalse);

      await tester.tap(find.byKey(const Key('toggle-button')));
      await tester.pump();
      await emitSamples(tester, tilt15X, count: 10);
      expect(textOf(tester, 'control-reason'), 'Kalibrasyon gerekli');
      expect(textOf(tester, 'control-x-value'), '—');
      expect(source.activeListeners, 1);
    });

    testWidgets('arka plana alınınca kalibrasyon geçersiz kılınır', (
      tester,
    ) async {
      await pumpScreen(tester);
      await emitSamples(tester, flat, count: 3);
      await calibrate(tester, flat);
      expect(textOf(tester, 'control-validity'), 'GEÇERLİ');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await emitSamples(tester, flat, count: 5);

      expect(textOf(tester, 'control-validity'), 'GEÇERSİZ');
      expect(textOf(tester, 'control-reason'), 'Kalibrasyon gerekli');
      expect(
        textOf(tester, 'calibration-detail'),
        contains('uygulama arka plana alındı'),
      );
    });

    testWidgets('küçük ekranda ve büyük yazı boyutunda taşma olmaz', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(640, 1136); // 320×568 dp
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: SensorDebugScreen(
            source: source,
            clock: clock.call,
            log: (_) {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);

      await emitSamples(tester, flat, count: 3);
      await tester.tap(find.byKey(const Key('calibrate-button')));
      await tester.pump();
      await emitSamples(tester, flat, count: 10);
      expect(tester.takeException(), isNull, reason: 'kalibrasyon sürerken');

      await emitSamples(tester, flat, count: 45);
      await emitSamples(tester, [-9.81, 0, 0], count: 20); // −1 sınırı
      expect(textOf(tester, 'control-x-value'), '-1.00');
      expect(tester.takeException(), isNull, reason: 'kalibre, uç değer');

      await tester.tap(find.byKey(const Key('calibrate-button')));
      await tester.pump();
      await emitSamples(tester, [0, 0, -9.81], count: 55); // ters: uzun mesaj
      expect(find.byKey(const Key('calibration-error')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'hata mesajı');
    });
  });

  group('biçimlendirme', () {
    test('işaretli değerler +/− ile ve -0.00 olmadan gösterilir', () {
      expect(formatSignedValue(0.476), '+0.48');
      expect(formatSignedValue(-0.476), '-0.48');
      expect(formatSignedValue(0), '0.00');
      expect(formatSignedValue(-0.001), '0.00');
      expect(formatSignedValue(1), '+1.00');
    });

    test('eksen değerleri iki ondalıkla ve -0.00 olmadan gösterilir', () {
      expect(formatAxisValue(9.80665), '9.81');
      expect(formatAxisValue(-0.001), '0.00');
      expect(formatAxisValue(-12.345), '-12.35');
    });

    test('frekans ve son veri süresi biçimlenir', () {
      expect(formatFrequency(null), '—');
      expect(formatFrequency(49.96), '50.0 Hz');
      expect(formatSampleAge(const Duration(milliseconds: 40)), '40 ms önce');
      expect(formatSampleAge(const Duration(milliseconds: 1500)), '1.5 sn önce');
    });
  });
}
