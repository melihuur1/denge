import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../sensors/accelerometer_service.dart';
import '../sensors/tilt_processor.dart';

/// Eksen göstergesinin kapsadığı aralık (±m/s², yaklaşık ±2 g).
const double kAxisIndicatorRange = 20;

/// Sensör değerini iki ondalık basamakla biçimlendirir.
String formatAxisValue(double value) {
  final text = value.toStringAsFixed(2);
  return text == '-0.00' ? '0.00' : text;
}

/// İşaretli iki ondalıklı biçim: `+0.48`, `-0.48`, `0.00`.
String formatSignedValue(double value) {
  final text = formatAxisValue(value);
  return (text == '0.00' || text.startsWith('-')) ? text : '+$text';
}

String calibrationStatusLabel(TiltSnapshot tilt) =>
    switch (tilt.calibrationStatus) {
      TiltCalibrationStatus.uncalibrated => 'Kalibre edilmedi',
      TiltCalibrationStatus.calibrating =>
        'Kalibre ediliyor… %${(tilt.calibrationProgress * 100).round()}',
      TiltCalibrationStatus.calibrated => 'Kalibre edildi',
      TiltCalibrationStatus.failed => 'Kalibrasyon başarısız',
    };

String invalidReasonLabel(TiltInvalidReason reason) => switch (reason) {
  TiltInvalidReason.notCalibrated => 'Kalibrasyon gerekli',
  TiltInvalidReason.calibrating => 'Kalibrasyon sürüyor',
  TiltInvalidReason.calibrationFailed => 'Kalibrasyon başarısız',
  TiltInvalidReason.stopped => 'Ölçüm durduruldu',
  TiltInvalidReason.background => 'Uygulama arka planda',
  TiltInvalidReason.sensorError => 'Sensör hatası',
  TiltInvalidReason.noCurrentData => 'Güncel sensör verisi yok',
};

/// Önceki kalibrasyonun neden geçersiz kılındığını açıklar.
String resetReasonText(TiltInvalidReason reason, TiltConfig config) =>
    switch (reason) {
      TiltInvalidReason.stopped => 'ölçüm durduruldu',
      TiltInvalidReason.background => 'uygulama arka plana alındı',
      TiltInvalidReason.sensorError => 'sensör hatası oluştu',
      TiltInvalidReason.noCurrentData =>
        'sensör verisi ${config.dataTimeout.inMilliseconds} ms\'den uzun '
            'süre kesildi',
      _ => invalidReasonLabel(reason).toLowerCase(),
    };

/// Reddedilen kalibrasyonu kullanıcıya açıklar.
String describeCalibrationFailure(
  TiltCalibrationFailure failure,
  TiltConfig config,
) {
  final stats = failure.stats;
  switch (failure.reason) {
    case TiltCalibrationFailureReason.insufficientData:
      return 'Yetersiz veri: ${config.calibrationTimeout.inSeconds} sn içinde '
          '${failure.sampleCount} geçerli örnek alındı (en az '
          '${config.minCalibrationSamples} gerekli).';
    case TiltCalibrationFailureReason.dataInterrupted:
      return 'Kalibrasyon sırasında ${config.dataTimeout.inMilliseconds} '
          'ms\'den uzun süre sensör verisi alınamadı.';
    case TiltCalibrationFailureReason.moving:
      return 'Telefon hareketli (std '
          '${stats!.maxStdDev.toStringAsFixed(2)}, aralık '
          '${stats.maxRange.toStringAsFixed(2)} m/s²). Telefonu sabit tutup '
          'tekrar deneyin.';
    case TiltCalibrationFailureReason.gravityMismatch:
      return 'Toplam ivme ${stats!.magnitude.toStringAsFixed(2)} m/s²; yer '
          'çekimine (${config.gravity.toStringAsFixed(2)}) yakın olmalı. '
          'Telefonu sabit tutun.';
    case TiltCalibrationFailureReason.upsideDown:
      return 'Telefon ters duruyor (ekran aşağı bakıyor). Ekranı yukarı '
          'çevirip tekrar deneyin.';
    case TiltCalibrationFailureReason.tooSteep:
      return 'Telefon çok dik: yataydan '
          '${stats!.tiltDegrees.toStringAsFixed(0)}° eğik (en fazla '
          '${config.maxNeutralTiltDegrees.toStringAsFixed(0)}°). Telefonu '
          'yataya yakın tutun.';
  }
}

