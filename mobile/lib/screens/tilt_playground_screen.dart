import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../game/prototype/ball_simulation.dart';
import '../game/prototype/game_axis_mapper.dart';
import '../sensors/accelerometer_service.dart';
import '../sensors/tilt_processor.dart';
import 'sensor_debug_screen.dart';

/// Oyun döngüsünün neden duraklatıldığı.
enum PlaygroundPause {
  /// Uygulama `inactive` (ör. bildirim paneli, sistem iletişim kutusu).
  inactive,

  /// Uygulama arka planda (`hidden`, `paused`, `detached`).
  background,

  /// Sensör geliştirici ekranı açık.
  sensorScreen,
}

/// Yerel eğim kontrolü prototipi: tek telefon hem X hem Y eksenini kontrol
/// eder. Nihai oyun ekranı değildir; multiplayer'da bu davranış
/// kullanılmayacaktır.
///
/// Uygulamadaki tek [AccelerometerService] bu ekrana aittir. Sensör
/// geliştirici ekranı aynı servisi paylaşır ([SensorDebugScreen.shared]);
/// böylece ekranlar arasında geçişte ikinci abonelik açılmaz ve
/// kalibrasyon korunur.
class TiltPlaygroundScreen extends StatefulWidget {
  const TiltPlaygroundScreen({
    super.key,
    required this.source,
    this.clock,
    this.log,
    this.physics = const BallPhysicsConfig(),
    this.mapper = const GameAxisMapper(),
  });

  final AccelerometerSource source;
  final Duration Function()? clock;
  final void Function(String message)? log;
  final BallPhysicsConfig physics;
  final GameAxisMapper mapper;

  @override
  State<TiltPlaygroundScreen> createState() => _TiltPlaygroundScreenState();
}

/// Bir karede ekrana yansıtılan durum.
class _Frame {
  const _Frame({
    required this.sensor,
    required this.control,
    required this.pause,
  });

  final AccelerometerSnapshot sensor;
  final GameControl control;
  final PlaygroundPause? pause;
}

