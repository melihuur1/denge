import 'package:denge/design/denge_logo.dart';
import 'package:denge/design/denge_theme.dart';
import 'package:denge/main.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/screens/home_screen.dart';
import 'package:denge/screens/multiplayer_screen.dart';
import 'package:denge/screens/tilt_playground_screen.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_accelerometer_source.dart';
import '../support/fake_timers.dart';
import '../support/fake_transport.dart';

// Aşama 4.0: ana menü (tasarım sistemi + gezinme + küçük ekran/büyük metin).
void main() {
  late FakeAccelerometerSource source;
  late FakeClock clock;
  late FakeConnector connector;
  late FakeTimers timers;
  late int controllersCreated;

  setUp(() {
    source = FakeAccelerometerSource();
    clock = FakeClock();
    connector = FakeConnector();
    timers = FakeTimers();
    controllersCreated = 0;
  });

  MultiplayerController createController() {
    controllersCreated++;
    return MultiplayerController(connector: connector.call, timerFactory: timers.call);
  }

  void setView(WidgetTester tester, Size size) {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  /// Ana menü gerçek uygulama temasıyla; metin ölçeği MediaQuery ile verilir.
  Future<void> pumpHome(WidgetTester tester,
      {Size size = const Size(412, 915), double textScale = 1, bool? showDeveloperTools}) async {
    setView(tester, size);
    await tester.pumpWidget(MaterialApp(
      theme: DengeTheme.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: showDeveloperTools == null
          ? HomeScreen(source: source, clock: clock.call, createMultiplayerController: createController)
          : HomeScreen(
              source: source,
              clock: clock.call,
              createMultiplayerController: createController,
              showDeveloperTools: showDeveloperTools,
            ),
    ));
  }

  Future<void> frames(WidgetTester tester, int n) async {
    for (var i = 0; i < n; i++) {
      clock.advance(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  final home = find.byKey(const Key('home-screen'));
  final play = find.byKey(const Key('home-open-multiplayer'));
  final dev = find.byKey(const Key('home-open-playground'));

  testWidgets('içerik ve hiyerarşi: logo, slogan, tek ana eylem Oyna, Nasıl Oynanır, ikincil geliştirici erişimi', (tester) async {
    await pumpHome(tester);
    expect(find.byType(DengeLogoMark), findsOneWidget);
    expect(find.byType(DengeWordmark), findsOneWidget);
    expect(find.text('DENGE'), findsOneWidget);
    expect(find.text('İki telefon. Tek oyun.'), findsOneWidget);
    expect(find.descendant(of: play, matching: find.text('Oyna')), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is FilledButton), findsOneWidget, reason: 'ekranda tek ana eylem');
    expect(find.text('Nasıl Oynanır?'), findsOneWidget);

    Color titleColor(String stepKey, String title) => tester
        .renderObject<RenderParagraph>(find.descendant(of: find.byKey(Key(stepKey)), matching: find.text(title)))
        .text
        .style!
        .color!;
    expect(titleColor('home-howto-x', 'X oyuncusu'), DengeColors.playerX);
    expect(titleColor('home-howto-y', 'Y oyuncusu'), DengeColors.playerY);
    expect(titleColor('home-howto-goal', 'Birlikte'), DengeColors.goal);
    expect(find.textContaining('sağa veya sola eğ; top yatay eksende'), findsOneWidget);
    expect(find.textContaining('öne veya arkaya eğ; top dikey eksende'), findsOneWidget);
    expect(find.textContaining('yeşil hedefe'), findsOneWidget);

    expect(find.text('GELİŞTİRİCİ ARAÇLARI'), findsOneWidget);
    expect(find.descendant(of: dev, matching: find.text('Yerel kontrol prototipi')), findsOneWidget);

    // Dikey sıra: kimlik → ana eylem → anlatım → ikincil erişim.
    double top(Finder f) => tester.getRect(f).top;
    expect(top(find.byType(DengeLogoMark)), lessThan(top(find.byType(DengeWordmark))));
    expect(top(find.byKey(const Key('home-slogan'))), lessThan(top(play)));
    expect(top(play), lessThan(top(find.byKey(const Key('home-how-to-play')))));
    expect(top(find.byKey(const Key('home-how-to-play'))), lessThan(top(dev)));
    // Ana eylem daha belirgin: vurgu zemini ve daha büyük etiket; geliştirici
    // erişimi vurgusuz yüzeyde. (Test yazı tipi her harfi 1 em genişliğinde
    // çizdiği için yükseklik karşılaştırması anlamlı değildir.)
    Material materialOf(Finder f) =>
        tester.widget<Material>(find.descendant(of: f, matching: find.byType(Material)).first);
    expect(materialOf(play).color, DengeColors.goal);
    expect(materialOf(dev).color, DengeColors.surfaceLow);
    double fontSize(Finder f) => tester.renderObject<RenderParagraph>(f).text.style!.fontSize!;
    expect(fontSize(find.text('Oyna')), greaterThan(fontSize(find.text('Yerel kontrol prototipi'))));
    expect(source.activeListeners, 0, reason: 'menü sensör aboneliği açmaz');
  });

  testWidgets('uygulama ana menüyle ve ortak temayla açılır', (tester) async {
    setView(tester, const Size(412, 915));
    await tester.pumpWidget(DengeApp(source: source, clock: clock.call, createMultiplayerController: createController));
    expect(home, findsOneWidget);
    final theme = Theme.of(tester.element(home));
    expect(theme.scaffoldBackgroundColor, DengeColors.background);
    expect(theme.colorScheme.primary, DengeColors.goal);
    expect(controllersCreated, 0, reason: 'multiplayer kontrolcüsü yalnızca Oyna ile oluşur');
  });

  testWidgets('Oyna mevcut multiplayer akışını açar; çift dokunuş tek rota açar; geri dönülünce menü', (tester) async {
    setView(tester, const Size(412, 915));
    await tester.pumpWidget(DengeApp(source: source, clock: clock.call, createMultiplayerController: createController));
    await tester.tap(play);
    await tester.tap(play); // ilk dokunuşun rotası açılmadan ikinci dokunuş
    await frames(tester, 20);
    expect(controllersCreated, 1, reason: 'tek rota, tek kontrolcü');
    expect(find.byType(MultiplayerScreen, skipOffstage: false), findsOneWidget);
    expect(find.byKey(const Key('mp-connection-card')), findsOneWidget, reason: 'bağlantı ekranı');
    // Aşama 8.5: bağlantı ekranı açılınca sunucuya kendiliğinden bağlanılır (tek bağlantı).
    expect(connector.created, hasLength(1), reason: 'çift dokunuşta da tek bağlantı');
    expect(source.activeListeners, 0);

    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await frames(tester, 20);
    expect(home, findsOneWidget);
    expect(connector.last.closed, isTrue, reason: 'rotadan çıkış bağlantıyı kapatır');
    expect(find.byType(MultiplayerScreen, skipOffstage: false), findsNothing);
    expect(timers.activeCount, 0);

    await tester.tap(play);
    await frames(tester, 20);
    expect(controllersCreated, 2, reason: 'geri dönüşten sonra yeniden açılabilir');
  });

  testWidgets('geliştirici erişimi yerel kontrol prototipini açar (320×568); çıkınca sensör aboneliği kapanır', (tester) async {
    setView(tester, const Size(320, 568));
    await tester.pumpWidget(DengeApp(source: source, clock: clock.call, createMultiplayerController: createController));
    await tester.ensureVisible(dev);
    await tester.pump();
    await tester.tap(dev);
    await frames(tester, 20);
    expect(find.byType(TiltPlaygroundScreen), findsOneWidget);
    expect(source.activeListeners, 1);
    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await frames(tester, 20);
    expect(home, findsOneWidget);
    expect(source.activeListeners, 0);
    expect(controllersCreated, 0);
  });

  testWidgets('erişilebilirlik: buton/başlık semantiği, etiketli logo; dokunma hedefi ve metin kontrastı yönergeleri', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpHome(tester);
    expect(tester.getSemantics(find.bySemanticsLabel('Oyna')),
        isSemantics(label: 'Oyna', isButton: true, hasTapAction: true, isEnabled: true));
    expect(tester.getSemantics(find.bySemanticsLabel(RegExp('^Yerel kontrol prototipi'))),
        isSemantics(isButton: true, hasTapAction: true));
    expect(find.bySemanticsLabel('Denge logosu'), findsOneWidget);
    expect(tester.getSemantics(find.bySemanticsLabel('Denge')), isSemantics(isHeader: true));
    expect(tester.getSemantics(find.bySemanticsLabel('Nasıl Oynanır?')), isSemantics(isHeader: true));
    // Adım kartı tek düğüm olarak okunur (başlık + açıklama).
    expect(find.bySemanticsLabel(RegExp(r'^X oyuncusu\nTelefonunu sağa veya sola eğ')), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    handle.dispose();
  });

  // Küçük ekranlar ve büyütülmüş metin: taşma yok, metin kesilmez, metinler
  // yatayda ekran içinde, Oyna kaydırmadan görünür ve tüm içerik kaydırmayla
  // erişilebilir.
  for (final size in const [Size(320, 568), Size(360, 640), Size(412, 915)]) {
    for (final scale in const [1.0, 1.3, 2.0]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} dp, metin ×$scale', (tester) async {
        await pumpHome(tester, size: size, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(MediaQuery.textScalerOf(tester.element(home)).scale(10), closeTo(10 * scale, 1e-9));

        void checkTexts() {
          for (final p in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
            final r = MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
            expect(r.left, greaterThanOrEqualTo(-0.5), reason: '"${p.text.toPlainText()}" sola taştı');
            expect(r.right, lessThanOrEqualTo(size.width + 0.5), reason: '"${p.text.toPlainText()}" sağa taştı');
            expect(p.didExceedMaxLines, isFalse, reason: '"${p.text.toPlainText()}" kesildi');
          }
        }

        checkTexts();
        final playRect = tester.getRect(play);
        expect(playRect.bottom, lessThanOrEqualTo(size.height), reason: 'Oyna ilk ekranda');
        expect(playRect.height, greaterThanOrEqualTo(64));
        expect(playRect.width, greaterThanOrEqualTo(size.width - 2 * DengeSpacing.lg - 0.5));

        await tester.ensureVisible(dev);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final devRect = tester.getRect(dev);
        expect(devRect.top, greaterThanOrEqualTo(0));
        expect(devRect.bottom, lessThanOrEqualTo(size.height + 0.5), reason: 'geliştirici erişimi kaydırmayla görünür');
        checkTexts();
        expect(dev.hitTestable(), findsOneWidget, reason: 'büyük metinde de dokunulabilir');
        await tester.ensureVisible(play);
        await tester.pump();
        expect(play.hitTestable(), findsOneWidget);
      });
    }
  }

  // Aşama 5.0: geliştirici araçları release derlemede varsayılan olarak gizli.
  group('geliştirici araçları', () {
    test('varsayılan: debug/profile derlemede görünür, release derlemede gizli', () {
      // Testler debug kipinde çalışır; release'te kReleaseMode true olur ve
      // (DENGE_DEV_TOOLS tanımlanmadıkça) bölüm gizlenir.
      expect(kShowDeveloperTools, !kReleaseMode || const bool.fromEnvironment('DENGE_DEV_TOOLS'));
      expect(kShowDeveloperTools, isTrue, reason: 'debug test ortamı');
      expect(
        HomeScreen(source: FakeAccelerometerSource(), createMultiplayerController: _unusedFactory).showDeveloperTools,
        kShowDeveloperTools,
        reason: 'parametre verilmezse derleme kipine göre',
      );
    });

    testWidgets('gizliyken bölüm ve prototip erişimi yok; menünün geri kalanı aynı', (tester) async {
      await pumpHome(tester, showDeveloperTools: false);
      expect(find.text('GELİŞTİRİCİ ARAÇLARI'), findsNothing);
      expect(dev, findsNothing);
      expect(find.text('Yerel kontrol prototipi'), findsNothing);
      expect(find.byType(DengeLogoMark), findsOneWidget);
      expect(play, findsOneWidget);
      expect(find.byKey(const Key('home-how-to-play')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('gizliyken 320×568 dp ve metin ×2,0: taşma yok, Oyna ilk ekranda', (tester) async {
      await pumpHome(tester, size: const Size(320, 568), textScale: 2, showDeveloperTools: false);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(play).bottom, lessThanOrEqualTo(568));
      await tester.ensureVisible(find.byKey(const Key('home-howto-goal')));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('açıkça istenince görünür (ör. --dart-define=DENGE_DEV_TOOLS=true)', (tester) async {
      await pumpHome(tester, showDeveloperTools: true);
      expect(find.text('GELİŞTİRİCİ ARAÇLARI'), findsOneWidget);
      expect(dev, findsOneWidget);
    });
  });
}

MultiplayerController _unusedFactory() => throw StateError('kullanılmaz');
