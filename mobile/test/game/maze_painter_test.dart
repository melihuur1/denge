import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:denge/game/multiplayer/maze_painter.dart';
import 'package:denge/network/server_message.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/server_fixtures.dart';

void main() {
  final fx = ServerFixtures.load();
  final start = (parseServerMessage(fx.raw('game_started_response')).message! as GameStartedMessage).start;
  final level = start.level;
  final raw = fx.payload('game_started_response')['level']! as Map<String, Object?>;

  test('yerleşim sunucunun bölüm geometrisinden ölçeklenir (kare alan)', () {
    final layout = MazeLayout(level, start.physics.ballRadius, const Size(640, 640));
    expect(layout.scale, 2);
    expect(layout.field, const Rect.fromLTWH(0, 0, 640, 640));
    final walls = raw['walls']! as List;
    expect(layout.walls, hasLength(walls.length));
    for (var i = 0; i < walls.length; i++) {
      final w = walls[i] as Map;
      expect(
        layout.walls[i],
        Rect.fromLTWH((w['x'] as num) * 2.0, (w['y'] as num) * 2.0,
            (w['width'] as num) * 2.0, (w['height'] as num) * 2.0),
      );
    }
    final holes = raw['holes']! as List;
    expect(layout.holes, hasLength(holes.length));
    final h0 = holes.first as Map;
    expect(layout.holes.first.$1, Offset((h0['x'] as num) * 2.0, (h0['y'] as num) * 2.0));
    expect(layout.holes.first.$2, (h0['radius'] as num) * 2.0);
    final goal = raw['goal']! as Map;
    expect(layout.goal.$2, (goal['radius'] as num) * 2.0);
    expect(layout.ballRadiusPx, 32, reason: 'yarıçap sunucu fiziğinden (16)');
  });

  test('dikdörtgen tuvalde en-boy oranı korunur ve alan ortalanır', () {
    final layout = MazeLayout(level, 16, const Size(400, 300));
    expect(layout.scale, 300 / 320);
    expect(layout.field, const Rect.fromLTWH(50, 0, 300, 300));
    expect(layout.point(160, 160), const Offset(200, 150));
  });

  test('çizim verilen top konumunu kullanır; konum yoksa başlangıç noktası', () {
    Offset? position = const Offset(100.5, 40.25);
    final painter = MazePainter(
      level: level,
      ballRadius: 16,
      ballPosition: () => position,
      active: () => true,
    );
    void paintOnce() {
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size(320, 320));
      recorder.endRecording().dispose();
    }

    paintOnce();
    expect(painter.lastDrawnBall, const Offset(100.5, 40.25));
    position = null;
    paintOnce();
    expect(painter.lastDrawnBall, Offset(level.spawn.x, level.spawn.y));
  });

  // Aşama 4.2: görsel katmanlar çarpışma sınırlarını yanıltmaz.
  group('Aşama 4.2 çizim', () {
    test('çerçeve payı (inset): alan payın içinde, ölçek payı düşerek hesaplanır', () {
      final layout = MazeLayout(level, 16, const Size(332, 332), inset: 6);
      expect(layout.scale, 1);
      expect(layout.field, const Rect.fromLTWH(6, 6, 320, 320));
      expect(layout.point(0, 0), const Offset(6, 6));
      expect(layout.ballRadiusPx, 16);
    });

    /// 332×332 tuvale (ölçek 1, pay 6) çizip RGBA pikselleri döndürür.
    Future<(int Function(int, int), Color Function(int, int))> render(WidgetTester tester, CustomPainter painter) async {
      const side = 332;
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size.square(332));
      final picture = recorder.endRecording();
      final data = (await tester.runAsync(() async {
        final image = await picture.toImage(side, side);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return bytes;
      }))!;
      picture.dispose();
      int alpha(int x, int y) => data.getUint8((y * side + x) * 4 + 3);
      Color at(int x, int y) {
        final i = (y * side + x) * 4;
        return Color.fromARGB(data.getUint8(i + 3), data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
      }

      return (alpha, at);
    }

    double lum(Color c) => c.computeLuminance();

    testWidgets('duvarlar, delikler ve hedef yalnızca kendi sunucu sınırlarının içine çizilir', (tester) async {
      const inset = 6.0;
      final layout = MazeLayout(level, 16, const Size(332, 332), inset: inset);
      final (_, at) = await render(tester, MazeBoardPainter(level: level, ballRadius: 16, inset: inset));
      final floorLum = lum(MazeColors.floor);
      final edgeLum = lum(MazeColors.wallEdge);
      final threshold = (floorLum + edgeLum) / 2;

      bool occupied(Offset p, {double margin = 2}) =>
          layout.walls.any((w) => w.inflate(margin).contains(p)) ||
          layout.holes.any((h) => (p - h.$1).distance <= h.$2 + margin) ||
          (p - layout.goal.$1).distance <= layout.goal.$2 + margin ||
          !layout.field.deflate(margin).contains(p);

      var checkedOutside = 0;
      for (final w in layout.walls) {
        final c = w.center;
        expect(lum(at(c.dx.floor(), c.dy.floor())), greaterThan(threshold), reason: 'duvar içi: $w');
        // Sol ve üst kenarın 2 px dışı zemin olmalı (görsel efekt sınırın dışına taşmaz).
        for (final p in [Offset(w.left - 2, c.dy), Offset(c.dx, w.top - 2), Offset(w.right + 2, c.dy), Offset(c.dx, w.bottom + 2)]) {
          final probe = p;
          if (occupied(probe, margin: 1)) continue;
          checkedOutside++;
          expect(lum(at(probe.dx.floor(), probe.dy.floor())), lessThan(threshold), reason: 'duvar dışı $probe ($w)');
        }
      }
      expect(checkedOutside, greaterThan(4), reason: 'yeterli sınır örneği');

      for (final (center, r) in layout.holes) {
        final pit = at(center.dx.floor(), center.dy.floor());
        expect(lum(pit), lessThan(0.01), reason: 'delik merkezi koyu çukur');
        final rim = at((center.dx + r - 1.2).floor(), center.dy.floor());
        expect(rim.r, greaterThan(rim.g + 0.25), reason: 'delik kenarı tehlike renginde (yarıçapın içinde)');
        final outside = Offset(center.dx + r + 2, center.dy);
        if (!occupied(outside, margin: 1)) {
          final o = at(outside.dx.floor(), outside.dy.floor());
          expect(o.r, lessThan(o.b), reason: 'delik yarıçapının dışında tehlike rengi yok');
        }
      }

      final (gc, gr) = layout.goal;
      final ring = at((gc.dx + gr - 1.5).floor(), gc.dy.floor());
      expect(ring.g, greaterThan(ring.r + 0.3), reason: 'hedef halkası yeşil, yarıçapın içinde');
      final goalOut = Offset(gc.dx + gr + 2.5, gc.dy);
      if (!occupied(goalOut, margin: 1)) {
        expect(lum(at(goalOut.dx.floor(), goalOut.dy.floor())), lessThan(threshold), reason: 'hedef dışında halka yok');
      }
      final frame = at(2, 166);
      expect(frame, isSameColorAs(MazeColors.frame), reason: 'çerçeve alanın dışındaki payda');
    });

    testWidgets('top gövdesi tam yarıçapta; gölge yalnızca sağ-altta; aktif top daha parlak', (tester) async {
      MazePainter ball({required bool active}) => MazePainter(
            level: level,
            ballRadius: 16,
            inset: 6,
            ballPosition: () => const Offset(160, 160),
            active: () => active,
          );
      final (alpha, at) = await render(tester, ball(active: true));
      const c = 166; // 6 + 160
      final d = (16 - 1.5) / math.sqrt2; // sol-üst köşegende gövde içi
      final dOut = (16 + 1.5) / math.sqrt2;
      expect(alpha((c - d).floor(), (c - d).floor()), 255, reason: 'gövde kenarı içi');
      expect(alpha((c - dOut).floor(), (c - dOut).floor()), 0, reason: 'sol-üstte yarıçapın dışı boş (parlama yok)');
      final shadow = at((c + dOut).floor(), (c + dOut).floor());
      expect(shadow.a, greaterThan(0), reason: 'sağ-altta gölge');
      expect(lum(shadow), lessThan(0.05), reason: 'gölge koyu ve yarı saydam');
      final activeLum = lum(at(c, c));
      final (_, idleAt) = await render(tester, ball(active: false));
      expect(activeLum, greaterThan(lum(idleAt(c, c))), reason: 'kontroller geçerliyken top daha parlak');
    });

    test('durağan katman yalnızca girdiler değişince yeniden çizilmek ister', () {
      final a = MazeBoardPainter(level: level, ballRadius: 16, inset: 6);
      expect(a.shouldRepaint(MazeBoardPainter(level: level, ballRadius: 16, inset: 6)), isFalse);
      expect(a.shouldRepaint(MazeBoardPainter(level: level, ballRadius: 16, inset: 0)), isTrue);
    });
  });
}
