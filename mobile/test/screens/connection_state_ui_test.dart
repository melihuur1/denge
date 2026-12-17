// Aşama 4.4: fiziksel cihaz testinde (Aşama 4.3) bulunan bağlantı durumu
// sorunlarının regresyon testleri:
//  1. dar çipte "Yeniden bağlanılıyor…" kırpılıyordu ("Yeniden bağlanılı…"),
//  2. bağlantı bandı açılınca labirent küçülüyordu (~%7, ekran zıplıyordu),
//  3. kendi bağlantı kopukken kontrol göstergeleri bayat "X: aktif" gösteriyordu.
// Sunucu mesajları gerçek yakalamalardır (server_messages_reconnect.json);
// kontrolcünün zamanlayıcıları ve saati test bağlamının sahte zamanıyla ilerler.

import 'package:denge/design/denge_theme.dart';
import 'package:denge/game/multiplayer/maze_painter.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:flutter/rendering.dart';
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
  late Duration Function() clock;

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

  Future<void> serve(WidgetTester tester, String name) => send(tester, rx.raw(name));
  Future<void> reply(WidgetTester tester, String name) => send(tester, rx.withRequestId(name, t().lastRequestId));

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await advance(tester, const Duration(milliseconds: 100));
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, {required Size size, double textScale = 1}) async {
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

  Future<void> connect(WidgetTester tester, String welcome) async {
    // Aşama 8.5: bağlantı ekranı açılınca kendiliğinden bağlanır; bağlı değilse
    // (ör. arka plandan dönüş) kullanıcı "Bağlan"a basar.
    await tester.pump();
    if (find.byKey(const Key('mp-connect-button')).evaluate().isNotEmpty) await tapKey(tester, 'mp-connect-button');
    t().open();
    await serve(tester, welcome);
    await send(tester, fx.withRequestId('level_list', t().lastRequestId));
  }

  /// Misafir (Y), oda A: oynanıyor (iki kontrol de geçerli).
  Future<void> guestPlaying(WidgetTester tester) async {
    await connect(tester, 'welcome_guest');
    final code = (rx.payload('room_joined')['room']! as Map)['roomCode']! as String;
    await tester.enterText(find.byKey(const Key('mp-code-field')), code);
    await tapKey(tester, 'mp-join-button');
    await reply(tester, 'room_joined');
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
    await serve(tester, 'game_started_event');
    await serve(tester, 'game_snapshot_playing_moving');
    await advance(tester, const Duration(milliseconds: 200));
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget);
  }

  /// Ev sahibi (X), oda A: oynanıyor.
  Future<void> hostPlaying(WidgetTester tester) async {
    await connect(tester, 'welcome_host');
    await tapKey(tester, 'mp-create-button');
    await reply(tester, 'room_created');
    await serve(tester, 'room_state_event_guest_joined');
    await tapKey(tester, 'mp-calibrate-button');
    await advance(tester, const Duration(milliseconds: 1300));
    await serve(tester, 'game_started_response');
    await serve(tester, 'game_snapshot_playing_moving');
    await advance(tester, const Duration(milliseconds: 200));
    expect(find.byKey(const Key('mp-game-screen')), findsOneWidget);
  }

  /// Kendi bağlantım kopar (FakeTransport kapanır): kurtarma bandı görünür.
  Future<void> dropOwn(WidgetTester tester) async {
    t().serverClose();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('mp-reconnect-banner')), findsOneWidget);
  }

  /// Kurtarma: ilk deneme, resume ve "Bağlantı yeniden kuruldu." bildirimi.
  Future<void> resumeOwn(WidgetTester tester) async {
    await advance(tester, const Duration(milliseconds: 40));
    t().open();
    await serve(tester, 'welcome_guest_resume');
    expect(t().lastSent['type'], 'resume_room');
    await reply(tester, 'room_resumed_playing');
    await advance(tester, const Duration(milliseconds: 100));
    expect(find.text('Bağlantı yeniden kuruldu.'), findsOneWidget);
  }

  String textOf(WidgetTester tester, String key) => (tester.widget(find.byKey(Key(key))) as Text).data!;

  /// Anahtarlı Text'in paragrafı (semanticsLabel varsa Text önce Semantics kurar).
  RenderParagraph paragraph(WidgetTester tester, String key) =>
      tester.renderObject<RenderParagraph>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText)));

  /// Kontrol göstergesinin sağındaki durum simgesi.
  IconData? pillIcon(WidgetTester tester, String key) {
    final row = find.ancestor(of: find.byKey(Key(key)), matching: find.byType(Row)).first;
    return tester.widgetList<Icon>(find.descendant(of: row, matching: find.byType(Icon))).last.icon;
  }
  Rect mazeRect(WidgetTester tester) => tester.getRect(find.byKey(const Key('mp-maze')));
  MazePainter painter(WidgetTester tester) =>
      tester.widget<CustomPaint>(find.byKey(const Key('mp-maze'))).painter! as MazePainter;

  void expectSameRect(Rect actual, Rect expected, String where) {
    expect(actual.left, closeTo(expected.left, 0.01), reason: '$where: sol');
    expect(actual.top, closeTo(expected.top, 0.01), reason: '$where: üst');
    expect(actual.width, closeTo(expected.width, 0.01), reason: '$where: boyut');
  }

  const cases = <(Size, double)>[
    (Size(393, 873), 1.0), // Aşama 4.3 fiziksel test telefonunun ekranı (~393×873 dp)
    (Size(412, 915), 1.0),
    (Size(320, 568), 1.0),
    (Size(320, 568), 1.3),
    (Size(320, 568), 2.0),
  ];

  group('bağlantı çipi', () {
    for (final (size, scale) in cases) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} dp, metin ×$scale: "Bağlanıyor…" kısaltılmaz; üst çubuk yüksekliği sabit',
          (tester) async {
        final semantics = tester.ensureSemantics();
        await open(tester, size: size, textScale: scale);
        await guestPlaying(tester);
        final roleBefore = tester.getRect(find.byKey(const Key('mp-round-role')));
        expect(textOf(tester, 'mp-connection-chip'), 'Bağlı');

        await dropOwn(tester);
        expect(textOf(tester, 'mp-connection-chip'), 'Bağlanıyor…');
        final chip = paragraph(tester, 'mp-connection-chip');
        expect(chip.maxLines, 1);
        expect(chip.overflow, isNot(TextOverflow.ellipsis), reason: 'üç noktayla kırpılmaz');
        expect(chip.didExceedMaxLines, isFalse, reason: 'tek satıra bütünüyle sığar');
        final rect = MatrixUtils.transformRect(chip.getTransformTo(null), Offset.zero & chip.size);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(size.width + 0.5), reason: 'ekran içinde');
        expect(find.bySemanticsLabel('Bağlantı durumu: yeniden bağlanılıyor'), findsOneWidget,
            reason: 'ekran okuyucuya tam durum');
        expect(tester.getRect(find.byKey(const Key('mp-round-role'))), roleBefore,
            reason: 'üst çubuk yüksekliği değişmez (labirent yerinde kalır)');
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  });

  group('labirent bant/bildirim açılınca yerinde ve aynı boyutta kalır', () {
    for (final (size, scale) in cases) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} dp, metin ×$scale: kendi kopmam, Vazgeç, dönüş bildirimi',
          (tester) async {
        await open(tester, size: size, textScale: scale);
        await guestPlaying(tester);
        final base = mazeRect(tester);
        expect(base.width, greaterThanOrEqualTo(160), reason: 'labirent yeterince büyük');

        await dropOwn(tester);
        expectSameRect(mazeRect(tester), base, 'yeniden bağlanma bandı');
        // Vazgeç her ekranda erişilebilir (gerekirse panel kendi içinde kayar).
        final cancel = find.byKey(const Key('mp-reconnect-cancel'));
        await Scrollable.ensureVisible(tester.element(cancel));
        await tester.pump();
        expect(cancel.hitTestable(), findsOneWidget, reason: 'Vazgeç dokunulabilir');
        expectSameRect(mazeRect(tester), base, 'panel kaydırıldıktan sonra');

        await advance(tester, const Duration(milliseconds: 1200)); // geri sayım metni değişir
        expectSameRect(mazeRect(tester), base, 'deneme sayacı ilerledi');

        await resumeOwn(tester);
        expectSameRect(mazeRect(tester), base, '"Bağlantı yeniden kuruldu." bildirimi');
        expect(tester.takeException(), isNull);
      });

      testWidgets('${size.width.toInt()}×${size.height.toInt()} dp, metin ×$scale: diğer oyuncu kopar ve döner',
          (tester) async {
        await open(tester, size: size, textScale: scale);
        await hostPlaying(tester);
        final base = mazeRect(tester);
        await serve(tester, 'player_disconnected_guest');
        await serve(tester, 'room_state_event_guest_reconnecting');
        await serve(tester, 'game_snapshot_paused');
        await advance(tester, const Duration(milliseconds: 100));
        expect(find.byKey(const Key('mp-peer-offline-banner')), findsOneWidget);
        expectSameRect(mazeRect(tester), base, 'diğer oyuncu bandı');
        await serve(tester, 'player_reconnected_guest');
        await serve(tester, 'room_state_event_guest_online');
        await serve(tester, 'game_snapshot_resumed');
        await advance(tester, const Duration(milliseconds: 100));
        expect(find.byKey(const Key('mp-peer-offline-banner')), findsNothing);
        expectSameRect(mazeRect(tester), base, 'diğer oyuncu döndü');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('panel kaydırılmışken bant gelirse panel başa döner: bant görünür', (tester) async {
      await open(tester, size: const Size(320, 568), textScale: 2);
      await guestPlaying(tester);
      final panel = find.byKey(const Key('mp-game-panel'));
      final leave = find.byKey(const Key('mp-leave-game-button'));
      await Scrollable.ensureVisible(tester.element(leave));
      await tester.pump();
      final scrollable = tester.state<ScrollableState>(find.descendant(of: panel, matching: find.byType(Scrollable)));
      expect(scrollable.position.pixels, greaterThan(0), reason: 'panel kaydırıldı');
      await dropOwn(tester);
      await tester.pump();
      expect(scrollable.position.pixels, 0, reason: 'bant panelin en üstünde ve görünür');
      expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…').hitTestable(), findsOneWidget);
    });
  });

  group('kontrol göstergeleri bağlantı durumuna uygun', () {
    testWidgets('kendi bağlantım yokken bayat "aktif" gösterilmez; dönünce sunucunun durumu', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, size: const Size(393, 873));
      await guestPlaying(tester);
      expect(textOf(tester, 'mp-control-x'), 'X: aktif');
      expect(textOf(tester, 'mp-control-y'), 'Y (sen): aktif');
      expect(pillIcon(tester, 'mp-control-x'), Icons.check_circle_rounded);
      expect(painter(tester).active(), isTrue);

      await dropOwn(tester);
      expect(find.byKey(const Key('mp-control-x')), findsNothing, reason: 'bayat "X: aktif" gösterilmez');
      expect(find.byKey(const Key('mp-control-y')), findsNothing);
      expect(find.byKey(const Key('mp-controls-offline')), findsOneWidget);
      expect(textOf(tester, 'mp-controls-offline-text'), 'Bağlantın yok; kontrol durumu bilinmiyor.');
      expect(
        find.descendant(of: find.byKey(const Key('mp-controls-offline')), matching: find.byIcon(Icons.cloud_off_rounded)),
        findsOneWidget,
        reason: 'yalnızca renge dayanmaz',
      );
      expect(find.bySemanticsLabel('Bağlantın yok; kontrol durumu bilinmiyor.'), findsOneWidget);
      expect(painter(tester).active(), isFalse, reason: 'top etkin çizilmez');

      await resumeOwn(tester);
      expect(find.byKey(const Key('mp-controls-offline')), findsNothing);
      // room_resumed_playing: sunucu iki kontrolü de henüz geçersiz bildiriyor.
      expect(textOf(tester, 'mp-control-x'), 'X: kontrol yok');
      expect(textOf(tester, 'mp-control-y'), 'Y (sen): kontrol yok');
      await serve(tester, 'game_snapshot_after_resume_moving');
      await advance(tester, const Duration(milliseconds: 60));
      final moving = rx.payload('game_snapshot_after_resume_moving')['controls']! as Map;
      String expected(String axis, String name) =>
          '$name: ${((moving[axis]! as Map)['valid']! as bool) ? 'aktif' : 'kontrol yok'}';
      expect(textOf(tester, 'mp-control-x'), expected('x', 'X'));
      expect(textOf(tester, 'mp-control-y'), expected('y', 'Y (sen)'));
      semantics.dispose();
    });

    testWidgets('diğer oyuncu koptuğunda kendi bağlantım varken sunucunun durumu gösterilir (bilinmiyor değil)', (tester) async {
      await open(tester, size: const Size(393, 873));
      await hostPlaying(tester);
      await serve(tester, 'player_disconnected_guest');
      await serve(tester, 'room_state_event_guest_reconnecting');
      await serve(tester, 'game_snapshot_paused');
      // Sunucu duraklamada snapshot göndermez: bu "veri gelmiyor" sayılmaz.
      await advance(tester, const Duration(milliseconds: 2500));
      expect(textOf(tester, 'mp-control-x'), 'X (sen): kontrol yok');
      expect(textOf(tester, 'mp-control-y'), 'Y: kontrol yok');
      expect(pillIcon(tester, 'mp-control-y'), Icons.pause_circle_outline_rounded);
      expect(find.byKey(const Key('mp-controls-offline')), findsNothing);
    });

    // Emülatörde bulundu: sessiz yol kaybında istemcinin kendi ping'i kopmayı
    // 4–8 sn'de fark eder; o sürede snapshot akışı kesiktir.
    testWidgets('oynanırken 1,5 sn snapshot gelmezse kontrol durumu "bilinmiyor"; akış dönünce sunucunun durumu', (tester) async {
      await open(tester, size: const Size(393, 873));
      await guestPlaying(tester);
      final base = mazeRect(tester);
      await advance(tester, const Duration(milliseconds: 1200));
      expect(textOf(tester, 'mp-control-x'), 'X: aktif', reason: '1,5 sn dolmadan değişmez');
      await advance(tester, const Duration(milliseconds: 500));
      expect(find.byKey(const Key('mp-control-x')), findsNothing, reason: 'bayat "aktif" gösterilmez');
      expect(textOf(tester, 'mp-controls-offline-text'), 'Sunucudan veri gelmiyor; kontrol durumu bilinmiyor.');
      expect(
        find.descendant(of: find.byKey(const Key('mp-controls-offline')), matching: find.byIcon(Icons.sync_problem_rounded)),
        findsOneWidget,
      );
      expect(painter(tester).active(), isFalse, reason: 'top etkin çizilmez');
      expect(textOf(tester, 'mp-connection-chip'), 'Bağlı', reason: 'bağlantının koptuğu henüz bilinmiyor');
      expectSameRect(mazeRect(tester), base, 'veri gelmiyor');

      // Akış döner: daha yeni bir snapshot (eski seq'li olanı denetleyici yok sayar).
      final moving = rx.payload('game_snapshot_playing_moving');
      await send(tester, rx.mutated('game_snapshot_playing_moving', (m) {
        final p = m['payload']! as Map;
        p['seq'] = (moving['seq'] as num).toInt() + 100;
        p['tick'] = (moving['tick'] as num).toInt() + 200;
      }));
      await advance(tester, const Duration(milliseconds: 60));
      expect(find.byKey(const Key('mp-controls-offline')), findsNothing);
      expect(textOf(tester, 'mp-control-x'), 'X: aktif');
      expect(painter(tester).active(), isTrue);
      expectSameRect(mazeRect(tester), base, 'akış döndü');
    });
  });
  // Kelime ortasından bölünme denetimi gerçek Roboto ölçüleri ister (test
  // fontunda her harf 1 em genişliktedir): connection_state_font_test.dart.
}
