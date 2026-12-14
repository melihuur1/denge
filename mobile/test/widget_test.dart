import 'package:denge/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_accelerometer_source.dart';

void main() {
  // Aşama 4.0: açılış ekranı ana menüdür (geçici geliştirme menüsünün
  // yerine). Aşama 1.3/1.1/3.3A kontrolleri korunur; yerel prototipe
  // menünün ikincil geliştirici erişiminden geçilir.
  testWidgets('uygulama ana menüyle açılır; yerel kontrol prototipi '
      've sensör prototipi ekranına uygulama içinden geçilir', (tester) async {
    final source = FakeAccelerometerSource();
    final clock = FakeClock();

    await tester.pumpWidget(DengeApp(source: source, clock: clock.call));

    expect(find.text('DENGE'), findsOneWidget);
    expect(find.byKey(const Key('home-screen')), findsOneWidget);
    expect(find.text('İki telefon. Tek oyun.'), findsOneWidget);
    expect(source.activeListeners, 0, reason: 'menü sensör aboneliği açmaz');
    // Varsayılan sayaç uygulaması kaldırıldı.
    expect(find.text('You have pushed the button this many times:'),
        findsNothing);

    await tester.ensureVisible(find.byKey(const Key('home-open-playground')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('home-open-playground')));
    for (var i = 0; i < 8; i++) {
      clock.advance(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Yerel Kontrol Prototipi'), findsWidgets);
    expect(source.activeListeners, 1);
    expect(source.lastSamplingPeriod, const Duration(milliseconds: 20));

    await tester.tap(find.byKey(const Key('pg-open-sensor-screen')));
    for (var i = 0; i < 8; i++) {
      clock.advance(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Hareket Sensörü Prototipi'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('status-label'))).data,
      'Bekleniyor',
    );
    expect(source.activeListeners, 1);
    expect(source.totalListens, 1, reason: 'ikinci abonelik açılmaz');

    // Sensör ekranından ve prototipten çıkılınca abonelik kapanır.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pop();
    for (var i = 0; i < 8; i++) {
      clock.advance(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
    navigator.pop();
    for (var i = 0; i < 8; i++) {
      clock.advance(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('home-screen')), findsOneWidget);
    expect(source.activeListeners, 0, reason: 'prototipten çıkınca abonelik kapanır');
  });
}
