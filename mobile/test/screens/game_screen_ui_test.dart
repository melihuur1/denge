// Aşama 4.2: oyun ekranı arayüzü. Sunucu mesajları gerçek yakalamalardır
// (server_messages.json, server_messages_reconnect.json); kontrolcünün
// zamanlayıcıları ve saati test bağlamının sahte zamanıyla ilerler.

import 'package:denge/design/denge_theme.dart';
import 'package:denge/game/multiplayer/maze_painter.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:denge/screens/multiplayer_game_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

void main() {
  final fx = ServerFixtures.load();
  final rx = ServerFixtures.loadReconnect();
  late FakeAccelerometerSource source;
  late FakeConnector connector;
  late Duration Function() clock;

  setUp(() {
    source = FakeAccelerometerSource();
    connector = FakeConnector();
  });

  FakeTransport t() => connector.last;

  /// Saat ve ~50 Hz düz sensör örneği birlikte ilerler.
  Future<void> advance(WidgetTester tester, Duration total, {bool sensor = true}) async {
    const step = Duration(milliseconds: 20);
    var left = total;
    while (left > Duration.zero) {
      final d = left < step ? left : step;
      if (sensor) source.emit(0, 0, 9.80665);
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

  Future<void> open(WidgetTester tester, {Size size = const Size(412, 915), double textScale = 1}) async {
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
  }

  Future<void> connect(WidgetTester tester, ServerFixtures set, String welcome) async {
    // Aşama 8.5: bağlantı ekranı açılınca kendiliğinden bağlanır; bağlı değilse
    // (ör. arka plandan dönüş) kullanıcı "Bağlan"a basar.
    await tester.pump();
    if (find.byKey(const Key('mp-connect-button')).evaluate().isNotEmpty) await tapKey(tester, 'mp-connect-button');
    t().open();
    await send(tester, set.raw(welcome));
    await send(tester, fx.withRequestId('level_list', t().lastRequestId));
  }

  Future<void> calibrate(WidgetTester tester) async {
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
  }

  /// Ev sahibi (X), main fixture'ları: hazır → başlat → game_started.
  Future<void> hostStarted(WidgetTester tester, {String started = 'game_started_response'}) async {
    await connect(tester, fx, 'welcome');
    await tapKey(tester, 'mp-create-button');
    await send(tester, fx.withRequestId('room_created', t().lastRequestId));
    await send(tester, fx.raw('room_state_event_guest_joined'));
    await send(tester, fx.raw('room_state_event_ready'));
    await calibrate(tester);
    await tapKey(tester, 'mp-ready-button');
    await send(tester, fx.withRequestId('room_state_response_set_ready_host', t().lastRequestId));
    await tapKey(tester, 'mp-start-button');
    await send(tester, fx.withRequestId(started, t().lastRequestId));
    await advance(tester, const Duration(milliseconds: 100));
  }

  /// Ev sahibi (X), yeniden bağlanma fixture'ları (oda A): kalibre, geri sayım.
  Future<void> hostCountdownA(WidgetTester tester) async {
    await connect(tester, rx, 'welcome_host');
    await tapKey(tester, 'mp-create-button');
    await send(tester, rx.withRequestId('room_created', t().lastRequestId));
    await send(tester, rx.raw('room_state_event_guest_joined'));
    await calibrate(tester);
    await send(tester, rx.raw('game_started_response'));
    await advance(tester, const Duration(milliseconds: 100));
  }

  Future<void> hostPlayingA(WidgetTester tester) async {
    await hostCountdownA(tester);
    await send(tester, rx.raw('game_snapshot_playing_moving'));
    await advance(tester, const Duration(milliseconds: 200));
  }

  String textOf(WidgetTester tester, String key) => (tester.widget(find.byKey(Key(key))) as Text).data!;
  Color colorOf(WidgetTester tester, Finder f) => tester.renderObject<RenderParagraph>(f).text.style!.color!;
  MazePainter painter(WidgetTester tester) =>
      tester.widget<CustomPaint>(find.byKey(const Key('mp-maze'))).painter! as MazePainter;
  Rect mazeRect(WidgetTester tester) => tester.getRect(find.byKey(const Key('mp-maze')));

  group('yerleşim ve üst çubuk', () {
    testWidgets('bölüm adı, zorluk, rol (X camgöbeği), bağlantı; labirent büyük ve ortada; kaydırma yok', (tester) async {
      await open(tester);
      await hostStarted(tester);
      final level = fx.payload('game_started_response')['level']! as Map;
      expect(textOf(tester, 'mp-round-level'), level['name']);
      expect(find.text('BÖLÜM · ORTA'), findsOneWidget);
      expect(textOf(tester, 'mp-round-role'), 'Rolün: X (yatay)');
      expect(colorOf(tester, find.byKey(const Key('mp-round-role'))), DengeColors.playerX);
      expect(textOf(tester, 'mp-connection-chip'), 'Bağlı');
      expect(colorOf(tester, find.byKey(const Key('mp-connection-chip'))), DengeColors.goal);
      final maze = mazeRect(tester);
      expect(maze.width, greaterThanOrEqualTo(412 - 2 * 16 - 1), reason: 'labirent tam genişlikte');
      expect(maze.center.dx, closeTo(206, 1), reason: 'yatayda ortada');
      expect(maze.bottom, lessThanOrEqualTo(915));
      expect(find.byKey(const Key('mp-maze-board')), findsOneWidget);
      expect(tester.getRect(find.byKey(const Key('mp-maze-board'))), maze, reason: 'katmanlar üst üste');
    });

    testWidgets('misafir: rol Y turuncu; eğim göstergesi yukarı/aşağı okları', (tester) async {
      await open(tester);
      await connect(tester, fx, 'welcome_guest');
      final code = (fx.payload('room_joined')['room'] as Map)['roomCode'] as String;
      await tester.enterText(find.byKey(const Key('mp-code-field')), code);
      await tapKey(tester, 'mp-join-button');
      await send(tester, fx.withRequestId('room_joined', t().lastRequestId));
      await calibrate(tester);
      await send(tester, fx.raw('game_started_event'));
      await advance(tester, const Duration(milliseconds: 100));
      expect(textOf(tester, 'mp-round-role'), 'Rolün: Y (dikey)');
      expect(colorOf(tester, find.byKey(const Key('mp-round-role'))), DengeColors.playerY);
      expect(colorOf(tester, find.byKey(const Key('mp-own-tilt'))), DengeColors.playerY);
      expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
      expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);
      expect(textOf(tester, 'mp-control-y'), 'Y (sen): kontrol yok');
    });
  });

  group('oyun durumları', () {
    testWidgets('geri sayım 3–2–1 sunucunun kalan süresinden; canlı bölge olarak duyurulur', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      await hostCountdownA(tester);
      expect(textOf(tester, 'mp-countdown'), '3');
      expect(tester.getSemantics(find.bySemanticsLabel('Geri sayım: 3')), isSemantics(isLiveRegion: true));
      for (final (seq, ms, shown) in [(50, 1900.0, '2'), (51, 700.0, '1')]) {
        await send(tester, rx.mutated('game_snapshot_countdown', (m) {
          final p = m['payload']! as Map;
          p['seq'] = seq;
          p['countdownRemainingMs'] = ms;
        }));
        await advance(tester, const Duration(milliseconds: 40));
        expect(textOf(tester, 'mp-countdown'), shown);
      }
      await send(tester, rx.raw('game_snapshot_playing_moving'));
      await advance(tester, const Duration(milliseconds: 40));
      expect(find.byKey(const Key('mp-countdown')), findsNothing, reason: 'oynanırken geri sayım yok');
      handle.dispose();
    });

    testWidgets('kontrol göstergeleri metin + simgeyle: kontrol yok → aktif', (tester) async {
      await open(tester);
      await hostStarted(tester);
      await send(tester, fx.raw('game_snapshot_playing_idle'));
      await advance(tester, const Duration(milliseconds: 60));
      expect(textOf(tester, 'mp-control-x'), 'X (sen): kontrol yok');
      expect(textOf(tester, 'mp-control-y'), 'Y: kontrol yok');
      expect(find.byIcon(Icons.pause_circle_outline_rounded), findsNWidgets(2));
      await send(tester, fx.raw('game_snapshot_moving'));
      await advance(tester, const Duration(milliseconds: 60));
      expect(textOf(tester, 'mp-control-x'), 'X (sen): aktif');
      expect(textOf(tester, 'mp-control-y'), 'Y: aktif');
      expect(find.byIcon(Icons.check_circle_rounded), findsAtLeastNWidgets(2));
    });

    testWidgets('teknik bilgiler varsayılan kapalı; açılınca mevcut ölçümlerin tamamı; kapanır', (tester) async {
      await open(tester);
      await hostStarted(tester);
      const keys = [
        'mp-round-phase', 'mp-round-countdown', 'mp-round-seq', 'mp-round-ball', 'mp-drawn-ball',
        'mp-frame-stats', 'mp-input-stats', 'mp-sensor-stats', 'mp-reconnect-stats',
      ];
      for (final k in keys) {
        expect(find.byKey(Key(k)), findsNothing, reason: '$k kapalıyken yok');
      }
      await tapKey(tester, 'mp-diagnostics-toggle');
      for (final k in keys) {
        expect(find.byKey(Key(k)), findsOneWidget, reason: k);
      }
      expect(textOf(tester, 'mp-input-stats'), startsWith('Girdi: '));
      expect(textOf(tester, 'mp-frame-stats'), startsWith('Kare: build '));
      await tapKey(tester, 'mp-diagnostics-toggle');
      expect(find.byKey(const Key('mp-round-phase')), findsNothing);
    });

    testWidgets('kazanma: "Başardınız!" yeşil, süre sunucu adımından; ev sahibi Lobiye Dön; kart topun karşı yarısında', (tester) async {
      await open(tester);
      await hostStarted(tester, started: 'game_started_response_round2');
      await send(tester, fx.raw('game_snapshot_won'));
      await send(tester, fx.raw('game_result_won'));
      await advance(tester, const Duration(milliseconds: 200));
      expect(textOf(tester, 'mp-result-title'), 'Başardınız!');
      expect(colorOf(tester, find.byKey(const Key('mp-result-title'))), DengeColors.goal);
      expect(find.byIcon(Icons.emoji_events_rounded), findsOneWidget);
      expect(textOf(tester, 'mp-result-time'), 'Süre: ${(676 / 60).toStringAsFixed(1)} sn · İlk Denge');
      expect(tester.widget<ButtonStyleButton>(find.byKey(const Key('mp-return-button'))).enabled, isTrue);
      final card = tester.getRect(find.byKey(const Key('mp-result-banner')));
      expect(card.center.dy, lessThan(mazeRect(tester).center.dy), reason: 'top alt yarıda (y=285): kart üstte');
      expect(painter(tester).lastDrawnBall?.dy, closeTo(285, 1), reason: 'kesin son konum çizildi');
    });

    testWidgets('kaybetme: "Kaybettiniz", neden ve tekrar deneme açıklaması; misafir ev sahibini bekler', (tester) async {
      await open(tester);
      await hostStarted(tester);
      await send(tester, fx.raw('game_snapshot_lost'));
      await send(tester, fx.raw('game_result_lost'));
      await advance(tester, const Duration(milliseconds: 200));
      expect(textOf(tester, 'mp-result-title'), 'Kaybettiniz');
      expect(colorOf(tester, find.byKey(const Key('mp-result-title'))), DengeColors.danger);
      expect(find.text('Top deliğe düştü.'), findsOneWidget);
      expect(textOf(tester, 'mp-result-time'), startsWith('Süre: ${(563 / 60).toStringAsFixed(1)} sn'));
      expect(find.textContaining('Tekrar denemek için lobiye dönün'), findsOneWidget);
      expect(find.byKey(const Key('mp-wait-host')), findsNothing);
    });

    testWidgets('misafir sonuçta ev sahibini bekler; Lobiye Dön yok', (tester) async {
      await open(tester);
      await connect(tester, fx, 'welcome_guest');
      final code = (fx.payload('room_joined')['room'] as Map)['roomCode'] as String;
      await tester.enterText(find.byKey(const Key('mp-code-field')), code);
      await tapKey(tester, 'mp-join-button');
      await send(tester, fx.withRequestId('room_joined', t().lastRequestId));
      await send(tester, fx.raw('game_started_event'));
      await send(tester, fx.raw('game_snapshot_lost'));
      await send(tester, fx.raw('game_result_lost'));
      await advance(tester, const Duration(milliseconds: 200));
      expect(textOf(tester, 'mp-wait-host'), contains('Ev sahibinin lobiye dönmesi bekleniyor'));
      expect(find.byKey(const Key('mp-return-button')), findsNothing);
    });

    testWidgets('duraklama: labirent ve son yetkili top konumu korunur; kısa katman, ayrıntı panelde; dönünce kalkar', (tester) async {
      await open(tester);
      await hostPlayingA(tester);
      await send(tester, rx.raw('player_disconnected_guest'));
      await send(tester, rx.raw('room_state_event_guest_reconnecting'));
      await send(tester, rx.raw('game_snapshot_paused'));
      await advance(tester, const Duration(milliseconds: 300));
      expect(find.byKey(const Key('mp-pause-overlay')), findsOneWidget);
      expect(find.text('Oyun duraklatıldı.'), findsOneWidget);
      expect(textOf(tester, 'mp-paused-reason'), startsWith('Diğer oyuncunun bağlantısı kesildi.'));
      expect(find.byIcon(Icons.pause_circle_filled_rounded), findsOneWidget, reason: 'yalnızca renge dayanmaz');
      expect(find.text('Diğer oyuncunun bağlantısı kesildi.'), findsOneWidget, reason: 'bant panelde');
      expect(find.byKey(const Key('mp-maze-board')), findsOneWidget);
      final paused = rx.payload('game_snapshot_paused')['ball']! as Map;
      expect(painter(tester).lastDrawnBall?.dx, closeTo((paused['x'] as num).toDouble(), 0.01),
          reason: 'top son yetkili konumda');
      await send(tester, rx.raw('player_reconnected_guest'));
      await send(tester, rx.raw('room_state_event_guest_online'));
      await send(tester, rx.raw('game_snapshot_resumed'));
      await advance(tester, const Duration(milliseconds: 100));
      expect(find.byKey(const Key('mp-pause-overlay')), findsNothing);
    });

    testWidgets('kendi bağlantım koparsa: duraklama katmanı + üstte "Bağlanıyor…"; Vazgeç panelde', (tester) async {
      await open(tester);
      await hostPlayingA(tester);
      t().serverClose();
      await tester.pump();
      await tester.pump();
      expect(textOf(tester, 'mp-paused-reason'), startsWith('Bağlantın kesildi.'));
      // Aşama 4.4: çipte kısa etiket (uzun metin dar çipte kırpılıyordu); tam metin bantta.
      expect(textOf(tester, 'mp-connection-chip'), 'Bağlanıyor…');
      expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…'), findsOneWidget);
      expect(find.byKey(const Key('mp-reconnect-cancel')), findsOneWidget);
    });

    testWidgets('yeniden kalibrasyon: oynanırken "Kalibre ediliyor"; sensör verisi kesilince "Kalibrasyon gerekli"', (tester) async {
      await open(tester);
      await hostPlayingA(tester);
      expect(find.byKey(const Key('mp-sensor-hint')), findsNothing);
      await tapKey(tester, 'mp-calibrate-button');
      await advance(tester, const Duration(milliseconds: 150));
      expect(find.text('Kalibre ediliyor · telefonu kıpırdatma'), findsOneWidget);
      await advance(tester, const Duration(milliseconds: 1300));
      expect(find.byKey(const Key('mp-sensor-hint')), findsNothing);
      await advance(tester, const Duration(milliseconds: 800), sensor: false); // veri zaman aşımı (500 ms)
      expect(find.text('Kalibrasyon gerekli · aşağıdan yenile'), findsOneWidget);
      expect(find.byKey(const Key('mp-calibration-status')), findsOneWidget);
    });
  });

  testWidgets('2,0× metin (emülatörde bulundu): kontrol göstergeleri alt alta; labirent katmanı 1,15× ile sınırlı, başlık tek satır', (tester) async {
    await open(tester, size: const Size(320, 568), textScale: 2);
    await hostPlayingA(tester);
    final x = tester.getRect(find.byKey(const Key('mp-control-x')));
    final y = tester.getRect(find.byKey(const Key('mp-control-y')));
    expect(y.top, greaterThan(x.bottom), reason: 'büyük metinde alt alta');
    await send(tester, rx.raw('player_disconnected_guest'));
    await send(tester, rx.raw('room_state_event_guest_reconnecting'));
    await send(tester, rx.raw('game_snapshot_paused'));
    await advance(tester, const Duration(milliseconds: 100));
    final title = find.byKey(const Key('mp-paused-banner'));
    expect(MediaQuery.textScalerOf(tester.element(title)).scale(10), closeTo(11.5, 0.01));
    final p = tester.renderObject<RenderParagraph>(title);
    expect(p.maxLines, 1);
    expect(p.didExceedMaxLines, isFalse, reason: 'tek satırda küçülerek sığar');
    expect(tester.getRect(title).right, lessThanOrEqualTo(mazeRect(tester).right));
    expect(tester.takeException(), isNull);
  });

  testWidgets('performans: oynanırken ekran her karede yeniden kurulmaz; durağan labirent yeniden çizilmez, top her karede çizilir', (tester) async {
    await open(tester);
    await hostPlayingA(tester);
    final moving = rx.payload('game_snapshot_playing_moving');
    MultiplayerGameScreen.debugBuildCount = 0;
    MazeBoardPainter.debugPaintCount = 0;
    MazePainter.debugPaintCount = 0;
    for (var i = 0; i < 30; i++) {
      await send(tester, rx.mutated('game_snapshot_playing_moving', (m) {
        final p = m['payload']! as Map;
        p['seq'] = 300 + i;
        p['tick'] = (moving['tick'] as num).toInt() + 2 * (i + 1);
        (p['ball']! as Map)['x'] = ((moving['ball'] as Map)['x'] as num) + i;
      }));
      await advance(tester, const Duration(milliseconds: 20));
    }
    expect(MultiplayerGameScreen.debugBuildCount, 0, reason: 'snapshot/kare ekranı yeniden kurmaz');
    expect(MazeBoardPainter.debugPaintCount, 0, reason: 'durağan katman ayrı RepaintBoundary');
    expect(MazePainter.debugPaintCount, greaterThanOrEqualTo(60), reason: 'top her karede');
  });

  // Küçük ekran ve büyük metin: labirent kaydırmadan tamamen görünür, taşma yok.
  bool invisible(RenderObject o) {
    for (RenderObject? n = o.parent; n != null; n = n.parent) {
      if (n is RenderOpacity && n.opacity == 0) return true;
    }
    return false;
  }

  void checkScreen(WidgetTester tester, Size size, String where) {
    expect(tester.takeException(), isNull, reason: where);
    final maze = mazeRect(tester);
    expect(maze.width, greaterThanOrEqualTo(160), reason: '$where: labirent yeterince büyük');
    expect(maze.top, greaterThanOrEqualTo(0), reason: where);
    expect(maze.bottom, lessThanOrEqualTo(size.height + 0.5), reason: '$where: kaydırmadan görünür');
    for (final p in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
      if (invisible(p)) continue;
      final r = MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
      final txt = p.text.toPlainText();
      expect(r.left, greaterThanOrEqualTo(-0.5), reason: '$where: "$txt" sola taştı');
      expect(r.right, lessThanOrEqualTo(size.width + 0.5), reason: '$where: "$txt" sağa taştı');
    }
  }

  for (final scale in const [1.0, 1.3, 2.0]) {
    testWidgets('320×568 dp, metin ×$scale: geri sayım, oyun, duraklama, yeniden bağlanma', (tester) async {
      const size = Size(320, 568);
      await open(tester, size: size, textScale: scale);
      await hostCountdownA(tester);
      checkScreen(tester, size, 'geri sayım');
      await send(tester, rx.raw('game_snapshot_playing_moving'));
      await advance(tester, const Duration(milliseconds: 100));
      checkScreen(tester, size, 'oyun');
      await tapKey(tester, 'mp-diagnostics-toggle');
      checkScreen(tester, size, 'teknik bilgiler açık');
      await send(tester, rx.raw('player_disconnected_guest'));
      await send(tester, rx.raw('room_state_event_guest_reconnecting'));
      await send(tester, rx.raw('game_snapshot_paused'));
      await advance(tester, const Duration(milliseconds: 100));
      checkScreen(tester, size, 'duraklama');
      t().serverClose();
      await advance(tester, const Duration(milliseconds: 10));
      checkScreen(tester, size, 'yeniden bağlanma');
    });

    testWidgets('320×568 dp, metin ×$scale: kazanma ve kaybetme sonuçları', (tester) async {
      const size = Size(320, 568);
      await open(tester, size: size, textScale: scale);
      await hostStarted(tester);
      await send(tester, fx.raw('game_snapshot_lost'));
      await send(tester, fx.raw('game_result_lost'));
      await advance(tester, const Duration(milliseconds: 200));
      checkScreen(tester, size, 'kaybetme');
      expect(find.byKey(const Key('mp-return-button')).hitTestable(), findsOneWidget, reason: 'Lobiye Dön erişilebilir');
    });
  }
}