class _TiltPlaygroundScreenState extends State<TiltPlaygroundScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AccelerometerService _service;
  late final BallSimulation _ball;
  late final Ticker _ticker;
  late final ValueNotifier<_Frame> _frame;
  Duration? _lastTick;
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;
  bool _sensorScreenOpen = false;

  @override
  void initState() {
    super.initState();
    _service = AccelerometerService(
      source: widget.source,
      clock: widget.clock,
      log: widget.log,
    );
    _ball = BallSimulation(config: widget.physics);
    _ticker = createTicker(_onTick);
    _lifecycle =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    _frame = ValueNotifier<_Frame>(_makeFrame());
    _service.addListener(_publish);
    WidgetsBinding.instance.addObserver(this);
    _service.start();
    _updateLoop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _service.pauseForBackground();
      case AppLifecycleState.resumed:
        _service.resumeFromBackground();
      case AppLifecycleState.inactive:
        // Sensör aboneliği sürer; yalnızca oyun döngüsü duraklatılır.
        break;
    }
    _updateLoop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _service.removeListener(_publish);
    _service.dispose();
    _frame.dispose();
    super.dispose();
  }

  PlaygroundPause? get _pause {
    if (_sensorScreenOpen) return PlaygroundPause.sensorScreen;
    return switch (_lifecycle) {
      AppLifecycleState.resumed => null,
      AppLifecycleState.inactive => PlaygroundPause.inactive,
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => PlaygroundPause.background,
    };
  }

  /// Döngüyü duruma göre başlatır veya durdurur. Duraklatmada top yerinde
  /// durdurulur (hız sıfırlanır).
  void _updateLoop() {
    if (_pause == null) {
      if (!_ticker.isActive) {
        _lastTick = null;
        _ticker.start();
      }
    } else {
      if (_ticker.isActive) _ticker.stop();
      _ball.halt();
    }
    _publish();
  }

  void _onTick(Duration elapsed) {
    final last = _lastTick;
    _lastTick = elapsed;
    // Her karede güncel kontrol okunur; zaman aşımları bu anda değerlendirilir
    // (geliştirici ekranının 100 ms'lik önbelleği kullanılmaz).
    final sensor = _service.snapshot();
    final control = widget.mapper.map(sensor.tilt.control);
    if (!control.isValid) {
      _ball.halt();
    } else if (last != null) {
      _ball.advance(
        (elapsed - last).inMicroseconds / Duration.microsecondsPerSecond,
        control,
      );
    }
    _frame.value = _Frame(sensor: sensor, control: control, pause: null);
  }

  _Frame _makeFrame() {
    final sensor = _service.snapshot();
    return _Frame(
      sensor: sensor,
      control: widget.mapper.map(sensor.tilt.control),
      pause: _pause,
    );
  }

  void _publish() {
    if (!mounted) return;
    _frame.value = _makeFrame();
  }

  void _calibrate() {
    _service.calibrate();
  }

  void _resetBall() {
    _ball.reset();
    _publish();
  }

  Future<void> _openSensorScreen() async {
    if (_sensorScreenOpen) return; // çift dokunuşta ikinci kez açılmaz
    _sensorScreenOpen = true;
    _updateLoop();
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SensorDebugScreen.shared(service: _service),
      ),
    );
    if (!mounted) return;
    _sensorScreenOpen = false;
    // Oyun ekranı görünürken ölçüm açık olmalıdır. Sensör ekranında
    // durdurulduysa yeniden başlatılır (kalibrasyon yeniden gerekir); zaten
    // çalışıyorsa hiçbir şey değişmez ve ikinci abonelik açılmaz.
    _service.start();
    _updateLoop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          child: ValueListenableBuilder<_Frame>(
            valueListenable: _frame,
            builder: (context, frame, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PlaygroundHeader(onOpenSensorScreen: _openSensorScreen),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _PlaygroundCalibrateButton(
                        frame: frame,
                        onPressed: _calibrate,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('pg-reset-button'),
                        onPressed: _resetBall,
                        icon: const Icon(Icons.restart_alt_rounded),
                        label: const Text('Topu Sıfırla'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: Semantics(
                        label:
                            'Oyun alanı; top konumu '
                            '${_ball.x.toStringAsFixed(0)}, '
                            '${_ball.y.toStringAsFixed(0)}',
                        child: CustomPaint(
                          key: const Key('pg-field'),
                          painter: _FieldPainter(
                            config: _ball.config,
                            ballX: _ball.x,
                            ballY: _ball.y,
                            active:
                                frame.pause == null && frame.control.isValid,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _BallInfo(ball: _ball),
                const SizedBox(height: 12),
                _ControlStatusCard(frame: frame, config: _service.tiltConfig),
                const SizedBox(height: 12),
                _ControlMeters(frame: frame),
                const SizedBox(height: 14),
                const _PlaygroundFootnote(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaygroundHeader extends StatelessWidget {
  const _PlaygroundHeader({required this.onOpenSensorScreen});

  final VoidCallback onOpenSensorScreen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'DENGE',
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: 6,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Yerel Kontrol Prototipi',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton.filledTonal(
          key: const Key('pg-open-sensor-screen'),
          tooltip: 'Sensör ekranı',
          onPressed: onOpenSensorScreen,
          icon: const Icon(Icons.sensors_rounded),
        ),
      ],
    );
  }
}

class _PlaygroundCalibrateButton extends StatelessWidget {
  const _PlaygroundCalibrateButton({
    required this.frame,
    required this.onPressed,
  });

  final _Frame frame;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final sensor = frame.sensor;
    final status = sensor.tilt.calibrationStatus;
    final measuring =
        sensor.isRunRequested &&
        !sensor.isPausedInBackground &&
        sensor.errorMessage == null;
    final calibrating = status == TiltCalibrationStatus.calibrating;
    final label = switch (status) {
      TiltCalibrationStatus.calibrating => 'Kalibre Ediliyor…',
      TiltCalibrationStatus.calibrated => 'Yeniden Kalibre Et',
      TiltCalibrationStatus.uncalibrated ||
      TiltCalibrationStatus.failed => 'Kalibre Et',
    };
    return FilledButton.tonalIcon(
      key: const Key('pg-calibrate-button'),
      onPressed: measuring && !calibrating && frame.pause == null
          ? onPressed
          : null,
      icon: const Icon(Icons.my_location_rounded),
      label: Text(label),
    );
  }
}

class _BallInfo extends StatelessWidget {
  const _BallInfo({required this.ball});

  final BallSimulation ball;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    const mono = TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w600);
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 14,
      runSpacing: 2,
      children: [
        Text(
          'Konum (${ball.x.toStringAsFixed(1)}, ${ball.y.toStringAsFixed(1)})',
          key: const Key('pg-ball-position'),
          style: mono,
        ),
        Text(
          'Hız ${ball.speed.toStringAsFixed(1)} birim/sn',
          key: const Key('pg-ball-speed'),
          style: mono,
        ),
        Text(
          'Adım ${ball.stepCount}',
          key: const Key('pg-step-count'),
          style: TextStyle(color: muted),
        ),
      ],
    );
  }
}