String formatFrequency(double? hz) =>
    hz == null ? '—' : '${hz.toStringAsFixed(1)} Hz';

String formatSampleAge(Duration? age) {
  if (age == null) return '—';
  final ms = age.inMilliseconds;
  if (ms < 1000) return '$ms ms önce';
  return '${(ms / 1000).toStringAsFixed(1)} sn önce';
}

String statusLabel(AccelerometerStatus status) => switch (status) {
  AccelerometerStatus.waiting => 'Bekleniyor',
  AccelerometerStatus.active => 'Aktif',
  AccelerometerStatus.stopped => 'Durduruldu',
  AccelerometerStatus.error => 'Hata',
};

/// Geçici geliştirici ekranı: ham ivmeölçer verisini gösterir.
///
/// Sensör örneklemesi [AccelerometerService] içinde yapılır; ekran yalnızca
/// [refreshInterval] aralığıyla anlık görüntü alır.
///
/// İki kipte çalışır:
/// * [SensorDebugScreen.new]: servisi kendisi oluşturur, başlatır, yaşam
///   döngüsünü yönetir ve kapatır.
/// * [SensorDebugScreen.shared]: başka bir ekranın servisini kullanır; yeni
///   abonelik açmaz, servisi başlatmaz/kapatmaz ve yaşam döngüsünü servisin
///   sahibine bırakır.
class SensorDebugScreen extends StatefulWidget {
  const SensorDebugScreen({
    super.key,
    required AccelerometerSource this.source,
    this.clock,
    this.log,
    this.refreshInterval = const Duration(milliseconds: 100),
  }) : service = null;

  const SensorDebugScreen.shared({
    super.key,
    required AccelerometerService this.service,
    this.refreshInterval = const Duration(milliseconds: 100),
  }) : source = null,
       clock = null,
       log = null;

  final AccelerometerSource? source;

  /// Paylaşılan servis (yalnızca [SensorDebugScreen.shared]).
  final AccelerometerService? service;
  final Duration Function()? clock;
  final void Function(String message)? log;

  /// Ekran yenileme aralığı; sensör örnekleme aralığından bağımsızdır.
  final Duration refreshInterval;

  @override
  State<SensorDebugScreen> createState() => _SensorDebugScreenState();
}

