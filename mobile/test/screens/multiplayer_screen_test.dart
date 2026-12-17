import 'dart:io';

import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/network/protocol.dart';
import 'package:denge/design/denge_theme.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:flutter/services.dart';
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
  late FakeClock clock;
  late int controllersCreated;

  setUp(() {
    source = FakeAccelerometerSource();
    connector = FakeConnector();
    timers = FakeTimers();
    clock = FakeClock();
    controllersCreated = 0;
  });

  FakeTransport t() => connector.last;

  /// Aşama 3.3B: lobide sensör aboneliği açılır ve kalibrasyon veri
  /// kesintisinde (500 ms) geçersizleşir. Bu yüzden test zamanı ilerlerken
  /// sahte sensör ~50 Hz düz (yatay telefon) örnek üretir; saat ile
  /// zamanlayıcılar birlikte ilerler.
  Future<void> advance(WidgetTester tester, Duration total) async {
    const step = Duration(milliseconds: 20);
    var left = total;
    while (left > Duration.zero) {
      final d = left < step ? left : step;
      clock.advance(d);
      source.emit(0, 0, 9.80665);
      await tester.pump(d);
      left -= d;
    }
  }

  Future<void> frames(WidgetTester tester, [int count = 8]) =>
      advance(tester, Duration(milliseconds: 50 * count));

  Future<void> openMultiplayer(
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
        // Aşama 4.0: gerçek uygulama teması (ortak tasarım sistemi).
        theme: DengeTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: HomeScreen(
          source: source,
          clock: clock.call,
          createMultiplayerController: () {
            controllersCreated++;
            return MultiplayerController(connector: connector.call, timerFactory: timers.call);
          },
        ),
      ),
    );
    final open = find.byKey(const Key('home-open-multiplayer'));
    await tester.ensureVisible(open);
    await tester.pump();
    await tester.tap(open);
    await frames(tester, 30); // rota geçiş animasyonu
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
    // Metin alanının imleci görünür tutma kaydırması bitsin.
    await advance(tester, const Duration(milliseconds: 300));
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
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

  String textOf(WidgetTester tester, String key) {
    final widget = tester.widget(find.byKey(Key(key)));
    return switch (widget) {
      Text(:final data) => data!,
      SelectableText(:final data) => data!,
      _ => throw StateError('metin değil: $widget'),
    };
  }

  bool enabled(WidgetTester tester, String key) =>
      tester.widget<ButtonStyleButton>(find.byKey(Key(key))).enabled;

  /// Lobide kalibrasyon: düğme + 1,3 sn sabit düz örnek.
  Future<void> calibrate(WidgetTester tester) async {
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
  }

  Future<void> hostInFullReadyRoom(WidgetTester tester) async {
    await connect(tester, 'welcome');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    await serve(tester, fx.raw('room_state_event_guest_joined'));
    await serve(tester, fx.raw('room_state_event_ready'));
    await calibrate(tester);
    await tapKey(tester, 'mp-ready-button');
    await reply(tester, 'room_state_response_set_ready_host');
  }

  testWidgets('bağlantı ekranı: oda işlemleri yalnızca welcome sonrası etkin; '
      'multiplayer sensör aboneliği açmaz', (tester) async {
    await openMultiplayer(tester);
    expect(controllersCreated, 1);
    expect(source.activeListeners, 0);
    expect(source.readingsCalls, 0);
    // Aşama 8.5: ekran açılınca kendiliğinden bağlanılır ("Bağlan"a basılmaz).
    expect(textOf(tester, 'mp-connection-status'), 'Bağlanıyor…');
    expect(connector.created, hasLength(1));
    // Aşama 4.1: sunucu adresi ikincil "Sunucu ayarları" bölümünde (kapalı başlar).
    expect(textOf(tester, 'mp-server-summary'), kDefaultServerAddress);
    expect(find.byKey(const Key('mp-address-field')), findsNothing);
    await tapKey(tester, 'mp-server-toggle');
    expect(tester.widget<TextField>(find.byKey(const Key('mp-address-field'))).controller!.text,
        kDefaultServerAddress);
    expect(enabled(tester, 'mp-create-button'), isFalse);
    expect(enabled(tester, 'mp-join-button'), isFalse);
    expect(enabled(tester, 'mp-create-button'), isFalse);
    t().open();
    await tester.pump();
    expect(enabled(tester, 'mp-create-button'), isFalse, reason: 'welcome bekleniyor');

    await serve(tester, fx.raw('welcome'));
    expect(textOf(tester, 'mp-connection-status'), 'Bağlı');
    expect(enabled(tester, 'mp-create-button'), isTrue);
    // Aşama 4.1: katılma düğmesi kod 6 karakter olunca etkinleşir.
    expect(enabled(tester, 'mp-join-button'), isFalse);
    await tester.enterText(find.byKey(const Key('mp-code-field')), 'abc23');
    await tester.pump();
    expect(enabled(tester, 'mp-join-button'), isFalse);
    expect(textOf(tester, 'mp-code-counter'), startsWith('5/6'));
    await tester.enterText(find.byKey(const Key('mp-code-field')), 'abc234');
    await tester.pump();
    expect(enabled(tester, 'mp-join-button'), isTrue);
    await reply(tester, 'level_list');
    expect(textOf(tester, 'mp-level-count'), 'Sunucu hazır · 3 bölüm');
    expect(connector.created, hasLength(1));
  });

  testWidgets('bağlantı ve adres hataları ekranda gösterilir', (tester) async {
    await openMultiplayer(tester);
    expect(connector.created, hasLength(1), reason: 'açılışta kendiliğinden bağlanma');
    await tapKey(tester, 'mp-server-toggle');
    await tester.enterText(find.byKey(const Key('mp-address-field')), 'http://10.0.2.2:8080/ws');
    await tapKey(tester, 'mp-server-apply');
    // Aşama 4.1: adres hatası alanın altında gösterilir; genel hata bandı tekrarlamaz.
    expect(find.byKey(const Key('mp-error')), findsNothing);
    expect(find.textContaining('ws:// veya wss://'), findsOneWidget);
    expect(connector.created, hasLength(1), reason: 'geçersiz adres yeni bağlantı açmaz');

    await tester.enterText(find.byKey(const Key('mp-address-field')), 'ws://10.0.2.2:8080/ws');
    await tapKey(tester, 'mp-server-apply');
    expect(connector.created, hasLength(2));
    t().failToConnect(const SocketException('Connection refused'));
    await tester.pump();
    await tester.pump();
    expect(textOf(tester, 'mp-connection-status'), 'Bağlantı hatası');
    expect(find.byKey(const Key('mp-connection-error')), findsOneWidget);
    expect(find.textContaining('Oyun sunucusuna ulaşılamıyor'), findsOneWidget);
    expect(find.byKey(const Key('mp-connect-button')), findsOneWidget, reason: 'tekrar denenebilir');
    expect(tester.takeException(), isNull);
  });

  testWidgets('ev sahibi lobisi: kod, kopyalama, oyuncu sayısı, rol, hazır ve başlatma kuralı',
      (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await openMultiplayer(tester);
    await connect(tester, 'welcome');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    await frames(tester, 2);

    final code = (fx.payload('room_created')['room'] as Map)['roomCode'] as String;
    expect(textOf(tester, 'mp-room-code'), code);
    // Aşama 4.1: bekleme odası yeniden tasarlandı (sayaç, rol cümlesi, etiketler).
    expect(textOf(tester, 'mp-player-count'), '1/2');
    expect(textOf(tester, 'mp-my-role'), startsWith('Sen X oyuncususun'));
    expect(find.byKey(const Key('mp-tag-host-x')), findsOneWidget);
    expect(find.byKey(const Key('mp-tag-me-x')), findsOneWidget);
    expect(textOf(tester, 'mp-status-y'), 'Bekleniyor');
    // Aşama 3.3B: lobide tek sensör aboneliği açılır; kalibrasyonsuz hazır olunamaz.
    expect(source.activeListeners, 1);
    expect(textOf(tester, 'mp-start-hint'), 'Hazır olmak için önce telefonunu kalibre et.');
    expect(textOf(tester, 'mp-status-x'), 'Kalibrasyon gerekli');
    expect(enabled(tester, 'mp-ready-button'), isFalse);
    await calibrate(tester);
    expect(textOf(tester, 'mp-status-x'), 'Çevrimiçi');
    expect(textOf(tester, 'mp-calibration-status'), 'Kalibre edildi.');
    expect(enabled(tester, 'mp-ready-button'), isTrue);
    expect(textOf(tester, 'mp-start-hint'), 'İkinci oyuncu bekleniyor.');
    expect(enabled(tester, 'mp-start-button'), isFalse);
    expect(tester.widget<Text>(find.byKey(const Key('mp-my-role'))).style!.color,
        DengeColors.playerX, reason: 'X camgöbeği (Aşama 4.1 renk sistemi)');

    await tapKey(tester, 'mp-copy-code');
    await tester.pump();
    expect(clipboard, code);
    // SnackBar, ScaffoldMessenger'ın yönettiği her Scaffold'da (alt rota dahil) gösterilir.
    expect(find.text('Oda kodu kopyalandı.'), findsWidgets);

    await serve(tester, fx.raw('room_state_event_guest_joined'));
    expect(textOf(tester, 'mp-player-count'), '2/2');
    expect(textOf(tester, 'mp-status-y'), 'Çevrimiçi');
    expect(textOf(tester, 'mp-start-hint'), 'İki oyuncu da hazır olmalı.');
    expect(enabled(tester, 'mp-start-button'), isFalse);

    await tapKey(tester, 'mp-level-option-level-02');
    expect(t().lastSent['type'], 'select_level');
    await reply(tester, 'room_state_response_select_level');
    expect(textOf(tester, 'mp-level-name'), startsWith('Seçilen bölüm: '));
    expect(textOf(tester, 'mp-level-name'), isNot(contains('level-02')),
        reason: 'bölüm adı listeden gösterilir');

    await serve(tester, fx.raw('room_state_event_ready'));
    expect(textOf(tester, 'mp-status-y'), 'Hazır');
    expect(enabled(tester, 'mp-start-button'), isFalse, reason: 'ev sahibi hazır değil');
    await tapKey(tester, 'mp-ready-button');
    expect(enabled(tester, 'mp-ready-button'), isFalse, reason: 'bekleyen istek');
    await reply(tester, 'room_state_response_set_ready_host');
    expect(find.text('Hazır Değilim'), findsOneWidget);
    expect(enabled(tester, 'mp-start-button'), isTrue);
    expect(find.byKey(const Key('mp-start-hint')), findsNothing);

    await tapKey(tester, 'mp-start-button');
    expect(t().lastSent['type'], 'start_game');
    expect(enabled(tester, 'mp-start-button'), isFalse);
    expect(find.byKey(const Key('mp-round-panel')), findsNothing,
        reason: 'game_started gelmeden tur gösterilmez');
    await reply(tester, 'game_started_response');
    await frames(tester, 2);
    expect(find.byKey(const Key('mp-round-panel')), findsOneWidget);
    // Aşama 4.2: teknik bilgiler varsayılan kapalı; açılınca aynı ölçümler.
    await tapKey(tester, 'mp-diagnostics-toggle');
    expect(textOf(tester, 'mp-round-phase'), 'Evre: Geri sayım');
    expect(textOf(tester, 'mp-round-countdown'), 'Kalan geri sayım: 3.0 sn');
    expect(textOf(tester, 'mp-round-role'), 'Rolün: X (yatay)');
    expect(textOf(tester, 'mp-round-level'), isNotEmpty, reason: 'bölüm adı üst çubukta');
    expect(textOf(tester, 'mp-round-seq'), startsWith('Snapshot #1 '));

    await serve(tester, fx.raw('game_snapshot_moving'));
    final ball = fx.payload('game_snapshot_moving')['ball'] as Map;
    expect(textOf(tester, 'mp-round-phase'), 'Evre: Oynanıyor');
    expect(textOf(tester, 'mp-round-ball'),
        contains('(${(ball['x'] as num).toStringAsFixed(2)}, ${(ball['y'] as num).toStringAsFixed(2)})'));
    await serve(tester, fx.raw('game_snapshot_lost'));
    await serve(tester, fx.raw('game_result_lost'));
    expect(textOf(tester, 'mp-round-result'), contains('kaybedildi'));
    expect(enabled(tester, 'mp-return-button'), isTrue);
    // Aşama 3.3B: playing evresinde X ekseni girdisi gönderildi (düz telefon →
    // geçerli nötr 0); sonuçtan sonra gönderim durur. Tek abonelik korunur.
    final inputs = t().sentJson.where((m) => m['type'] == 'input').toList();
    expect(inputs, isNotEmpty);
    final roundId = fx.payload('game_started_response')['roundId'];
    for (final m in inputs) {
      final p = m['payload']! as Map;
      expect(p['roundId'], roundId);
      expect(p['value'], 0.0);
      expect(p.keys.toSet(), {'roomCode', 'roundId', 'seq', 'value'});
    }
    final sentAtResult = inputs.length;
    await frames(tester, 10);
    expect(t().sentJson.where((m) => m['type'] == 'input'), hasLength(sentAtResult));
    expect(source.activeListeners, 1);
    expect(source.totalListens, 1);
  });

  testWidgets('misafir: rol Y turuncu, bölüm seçimi ve başlatma kapalı', (tester) async {
    await openMultiplayer(tester);
    await connect(tester, 'welcome_guest');
    final code = (fx.payload('room_joined')['room'] as Map)['roomCode'] as String;
    await tester.enterText(find.byKey(const Key('mp-code-field')), code.toLowerCase());
    await tapKey(tester, 'mp-join-button');
    expect(t().lastSent['payload'], {'roomCode': code});
    await reply(tester, 'room_joined');
    await frames(tester, 2);
    expect(textOf(tester, 'mp-my-role'), startsWith('Sen Y oyuncususun'));
    expect(tester.widget<Text>(find.byKey(const Key('mp-my-role'))).style!.color,
        DengeColors.playerY, reason: 'Y turuncu (Aşama 4.1 renk sistemi)');
    expect(find.byKey(const Key('mp-tag-host-x')), findsOneWidget, reason: 'ev sahibi diğer oyuncu');
    expect(find.byKey(const Key('mp-tag-me-y')), findsOneWidget);
    expect(find.byKey(const Key('mp-tag-host-y')), findsNothing);
    expect(find.byKey(const Key('mp-level-guest-hint')), findsOneWidget);
    expect(find.byKey(const Key('mp-level-option-level-01')), findsNothing);
    expect(find.byKey(const Key('mp-level-view-level-01')), findsOneWidget, reason: 'misafir bölümleri görür, seçemez');
    expect(enabled(tester, 'mp-ready-button'), isFalse, reason: 'kalibrasyon yok');
    await calibrate(tester);
    await tapKey(tester, 'mp-ready-button');
    await reply(tester, 'room_state_response_set_ready');
    await serve(tester, fx.raw('room_state_event_host_ready'));
    expect(textOf(tester, 'mp-status-x'), 'Hazır');
    expect(textOf(tester, 'mp-status-y'), 'Hazır');
    // Aşama 4.1: Başlat düğmesi yalnızca ev sahibinde; misafire bekleme metni.
    expect(find.byKey(const Key('mp-start-button')), findsNothing);
    expect(textOf(tester, 'mp-start-hint'), 'Ev sahibinin oyunu başlatması bekleniyor.');
  });

  testWidgets('lobide geri tuşu odadan ayrılır; bağlantı ekranından çıkış bağlantıyı kapatır',
      (tester) async {
    await openMultiplayer(tester);
    await connect(tester, 'welcome_guest2');
    final code = (fx.payload('room_joined_guest2')['room'] as Map)['roomCode'] as String;
    await tester.enterText(find.byKey(const Key('mp-code-field')), code);
    await tapKey(tester, 'mp-join-button');
    await reply(tester, 'room_joined_guest2');
    await frames(tester, 2);
    expect(find.byKey(const Key('mp-room-code')), findsOneWidget);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await navigator.maybePop();
    await tester.pump();
    expect(t().lastSent['type'], 'leave_room');
    expect(find.byKey(const Key('mp-room-code')), findsOneWidget, reason: 'yanıt bekleniyor');
    expect(source.activeListeners, 1, reason: 'lobide sensör açık');
    await reply(tester, 'room_left_guest');
    await frames(tester, 2);
    expect(find.byKey(const Key('mp-create-button')), findsOneWidget);
    expect(connector.created, hasLength(1), reason: 'görünüm geçişinde yeni bağlantı yok');
    expect(source.activeListeners, 0, reason: 'odadan çıkınca sensör kapanır');

    final transport = t();
    await navigator.maybePop();
    await frames(tester, 30);
    expect(find.byKey(const Key('home-screen')), findsOneWidget);
    expect(transport.closed, isTrue);
    expect(transport.cancelCount, 1);
    expect(timers.activeCount, 0);
  });

  testWidgets('arka plana geçince bağlantı kapanır; dönünce otomatik bağlanılmaz', (tester) async {
    await openMultiplayer(tester);
    await connect(tester, 'welcome');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    await frames(tester, 2);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await frames(tester, 2);
    expect(t().sentJson.last['type'], 'leave_room');
    expect(t().closed, isTrue);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await frames(tester, 2);
    expect(find.byKey(const Key('mp-connect-button')), findsOneWidget);
    expect(textOf(tester, 'mp-connection-status'), 'Bağlı değil');
    expect(find.textContaining('arka plana geçtiği için'), findsOneWidget);
    expect(connector.created, hasLength(1));
  });

  testWidgets('küçük ekranda ve büyük yazıda taşma olmaz', (tester) async {
    await openMultiplayer(
      tester,
      physicalSize: const Size(640, 1136), // 320×568 dp
      devicePixelRatio: 2,
      textScale: 1.3,
    );
    expect(tester.takeException(), isNull, reason: 'bağlantı ekranı');
    await tapKey(tester, 'mp-server-toggle');
    await tester.enterText(find.byKey(const Key('mp-address-field')), 'ftp://x');
    await tapKey(tester, 'mp-server-apply');
    await tester.enterText(find.byKey(const Key('mp-address-field')), kDefaultServerAddress);
    await tapKey(tester, 'mp-server-apply');
    t().failToConnect(const SocketException('x'));
    await frames(tester, 2);
    expect(tester.takeException(), isNull, reason: 'hata mesajları');

    await hostInFullReadyRoom(tester);
    await frames(tester, 2);
    expect(tester.takeException(), isNull, reason: 'lobi');
    await tapKey(tester, 'mp-start-button');
    await reply(tester, 'game_started_response');
    await serve(tester, fx.raw('game_snapshot_lost'));
    await serve(tester, fx.raw('game_result_lost'));
    await frames(tester, 2);
    expect(find.byKey(const Key('mp-round-panel')), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'tur tanılama ve sonuç');
    await serve(tester, fx.raw('error_invalid_json_no_request_id'));
    await frames(tester, 2);
    expect(find.byKey(const Key('mp-error')), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'hata bandı');
  });
}
