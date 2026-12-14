// DENGE logosu (Aşama 4.0): tamamen kodla çizilen özgün geometrik işaret ve
// yazı markası. Harici görsel varlık kullanılmaz.
//
// İşaret: oyun alanını temsil eden yuvarlatılmış kare çerçeve; X oyuncusunun
// yatay ekseni (camgöbeği) ve Y oyuncusunun dikey ekseni (turuncu) ortada
// kesişir; kesişimde dengedeki top, sağ üst köşede yeşil hedef halkası.

import 'package:material_ui/material_ui.dart';

import 'denge_theme.dart';

class DengeLogoMark extends StatelessWidget {
  const DengeLogoMark({super.key, this.size = 96});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Denge logosu',
      image: true,
      child: CustomPaint(size: Size.square(size), painter: const DengeLogoPainter()),
    );
  }
}

/// Logo işaretinin çizimi (oranlar kenar uzunluğuna göredir).
class DengeLogoPainter extends CustomPainter {
  const DengeLogoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final origin = Offset((size.width - s) / 2, (size.height - s) / 2);
    Offset p(double x, double y) => origin + Offset(x * s, y * s);

    final frameStroke = s * 0.055;
    final frame = RRect.fromRectAndRadius(
      (origin & Size.square(s)).deflate(frameStroke / 2),
      Radius.circular(s * 0.24),
    );
    canvas.drawRRect(frame, Paint()..color = DengeColors.surface);
    canvas.drawRRect(
      frame,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = frameStroke
        ..color = DengeColors.textPrimary,
    );

    Paint bar(Color color) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = s * 0.11
      ..color = color;
    canvas.drawLine(p(0.5, 0.21), p(0.5, 0.79), bar(DengeColors.playerY));
    canvas.drawLine(p(0.21, 0.5), p(0.79, 0.5), bar(DengeColors.playerX));

    // Top: çubuklardan zemin renginde bir boşlukla ayrılır.
    canvas.drawCircle(p(0.5, 0.5), s * 0.15, Paint()..color = DengeColors.surface);
    canvas.drawCircle(p(0.5, 0.5), s * 0.105, Paint()..color = DengeColors.textPrimary);

    // Hedef halkası.
    canvas.drawCircle(
      p(0.765, 0.235),
      s * 0.065,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.04
        ..color = DengeColors.goal,
    );
  }

  @override
  bool shouldRepaint(DengeLogoPainter oldDelegate) => false;
}

/// "DENGE" yazı markası ve iki oyuncuyu simgeleyen camgöbeği/turuncu çift
/// çizgi. Logo olduğu için sistem metin ölçeğiyle büyümez; dar alanda
/// küçülür.
class DengeWordmark extends StatelessWidget {
  const DengeWordmark({super.key, this.fontSize = 44});

  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final spacing = fontSize * 0.28;
    return Semantics(
      header: true,
      label: 'Denge',
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              // Son harften sonraki harf aralığı görsel merkezi kaydırmasın.
              padding: EdgeInsets.only(left: spacing),
              child: Text(
                'DENGE',
                textScaler: TextScaler.noScaling,
                maxLines: 1,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w900,
                  letterSpacing: spacing,
                  height: 1,
                  color: DengeColors.textPrimary,
                ),
              ),
            ),
          ),
          SizedBox(height: fontSize * 0.26),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Dash(color: DengeColors.playerX, width: fontSize * 0.7),
              SizedBox(width: fontSize * 0.14),
              _Dash(color: DengeColors.playerY, width: fontSize * 0.7),
            ],
          ),
        ],
      ),
    );
  }
}

class _Dash extends StatelessWidget {
  const _Dash({required this.color, required this.width});

  final Color color;
  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: 4,
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(DengeRadii.pill)),
    );
  }
}
