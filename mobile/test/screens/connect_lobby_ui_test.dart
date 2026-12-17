// Aşama 4.1: bağlantı ve bekleme odası arayüzü. Sunucu mesajları gerçek
// yakalamalardır; kontrolcünün zamanlayıcıları ve saati test bağlamının sahte
// zamanıyla ilerler.

import 'dart:io';

import 'package:denge/design/denge_theme.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/network/server_endpoint.dart';
import 'package:denge/platform/device_kind.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
  Future<void> reply(WidgetTester tester, String name) => send(tester, rx.withRequestId(name, t().lastRequestId));

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await advance(tester, const Duration(milliseconds: 100));
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> enterMultiplayer(WidgetTester tester) async {
    await tapKey(tester, 'home-open-multiplayer');
    await advance(tester, const Duration(milliseconds: 1500));
  }

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(412, 915),
    double textScale = 1,
    ServerAddressBook? book,
  }) async {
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
        createMultiplayerController: () =>
            MultiplayerController(connector: connector.call, clock: () => clock(), addressBook: book),
      ),
    ));
    await enterMultiplayer(tester);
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

  Future<void> fail(WidgetTester tester, Object error) async {
    t().failToConnect(error);
    await tester.pump();
    await tester.pump();
  }

  ServerAddressBook releaseBook([DeviceKind kind = DeviceKind.physical]) =>
      ServerAddressBook(deviceKind: kind, configuredAddress: '', releaseMode: true);
  ServerAddressBook debugBook(DeviceKind kind) =>
      ServerAddressBook(deviceKind: kind, configuredAddress: '', releaseMode: false);

  Future<void> leaveRoute(WidgetTester tester) async {
    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await advance(tester, const Duration(milliseconds: 1500));
    expect(find.byKey(const Key('home-screen')), findsOneWidget);
  }

  String textOf(WidgetTester tester, String key) => (tester.widget(find.byKey(Key(key))) as Text).data!;
  Color colorOf(WidgetTester tester, Finder f) => tester.renderObject<RenderParagraph>(f).text.style!.color!;
  bool enabled(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(find.byKey(Key(key))).enabled;
  String fieldText(WidgetTester tester, String key) =>
      tester.widget<TextField>(find.byKey(Key(key))).controller!.text;
  List<String> allTexts(WidgetTester tester) => [
        for (final w in tester.allWidgets)
          if (w is Text) w.data ?? w.textSpan?.toPlainText() ?? '',
      ];

  group('bağlantı ekranı', () {
    // Aşama 8.5: release derleme — canlı sunucu, kendiliğinden bağlanma, adres yok.
    testWidgets('release: canlı sunucuya kendiliğinden bağlanır; adres alanı ve sunucu ayarları yok', (tester) async {
      await open(tester, book: releaseBook());
      expect(connector.created, hasLength(1), reason: 'kullanıcı Bağlan’a basmaz');
      expect(t().uri, Uri.parse('wss://denge.melihugur.com/ws'));
      expect(textOf(tester, 'mp-connection-status'), 'Bağlanıyor…');
      expect(textOf(tester, 'mp-connecting-detail'), contains('Oyun sunucusuna'));
      expect(find.byKey(const Key('mp-server-settings')), findsNothing);
      expect(find.byKey(const Key('mp-address-field')), findsNothing);
      expect(allTexts(tester).where((s) => s.contains('ws://') || s.contains('10.0.2.2') || s.contains(' IP')), isEmpty);
      expect(enabled(tester, 'mp-join-button'), isFalse);
      expect(textOf(tester, 'mp-room-hint'), contains('bağlanılınca'));

      t().open();
      await serve(tester, 'welcome_host');
      await send(tester, fx.withRequestId('level_list', t().lastRequestId));
      expect(textOf(tester, 'mp-connection-status'), 'Bağlı');
      expect(textOf(tester, 'mp-level-count'), 'Sunucu hazır · 3 bölüm');
      expect(find.byKey(const Key('mp-connect-button')), findsNothing, reason: 'bağlıyken ek eylem yok');
      expect(find.byKey(const Key('mp-disconnect-button')), findsNothing);
      expect(find.byKey(const Key('mp-room-hint')), findsNothing);
      await tapKey(tester, 'mp-create-button');
      expect(t().lastSent['type'], 'create_room');
    });

    testWidgets('release: internet yok, sunucuya ulaşılamıyor ve TLS hatası ayrı, anlaşılır Türkçe mesajlarla', (tester) async {
      await open(tester, book: releaseBook());
      await fail(tester, const SocketException("Failed host lookup: 'denge.melihugur.com'"));
      expect(textOf(tester, 'mp-connection-status'), 'Bağlantı hatası');
      expect(textOf(tester, 'mp-connection-error'), contains('İnternete bağlanılamıyor'));
      expect(find.byKey(const Key('mp-connection-hint')), findsNothing, reason: 'release: adres/ağ ipucu yok');
      expect(find.descendant(of: find.byKey(const Key('mp-connect-button')), matching: find.text('Tekrar Dene')),
          findsOneWidget);

      await tapKey(tester, 'mp-connect-button');
      expect(textOf(tester, 'mp-connection-status'), 'Yeniden deneniyor…');
      expect(connector.created, hasLength(2));
      expect(t().uri.scheme, 'wss');
      await fail(tester, const SocketException('Connection refused', osError: OSError('Connection refused', 111)));
      expect(textOf(tester, 'mp-connection-error'), contains('Oyun sunucusuna ulaşılamıyor'));

      await tapKey(tester, 'mp-connect-button');
      await fail(tester, const HandshakeException('CERTIFICATE_VERIFY_FAILED'));
      expect(textOf(tester, 'mp-connection-error'), allOf(contains('Güvenli bağlantı kurulamadı'), contains('tarih ve saat')));

      await tapKey(tester, 'mp-connect-button');
      t().open();
      await serve(tester, 'welcome_host');
      expect(textOf(tester, 'mp-connection-status'), 'Bağlı');
      expect(tester.takeException(), isNull);
    });

    testWidgets('fiziksel cihaz (geliştirici): canlı sunucu varsayılan; yerel adres ayarlardan girilir', (tester) async {
      await open(tester, book: debugBook(DeviceKind.physical));
      expect(connector.created, hasLength(1));
      expect(t().uri, Uri.parse(kProductionServerAddress));
      expect(textOf(tester, 'mp-server-summary'), kProductionServerAddress);
      expect(find.byKey(const Key('mp-address-field')), findsNothing, reason: 'ikincil bölüm kapalı');
      expect(allTexts(tester).where((s) => s.contains('10.0.2.2')), isEmpty);
      await tapKey(tester, 'mp-server-toggle');
      expect(fieldText(tester, 'mp-address-field'), kProductionServerAddress);
      expect(textOf(tester, 'mp-address-help'), contains('Canlı Denge sunucusu'));
      expect(find.byKey(const Key('mp-server-local')), findsNothing, reason: 'yerel kısayol yalnızca emülatörde');

      final first = t();
      await tester.enterText(find.byKey(const Key('mp-address-field')), 'ws://192.0.2.10:18080/ws');
      await tester.pump();
      expect(textOf(tester, 'mp-address-help'), contains('aynı Wi‑Fi'));
      await tapKey(tester, 'mp-server-apply');
      expect(first.closed, isTrue, reason: 'önceki bağlantı kapanır');
      expect(connector.created, hasLength(2));
      expect(t().uri, Uri.parse('ws://192.0.2.10:18080/ws'));
    });

    testWidgets('emülatör (geliştirici): 10.0.2.2 önerilir ve etiketlenir; canlı sunucu tek dokunuşla seçilir', (tester) async {
      await open(tester, book: debugBook(DeviceKind.emulator));
      expect(textOf(tester, 'mp-server-summary'), kEmulatorServerAddress);
      expect(t().uri, Uri.parse(kEmulatorServerAddress));
      expect(find.byKey(const Key('mp-address-field')), findsNothing, reason: 'ikincil bölüm kapalı');
      await tapKey(tester, 'mp-server-toggle');
      expect(fieldText(tester, 'mp-address-field'), kEmulatorServerAddress);
      expect(textOf(tester, 'mp-address-help'), allOf(contains('Android emülatörü'), contains('Fiziksel telefonda çalışmaz')));

      await tapKey(tester, 'mp-server-production');
      expect(connector.created, hasLength(2));
      expect(t().uri, Uri.parse(kProductionServerAddress));
      expect(textOf(tester, 'mp-server-summary'), kProductionServerAddress);
      await tapKey(tester, 'mp-server-local');
      expect(t().uri, Uri.parse(kEmulatorServerAddress));
    });

    testWidgets('son başarılı adres ekrandan çıkıp girince korunur; başarısız adres yerini almaz', (tester) async {
      await open(tester, book: debugBook(DeviceKind.physical));
      await tapKey(tester, 'mp-server-toggle');
      await tester.enterText(find.byKey(const Key('mp-address-field')), 'ws://192.0.2.10:18080/ws');
      await tapKey(tester, 'mp-server-apply');
      await connect(tester, 'welcome_host');
      expect(textOf(tester, 'mp-connection-status'), 'Bağlı');
      await leaveRoute(tester);
      expect(t().closed, isTrue, reason: 'rotadan çıkış bağlantıyı kapatır');

      await enterMultiplayer(tester);
      expect(textOf(tester, 'mp-server-summary'), 'ws://192.0.2.10:18080/ws');
      expect(t().uri, Uri.parse('ws://192.0.2.10:18080/ws'), reason: 'hatırlanan adrese kendiliğinden bağlanır');
      await tapKey(tester, 'mp-server-toggle');
      expect(fieldText(tester, 'mp-address-field'), 'ws://192.0.2.10:18080/ws');
      expect(textOf(tester, 'mp-address-help'), 'Bu oturumda en son bu adrese bağlanıldı.');
      await tester.enterText(find.byKey(const Key('mp-address-field')), 'ws://192.0.2.99:18080/ws');
      await tapKey(tester, 'mp-server-apply');
      await fail(tester, const SocketException('Connection refused'));
      expect(textOf(tester, 'mp-connection-status'), 'Bağlantı hatası');
      await leaveRoute(tester);

      await enterMultiplayer(tester);
      expect(textOf(tester, 'mp-server-summary'), 'ws://192.0.2.10:18080/ws');
    });

    testWidgets('bağlanıyor, bağlı değil, bağlantı hatası ve yeniden deneme durumları Türkçe ve ayırt edilir', (tester) async {
      await open(tester);
      expect(textOf(tester, 'mp-connection-status'), 'Bağlanıyor…', reason: 'kendiliğinden bağlanır');
      expect(find.byKey(const Key('mp-disconnect-button')), findsOneWidget, reason: 'Vazgeç');
      await tapKey(tester, 'mp-disconnect-button');
      expect(textOf(tester, 'mp-connection-status'), 'Bağlı değil');
      expect(find.descendant(of: find.byKey(const Key('mp-connect-button')), matching: find.text('Bağlan')),
          findsOneWidget);
      await tapKey(tester, 'mp-connect-button');
      expect(textOf(tester, 'mp-connection-status'), 'Bağlanıyor…');
      await fail(tester, const SocketException('Connection refused'));
      expect(textOf(tester, 'mp-connection-status'), 'Bağlantı hatası');
      expect(textOf(tester, 'mp-connection-error'), contains('ulaşılamıyor'));
      expect(textOf(tester, 'mp-connection-hint'), contains('aynı ağda'), reason: 'geliştirici: yerel adres ipucu');
      expect(find.descendant(of: find.byKey(const Key('mp-connect-button')), matching: find.text('Tekrar Dene')),
          findsOneWidget);
      await tapKey(tester, 'mp-connect-button');
      expect(textOf(tester, 'mp-connection-status'), 'Yeniden deneniyor…');
      t().open();
      await serve(tester, 'welcome_host');
      expect(textOf(tester, 'mp-connection-status'), 'Bağlı');
      await send(tester, fx.withRequestId('level_list', t().lastRequestId));
      expect(textOf(tester, 'mp-level-count'), 'Sunucu hazır · 3 bölüm');
      expect(colorOf(tester, find.byKey(const Key('mp-connection-status'))), DengeColors.goal);
    });

    testWidgets('oda kodu: altı hücre, yalnızca harf/rakam, büyük harf, en fazla 6; klavyenin "git" eylemi katılır', (tester) async {
      await open(tester);
      await connect(tester, 'welcome_guest_b');
      final field = find.byKey(const Key('mp-code-field'));
      await tester.enterText(field, 'ab-c 2');
      await tester.pump();
      expect(fieldText(tester, 'mp-code-field'), 'ABC2');
      for (final ch in ['A', 'B', 'C', '2']) {
        expect(find.text(ch), findsOneWidget, reason: 'hücre $ch');
      }
      expect(find.text('–'), findsNWidgets(2), reason: 'iki boş hücre');
      expect(textOf(tester, 'mp-code-counter'), startsWith('4/6'));
      expect(enabled(tester, 'mp-join-button'), isFalse);

      final code = roomCodeOf('room_joined_b');
      await tester.enterText(field, '${code.toLowerCase()}zz');
      await tester.pump();
      expect(fieldText(tester, 'mp-code-field'), code);
      expect(enabled(tester, 'mp-join-button'), isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(t().lastSent['type'], 'join_room');
      expect(t().lastSent['payload'], {'roomCode': code});
      await reply(tester, 'room_joined_b');
      await advance(tester, const Duration(milliseconds: 100));
      expect(textOf(tester, 'mp-room-code'), code);
    });

    testWidgets('klavye açıkken (320×568 dp) taşma yok; odaklanan alan klavyenin üstünde görünür', (tester) async {
      const size = Size(320, 568);
      const keyboard = 260.0;
      await open(tester, size: size, book: debugBook(DeviceKind.physical));
      addTearDown(tester.view.resetViewInsets);
      await tapKey(tester, 'mp-server-toggle');

      Future<void> checkFocused(String key) async {
        await tester.showKeyboard(find.byKey(Key(key)));
        tester.view.viewInsets = const FakeViewPadding(bottom: keyboard * 3);
        await advance(tester, const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: key);
        final r = tester.getRect(find.byKey(Key(key)));
        expect(r.top, greaterThanOrEqualTo(0), reason: key);
        expect(r.bottom, lessThanOrEqualTo(size.height - keyboard + 0.5), reason: '$key klavyenin altında kaldı');
        tester.view.resetViewInsets();
        FocusManager.instance.primaryFocus?.unfocus();
        await advance(tester, const Duration(milliseconds: 200));
      }

      await checkFocused('mp-address-field');
      await tester.enterText(find.byKey(const Key('mp-address-field')), 'ws://192.0.2.10:18080/ws');
      await connect(tester, 'welcome_guest_b');
      await checkFocused('mp-code-field');
    });
  });

  group('bekleme odası', () {
    testWidgets('oda kodu büyük; koda dokunmak ve Kopyala kodu kopyalar', (tester) async {
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await open(tester);
      await connect(tester, 'welcome_host_b');
      await tapKey(tester, 'mp-create-button');
      await reply(tester, 'room_created_b');
      await advance(tester, const Duration(milliseconds: 100));
      final code = roomCodeOf('room_created_b');
      expect(textOf(tester, 'mp-room-code'), code);
      expect(tester.renderObject<RenderParagraph>(find.byKey(const Key('mp-room-code'))).text.style!.fontSize,
          greaterThanOrEqualTo(36));
      await tester.tap(find.byKey(const Key('mp-room-code')));
      await tester.pump();
      expect(clipboard, code);
      expect(find.text('Oda kodu kopyalandı.'), findsWidgets);
      clipboard = null;
      await tapKey(tester, 'mp-copy-code');
      expect(clipboard, code);
      expect(textOf(tester, 'mp-room-caption'), contains('paylaş'));
    });

    testWidgets('oyuncu kartları: X camgöbeği, Y turuncu; bekleniyor/kalibrasyon/çevrimiçi/hazır/yeniden bağlanıyor metin ve simgeyle', (tester) async {
      await open(tester);
      await connect(tester, 'welcome_host_b');
      await tapKey(tester, 'mp-create-button');
      await reply(tester, 'room_created_b');
      await advance(tester, const Duration(milliseconds: 100));
      final cardX = find.byKey(const Key('mp-player-x'));
      final cardY = find.byKey(const Key('mp-player-y'));
      expect(colorOf(tester, find.descendant(of: cardX, matching: find.text('X oyuncusu'))), DengeColors.playerX);
      expect(colorOf(tester, find.descendant(of: cardY, matching: find.text('Y oyuncusu'))), DengeColors.playerY);

      void status(String role, String label, IconData icon, Color color) {
        expect(textOf(tester, 'mp-status-$role'), label);
        expect(colorOf(tester, find.byKey(Key('mp-status-$role'))), color);
        final card = find.byKey(Key('mp-player-$role'));
        expect(find.descendant(of: card, matching: find.byIcon(icon)), findsOneWidget, reason: '$label simgesi');
      }

      status('x', 'Kalibrasyon gerekli', Icons.explore_rounded, DengeColors.warning);
      status('y', 'Bekleniyor', Icons.hourglass_empty_rounded, DengeColors.textMuted);
      await serve(tester, 'room_state_event_guest_joined_b');
      status('y', 'Çevrimiçi', Icons.wifi_rounded, DengeColors.textPrimary);
      await tapKey(tester, 'mp-calibrate-button');
      await advance(tester, const Duration(milliseconds: 1300));
      expect(textOf(tester, 'mp-calibration-status'), 'Kalibre edildi.');
      status('x', 'Çevrimiçi', Icons.wifi_rounded, DengeColors.textPrimary);
      await serve(tester, 'room_state_event_ready_guest_b');
      status('y', 'Hazır', Icons.check_circle_rounded, DengeColors.goal);

      t().serverClose(); // kendi bağlantım koptu
      await tester.pump();
      await tester.pump();
      expect(textOf(tester, 'mp-status-x'), 'Yeniden bağlanıyor');
      expect(colorOf(tester, find.byKey(const Key('mp-status-x'))), DengeColors.warning);
      expect(find.text('Bağlantı kesildi. Yeniden bağlanılıyor…'), findsOneWidget);
    });

    testWidgets('bölüm seçimi: üç bölüm zorluk bilgisiyle; ev sahibi seçer, seçili kart işaretli; misafir seçemez', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      await connect(tester, 'welcome_host_b');
      await tapKey(tester, 'mp-create-button');
      await reply(tester, 'room_created_b');
      await serve(tester, 'room_state_event_guest_joined_b');
      await advance(tester, const Duration(milliseconds: 100));
      for (final id in ['level-01', 'level-02', 'level-03']) {
        expect(find.byKey(Key('mp-level-option-$id')), findsOneWidget);
      }
      for (final d in ['Kolay', 'Orta', 'Zor']) {
        expect(find.text('Zorluk: $d'), findsOneWidget);
      }
      // Yakalanmış B odası level-03 ile başlar.
      expect(textOf(tester, 'mp-level-name'), 'Seçilen bölüm: Kusursuz Uyum · Zor');
      expect(find.textContaining('Dış halkayı saat yönünde'), findsOneWidget, reason: 'seçili bölümün açıklaması');
      expect(find.textContaining('Geniş koridorlarda'), findsNothing);
      expect(tester.getSemantics(find.text('Kusursuz Uyum')), isSemantics(isSelected: true, isButton: true));
      expect(tester.getSemantics(find.text('İlk Denge')), isSemantics(isSelected: false, isButton: true));

      await tapKey(tester, 'mp-level-option-level-01');
      expect(t().lastSent['type'], 'select_level');
      expect((t().lastSent['payload']! as Map)['levelId'], 'level-01');
      await send(tester, rx.mutated('room_state_event_guest_joined_b', (m) {
        m['requestId'] = t().lastRequestId;
        ((m['payload']! as Map)['room']! as Map)['levelId'] = 'level-01';
      }));
      await advance(tester, const Duration(milliseconds: 100));
      expect(textOf(tester, 'mp-level-name'), 'Seçilen bölüm: İlk Denge · Kolay');
      expect(find.textContaining('Geniş koridorlarda'), findsOneWidget);
      expect(find.textContaining('Dış halkayı saat yönünde'), findsNothing);
      expect(tester.getSemantics(find.text('İlk Denge')), isSemantics(isSelected: true));
      handle.dispose();
    });

    testWidgets('misafir: bölümleri görür ama seçemez; Başlat yok, hazır ol akışı', (tester) async {
      await open(tester);
      await connect(tester, 'welcome_guest_b');
      await tester.enterText(find.byKey(const Key('mp-code-field')), roomCodeOf('room_joined_b'));
      await tapKey(tester, 'mp-join-button');
      await reply(tester, 'room_joined_b');
      await advance(tester, const Duration(milliseconds: 100));
      expect(find.byKey(const Key('mp-level-option-level-01')), findsNothing);
      expect(find.byKey(const Key('mp-level-view-level-02')), findsOneWidget);
      final sentBefore = t().sentJson.length;
      await tapKey(tester, 'mp-level-view-level-02');
      expect(t().sentJson.skip(sentBefore).where((m) => m['type'] == 'select_level'), isEmpty);
      expect(find.byKey(const Key('mp-start-button')), findsNothing);
      expect(textOf(tester, 'mp-start-hint'), 'Hazır olmak için önce telefonunu kalibre et.');
      await tapKey(tester, 'mp-calibrate-button');
      await advance(tester, const Duration(milliseconds: 1300));
      expect(textOf(tester, 'mp-start-hint'), 'Hazır olunca oyunu ev sahibi başlatır.');
      await tapKey(tester, 'mp-ready-button');
      expect(t().lastSent['type'], 'set_ready');
      await reply(tester, 'room_state_response_set_ready_guest_b');
      expect(find.text('Hazır Değilim'), findsOneWidget);
      expect(textOf(tester, 'mp-status-y'), 'Hazır');
      expect(textOf(tester, 'mp-start-hint'), 'Ev sahibinin oyunu başlatması bekleniyor.');
    });
  });

  group('bildirimler', () {
    testWidgets('regresyon: önceki odanın "Bağlantı yeniden kuruldu." bildirimi ayrılınca kalkar, yeni odada görünmez', (tester) async {
      await open(tester);
      await connect(tester, 'welcome_guest_b');
      await tester.enterText(find.byKey(const Key('mp-code-field')), roomCodeOf('room_joined_b'));
      await tapKey(tester, 'mp-join-button');
      await reply(tester, 'room_joined_b');
      t().serverClose();
      await advance(tester, const Duration(milliseconds: 40));
      t().open();
      await serve(tester, 'welcome_guest_b_resume2');
      await reply(tester, 'room_resumed_lobby');
      await advance(tester, const Duration(milliseconds: 100));
      final notice = find.byKey(const Key('mp-notice'));
      expect(find.descendant(of: notice, matching: find.text('Bağlantı yeniden kuruldu.')), findsOneWidget);
      expect(find.descendant(of: notice, matching: find.byIcon(Icons.check_circle_outline_rounded)), findsOneWidget);

      await tapKey(tester, 'mp-leave-button');
      expect(find.text('Bağlantı yeniden kuruldu.'), findsNothing, reason: 'bilinçli ayrılma');
      await reply(tester, 'room_left_guest_after_resume');
      await advance(tester, const Duration(milliseconds: 100));
      expect(find.byKey(const Key('mp-create-button')), findsOneWidget);
      expect(find.text('Bağlantı yeniden kuruldu.'), findsNothing);

      await tapKey(tester, 'mp-create-button');
      await reply(tester, 'room_created_after_resume_leave');
      await advance(tester, const Duration(milliseconds: 100));
      expect(textOf(tester, 'mp-room-code'), roomCodeOf('room_created_after_resume_leave'));
      expect(find.byKey(const Key('mp-notice')), findsNothing);
    });

    testWidgets('güncel uyarı simgesiyle görünür ve kullanıcı kapatabilir', (tester) async {
      await open(tester);
      await connect(tester, 'welcome_guest_c4');
      await tester.enterText(find.byKey(const Key('mp-code-field')), roomCodeOf('room_joined_c4'));
      await tapKey(tester, 'mp-join-button');
      await reply(tester, 'room_joined_c4');
      t().serverClose();
      await advance(tester, const Duration(milliseconds: 40));
      t().open();
      await serve(tester, 'welcome_guest_c4_resume');
      await reply(tester, 'error_resume_failed_expired');
      await advance(tester, const Duration(milliseconds: 200));
      final notice = find.byKey(const Key('mp-notice'));
      expect(find.descendant(of: notice, matching: find.textContaining('Yeniden bağlanma süresi doldu.')), findsOneWidget);
      expect(find.descendant(of: notice, matching: find.byIcon(Icons.warning_amber_rounded)), findsOneWidget);
      await advance(tester, const Duration(seconds: 3));
      expect(notice, findsOneWidget, reason: 'kendiliğinden kaybolmaz');
      await tester.tap(find.descendant(of: notice, matching: find.byTooltip('Kapat')));
      await tester.pump();
      expect(notice, findsNothing);
    });
  });

  /// Opaklığı 0 olan bir atanın altındaki metin ekranda görünmez.
  bool invisible(RenderObject o) {
    for (RenderObject? n = o.parent; n != null; n = n.parent) {
      if (n is RenderOpacity && n.opacity == 0) return true;
    }
    return false;
  }

  // Küçük ekran ve büyütülmüş metin: taşma yok, metin yatayda ekran içinde,
  // ana eylemler kaydırılarak erişilebilir ve dokunulabilir.
  for (final scale in const [1.0, 1.3, 2.0]) {
    testWidgets('320×568 dp, metin ×$scale: bağlantı ve bekleme odası', (tester) async {
      const size = Size(320, 568);
      await open(tester, size: size, textScale: scale,
          book: ServerAddressBook(deviceKind: DeviceKind.physical, configuredAddress: ''));

      void checkTexts(String where) {
        expect(tester.takeException(), isNull, reason: where);
        for (final p in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
          if (invisible(p)) continue; // ör. oda kodu hücrelerinin üstündeki görünmez metin alanı
          final r = MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
          final text = p.text.toPlainText();
          expect(r.left, greaterThanOrEqualTo(-0.5), reason: '$where: "$text" sola taştı');
          expect(r.right, lessThanOrEqualTo(size.width + 0.5), reason: '$where: "$text" sağa taştı');
          // Tek satırda üç noktayla kısalmak üzere tasarlanmış metinler (uygulama çubuğu başlığı,
          // alan etiketi, adres özeti) hariç: satır kaydırabilen hiçbir metin kesilmemeli.
          if (p.maxLines == null && p.softWrap && p.overflow == TextOverflow.clip) {
            expect(p.didExceedMaxLines, isFalse, reason: '$where: "$text" kesildi');
          }
        }
      }

      Future<void> reachable(String key) async {
        await Scrollable.ensureVisible(tester.element(find.byKey(Key(key))), alignment: 0.5);
        await tester.pump();
        expect(find.byKey(Key(key)).hitTestable(), findsOneWidget, reason: '$key dokunulabilir');
        checkTexts(key);
      }

      checkTexts('bağlanıyor (kendiliğinden)');
      await tapKey(tester, 'mp-server-toggle');
      checkTexts('sunucu ayarları açık');
      await fail(tester, const SocketException('Connection refused'));
      checkTexts('bağlantı hatası');
      await connect(tester, 'welcome_host_b');
      checkTexts('bağlı');
      for (final key in ['mp-create-button', 'mp-code-field', 'mp-join-button', 'mp-server-toggle', 'mp-server-apply']) {
        await reachable(key);
      }

      await tapKey(tester, 'mp-create-button');
      await reply(tester, 'room_created_b');
      await serve(tester, 'room_state_event_guest_joined_b');
      await advance(tester, const Duration(milliseconds: 100));
      checkTexts('bekleme odası');
      for (final key in [
        'mp-copy-code',
        'mp-player-y',
        'mp-level-option-level-01',
        'mp-calibrate-button',
        'mp-ready-button',
        'mp-start-button',
        'mp-leave-button',
      ]) {
        await reachable(key);
      }
    });
  }

  // Aşama 8.5: release bağlantı ekranı (canlı sunucu, uzun Türkçe hata mesajları) en küçük
  // ekranda ve en büyük metinde taşmaz; eylemler dokunulabilir.
  testWidgets('release, 320×568 dp, metin ×2.0: bağlanıyor, hata mesajları ve bağlı durum taşmaz', (tester) async {
    const size = Size(320, 568);
    await open(tester, size: size, textScale: 2.0, book: releaseBook());

    void checkTexts(String where) {
      expect(tester.takeException(), isNull, reason: where);
      for (final p in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
        if (invisible(p)) continue;
        final r = MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
        final text = p.text.toPlainText();
        expect(r.left, greaterThanOrEqualTo(-0.5), reason: '$where: "$text" sola taştı');
        expect(r.right, lessThanOrEqualTo(size.width + 0.5), reason: '$where: "$text" sağa taştı');
        if (p.maxLines == null && p.softWrap && p.overflow == TextOverflow.clip) {
          expect(p.didExceedMaxLines, isFalse, reason: '$where: "$text" kesildi');
        }
      }
    }

    checkTexts('bağlanıyor');
    for (final (label, error) in <(String, Object)>[
      ('internet yok', const SocketException("Failed host lookup: 'denge.melihugur.com'")),
      ('sunucuya ulaşılamıyor', const SocketException('Connection refused', osError: OSError('Connection refused', 111))),
      ('TLS', const HandshakeException('CERTIFICATE_VERIFY_FAILED')),
    ]) {
      await fail(tester, error);
      checkTexts(label);
      await Scrollable.ensureVisible(tester.element(find.byKey(const Key('mp-connect-button'))), alignment: 0.5);
      await tester.pump();
      expect(find.byKey(const Key('mp-connect-button')).hitTestable(), findsOneWidget, reason: '$label: Tekrar Dene');
      await tapKey(tester, 'mp-connect-button');
    }
    t().open();
    await serve(tester, 'welcome_host_b');
    await send(tester, fx.withRequestId('level_list', t().lastRequestId));
    checkTexts('bağlı');
  });
}
