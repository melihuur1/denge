// Sunucunun `game_started` ile gönderdiği bölüm geometrisini çizer.
// Geometri Flutter'da yeniden tanımlanmaz; mantıksal alan (fieldSize) ekrana
// en-boy oranı korunarak ölçeklenir. Top yarıçapı sunucunun fizik bilgisinden
// gelir.
//
// Aşama 4.2: iki katman.
// - [MazeBoardPainter]: alan, zemin dokusu, hedef, delikler, duvarlar ve
//   çerçeve. Durağandır; yalnızca boyut/bölüm değişince yeniden çizilir (ayrı
//   RepaintBoundary içinde, ızgara önbelleğine uygun).
// - [MazePainter]: yalnızca top (ve gölgesi). Konum her karede [ballPosition]
//   ile okunur; yeniden çizim [repaint] bildiricisiyle tetiklenir (widget
//   ağacı yeniden kurulmaz).
//
// Çarpışma sınırları yanıltılmaz: duvarların derinlik efekti (iç pah, üst
// parlama) dikdörtgenin İÇİNE; delik ve hedef kenarları yarıçapın İÇİNE
// çizilir. Alan çerçevesi alanın dışındaki [MazeLayout.inset] payındadır.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import '../../multiplayer/models/round_models.dart';

/// Labirent renkleri (tasarım sisteminin lacivert tonlarıyla uyumlu).
abstract final class MazeColors {
  static const Color frame = Color(0xFF223052);
  static const Color frameHighlight = Color(0xFF3A4C78);
  static const Color floor = Color(0xFF101A33);
  static const Color texture = Color(0x12FFFFFF);
  static const Color textureDot = Color(0x24FFFFFF);
  static const Color wallFace = Color(0xFF5D71A6);
  static const Color wallEdge = Color(0xFF34446B);
  static const Color wallHighlight = Color(0xE69DB0E0);
  static const Color holePit = Color(0xFF020409);
  static const Color holePitEdge = Color(0xFF0B1226);
  static const Color holeRim = Color(0xFFFF6B7D);
  static const Color goal = Color(0xFF43D9A0);
  static const Color ballShadow = Color(0x61000000);
  static const List<Color> ballActive = [Color(0xFFFFFFFF), Color(0xFFDCE4F7), Color(0xFF8D9BC2)];
  static const List<Color> ballIdle = [Color(0xFFC9D1E3), Color(0xFF8E99B6), Color(0xFF59647F)];
}

/// Mantıksal koordinatlardan ekran koordinatlarına ölçekli yerleşim.
class MazeLayout {
  /// [inset]: alanın çevresinde çerçeve için ayrılan pay (piksel).
  MazeLayout(this.level, this.ballRadius, Size size, {this.inset = 0})
      : scale = math.max(0, size.shortestSide - 2 * inset) / level.fieldSize,
        origin = Offset(
          (size.width - size.shortestSide) / 2 + inset,
          (size.height - size.shortestSide) / 2 + inset,
        );

  final LevelGeometry level;
  final double ballRadius;
  final double inset;

  /// Ekran pikseli / oyun birimi (en-boy oranı korunur).
  final double scale;

  /// Kare alanın sol üst köşesi (dikdörtgen tuvalde ortalanır).
  final Offset origin;

  Rect get field =>
      Rect.fromLTWH(origin.dx, origin.dy, level.fieldSize * scale, level.fieldSize * scale);

  Offset point(double x, double y) => origin + Offset(x * scale, y * scale);

  List<Rect> get walls => [
        for (final w in level.walls)
          Rect.fromLTWH(origin.dx + w.x * scale, origin.dy + w.y * scale,
              w.width * scale, w.height * scale),
      ];

  List<(Offset, double)> get holes => [
        for (final h in level.holes) (point(h.x, h.y), h.radius * scale),
      ];

  (Offset, double) get goal => (point(level.goal.x, level.goal.y), level.goal.radius * scale);

  double get ballRadiusPx => ballRadius * scale;
}

/// Durağan katman: alan, doku, hedef, delikler, duvarlar ve çerçeve.
class MazeBoardPainter extends CustomPainter {
  const MazeBoardPainter({required this.level, required this.ballRadius, this.inset = 0});

  final LevelGeometry level;
  final double ballRadius;
  final double inset;

  /// Kaç kez çizildiği (yalnızca testler: her karede çizilmediğini doğrulamak için).
  @visibleForTesting
  static int debugPaintCount = 0;

  @override
  void paint(Canvas canvas, Size size) {
    debugPaintCount++;
    final layout = MazeLayout(level, ballRadius, size, inset: inset);
    final field = layout.field;
    if (field.isEmpty) return;

    // Çerçeve (alanın dışındaki payda).
    if (inset > 0) {
      final outer = RRect.fromRectAndRadius(field.inflate(inset), Radius.circular(inset + 6));
      canvas.drawRRect(outer, Paint()..color = MazeColors.frame);
      canvas.drawRRect(
        outer.deflate(0.75),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = MazeColors.frameHighlight,
      );
    }

    // Zemin ve hafif geometrik doku (her 20 birimde ince çizgi, kesişimlerde nokta).
    canvas.drawRect(field, Paint()..color = MazeColors.floor);
    canvas.save();
    canvas.clipRect(field);
    // Tüm çizgiler tek yol, tüm noktalar tek çağrı (az çizim komutu).
    final cell = level.fieldSize / 16;
    final grid = Path();
    for (var u = cell; u < level.fieldSize - 0.01; u += cell) {
      final p = u * layout.scale;
      grid
        ..moveTo(field.left + p, field.top)
        ..lineTo(field.left + p, field.bottom)
        ..moveTo(field.left, field.top + p)
        ..lineTo(field.right, field.top + p);
    }
    canvas.drawPath(
      grid,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = MazeColors.texture,
    );
    final dots = <Offset>[
      for (var u = cell * 2; u < level.fieldSize - 0.01; u += cell * 2)
        for (var v = cell * 2; v < level.fieldSize - 0.01; v += cell * 2) layout.point(u, v),
    ];
    canvas.drawPoints(
      ui.PointMode.points,
      dots,
      Paint()
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2 * math.max(1.0, layout.scale * 0.6)
        ..color = MazeColors.textureDot,
    );
    canvas.restore();

    _paintGoal(canvas, layout);
    for (final (center, radius) in layout.holes) {
      _paintHole(canvas, center, radius);
    }
    _paintWalls(canvas, layout.walls);
  }