class _SensorDebugScreenState extends State<SensorDebugScreen>
    with WidgetsBindingObserver {
  late final AccelerometerService _service;
  late final bool _ownsService;
  late final ValueNotifier<AccelerometerSnapshot> _snapshot;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    final shared = widget.service;
    _ownsService = shared == null;
    _service =
        shared ??
        AccelerometerService(
          source: widget.source!,
          clock: widget.clock,
          log: widget.log,
        );
    _snapshot = ValueNotifier<AccelerometerSnapshot>(_service.snapshot());
    _service.addListener(_onServiceChanged);
    if (_ownsService) {
      WidgetsBinding.instance.addObserver(this);
      _service.start();
    } else {
      // Paylaşılan servis zaten çalışıyor olabilir; yenileme zamanlayıcısı
      // mevcut duruma göre kurulur. Yeni abonelik açılmaz.
      _onServiceChanged();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _service.pauseForBackground();
      case AppLifecycleState.resumed:
        _service.resumeFromBackground();
      case AppLifecycleState.inactive:
        break;
    }
  }

  @override
  void dispose() {
    if (_ownsService) WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _service.removeListener(_onServiceChanged);
    // Paylaşılan servis sahibine aittir; burada kapatılmaz.
    if (_ownsService) _service.dispose();
    _snapshot.dispose();
    super.dispose();
  }

  void _onServiceChanged() {
    if (_service.isListening) {
      _refreshTimer ??= Timer.periodic(
        widget.refreshInterval,
        (_) => _refreshSnapshot(),
      );
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
    _refreshSnapshot();
  }

  void _refreshSnapshot() {
    _snapshot.value = _service.snapshot();
  }

  void _calibrate() {
    _service.calibrate();
  }

  @override
  Widget build(BuildContext context) {
    // Başka bir ekrandan açıldığında geri dönüş için üst çubuk gösterilir.
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    return Scaffold(
      appBar: canPop ? AppBar(title: const Text('Sensör Ekranı')) : null,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _Header(),
              const SizedBox(height: 16),
              // Butonlar değişken içerikli panellerin üstünde durur; böylece
              // küçük ekranda da kaydırmadan erişilir ve konumları sabittir.
              ListenableBuilder(
                listenable: _service,
                builder: (context, _) {
                  final running = _service.isRunRequested;
                  return FilledButton.icon(
                    key: const Key('toggle-button'),
                    onPressed: _service.toggle,
                    icon: Icon(
                      running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    ),
                    label: Text(running ? 'Ölçümü Durdur' : 'Ölçümü Başlat'),
                  );
                },
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<AccelerometerSnapshot>(
                valueListenable: _snapshot,
                builder: (context, snapshot, _) =>
                    _CalibrateButton(snapshot: snapshot, onPressed: _calibrate),
              ),
              const SizedBox(height: 16),
              ValueListenableBuilder<AccelerometerSnapshot>(
                valueListenable: _snapshot,
                builder: (context, snapshot, _) => _SnapshotView(
                  snapshot: snapshot,
                  targetPeriod: _service.samplingPeriod,
                  config: _service.tiltConfig,
                ),
              ),
              const SizedBox(height: 16),
              _Footnote(config: _service.tiltConfig),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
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
          'Hareket Sensörü Prototipi',
          style: theme.textTheme.titleMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _SnapshotView extends StatelessWidget {
  const _SnapshotView({
    required this.snapshot,
    required this.targetPeriod,
    required this.config,
  });

  final AccelerometerSnapshot snapshot;
  final Duration targetPeriod;
  final TiltConfig config;

  @override
  Widget build(BuildContext context) {
    final reading = snapshot.reading;
    final current = snapshot.isReadingCurrent;
    final errorMessage = snapshot.errorMessage;
    final targetHz = Duration.microsecondsPerSecond / targetPeriod.inMicroseconds;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StatusCard(snapshot: snapshot),
        if (errorMessage != null) ...[
          const SizedBox(height: 12),
          _ErrorCard(message: errorMessage),
        ],
        const SizedBox(height: 12),
        _CalibrationPanel(tilt: snapshot.tilt, config: config),
        const SizedBox(height: 12),
        _ControlPanel(snapshot: snapshot),
        const SizedBox(height: 12),
        _Panel(
          title: 'Ham ivmeölçer · m/s² · yer çekimi dahil',
          children: [
            if (reading != null && !current)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Gösterilen değerler güncel değil (son bilinen ölçüm).',
                  key: const Key('stale-note'),
                  style: TextStyle(color: Colors.amber.shade300),
                ),
              ),
            _AxisRow(
              label: 'X',
              valueKey: const Key('axis-x-value'),
              value: reading?.x,
              isCurrent: current,
              color: const Color(0xFFFF6B6B),
            ),
            _AxisRow(
              label: 'Y',
              valueKey: const Key('axis-y-value'),
              value: reading?.y,
              isCurrent: current,
              color: const Color(0xFF51CF66),
            ),
            _AxisRow(
              label: 'Z',
              valueKey: const Key('axis-z-value'),
              value: reading?.z,
              isCurrent: current,
              color: const Color(0xFF4DABF7),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _Panel(
          title: 'Örnekleme',
          children: [
            _StatRow(
              label: 'Ölçülen frekans',
              value: formatFrequency(snapshot.measuredHz),
              valueKey: const Key('frequency-value'),
            ),
            _StatRow(
              label: 'Hedef (garanti edilmez)',
              value:
                  '${targetHz.toStringAsFixed(0)} Hz · '
                  '${targetPeriod.inMilliseconds} ms',
            ),
            _StatRow(
              label: 'Toplam örnek',
              value: '${snapshot.sampleCount}',
              valueKey: const Key('sample-count-value'),
            ),
            _StatRow(
              label: 'Geçersiz örnek',
              value: '${snapshot.invalidSampleCount}',
              valueKey: const Key('invalid-count-value'),
            ),
            _StatRow(
              label: 'Son veri',
              value: formatSampleAge(snapshot.lastSampleAge),
              valueKey: const Key('last-sample-value'),
            ),
          ],
        ),
      ],
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.snapshot});

  final AccelerometerSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final color = switch (snapshot.status) {
      AccelerometerStatus.waiting => Colors.amber.shade400,
      AccelerometerStatus.active => const Color(0xFF51CF66),
      AccelerometerStatus.stopped => Colors.grey.shade500,
      AccelerometerStatus.error => const Color(0xFFFF6B6B),
    };
    final detail = switch (snapshot.status) {
      AccelerometerStatus.active => 'Canlı veri alınıyor.',
      AccelerometerStatus.waiting when snapshot.hasDataSinceListen =>
        'Veri akışı kesildi; son veri '
            '${formatSampleAge(snapshot.lastSampleAge)}.',
      AccelerometerStatus.waiting => 'İlk sensör verisi bekleniyor…',
      AccelerometerStatus.stopped
          when snapshot.isPausedInBackground && snapshot.isRunRequested =>
        'Uygulama arka planda; ölçüm duraklatıldı.',
      AccelerometerStatus.stopped => 'Ölçüm durduruldu.',
      AccelerometerStatus.error => 'Sensör hatası nedeniyle ölçüm durdu.',
    };

    return MergeSemantics(
      child: _Panel(
        children: [
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              const Text('Durum: '),
              Flexible(
                child: Text(
                  statusLabel(snapshot.status),
                  key: const Key('status-label'),
                  style: TextStyle(color: color, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            detail,
            key: const Key('status-detail'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              key: const Key('error-message'),
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = this.title;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) ...[
            Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
          ],
          ...children,
        ],
      ),
    );
  }
}

class _AxisRow extends StatelessWidget {
  const _AxisRow({
    required this.label,
    required this.valueKey,
    required this.value,
    required this.isCurrent,
    required this.color,
  });

  final String label;
  final Key valueKey;
  final double? value;
  final bool isCurrent;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = this.value;
    final dimmed = value == null || !isCurrent;
    final valueColor = dimmed
        ? theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6)
        : theme.colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    label,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    value == null ? '—' : formatAxisValue(value),
                    key: valueKey,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: valueColor,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text('m/s²', style: TextStyle(color: valueColor)),
              ],
            ),
            const SizedBox(height: 6),
            _AxisBar(
              value: value,
              color: dimmed ? color.withValues(alpha: 0.35) : color,
            ),
          ],
        ),
      ),
    );
  }
}

