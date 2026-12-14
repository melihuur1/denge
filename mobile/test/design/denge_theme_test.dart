import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:denge/design/denge_components.dart';
import 'package:denge/design/denge_logo.dart';
import 'package:denge/design/denge_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// WCAG kontrast oranı.
double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Widget host(Widget child) => MaterialApp(
      theme: DengeTheme.dark(),
      home: Scaffold(body: Padding(padding: const EdgeInsets.all(20), child: child)),
    );

void main() {
  group('renk belirteçleri ve tema', () {
    test('palet tasarım yönüyle birebir', () {
      expect(DengeColors.background, const Color(0xFF0B1224));
      expect(DengeColors.playerX, const Color(0xFF36D9F5));
      expect(DengeColors.playerY, const Color(0xFFFFB85C));
      expect(DengeColors.goal, const Color(0xFF43D9A0));
    });

    test('tema: koyu lacivert zemin; ana eylem yeşil, X camgöbeği, Y turuncu', () {
      final t = DengeTheme.dark();
      expect(t.useMaterial3, isTrue);
      expect(t.brightness, Brightness.dark);
      expect(t.scaffoldBackgroundColor, DengeColors.background);
      expect(t.colorScheme.surface, DengeColors.background);
      expect(t.colorScheme.primary, DengeColors.goal);
      expect(t.colorScheme.onPrimary, DengeColors.onAccent);
      expect(t.colorScheme.secondary, DengeColors.playerX);
      expect(t.colorScheme.tertiary, DengeColors.playerY);
      expect(t.colorScheme.surfaceContainer, DengeColors.surface);
    });

    test('okunabilirlik: metin ve vurgu renkleri zemin ve kart yüzeylerinde ≥ 4,5:1; vurgu üstü metin ≥ 4,5:1', () {
      const surfaces = {
        'zemin': DengeColors.background,
        'en alçak': DengeColors.surfaceLowest,
        'alçak': DengeColors.surfaceLow,
        'kart': DengeColors.surface,
        'yüksek': DengeColors.surfaceHigh,
      };
      const inks = {
        'birincil metin': DengeColors.textPrimary,
        'ikincil metin': DengeColors.textSecondary,
        'soluk metin': DengeColors.textMuted,
        'X': DengeColors.playerX,
        'Y': DengeColors.playerY,
        'hedef': DengeColors.goal,
        'hata': DengeColors.danger,
      };
      for (final s in surfaces.entries) {
        for (final i in inks.entries) {
          final r = contrast(i.value, s.value);
          expect(r, greaterThanOrEqualTo(4.5), reason: '${i.key} / ${s.key}: ${r.toStringAsFixed(2)}');
        }
      }
      for (final accent in [DengeColors.goal, DengeColors.playerX, DengeColors.playerY, DengeColors.danger]) {
        expect(contrast(DengeColors.onAccent, accent), greaterThanOrEqualTo(4.5));
      }
    });

    test('tipografi hiyerarşisi: başlıktan gövdeye azalan boyut, kalın başlıklar, okunur gövde', () {
      final tt = DengeTheme.dark().textTheme;
      final ladder = [tt.headlineSmall!, tt.titleLarge!, tt.titleMedium!, tt.bodyMedium!, tt.bodySmall!];
      for (var i = 0; i + 1 < ladder.length; i++) {
        expect(ladder[i].fontSize!, greaterThan(ladder[i + 1].fontSize!), reason: 'basamak $i');
      }
      expect(tt.headlineSmall!.fontWeight, FontWeight.w800);
      expect(tt.titleLarge!.fontWeight, FontWeight.w700);
      expect(tt.bodyMedium!.fontWeight, FontWeight.w400);
      expect(tt.bodyLarge!.fontSize, 16);
      expect(tt.bodyMedium!.fontSize, 14);
      for (final body in [tt.bodyLarge!, tt.bodyMedium!, tt.bodySmall!]) {
        expect(body.height, greaterThanOrEqualTo(1.4));
      }
      expect(tt.bodyMedium!.color, DengeColors.textPrimary);
      expect(tt.headlineSmall!.color, DengeColors.textPrimary);
      expect(tt.bodySmall!.color, DengeColors.textSecondary, reason: 'yardımcı metin ikincil renkte');
    });
  });

  group('bileşenler', () {
    testWidgets('DengePrimaryButton: tam genişlik, ≥ 64 dp, yeşil zemin + lacivert etiket; onPressed yoksa devre dışı', (tester) async {
      var taps = 0;
      await tester.pumpWidget(host(Column(children: [
        DengePrimaryButton(key: const Key('on'), label: 'Oyna', icon: Icons.play_arrow_rounded, onPressed: () => taps++),
        const SizedBox(height: 12),
        const DengePrimaryButton(key: Key('off'), label: 'Kapalı', onPressed: null),
      ])));
      final rect = tester.getRect(find.byKey(const Key('on')));
      expect(rect.width, 800 - 40, reason: 'tam genişlik');
      expect(rect.height, greaterThanOrEqualTo(64));
      Material material(String key) => tester.widget<Material>(
          find.descendant(of: find.byKey(Key(key)), matching: find.byType(Material)).first);
      expect(material('on').color, DengeColors.goal);
      expect(material('off').color, DengeColors.surfaceHighest);
      final label = tester.renderObject<RenderParagraph>(find.text('Oyna'));
      expect(label.text.style?.color, DengeColors.onAccent);
      expect(label.text.style?.fontWeight, FontWeight.w900);
      await tester.tap(find.byKey(const Key('on')));
      await tester.tap(find.byKey(const Key('off')));
      expect(taps, 1);
    });

    testWidgets('DengeCard: onTap verilince buton semantiği ve dokunma; verilmezse buton değil', (tester) async {
      final handle = tester.ensureSemantics();
      var taps = 0;
      await tester.pumpWidget(host(Column(children: [
        DengeCard(key: const Key('tap'), onTap: () => taps++, child: const Text('Dokunulabilir kart')),
        const SizedBox(height: 12),
        const DengeCard(key: Key('static'), child: Text('Düz kart')),
      ])));
      expect(tester.getSemantics(find.text('Dokunulabilir kart')),
          isSemantics(label: 'Dokunulabilir kart', isButton: true, hasTapAction: true));
      expect(tester.getSemantics(find.text('Düz kart')), isSemantics(label: 'Düz kart', isButton: false));
      final material = tester.widget<Material>(
          find.descendant(of: find.byKey(const Key('static')), matching: find.byType(Material)));
      expect(material.color, DengeColors.surface);
      await tester.tap(find.byKey(const Key('tap')));
      expect(taps, 1);
      handle.dispose();
    });

    testWidgets('logo işareti: X ekseni camgöbeği, Y ekseni turuncu, ortada top, köşede yeşil hedef', (tester) async {
      const side = 200;
      final recorder = ui.PictureRecorder();
      const DengeLogoPainter().paint(Canvas(recorder), const Size.square(200));
      final picture = recorder.endRecording();
      final bytes = (await tester.runAsync(() async {
        final image = await picture.toImage(side, side);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data;
      }))!;
      Color at(double x, double y) {
        final i = ((y * side).round() * side + (x * side).round()) * 4;
        return Color.fromARGB(bytes.getUint8(i + 3), bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2));
      }

      void same(Color actual, Color expected, String what) {
        final d = [
          (actual.r - expected.r).abs(),
          (actual.g - expected.g).abs(),
          (actual.b - expected.b).abs(),
        ].reduce(math.max);
        expect(d, lessThan(0.02), reason: '$what: $actual ≠ $expected');
      }

      same(at(0.5, 0.5), DengeColors.textPrimary, 'top');
      same(at(0.29, 0.5), DengeColors.playerX, 'yatay (X) eksen');
      same(at(0.71, 0.5), DengeColors.playerX, 'yatay (X) eksen');
      same(at(0.5, 0.29), DengeColors.playerY, 'dikey (Y) eksen');
      same(at(0.5, 0.71), DengeColors.playerY, 'dikey (Y) eksen');
      same(at(0.83, 0.235), DengeColors.goal, 'hedef halkası');
      same(at(0.18, 0.82), DengeColors.surface, 'alan zemini');
      same(at(0.0275, 0.5), DengeColors.textPrimary, 'çerçeve');
      picture.dispose();
    });

    testWidgets('yazı markası: sistem metin ölçeğiyle büyümez, dar alanda taşmadan küçülür; "Denge" başlığı olarak duyurulur', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(MaterialApp(
        theme: DengeTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const Scaffold(
          body: Center(child: SizedBox(width: 120, child: DengeWordmark(fontSize: 44))),
        ),
      ));
      expect(tester.takeException(), isNull);
      final text = tester.getRect(find.text('DENGE'));
      expect(text.width, lessThanOrEqualTo(120.5));
      expect(text.height, lessThanOrEqualTo(44.5), reason: 'metin ölçeği uygulanmadı');
      expect(tester.getSemantics(find.byType(DengeWordmark)), isSemantics(label: 'Denge', isHeader: true));
      handle.dispose();
    });
  });
}
