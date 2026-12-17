// Aşama 4.4: bağlantı durumu metinleri GERÇEK Roboto ölçüleriyle (Android'deki
// varsayılan yazı tipi) küçük ekran + büyük metinde. Varsayılan test fontunda her
// harf 1 em genişlikte olduğundan kelime ortası kırılma ve küçülme oranı orada
// gerçekçi ölçülemez. Yazı tipi Flutter SDK önbelleğinden yüklenir; bulunamazsa
// test atlanır (gerekçesiyle). Yazı tipi yalnızca bu dosyanın yalıtımında yüklenir.

import 'dart:io';

import 'package:denge/design/denge_theme.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

/// Flutter SDK'daki Roboto dosyalarını 'Roboto' ailesi olarak yükler.
Future<String?> loadRoboto() async {
  final candidates = <String>[
    ?Platform.environment['FLUTTER_ROOT'],
    // flutter_tester: <kök>/bin/cache/artifacts/engine/<platform>/flutter_tester(.exe)
    File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path,
  ];
  for (final root in candidates) {
    final dir = Directory('$root/bin/cache/artifacts/material_fonts');
    if (!dir.existsSync()) continue;
    // Aşama 7.0: dosya adlarının harfleri SDK'ya göre değişir (Windows: roboto-regular.ttf,
    // Linux: Roboto-Regular.ttf) ve Linux dosya sistemi harf duyarlıdır; CI'da (Linux) test
    // sessizce atlanmasın diye ad harf duyarsız eşlenir.
    final byLowerName = {
      for (final f in dir.listSync().whereType<File>()) f.uri.pathSegments.last.toLowerCase(): f,
    };
    final files = [for (final w in ['regular', 'medium', 'bold', 'black']) byLowerName['roboto-$w.ttf']];
    if (files.any((f) => f == null)) continue;
    final loader = FontLoader('Roboto');
    for (final f in files.nonNulls) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
    return dir.path;
  }
  return null;
}

void main() {
  final rx = ServerFixtures.loadReconnect();
  final fx = ServerFixtures.load();
  late FakeAccelerometerSource source;
  late FakeConnector connector;
  late Duration Function() clock;
  String? fontDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    fontDir = await loadRoboto();
  });

  setUp(() {
    source = FakeAccelerometerSource();
    connector = FakeConnector();
  });

  FakeTransport t() => connector.last;

  Future<void> advance(WidgetTester tester, Duration total) async {
    const step = Duration(milliseconds: 20);
    var left = total;
    while (left > Duration.zero) {
      final d = left < step ? left : step;
      source.emit(0, 0, 9.80665);
      await tester.pump(d);
      left -= d;
    }
  }

  Future<void> send(WidgetTester tester, String text) async {
    t().serverSend(text);
    await tester.pump();
    await tester.pump();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await advance(tester, const Duration(milliseconds: 100));
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> guestPlaying(WidgetTester tester, Size size, double textScale) async {
    final origin = tester.binding.clock.now();
    clock = () => tester.binding.clock.now().difference(origin);
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: DengeTheme.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: HomeScreen(
        source: source,
        clock: () => clock(),
        createMultiplayerController: () => MultiplayerController(connector: connector.call, clock: () => clock()),
      ),
    ));
    await tapKey(tester, 'home-open-multiplayer');
    await advance(tester, const Duration(milliseconds: 1500));
    // Aşama 8.5: bağlantı ekranı açılınca kendiliğinden bağlanır; bağlı değilse
    // (ör. arka plandan dönüş) kullanıcı "Bağlan"a basar.
    await tester.pump();
    if (find.byKey(const Key('mp-connect-button')).evaluate().isNotEmpty) await tapKey(tester, 'mp-connect-button');
    t().open();
    await send(tester, rx.raw('welcome_guest'));
    await send(tester, fx.withRequestId('level_list', t().lastRequestId));
    final code = (rx.payload('room_joined')['room']! as Map)['roomCode']! as String;
    await tester.enterText(find.byKey(const Key('mp-code-field')), code);
    await tapKey(tester, 'mp-join-button');
    await send(tester, rx.withRequestId('room_joined', t().lastRequestId));
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
    await send(tester, rx.raw('game_started_event'));
    await send(tester, rx.raw('game_snapshot_playing_moving'));
    await advance(tester, const Duration(milliseconds: 200));
  }

  RenderParagraph paragraph(WidgetTester tester, String key) =>
      tester.renderObject<RenderParagraph>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText)));

  /// Paragraf aynı genişlikte yeniden dizilir; her satır başı bir boşluktan sonra gelmeli.
  void expectNoMidWordBreak(RenderParagraph p, String where) {
    final text = p.text.toPlainText();
    final tp = TextPainter(text: p.text, textDirection: TextDirection.ltr, textScaler: p.textScaler)
      ..layout(maxWidth: p.size.width);
    for (var offset = 1; offset < text.length; offset++) {
      if (tp.getLineBoundary(TextPosition(offset: offset)).start == offset) {
        expect(text[offset - 1], ' ', reason: '$where: "$text" kelime ortasından bölündü');
      }
    }
    tp.dispose();
  }

  for (final (size, scale) in const [(Size(320, 568), 1.0), (Size(320, 568), 1.3), (Size(320, 568), 2.0), (Size(393, 873), 1.0)]) {
    testWidgets('${size.width.toInt()}×${size.height.toInt()} dp, metin ×$scale (Roboto): çip ve kontrol göstergeleri okunur',
        (tester) async {
      if (fontDir == null) {
        markTestSkipped('Roboto Flutter SDK önbelleğinde bulunamadı');
        return;
      }
      await guestPlaying(tester, size, scale);
      final where = '${size.width.toInt()} dp ×$scale';
      // Bağlıyken: rol başına göstergeler (Aşama 4.2 metinleri).
      for (final key in ['mp-control-x', 'mp-control-y']) {
        await Scrollable.ensureVisible(tester.element(find.byKey(Key(key))));
        await tester.pump();
        expectNoMidWordBreak(paragraph(tester, key), '$where $key');
      }

      t().serverClose();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('mp-reconnect-banner')), findsOneWidget);
      final chip = paragraph(tester, 'mp-connection-chip');
      expect(chip.text.toPlainText(), 'Bağlanıyor…');
      expect(chip.didExceedMaxLines, isFalse, reason: where);
      final fitted = tester.renderObject<RenderFittedBox>(
          find.ancestor(of: find.byKey(const Key('mp-connection-chip')), matching: find.byType(FittedBox)).first);
      final shrink = fitted.size.width / fitted.child!.size.width;
      expect(shrink, greaterThanOrEqualTo(0.85), reason: '$where: çip okunaklı kalır (küçülme ${shrink.toStringAsFixed(2)})');

      // Kopukken: tek, tam genişlikte durum satırı.
      const offline = 'mp-controls-offline-text';
      await Scrollable.ensureVisible(tester.element(find.byKey(const Key(offline))));
      await tester.pump();
      expectNoMidWordBreak(paragraph(tester, offline), '$where $offline');
      final banner = find.text('Bağlantı kesildi. Yeniden bağlanılıyor…');
      await Scrollable.ensureVisible(tester.element(banner));
      await tester.pump();
      expectNoMidWordBreak(tester.renderObject<RenderParagraph>(banner), '$where bant');
      expect(tester.takeException(), isNull);
    });
  }
}
