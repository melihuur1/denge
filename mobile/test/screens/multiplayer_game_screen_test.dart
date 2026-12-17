import 'package:denge/game/multiplayer/maze_painter.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/design/denge_theme.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';
import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

void main() {
  final fx = ServerFixtures.load();
  late FakeAccelerometerSource source;
  late FakeConnector connector;
  late FakeTimers timers;
  // Saat, test bağlamının sahte zamanından okunur: zamanlayıcıların gerçek
  // tetiklenme anlarıyla tutarlıdır (girdi frekansı ölçümü için gerekli).
  late Duration Function() clock;

  setUp(() {
    source = FakeAccelerometerSource();
    connector = FakeConnector();
    timers = FakeTimers();
  });

  FakeTransport t() => connector.last;

  /// Saat, zamanlayıcılar ve ~50 Hz düz sensör örneği birlikte ilerler.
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

  Future<void> serve(WidgetTester tester, String text) async {
    t().serverSend(text);
    await tester.pump();
    await tester.pump();
  }

  Future<void> reply(WidgetTester tester, String name) =>
      serve(tester, fx.withRequestId(name, t().lastRequestId));

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await advance(tester, const Duration(milliseconds: 100));
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> open(WidgetTester tester,
      {Size size = const Size(1080, 2400), double dpr = 2.625, double textScale = 1}) async {
    final origin = tester.binding.clock.now();
    clock = () => tester.binding.clock.now().difference(origin);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      // Aşama 4.0: gerçek uygulama teması (ortak tasarım sistemi).
      theme: DengeTheme.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: HomeScreen(
        source: source,
        clock: () => clock(),
        createMultiplayerController: () =>
            MultiplayerController(connector: connector.call, timerFactory: timers.call),
      ),
    ));
    final entry = find.byKey(const Key('home-open-multiplayer'));
    await tester.ensureVisible(entry);
    await tester.pump();
    await tester.tap(entry);
    await advance(tester, const Duration(milliseconds: 1500));
  }

  Future<void> connect(WidgetTester tester, String welcome) async {
    // Aşama 8.5: bağlantı ekranı açılınca kendiliğinden bağlanır; bağlı değilse
    // (ör. arka plandan dönüş) kullanıcı "Bağlan"a basar.
    await tester.pump();
    if (find.byKey(const Key('mp-connect-button')).evaluate().isNotEmpty) await tapKey(tester, 'mp-connect-button');
    t().open();
    await serve(tester, fx.raw(welcome));
    await reply(tester, 'level_list');
  }

  Future<void> calibrate(WidgetTester tester) async {
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
  }

  /// Ev sahibi: oda, misafir, kalibrasyon, hazır, başlat → game_started.
  Future<void> hostStarted(WidgetTester tester, {String started = 'game_started_response'}) async {
    await connect(tester, 'welcome');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    await serve(tester, fx.raw('room_state_event_guest_joined'));
    await serve(tester, fx.raw('room_state_event_ready'));
    await calibrate(tester);
    await tapKey(tester, 'mp-ready-button');
    await reply(tester, 'room_state_response_set_ready_host');
    await tapKey(tester, 'mp-start-button');
    await reply(tester, started);
    await advance(tester, const Duration(milliseconds: 100));
  }

  String textOf(WidgetTester tester, String key) =>
      (tester.widget(find.byKey(Key(key))) as Text).data!;

  MazePainter painter(WidgetTester tester) =>
      tester.widget<CustomPaint>(find.byKey(const Key('mp-maze'))).painter! as MazePainter;

  List<Map<String, Object?>> inputs() =>
      [for (final m in t().sentJson) if (m['type'] == 'input') m['payload']! as Map<String, Object?>];

  testWidgets('oyun ekranı sunucu geometrisini çizer; geri sayım sunucudan; top başlangıçta',
      (tester) async {
    await open(tester);
    await hostStarted(tester);
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget);
    // Aşama 4.2: üst çubukta bölüm adı/zorluk, rol ve bağlantı; durağan labirent katmanı ayrı.
    expect(find.byKey(const Key('mp-maze-board')), findsOneWidget);
    final level = fx.payload('game_started_response')['level']! as Map<String, Object?>;
    final p = painter(tester);
    expect(p.level.id, level['id']);
    expect(p.level.walls, hasLength((level['walls']! as List).length));
    expect(p.level.holes, hasLength((level['holes']! as List).length));
    expect(p.ballRadius, 16, reason: 'sunucu fiziğinden');
    final spawn = level['spawn']! as Map;
    expect(p.lastDrawnBall, Offset((spawn['x'] as num).toDouble(), (spawn['y'] as num).toDouble()));
    expect(textOf(tester, 'mp-countdown'), '3');
    expect(textOf(tester, 'mp-round-level'), level['name']);
    expect(find.text('BÖLÜM · ORTA'), findsOneWidget, reason: 'zorluk sunucu geometrisinden');
    expect(textOf(tester, 'mp-round-role'), 'Rolün: X (yatay)');
    expect(textOf(tester, 'mp-connection-chip'), 'Bağlı');
    expect(textOf(tester, 'mp-own-tilt'), 'Eğimin (X, sağ +): 0.00');
    expect(textOf(tester, 'mp-control-x'), 'X (sen): kontrol yok');
    expect(textOf(tester, 'mp-control-y'), 'Y: kontrol yok');
    expect(textOf(tester, 'mp-calibration-status'), 'Kalibre edildi.');
    expect(find.byKey(const Key('mp-calibrate-button')), findsOneWidget);

    await serve(tester, fx.raw('game_snapshot_countdown'));
    await advance(tester, const Duration(milliseconds: 100));
    final remaining = fx.payload('game_snapshot_countdown')['countdownRemainingMs']! as num;
    expect(remaining, lessThan(3000));
    expect(textOf(tester, 'mp-countdown'), '${(remaining / 1000).ceil()}',
        reason: 'kalan süre sunucu snapshot\'ından');
    // Aşama 4.2: teknik bilgiler varsayılan kapalı; açılınca mevcut ölçümler görünür.
    expect(find.byKey(const Key('mp-round-countdown')), findsNothing);
    await tapKey(tester, 'mp-diagnostics-toggle');
    expect(textOf(tester, 'mp-round-countdown'),
        'Kalan geri sayım: ${(remaining / 1000).toStringAsFixed(1)} sn');
    expect(inputs(), isEmpty, reason: 'geri sayımda girdi yok');
  });

  testWidgets('oynanırken girdi gider, çizim snapshot\'lardan; sonuçta kesin son konum ve Lobiye Dön',
      (tester) async {
    await open(tester);
    await hostStarted(tester);
    // Aşama 4.2: teknik bilgiler varsayılan kapalı; tur başında açılır (dokunma
    // dalgası sonuçtaki 'kare planlanmıyor' denetiminden önce biter).
    await tapKey(tester, 'mp-diagnostics-toggle');
    await serve(tester, fx.raw('game_snapshot_playing_idle'));
    await advance(tester, const Duration(milliseconds: 500));
    expect(inputs().length, inInclusiveRange(14, 17), reason: '0,5 sn ≈ 15 girdi');
    expect(find.byKey(const Key('mp-countdown')), findsNothing);
    await serve(tester, fx.raw('game_snapshot_moving'));
    await advance(tester, const Duration(milliseconds: 300));
    final moving = fx.payload('game_snapshot_moving')['ball']! as Map;
    // Uzun boşlukta (300 ms) ileri tahmin yok: son yetkili konum.
    expect(painter(tester).lastDrawnBall,
        Offset((moving['x'] as num).toDouble(), (moving['y'] as num).toDouble()));

    await serve(tester, fx.raw('game_snapshot_lost'));
    await serve(tester, fx.raw('game_result_lost'));
    await advance(tester, const Duration(milliseconds: 200));
    final finalBall = fx.payload('game_result_lost')['ball']! as Map;
    expect(painter(tester).lastDrawnBall,
        Offset((finalBall['x'] as num).toDouble(), (finalBall['y'] as num).toDouble()));
    expect(textOf(tester, 'mp-drawn-ball'),
        startsWith('Çizilen top (${(finalBall['x'] as num).toStringAsFixed(2)}, '
            '${(finalBall['y'] as num).toStringAsFixed(2)})'),
        reason: 'ticker durunca tanılama son çizilen konumu gösterir');
    expect(find.byKey(const Key('mp-result-banner')), findsOneWidget);
    expect(textOf(tester, 'mp-result-title'), 'Kaybettiniz');
    expect(find.text('Top deliğe düştü.'), findsOneWidget);
    expect(textOf(tester, 'mp-round-result'), contains('kaybedildi'));
    final sent = inputs().length;
    await advance(tester, const Duration(milliseconds: 500));
    expect(inputs().length, sent, reason: 'sonuçtan sonra girdi yok');
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'çizim ticker\'ı durdu');

    await tapKey(tester, 'mp-return-button');
    await reply(tester, 'room_state_response_return_to_lobby');
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.byKey(const Key('mp-game-screen')), findsNothing);
    expect(find.byKey(const Key('mp-room-code')), findsOneWidget);
    expect(source.activeListeners, 1, reason: 'lobide sensör açık, kalibrasyon korunur');
    expect(source.totalListens, 1);
  });

  testWidgets('misafir sonuçta ev sahibini bekler; rolü Y', (tester) async {
    await open(tester);
    await connect(tester, 'welcome_guest');
    final code = (fx.payload('room_joined')['room'] as Map)['roomCode'] as String;
    await tester.enterText(find.byKey(const Key('mp-code-field')), code);
    await tapKey(tester, 'mp-join-button');
    await reply(tester, 'room_joined');
    await serve(tester, fx.raw('game_started_event'));
    await advance(tester, const Duration(milliseconds: 100));
    expect(textOf(tester, 'mp-round-role'), 'Rolün: Y (dikey)');
    expect(textOf(tester, 'mp-own-tilt'), startsWith('Eğimin (Y, aşağı +)'));
    await serve(tester, fx.raw('game_snapshot_lost'));
    await serve(tester, fx.raw('game_result_lost'));
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.byKey(const Key('mp-wait-host')), findsOneWidget);
    expect(find.byKey(const Key('mp-return-button')), findsNothing);
  });

  testWidgets('iptal: lobiye dönülür, ticker ve girdi döngüsü temizlenir', (tester) async {
    await open(tester);
    await hostStarted(tester, started: 'game_started_response_round3');
    final round3 = fx.payload('game_started_response_round3')['roundId'];
    // Test amaçlı: round3 için playing snapshot (gerçek mesajın roundId'si değiştirildi).
    await serve(tester, fx.mutated('game_snapshot_playing_idle', (m) {
      (m['payload']! as Map<String, Object?>)['roundId'] = round3;
    }));
    await advance(tester, const Duration(milliseconds: 300));
    expect(inputs(), isNotEmpty);
    await serve(tester, fx.raw('game_aborted_player_disconnected'));
    await serve(tester, fx.raw('room_state_event_guest_disconnected'));
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.byKey(const Key('mp-game-screen')), findsNothing);
    expect(find.textContaining('Oyun iptal edildi'), findsOneWidget);
    final sent = inputs().length;
    await advance(tester, const Duration(milliseconds: 500));
    expect(inputs().length, sent);
  });

  testWidgets('arka plan: oyunda hidden/paused bağlantıyı kapatır; dönünce eski tur başlamaz',
      (tester) async {
    await open(tester);
    await hostStarted(tester);
    await serve(tester, fx.raw('game_snapshot_playing_idle'));
    await advance(tester, const Duration(milliseconds: 200));
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await advance(tester, const Duration(milliseconds: 200));
    expect(t().closed, isTrue);
    expect(source.activeListeners, 0);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await advance(tester, const Duration(milliseconds: 500));
    expect(find.byKey(const Key('mp-game-screen')), findsNothing);
    expect(find.byKey(const Key('mp-connect-button')), findsOneWidget);
    expect(connector.created, hasLength(1));
    expect(source.activeListeners, 0);
  });

  testWidgets('küçük ekranda oyun ekranı taşmaz ve labirent görünür kalır', (tester) async {
    await open(tester, size: const Size(640, 1136), dpr: 2, textScale: 1.3);
    await hostStarted(tester);
    expect(tester.takeException(), isNull, reason: 'geri sayım');
    final maze = tester.getRect(find.byKey(const Key('mp-maze')));
    expect(maze.width, greaterThanOrEqualTo(160));
    expect(maze.top, lessThan(568), reason: 'labirent ilk ekranda başlar');
    await serve(tester, fx.raw('game_snapshot_playing_idle'));
    await advance(tester, const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull, reason: 'oynanıyor');
    await serve(tester, fx.raw('game_snapshot_lost'));
    await serve(tester, fx.raw('game_result_lost'));
    await serve(tester, fx.raw('error_invalid_json_no_request_id'));
    await advance(tester, const Duration(milliseconds: 200));
    expect(find.byKey(const Key('mp-error')), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'sonuç ve hata');
  });

  testWidgets('multiplayer kapanınca yerel prototip ayrı ve tek abonelikle çalışır', (tester) async {
    await open(tester);
    await connect(tester, 'welcome');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    expect(source.activeListeners, 1);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await navigator.maybePop(); // odadan ayrıl
    await reply(tester, 'room_left_host_closed');
    await navigator.maybePop(); // multiplayer'dan çık
    await advance(tester, const Duration(milliseconds: 1500));
    expect(find.byKey(const Key('home-screen')), findsOneWidget);
    expect(source.activeListeners, 0);
    // Aşama 4.0: geliştirici erişimi menünün altında; görünür alana kaydırılır.
    await tester.ensureVisible(find.byKey(const Key('home-open-playground')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('home-open-playground')));
    await advance(tester, const Duration(milliseconds: 1500));
    expect(find.text('Yerel Kontrol Prototipi'), findsWidgets);
    expect(source.activeListeners, 1, reason: 'yalnızca yerel prototipin aboneliği');
  });
}