  /// Hedef: yeşil halka (yarıçapın içinde), iç halka ve merkez noktası.
  void _paintGoal(Canvas canvas, MazeLayout layout) {
    final (c, r) = layout.goal;
    if (r <= 0) return;
    final ring = math.max(2.0, r * 0.14);
    canvas.drawCircle(c, r, Paint()..color = MazeColors.goal.withValues(alpha: 0.16));
    canvas.drawCircle(
      c,
      r - ring / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ring
        ..color = MazeColors.goal,
    );
    canvas.drawCircle(
      c,
      r * 0.6,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, ring * 0.55)
        ..color = MazeColors.goal.withValues(alpha: 0.5),
    );
    canvas.drawCircle(c, r * 0.2, Paint()..color = MazeColors.goal);
  }

  /// Delik: koyu çukur (merkez daha koyu) ve tehlike renginde kenar (yarıçapın içinde).
  void _paintHole(Canvas canvas, Offset c, double r) {
    if (r <= 0) return;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = ui.Gradient.radial(c, r, const [MazeColors.holePit, MazeColors.holePitEdge], const [0.55, 1]),
    );
    final rim = math.max(1.5, r * 0.12);
    canvas.drawCircle(
      c,
      r - rim / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = rim
        ..color = MazeColors.holeRim.withValues(alpha: 0.85),
    );
    // Çukurun üst iç kenarında gölge: derinlik hissi.
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r - rim * 1.6),
      math.pi * 1.05,
      math.pi * 0.9,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, rim * 0.8)
        ..color = const Color(0x8C000000),
    );
  }

  /// Duvarlar: alt/sağ kenar koyu (pah), üst yüz açık ve üst kenarda parlama;
  /// tamamı dikdörtgenin içinde. Her katman tüm duvarlar için tek yol.
  void _paintWalls(Canvas canvas, List<Rect> walls) {
    final edges = Path();
    final faces = Path();
    final highlights = Path();
    for (final wall in walls) {
      if (wall.isEmpty) continue;
      edges.addRect(wall);
      final bevel = (math.min(wall.width, wall.height) * 0.2).clamp(1.0, 4.0);
      final face = Rect.fromLTRB(wall.left, wall.top, wall.right - bevel, wall.bottom - bevel);
      if (face.isEmpty) continue;
      faces.addRect(face);
      highlights.addRect(Rect.fromLTWH(face.left, face.top, face.width, math.min(1.0, face.height)));
    }
    canvas.drawPath(edges, Paint()..color = MazeColors.wallEdge);
    canvas.drawPath(faces, Paint()..color = MazeColors.wallFace);
    canvas.drawPath(highlights, Paint()..color = MazeColors.wallHighlight);
  }

  @override
  bool shouldRepaint(MazeBoardPainter old) =>
      old.level != level || old.ballRadius != ballRadius || old.inset != inset;
}

/// Dinamik katman: yalnızca top ve gölgesi (her karede).
class MazePainter extends CustomPainter {
  MazePainter({
    required this.level,
    required this.ballRadius,
    required this.ballPosition,
    required this.active,
    this.inset = 0,
    super.repaint,
  });

  final LevelGeometry level;
  final double ballRadius;
  final double inset;

  /// Çizim anındaki top konumu (oyun birimi); yoksa başlangıç noktası.
  final Offset? Function() ballPosition;

  /// Kontroller geçerli mi (top tonu için; durum ayrıca metinle gösterilir).
  final bool Function() active;

  /// Son çizimde kullanılan top konumu (tanılama ve testler için).
  Offset? lastDrawnBall;

  /// Kaç kez çizildiği (yalnızca testler).
  @visibleForTesting
  static int debugPaintCount = 0;

  @override
  void paint(Canvas canvas, Size size) {
    debugPaintCount++;
    final layout = MazeLayout(level, ballRadius, size, inset: inset);
    final position = ballPosition() ?? Offset(level.spawn.x, level.spawn.y);
    lastDrawnBall = position;
    final center = layout.point(position.dx, position.dy);
    final r = layout.ballRadiusPx;
    if (r <= 0) return;

    // Ucuz gölge: bulanıklık yok, tek yarı saydam daire (sağ-alt).
    canvas.drawCircle(center + Offset(r * 0.16, r * 0.22), r, Paint()..color = MazeColors.ballShadow);

    canvas.drawCircle(
      center,
      r,
      Paint()
        ..shader = ui.Gradient.radial(
          center - Offset(r * 0.35, r * 0.38),
          r * 1.45,
          active() ? MazeColors.ballActive : MazeColors.ballIdle,
          const [0, 0.55, 1],
        ),
    );
    canvas.drawCircle(center - Offset(r * 0.36, r * 0.4), r * 0.2, Paint()..color = const Color(0xBFFFFFFF));
  }

  @override
  bool shouldRepaint(MazePainter old) =>
      old.level != level || old.ballRadius != ballRadius || old.inset != inset;
}