/// Sıfır merkezli basit yatay gösterge (±[kAxisIndicatorRange]).
class _AxisBar extends StatelessWidget {
  const _AxisBar({required this.value, required this.color});

  final double? value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final track = Theme.of(context).colorScheme.surfaceContainerHighest;
    final value = this.value;
    return SizedBox(
      height: 10,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final half = constraints.maxWidth / 2;
          final fraction = value == null
              ? 0.0
              : value.clamp(-kAxisIndicatorRange, kAxisIndicatorRange) /
                    kAxisIndicatorRange;
          final barWidth = half * fraction.abs();
          final left = fraction >= 0 ? half : half - barWidth;
          return Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: track,
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
              ),
              if (value != null)
                Positioned(
                  left: left,
                  top: 0,
                  bottom: 0,
                  width: barWidth,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ),
              Positioned(
                left: half - 1,
                top: 0,
                bottom: 0,
                width: 2,
                child: ColoredBox(
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value, this.valueKey});

  final String label;
  final String value;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: MergeSemantics(
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            Text(
              value,
              key: valueKey,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CalibrateButton extends StatelessWidget {
  const _CalibrateButton({required this.snapshot, required this.onPressed});

  final AccelerometerSnapshot snapshot;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final status = snapshot.tilt.calibrationStatus;
    final measuring =
        snapshot.isRunRequested &&
        !snapshot.isPausedInBackground &&
        snapshot.errorMessage == null;
    final calibrating = status == TiltCalibrationStatus.calibrating;
    final label = switch (status) {
      TiltCalibrationStatus.calibrating => 'Kalibre Ediliyor…',
      TiltCalibrationStatus.calibrated => 'Yeniden Kalibre Et',
      TiltCalibrationStatus.uncalibrated ||
      TiltCalibrationStatus.failed => 'Kalibre Et',
    };
    return FilledButton.tonalIcon(
      key: const Key('calibrate-button'),
      onPressed: measuring && !calibrating ? onPressed : null,
      icon: const Icon(Icons.my_location_rounded),
      label: Text(label),
    );
  }
}

class _CalibrationPanel extends StatelessWidget {
  const _CalibrationPanel({required this.tilt, required this.config});

  final TiltSnapshot tilt;
  final TiltConfig config;

  String _detail() {
    final calibration = tilt.calibration;
    final failure = tilt.failure;
    final resetReason = tilt.resetReason;
    switch (tilt.calibrationStatus) {
      case TiltCalibrationStatus.uncalibrated:
        if (resetReason != null) {
          return 'Önceki kalibrasyon geçersiz kılındı '
              '(${resetReasonText(resetReason, config)}). Telefonu yatay ve '
              'sabit tutup yeniden kalibre edin.';
        }
        return 'Telefonu ekranı yukarı bakacak şekilde, yataya yakın ve sabit '
            'tutun; ardından "Kalibre Et"e basın.';
      case TiltCalibrationStatus.calibrating:
        return 'Telefonu sabit tutun… ${tilt.calibrationSampleCount} örnek '
            'toplandı.';
      case TiltCalibrationStatus.calibrated:
        return '${calibration!.sampleCount} örnek · yataydan '
            '${calibration.tiltDegrees.toStringAsFixed(1)}° · |a| '
            '${calibration.magnitude.toStringAsFixed(2)} m/s²';
      case TiltCalibrationStatus.failed:
        return describeCalibrationFailure(failure!, config);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final status = tilt.calibrationStatus;
    final calibration = tilt.calibration;
    final failed = status == TiltCalibrationStatus.failed;
    final color = switch (status) {
      TiltCalibrationStatus.uncalibrated => Colors.grey.shade400,
      TiltCalibrationStatus.calibrating => Colors.amber.shade400,
      TiltCalibrationStatus.calibrated => const Color(0xFF51CF66),
      TiltCalibrationStatus.failed => const Color(0xFFFF6B6B),
    };

    return _Panel(
      title: 'Kalibrasyon',
      children: [
        MergeSemantics(
          child: Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  calibrationStatusLabel(tilt),
                  key: const Key('calibration-status'),
                  style: TextStyle(color: color, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
        if (status == TiltCalibrationStatus.calibrating) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            key: const Key('calibration-progress'),
            value: tilt.calibrationProgress,
          ),
        ],
        const SizedBox(height: 6),
        Text(
          _detail(),
          key: Key(failed ? 'calibration-error' : 'calibration-detail'),
          style: TextStyle(color: failed ? const Color(0xFFFF8787) : muted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            _InlineStat(
              label: 'Nötr X',
              value: calibration == null
                  ? '—'
                  : formatSignedValue(calibration.neutralX),
              unit: 'm/s²',
              valueKey: const Key('neutral-x-value'),
            ),
            _InlineStat(
              label: 'Nötr Y',
              value: calibration == null
                  ? '—'
                  : formatSignedValue(calibration.neutralY),
              unit: 'm/s²',
              valueKey: const Key('neutral-y-value'),
            ),
          ],
        ),
      ],
    );
  }
}

class _ControlPanel extends StatelessWidget {
  const _ControlPanel({required this.snapshot});

  final AccelerometerSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final control = snapshot.tilt.control;
    final valid = control.isValid;
    final reading = snapshot.isReadingCurrent ? snapshot.reading : null;

    return _Panel(
      title: 'Kontrol çıktısı · −1…+1',
      children: [
        MergeSemantics(
          child: Row(
            children: [
              _ValidityChip(valid: valid),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  valid
                      ? 'Kontrol değerleri kullanılabilir.'
                      : invalidReasonLabel(control.invalidReason!),
                  key: const Key('control-reason'),
                  style: TextStyle(color: muted),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        _ControlAxisRow(
          label: 'X',
          axis: 'x',
          valid: valid,
          control: control.x,
          raw: reading?.x,
          filtered: control.filteredX,
          normalized: control.normalizedX,
          color: const Color(0xFFFF6B6B),
        ),
        _ControlAxisRow(
          label: 'Y',
          axis: 'y',
          valid: valid,
          control: control.y,
          raw: reading?.y,
          filtered: control.filteredY,
          normalized: control.normalizedY,
          color: const Color(0xFF51CF66),
        ),
      ],
    );
  }
}

/// Geçerli ve geçersiz çıktıyı görsel olarak ayırır: geçersiz çıktı "0.00"
/// olarak değil "—" olarak, gri rozetle gösterilir.
class _ValidityChip extends StatelessWidget {
  const _ValidityChip({required this.valid});

  final bool valid;

  @override
  Widget build(BuildContext context) {
    final color = valid ? const Color(0xFF51CF66) : Colors.grey.shade400;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        border: Border.all(color: color.withValues(alpha: 0.7)),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            valid ? Icons.check_circle_rounded : Icons.block_rounded,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Text(
            valid ? 'GEÇERLİ' : 'GEÇERSİZ',
            key: const Key('control-validity'),
            style: TextStyle(color: color, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}

class _ControlAxisRow extends StatelessWidget {
  const _ControlAxisRow({
    required this.label,
    required this.axis,
    required this.valid,
    required this.control,
    required this.raw,
    required this.filtered,
    required this.normalized,
    required this.color,
  });

  final String label;

  /// Anahtar öneki: `x` veya `y`.
  final String axis;
  final bool valid;
  final double control;
  final double? raw;
  final double? filtered;
  final double? normalized;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final raw = this.raw;
    final filtered = this.filtered;
    final normalized = this.normalized;
    final valueColor = valid
        ? theme.colorScheme.onSurface
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    label,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    valid ? formatSignedValue(control) : '—',
                    key: Key('control-$axis-value'),
                    textAlign: TextAlign.end,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: valueColor,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            _ControlBar(value: valid ? control : null, color: color),
            const SizedBox(height: 6),
            Wrap(
              spacing: 14,
              runSpacing: 2,
              children: [
                _InlineStat(
                  label: 'ham',
                  value: raw == null ? '—' : formatAxisValue(raw),
                ),
                _InlineStat(
                  label: 'filtre Δ',
                  value: filtered == null ? '—' : formatSignedValue(filtered),
                  valueKey: Key('filtered-$axis-value'),
                ),
                _InlineStat(
                  label: 'normalize',
                  value: normalized == null
                      ? '—'
                      : formatSignedValue(normalized),
                  valueKey: Key('normalized-$axis-value'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// −1…+1 aralığında iki yönlü gösterge. Geçersiz çıktıda ([value] `null`)
/// yalnızca soluk iz çizilir; geçerli nötr çıktıda ortada renkli bir işaret
/// görünür.
class _ControlBar extends StatelessWidget {
  const _ControlBar({required this.value, required this.color});

  final double? value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = this.value;
    return SizedBox(
      height: 14,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final half = width / 2;
          final fraction = value == null ? 0.0 : value.clamp(-1.0, 1.0);
          final barWidth = half * fraction.abs();
          final left = fraction >= 0 ? half : half - barWidth;
          const thumb = 14.0;
          final thumbLeft = (half + half * fraction - thumb / 2).clamp(
            0.0,
            width - thumb,
          );
          return Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 3,
                bottom: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: value == null
                        ? scheme.surfaceContainerHighest.withValues(alpha: 0.5)
                        : scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              if (value != null)
                Positioned(
                  left: left,
                  top: 3,
                  bottom: 3,
                  width: barWidth,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              Positioned(
                left: half - 1,
                top: 0,
                bottom: 0,
                width: 2,
                child: ColoredBox(
                  color: scheme.outline.withValues(
                    alpha: value == null ? 0.4 : 1,
                  ),
                ),
              ),
              if (value != null)
                Positioned(
                  left: thumbLeft,
                  top: 0,
                  width: thumb,
                  height: thumb,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.onSurface, width: 2),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _InlineStat extends StatelessWidget {
  const _InlineStat({
    required this.label,
    required this.value,
    this.unit,
    this.valueKey,
  });

  final String label;
  final String value;
  final String? unit;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final small = TextStyle(color: muted, fontSize: 13);
    final unit = this.unit;
    // Wrap: dar ekranda veya büyük yazıda taşmak yerine alt satıra geçer.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        Text('$label ', style: small),
        Text(
          value,
          key: valueKey,
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            fontFamily: 'monospace',
            fontSize: 13,
          ),
        ),
        if (unit != null) Text(' $unit', style: small),
      ],
    );
  }
}

class _Footnote extends StatelessWidget {
  const _Footnote({required this.config});

  final TiltConfig config;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      'Geçici teknik doğrulama ekranı. Ham değerler cihazın sensör '
      'ekseninde, filtresiz ve kalibrasyonsuzdur (gösterge ±'
      '${kAxisIndicatorRange.toStringAsFixed(0)} m/s²). Kontrol çıktısı: '
      'nötr referans çıkarılır, low-pass filtre (τ = '
      '${config.filterTimeConstantSeconds} s) uygulanır, '
      '${config.sensitivity} m/s² ile ölçeklenip −1…+1 aralığına sınırlanır '
      've ${config.deadZone} ölü bölge uygulanır. "filtre Δ" nötr referansa '
      'göre sapmadır. Eksenler ekran/oyun eksenine eşlenmemiştir; işaretler '
      'ham sensör eksenleriyle aynıdır.',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