class _ControlStatusCard extends StatelessWidget {
  const _ControlStatusCard({required this.frame, required this.config});

  final _Frame frame;
  final TiltConfig config;

  String _warning() {
    final sensor = frame.sensor;
    final tilt = sensor.tilt;
    final reason = tilt.control.invalidReason;
    if (reason == null) return 'Top telefonun eğimiyle kontrol ediliyor.';
    final failure = tilt.failure;
    return switch (reason) {
      TiltInvalidReason.notCalibrated =>
        'Kalibrasyon gerekli: telefonu yatay ve sabit tutup "Kalibre Et"e '
            'basın. Top duruyor.',
      TiltInvalidReason.calibrating =>
        'Kalibre ediliyor; telefonu sabit tutun. Top duruyor.',
      TiltInvalidReason.calibrationFailed =>
        '${failure == null ? 'Kalibrasyon başarısız.' : describeCalibrationFailure(failure, config)} '
            'Top duruyor.',
      TiltInvalidReason.stopped => 'Ölçüm durduruldu. Top duruyor.',
      TiltInvalidReason.background => 'Uygulama arka planda. Top duruyor.',
      TiltInvalidReason.sensorError =>
        '${sensor.errorMessage ?? 'Sensör hatası.'} Top duruyor.',
      TiltInvalidReason.noCurrentData =>
        'Güncel sensör verisi yok; top güvenlik için durduruldu.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final valid = frame.control.isValid;
    final pause = frame.pause;
    final tilt = frame.sensor.tilt;
    final calibration = tilt.calibration;
    final color = valid ? const Color(0xFF51CF66) : Colors.amber.shade400;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: valid ? 0.35 : 0.8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                valid ? Icons.check_circle_rounded : Icons.warning_rounded,
                color: color,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                valid ? 'GEÇERLİ' : 'GEÇERSİZ',
                key: const Key('pg-validity'),
                style: TextStyle(color: color, fontWeight: FontWeight.w800),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _warning(),
                  key: const Key('pg-warning'),
                  style: TextStyle(
                    color: valid ? muted : theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${calibrationStatusLabel(tilt)}'
            '${calibration == null ? '' : ' · nötr X ${formatSignedValue(calibration.neutralX)}, Y ${formatSignedValue(calibration.neutralY)} m/s²'}',
            key: const Key('pg-calibration-status'),
            style: TextStyle(color: muted),
          ),
          const SizedBox(height: 4),
          Text(
            switch (pause) {
              null => 'Fizik döngüsü çalışıyor (sabit adım 1/60 sn).',
              PlaygroundPause.inactive =>
                'Prototip duraklatıldı: uygulama etkin değil.',
              PlaygroundPause.background =>
                'Prototip duraklatıldı: uygulama arka planda.',
              PlaygroundPause.sensorScreen =>
                'Prototip duraklatıldı: sensör ekranı açık.',
            },
            key: const Key('pg-loop-state'),
            style: TextStyle(color: muted, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _ControlMeters extends StatelessWidget {
  const _ControlMeters({required this.frame});

  final _Frame frame;

  @override
  Widget build(BuildContext context) {
    final control = frame.control;
    final sensorControl = frame.sensor.tilt.control;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _AxisMeter(
            label: 'X',
            hint: 'sağ +',
            valueKey: const Key('pg-control-x'),
            sensorKey: const Key('pg-sensor-x'),
            value: control.isValid ? control.x : null,
            sensorValue: sensorControl.isValid ? sensorControl.x : null,
            color: const Color(0xFFFF6B6B),
          ),
          const SizedBox(height: 10),
          _AxisMeter(
            label: 'Y',
            hint: 'aşağı +',
            valueKey: const Key('pg-control-y'),
            sensorKey: const Key('pg-sensor-y'),
            value: control.isValid ? control.y : null,
            sensorValue: sensorControl.isValid ? sensorControl.y : null,
            color: const Color(0xFF51CF66),
          ),
        ],
      ),
    );
  }
}

/// Oyun ekseni kontrol göstergesi (−1…+1). Geçersizken "—" ve soluk iz.
class _AxisMeter extends StatelessWidget {
  const _AxisMeter({
    required this.label,
    required this.hint,
    required this.valueKey,
    required this.sensorKey,
    required this.value,
    required this.sensorValue,
    required this.color,
  });

  final String label;
  final String hint;
  final Key valueKey;
  final Key sensorKey;
  final double? value;
  final double? sensorValue;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final value = this.value;
    final sensorValue = this.sensorValue;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 2,
            children: [
              Text(
                'Oyun $label',
                style: TextStyle(color: color, fontWeight: FontWeight.w700),
              ),
              Text('($hint)', style: TextStyle(color: muted, fontSize: 13)),
              Text(
                value == null ? '—' : formatSignedValue(value),
                key: valueKey,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'sensör ${sensorValue == null ? '—' : formatSignedValue(sensorValue)}',
                key: sensorKey,
                style: TextStyle(color: muted, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 10,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final half = constraints.maxWidth / 2;
                final fraction = value == null ? 0.0 : value.clamp(-1.0, 1.0);
                final width = half * fraction.abs();
                return Stack(
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: value == null ? 0.4 : 1),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ),
                    if (value != null)
                      Positioned(
                        left: fraction >= 0 ? half : half - width,
                        width: width,
                        top: 0,
                        bottom: 0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    Positioned(
                      left: half - 1,
                      width: 2,
                      top: 0,
                      bottom: 0,
                      child: ColoredBox(color: theme.colorScheme.outline),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaygroundFootnote extends StatelessWidget {
  const _PlaygroundFootnote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      'Yerel kontrol prototipi: tek telefon hem X hem Y eksenini kontrol eder; '
      'multiplayer oyunda bu davranış kullanılmayacak. Bu fizik nihai oyun '
      'motoru değildir; gerçek multiplayer fiziği sunucuda çalışacak. Eksen '
      'eşlemesi: oyun X = −kontrol X, oyun Y = +kontrol Y (fiziksel telefonla '
      'henüz doğrulanmadı). Alan 320×320 birim, sabit adım 1/60 sn.',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// Oyun alanını ve topu mantıksal 320×320 koordinatlardan ekrana ölçekleyerek
/// çizer. Fizik ekran çözünürlüğünden bağımsızdır.
class _FieldPainter extends CustomPainter {
  _FieldPainter({
    required this.config,
    required this.ballX,
    required this.ballY,
    required this.active,
  });

  final BallPhysicsConfig config;
  final double ballX;
  final double ballY;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / config.fieldSize;
    final field = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(18),
    );
    canvas.drawRRect(field, Paint()..color = const Color(0xFF161B22));

    final grid = Paint()
      ..color = const Color(0x1FFFFFFF)
      ..strokeWidth = 1;
    for (var u = 40.0; u < config.fieldSize; u += 40) {
      final p = u * scale;
      canvas.drawLine(Offset(p, 0), Offset(p, size.height), grid);
      canvas.drawLine(Offset(0, p), Offset(size.width, p), grid);
    }
    final center = Offset(size.width / 2, size.height / 2);
    final mark = Paint()
      ..color = const Color(0x55FFFFFF)
      ..strokeWidth = 2;
    canvas.drawLine(center - const Offset(8, 0), center + const Offset(8, 0), mark);
    canvas.drawLine(center - const Offset(0, 8), center + const Offset(0, 8), mark);

    canvas.drawRRect(
      field,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = active ? const Color(0xFF2EC4B6) : const Color(0xFF6C757D),
    );

    final ball = Offset(ballX * scale, ballY * scale);
    final r = config.ballRadius * scale;
    canvas.drawCircle(
      ball + Offset(0, r * 0.3),
      r,
      Paint()
        ..color = const Color(0x88000000)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.4),
    );
    final colors = active
        ? const [Color(0xFFFFE8A3), Color(0xFFFF9F1C)]
        : const [Color(0xFFD0D4D9), Color(0xFF7A828C)];
    canvas.drawCircle(
      ball,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.35),
          colors: colors,
        ).createShader(Rect.fromCircle(center: ball, radius: r)),
    );
  }

  @override
  bool shouldRepaint(_FieldPainter old) =>
      old.ballX != ballX ||
      old.ballY != ballY ||
      old.active != active ||
      old.config != config;
}
