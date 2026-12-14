import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';

import '../design/denge_components.dart';
import '../design/denge_logo.dart';
import '../design/denge_theme.dart';
import '../multiplayer/multiplayer_controller.dart';
import '../network/denge_connection.dart' show TimerFactory;
import '../sensors/accelerometer_service.dart';
import 'multiplayer_screen.dart';
import 'tilt_playground_screen.dart';

/// Ana menü (Aşama 4.0). "Oyna" mevcut multiplayer akışını açar; yerel
/// kontrol prototipi (ve oradan sensör ekranı) ikincil geliştirici
/// erişimidir.
///
/// Yerel prototip ve multiplayer ekranı ayrı rotalardır ve aynı anda açık
/// olamaz: yerel prototipten çıkıldığında sensör aboneliği ve fizik ticker'ı
/// kapanır; multiplayer kendi tek aboneliğini yalnızca odadayken açar. Menü
/// sensör aboneliği açmaz.
/// Aşama 5.0: geliştirici araçları release derlemede varsayılan olarak gizli;
/// debug/profile derlemede görünür. Release'te açmak için
/// `--dart-define=DENGE_DEV_TOOLS=true`.
const bool kShowDeveloperTools = !kReleaseMode || bool.fromEnvironment('DENGE_DEV_TOOLS');

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.source,
    required this.createMultiplayerController,
    this.clock,
    this.multiplayerTimerFactory,
    this.showDeveloperTools = kShowDeveloperTools,
  });

  /// Ana menüde "Geliştirici araçları" bölümü gösterilsin mi.
  final bool showDeveloperTools;

  final AccelerometerSource source;
  final Duration Function()? clock;
  final MultiplayerControllerFactory createMultiplayerController;

  /// Multiplayer sensör/girdi zamanlayıcıları (testlerde sahte).
  final TimerFactory? multiplayerTimerFactory;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _opening = false;

  /// Çift dokunuşta ikinci rota açılmaz.
  Future<void> _open(WidgetBuilder builder) async {
    if (_opening) return;
    _opening = true;
    try {
      await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: builder));
    } finally {
      if (mounted) _opening = false;
    }
  }

  void _openMultiplayer() => _open(
        (_) => MultiplayerScreen(
          createController: widget.createMultiplayerController,
          sensorSource: widget.source,
          clock: widget.clock,
          timerFactory: widget.multiplayerTimerFactory,
        ),
      );

  void _openPlayground() => _open(
        (_) => TiltPlaygroundScreen(source: widget.source, clock: widget.clock),
      );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      key: const Key('home-screen'),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxHeight < 700;
            final side = constraints.maxWidth < 360 ? DengeSpacing.md + 4 : DengeSpacing.lg;
            return SingleChildScrollView(
              key: const Key('home-scroll'),
              padding: EdgeInsets.fromLTRB(
                side,
                compact ? DengeSpacing.lg : DengeSpacing.xxl,
                side,
                DengeSpacing.lg,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Hero(compact: compact),
                      SizedBox(height: compact ? DengeSpacing.lg + 4 : DengeSpacing.xl + 8),
                      DengePrimaryButton(
                        key: const Key('home-open-multiplayer'),
                        label: 'Oyna',
                        icon: Icons.play_arrow_rounded,
                        onPressed: _openMultiplayer,
                      ),
                      const SizedBox(height: DengeSpacing.xs),
                      Text(
                        'Oda kur ya da oda koduyla katıl.',
                        textAlign: TextAlign.center,
                        style: text.bodySmall,
                      ),
                      SizedBox(height: compact ? DengeSpacing.xl : DengeSpacing.xxl),
                      const _HowToPlay(),
                      if (widget.showDeveloperTools) ...[
                        const SizedBox(height: DengeSpacing.xl),
                        _DeveloperTools(onOpenPlayground: _openPlayground),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        DengeLogoMark(key: const Key('home-logo'), size: compact ? 72 : 96),
        SizedBox(height: compact ? DengeSpacing.md : DengeSpacing.lg),
        DengeWordmark(fontSize: compact ? 38 : 44),
        const SizedBox(height: DengeSpacing.md),
        Text(
          'İki telefon. Tek oyun.',
          key: const Key('home-slogan'),
          textAlign: TextAlign.center,
          style: text.titleLarge?.copyWith(
            color: DengeColors.textSecondary,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _HowToPlay extends StatelessWidget {
  const _HowToPlay();

  @override
  Widget build(BuildContext context) {
    return const Column(
      key: Key('home-how-to-play'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DengeSectionHeader(
          title: 'Nasıl Oynanır?',
          subtitle: 'Her oyuncu topu tek bir eksende yönetir.',
        ),
        SizedBox(height: DengeSpacing.md),
        _HowToStep(
          key: Key('home-howto-x'),
          color: DengeColors.playerX,
          glyph: _AxisGlyphPainter(axis: Axis.horizontal, color: DengeColors.playerX),
          title: 'X oyuncusu',
          body: 'Telefonunu sağa veya sola eğ; top yatay eksende hareket eder.',
        ),
        SizedBox(height: DengeSpacing.sm),
        _HowToStep(
          key: Key('home-howto-y'),
          color: DengeColors.playerY,
          glyph: _AxisGlyphPainter(axis: Axis.vertical, color: DengeColors.playerY),
          title: 'Y oyuncusu',
          body: 'Telefonunu öne veya arkaya eğ; top dikey eksende hareket eder.',
        ),
        SizedBox(height: DengeSpacing.sm),
        _HowToStep(
          key: Key('home-howto-goal'),
          color: DengeColors.goal,
          glyph: _GoalGlyphPainter(),
          title: 'Birlikte',
          body: 'Topu deliklere düşürmeden yeşil hedefe ulaştırın.',
        ),
      ],
    );
  }
}

class _HowToStep extends StatelessWidget {
  const _HowToStep({
    super.key,
    required this.color,
    required this.glyph,
    required this.title,
    required this.body,
  });

  final Color color;
  final CustomPainter glyph;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return MergeSemantics(
      child: DengeCard(
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(DengeRadii.md),
              ),
              child: ExcludeSemantics(child: CustomPaint(painter: glyph)),
            ),
            const SizedBox(width: DengeSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: text.titleMedium?.copyWith(color: color)),
                  const SizedBox(height: DengeSpacing.xxs),
                  Text(body, style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeveloperTools extends StatelessWidget {
  const _DeveloperTools({required this.onOpenPlayground});

  final VoidCallback onOpenPlayground;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DengeOverline('GELİŞTİRİCİ ARAÇLARI'),
        const SizedBox(height: DengeSpacing.xs),
        DengeCard(
          key: const Key('home-open-playground'),
          onTap: onOpenPlayground,
          color: DengeColors.surfaceLow,
          padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.md, vertical: DengeSpacing.sm),
          child: Row(
            children: [
              const Icon(Icons.screen_rotation_alt_rounded, color: DengeColors.textSecondary),
              const SizedBox(width: DengeSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Yerel kontrol prototipi', style: text.titleSmall),
                    const SizedBox(height: 2),
                    Text(
                      'Tek telefonla eğim testi; sensör ekranı buradan açılır.',
                      style: text.bodySmall,
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: DengeColors.textMuted),
            ],
          ),
        ),
      ],
    );
  }
}

/// Eksen çizimi: soluk telefon silueti, üzerinde rol renginde çift yönlü ok
/// ve ortada top. Yatay ok X, dikey ok Y oyuncusunun eksenidir.
class _AxisGlyphPainter extends CustomPainter {
  const _AxisGlyphPainter({required this.axis, required this.color});

  final Axis axis;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: c, width: s * 0.40, height: s * 0.64),
        Radius.circular(s * 0.08),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.04
        ..color = DengeColors.textMuted,
    );
    final along = axis == Axis.horizontal ? const Offset(1, 0) : const Offset(0, 1);
    final across = Offset(along.dy, along.dx);
    final half = s * 0.38;
    final a = c - along * half;
    final b = c + along * half;
    canvas.drawLine(
      c - along * (half - s * 0.08),
      c + along * (half - s * 0.08),
      Paint()
        ..strokeWidth = s * 0.07
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
    final head = Paint()..color = color;
    for (final (tip, dir) in [(a, -1.0), (b, 1.0)]) {
      final base = tip - along * (dir * s * 0.14);
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo((base + across * (s * 0.10)).dx, (base + across * (s * 0.10)).dy)
          ..lineTo((base - across * (s * 0.10)).dx, (base - across * (s * 0.10)).dy)
          ..close(),
        head,
      );
    }
    canvas.drawCircle(c, s * 0.13, Paint()..color = DengeColors.surface);
    canvas.drawCircle(c, s * 0.09, Paint()..color = DengeColors.textPrimary);
  }

  @override
  bool shouldRepaint(_AxisGlyphPainter oldDelegate) =>
      oldDelegate.axis != axis || oldDelegate.color != color;
}

/// Hedef çizimi: kesikli yoldan yeşil hedef halkasına ilerleyen top.
class _GoalGlyphPainter extends CustomPainter {
  const _GoalGlyphPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    Offset p(double x, double y) => Offset(x * s, y * s);
    final dots = Paint()..color = DengeColors.textMuted;
    for (final t in [0.0, 0.25, 0.5, 0.75]) {
      canvas.drawCircle(Offset.lerp(p(0.30, 0.70), p(0.58, 0.42), t)!, s * 0.025, dots);
    }
    canvas.drawCircle(
      p(0.66, 0.34),
      s * 0.17,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.06
        ..color = DengeColors.goal,
    );
    canvas.drawCircle(p(0.66, 0.34), s * 0.06, Paint()..color = DengeColors.goal);
    canvas.drawCircle(p(0.27, 0.73), s * 0.09, Paint()..color = DengeColors.textPrimary);
  }

  @override
  bool shouldRepaint(_GoalGlyphPainter oldDelegate) => false;
}
