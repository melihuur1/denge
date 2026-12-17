// Aşama 3.4B: yeniden bağlanma arayüzü. Sunucu mesajları gerçek
// yakalamalardır (server_messages_reconnect.json). Kontrolcünün zamanlayıcıları
// ve saati test bağlamının sahte zamanıyla ilerler.

import 'package:denge/game/multiplayer/maze_painter.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/design/denge_theme.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

void main() {
  final rx = ServerFixtures.loadReconnect();
  final fx = ServerFixtures.load();
  late FakeAccelerometerSource source;
  late FakeConnector connector;
  late List<String> logs;
  late Duration Function() clock;

  setUp(() {
    source = FakeAccelerometerSource();
    connector = FakeConnector();
    logs = <String>[];
  });

  FakeTransport t() => connector.last;
  String roomCodeOf(String name) => (rx.payload(name)['room']! as Map)['roomCode']! as String;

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

  Future<void> serve(WidgetTester tester, String name) => send(tester, rx.raw(name));
  Future<void> reply(WidgetTester tester, String name) =>
      send(tester, rx.withRequestId(name, t().lastRequestId));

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
        createMultiplayerController: () => MultiplayerController(
          connector: connector.call,
          clock: () => clock(),
          log: logs.add,
        ),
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
    await serve(tester, welcome);
    await send(tester, fx.withRequestId('level_list', t().lastRequestId));
  }

  Future<void> guestPlayingA(WidgetTester tester) async {
    await connect(tester, 'welcome_guest');
    await tester.enterText(find.byKey(const Key('mp-code-field')), roomCodeOf('room_joined'));
    await tapKey(tester, 'mp-join-button');
    await reply(tester, 'room_joined');
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
    await serve(tester, 'game_started_event');
    await serve(tester, 'game_snapshot_playing_moving');
    await advance(tester, const Duration(milliseconds: 200));
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget);
  }

  Future<void> hostPlayingA(WidgetTester tester) async {
    await connect(tester, 'welcome_host');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    await serve(tester, 'room_state_event_guest_joined');
    await serve(tester, 'game_started_response');
    await serve(tester, 'game_snapshot_playing_moving');
    await advance(tester, const Duration(milliseconds: 200));
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget);
  }

  /// Ağaçtaki tüm metinler (token denetimi için).
  List<String> allTexts(WidgetTester tester) => [
        for (final w in tester.allWidgets)
          if (w is Text) w.data ?? w.textSpan?.toPlainText() ?? ''
          else if (w is SelectableText) w.data ?? '',
      ];

  String textOf(WidgetTester tester, String key) =>
      (tester.widget(find.byKey(Key(key))) as Text).data!;

  testWidgets('kendi bağlantım koparsa oyun ekranı korunur, duraklatıldı ve yeniden bağlanılıyor gösterilir; dönüşte yetkili konum',
      (tester) async {
    await open(tester);
    await guestPlayingA(tester);
    t().serverClose();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget, reason: 'oyun ekranı korunur');
    expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…'), findsOneWidget);
    expect(find.text('Oyun duraklatıldı.'), findsOneWidget);
    // Aşama 4.4: çipte kısa etiket; tam metin ("…Yeniden bağlanılıyor…") bantta.
    expect(textOf(tester, 'mp-connection-chip'), 'Bağlanıyor…');
    expect(find.byKey(const Key('mp-reconnect-cancel')), findsOneWidget);

    await advance(tester, const Duration(milliseconds: 40));
    expect(connector.created, hasLength(2));
    t().open();
    await serve(tester, 'welcome_guest_resume');
    expect(t().lastSent['type'], 'resume_room');
    await reply(tester, 'room_resumed_playing');
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…'), findsNothing);
    expect(find.text('Oyun duraklatıldı.'), findsNothing);
    expect(find.text('Bağlantı yeniden kuruldu.'), findsOneWidget);
    expect(textOf(tester, 'mp-connection-chip'), 'Bağlı');
    final resumed = (rx.payload('room_resumed_playing')['round']! as Map)['snapshot']! as Map;
    final ball = resumed['ball']! as Map;
    final drawn = tester.widget<CustomPaint>(find.byKey(const Key('mp-maze'))).painter! as MazePainter;
    expect(drawn.lastDrawnBall!.dx, closeTo((ball['x']! as num).toDouble(), 1e-9),
        reason: 'interpolasyon tamponu temizlendi: yetkili konumdan başlar');
    expect(drawn.lastDrawnBall!.dy, closeTo((ball['y']! as num).toDouble(), 1e-9));
    // Aşama 4.2: teknik bilgiler varsayılan kapalı.
    await tapKey(tester, 'mp-diagnostics-toggle');
    expect(textOf(tester, 'mp-reconnect-stats'), contains('1 başarılı / 1 kopma'));

    for (final text in [...allTexts(tester), ...logs]) {
      expect(text.contains('FIXTURE_TOKEN'), isFalse, reason: text);
    }
  });

  testWidgets('diğer oyuncu koparsa: bant, yaklaşık kalan süre, duraklatıldı; dönünce kalkar', (tester) async {
    await open(tester);
    await hostPlayingA(tester);
    await serve(tester, 'player_disconnected_guest');
    await serve(tester, 'room_state_event_guest_reconnecting');
    await serve(tester, 'game_snapshot_paused');
    await tester.pump();
    expect(find.text('Diğer oyuncunun bağlantısı kesildi.'), findsOneWidget);
    expect(textOf(tester, 'mp-peer-remaining'), 'Dönmesi için yaklaşık 30 sn kaldı.');
    expect(find.text('Oyun duraklatıldı.'), findsOneWidget);
    expect(textOf(tester, 'mp-connection-chip'), 'Bağlı', reason: 'kendi bağlantım sağlam');
    await advance(tester, const Duration(seconds: 10));
    expect(textOf(tester, 'mp-peer-remaining'), 'Dönmesi için yaklaşık 20 sn kaldı.');
    await advance(tester, const Duration(seconds: 25));
    expect(textOf(tester, 'mp-peer-remaining'), 'Süre doluyor; sunucunun kararı bekleniyor.');
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget, reason: 'yerel sayaç bir şey sonlandırmaz');

    await serve(tester, 'player_reconnected_guest');
    await serve(tester, 'room_state_event_guest_online');
    await serve(tester, 'game_snapshot_resumed');
    await tester.pump();
    expect(find.text('Diğer oyuncunun bağlantısı kesildi.'), findsNothing);
    expect(find.text('Oyun duraklatıldı.'), findsNothing);
    expect(find.text('Diğer oyuncu yeniden bağlandı.'), findsOneWidget);
  });

  testWidgets('lobide diğer oyuncu kopukken Başlat kapalı, rozet ve ipucu görünür', (tester) async {
    await open(tester);
    await connect(tester, 'welcome_host_b');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created_b');
    await serve(tester, 'room_state_event_guest_joined_b');
    await serve(tester, 'room_state_event_ready_guest_b');
    await serve(tester, 'room_state_response_set_ready_host_b');
    await tester.pump();
    final start = find.byKey(const Key('mp-start-button'));
    expect(tester.widget<ButtonStyleButton>(start).onPressed, isNotNull);
    await serve(tester, 'player_disconnected_guest_terminal');
    // Lobi evresinde presence: reconnecting (savunma amaçlı yapay durum: hazır korunmuş).
    await send(tester, rx.mutated('room_state_response_set_ready_host_b', (m) {
      m.remove('requestId');
      ((m['payload']! as Map)['presence']! as Map)['Y'] = 'reconnecting';
    }));
    await tester.pump();
    expect(tester.widget<ButtonStyleButton>(start).onPressed, isNull);
    // Aşama 4.1: oyuncu kartı durumu metinle ayırt edilir.
    expect(textOf(tester, 'mp-status-y'), 'Yeniden bağlanıyor');
    expect(textOf(tester, 'mp-start-hint'), 'Diğer oyuncunun bağlantısı kopuk; dönmesi bekleniyor.');
    expect(find.text('Diğer oyuncunun bağlantısı kesildi.'), findsOneWidget);
    expect(textOf(tester, 'mp-peer-remaining'), 'Dönmesi için yaklaşık 30 sn kaldı.');
  });

  testWidgets('sunucu RESUME_FAILED: bağlantı ekranında "Yeniden bağlanma süresi doldu."', (tester) async {
    await open(tester);
    await guestPlayingA(tester);
    t().serverClose();
    await advance(tester, const Duration(milliseconds: 40));
    t().open();
    await serve(tester, 'welcome_guest_resume');
    await reply(tester, 'error_resume_failed_expired');
    await advance(tester, const Duration(milliseconds: 200));
    expect(find.byKey(const Key('mp-game-screen')), findsNothing);
    expect(find.byKey(const Key('mp-create-button')), findsOneWidget);
    expect(find.textContaining('Yeniden bağlanma süresi doldu.'), findsOneWidget);
    await advance(tester, const Duration(seconds: 10));
    expect(connector.created, hasLength(2), reason: 'denemeler durdu');
  });

  testWidgets('Vazgeç: denemeler durur, bağlantı ekranına dönülür', (tester) async {
    await open(tester);
    await guestPlayingA(tester);
    t().serverClose();
    await advance(tester, const Duration(milliseconds: 40));
    t().failToConnect(Exception('ağ yok'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…'), findsOneWidget);
    await tapKey(tester, 'mp-reconnect-cancel');
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.byKey(const Key('mp-connect-button')), findsOneWidget);
    expect(find.textContaining('vazgeçildi'), findsOneWidget);
    final created = connector.created.length;
    await advance(tester, const Duration(seconds: 10));
    expect(connector.created.length, created);
  });

  testWidgets('arka plan: leave_room yok, ekran korunur; dönüşte oturum kurtarılır', (tester) async {
    await open(tester);
    await guestPlayingA(tester);
    final first = t();
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await advance(tester, const Duration(seconds: 2));
    expect(first.closed, isTrue);
    expect(first.sentJson.where((m) => m['type'] == 'leave_room'), isEmpty);
    expect(connector.created, hasLength(1), reason: 'arka planda deneme yok');
    expect(source.activeListeners, 0);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await advance(tester, const Duration(milliseconds: 40));
    expect(connector.created, hasLength(2));
    t().open();
    await serve(tester, 'welcome_guest_resume');
    await reply(tester, 'room_resumed_playing');
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget);
    expect(find.text('Bağlantı yeniden kuruldu.'), findsOneWidget);
    expect(source.activeListeners, 1);
  });

  testWidgets('ev sahibi: misafirin süresi dolunca tur iptali ve süre doldu mesajı; lobiye döner', (tester) async {
    await open(tester);
    await connect(tester, 'welcome_host_c4');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created_c4');
    await serve(tester, 'room_state_event_guest_joined_c4');
    await serve(tester, 'game_started_response_c4');
    await serve(tester, 'player_disconnected_guest_c4');
    await serve(tester, 'room_state_event_guest_reconnecting_c4');
    await serve(tester, 'game_snapshot_paused_c4');
    await serve(tester, 'game_aborted_guest_expired');
    await serve(tester, 'room_state_event_guest_expired');
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.byKey(const Key('mp-game-screen')), findsNothing);
    expect(find.textContaining('yeniden bağlanma süresi doldu'), findsOneWidget);
    expect(find.text('Diğer oyuncunun bağlantısı kesildi.'), findsNothing);
  });

  testWidgets('küçük ekran ve büyük yazıda bantlar taşmaz', (tester) async {
    await open(tester, size: const Size(640, 1136), dpr: 2, textScale: 1.3);
    await hostPlayingA(tester);
    await serve(tester, 'player_disconnected_guest');
    await serve(tester, 'game_snapshot_paused');
    await advance(tester, const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull, reason: 'diğer oyuncu kopuk');
    t().serverClose();
    await advance(tester, const Duration(milliseconds: 10));
    expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'kendi bağlantım kopuk');
  });
}
