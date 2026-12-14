import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../design/denge_components.dart';
import '../design/denge_theme.dart';
import '../game/multiplayer/maze_painter.dart';
import '../game/multiplayer/snapshot_interpolator.dart';
import '../multiplayer/models/room_models.dart';
import '../multiplayer/models/round_models.dart';
import '../multiplayer/multiplayer_controller.dart';
import '../multiplayer/multiplayer_sensor_bridge.dart';
import '../sensors/tilt_reading.dart';
import 'calibration_status.dart';
import 'multiplayer_connection_banner.dart';
import 'multiplayer_widgets.dart';

/// Multiplayer oyun ekranı (Aşama 4.2).
///
/// Frekanslar ayrıdır: sensör örnekleme (servis), girdi gönderimi (30 Hz,
/// köprü), snapshot alımı (ağ, ~30 Hz) ve çizim (ekran yenileme hızı, ticker).
/// Her karede yalnızca top katmanı ([MazePainter]) yeniden çizilir; durağan
/// labirent ([MazeBoardPainter]) ayrı bir RepaintBoundary içindedir. Metin
/// göstergeleri kendi küçük bildiricilerini dinler; ekranın tamamı yalnızca
/// evre/duraklama/bağlantı değişiminde yeniden kurulur.
class MultiplayerGameScreen extends StatefulWidget {
  const MultiplayerGameScreen({
    super.key,
    required this.controller,
    required this.bridge,
    this.log,
  });

  final MultiplayerController controller;
  final MultiplayerSensorBridge bridge;

  /// Periyodik (5 sn) ölçüm özeti için; her örnek loglanmaz.
  final void Function(String message)? log;

  /// Ekranın tamamının kaç kez kurulduğu (yalnızca testler: her karede
  /// yeniden kurulmadığını doğrulamak için).
  @visibleForTesting
  static int debugBuildCount = 0;

  @override
  State<MultiplayerGameScreen> createState() => _MultiplayerGameScreenState();
}

/// Çizim ve ölçüm özeti (5 Hz güncellenir).
class _RenderStats {
  const _RenderStats({
    required this.drawn,
    required this.fps,
    required this.avgBuildMs,
    required this.avgRasterMs,
    required this.maxTotalMs,
  });

  final Offset? drawn;
  final double? fps;
  final double? avgBuildMs;
  final double? avgRasterMs;
  final double? maxTotalMs;
}

/// İki oyuncunun kontrol geçerliliği (yalnızca değişince bildirilir).
@immutable
class _ControlFlags {
  const _ControlFlags(this.x, this.y);

  final bool x;
  final bool y;

  @override
  bool operator ==(Object other) => other is _ControlFlags && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

/// Labirent çevresindeki çerçeve payı (dp).
const double _kMazeInset = 6;

/// Etkin (duraklatılmamış) turda bu süre snapshot gelmezse kontrol durumları
/// bayat sayılır (Aşama 4.4). Sunucu ~30 Hz gönderir; sessiz bir ağ kaybında
/// istemcinin kendi ping'i kopmayı ancak 4–8 sn'de fark eder.
const Duration _kSnapshotStaleAfter = Duration(milliseconds: 1500);

enum _BodySlot { maze, panel }

/// Son "normal" (geçici bant/bildirim yokken) yerleşimin labirent geometrisi.
class _BodyLayoutMemo {
  Size? size;
  double panelCap = 0;
  double side = 0;
  double top = 0;
}

/// Labirent + alt panel yerleşimi (Aşama 4.4).
///
/// Normalde eski sütunla aynıdır: panel içeriği kadar (en çok [panelCap]) yer
/// alır, labirent kalan alandaki en büyük kare olarak ortalanır. Bağlantı
/// bandı veya bildirim gibi geçici bir içerik görünürken ([freeze]) labirent
/// son normal yerleşimdeki konumunda ve boyutunda kalır; panel labirentin
/// altındaki alanın tamamını alır ve içerik sığmazsa kendi içinde kayar.
/// Böylece bant açılıp kapanınca labirent küçülüp büyümez, yerinden oynamaz.
/// Ekran boyutu değişirse (döndürme vb.) geometri yeniden hesaplanır.
class _GameBodyLayout extends MultiChildLayoutDelegate {
  _GameBodyLayout({required this.memo, required this.freeze, required this.gap, required this.panelCap});

  final _BodyLayoutMemo memo;
  final bool freeze;
  final double gap;
  final double panelCap;

  @override
  void performLayout(Size size) {
    final frozen = freeze && memo.size == size && memo.panelCap == panelCap;
    final double side;
    final double top;
    final double panelTop;
    if (frozen) {
      side = memo.side;
      top = memo.top;
      panelTop = math.min(size.height, top + side + gap);
      layoutChild(_BodySlot.panel, BoxConstraints.tightFor(width: size.width, height: size.height - panelTop));
    } else {
      final panel = layoutChild(
        _BodySlot.panel,
        BoxConstraints(minWidth: size.width, maxWidth: size.width, maxHeight: math.min(panelCap, size.height)),
      );
      final area = math.max(0.0, size.height - gap - panel.height);
      side = math.min(size.width, area);
      top = (area - side) / 2;
      panelTop = size.height - panel.height;
      memo
        ..size = size
        ..panelCap = panelCap
        ..side = side
        ..top = top;
    }
    layoutChild(_BodySlot.maze, BoxConstraints.tight(Size.square(side)));
    positionChild(_BodySlot.maze, Offset((size.width - side) / 2, top));
    positionChild(_BodySlot.panel, Offset(0, panelTop));
  }

  @override
  bool shouldRelayout(_GameBodyLayout oldDelegate) =>
      oldDelegate.freeze != freeze ||
      oldDelegate.gap != gap ||
      oldDelegate.panelCap != panelCap ||
      !identical(oldDelegate.memo, memo);
}

class _MultiplayerGameScreenState extends State<MultiplayerGameScreen>
    with SingleTickerProviderStateMixin {
  final SnapshotInterpolator _interp = SnapshotInterpolator();
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  final ValueNotifier<_RenderStats> _stats = ValueNotifier<_RenderStats>(
    const _RenderStats(drawn: null, fps: null, avgBuildMs: null, avgRasterMs: null, maxTotalMs: null),
  );
  final ValueNotifier<_ControlFlags> _flags = ValueNotifier<_ControlFlags>(const _ControlFlags(false, false));

  /// Etkin turda [_kSnapshotStaleAfter] boyunca snapshot gelmedi (yalnızca değişince bildirilir).
  final ValueNotifier<bool> _stale = ValueNotifier<bool>(false);
  Duration? _lastSnapshotAt;
  late final Ticker _ticker;
  late MazePainter _painter;
  late MazeBoardPainter _board;
  bool _diagnosticsOpen = false;

  /// Labirentin bant/bildirim açılınca yerinde kalması için son normal geometri.
  final _BodyLayoutMemo _layoutMemo = _BodyLayoutMemo();
  final ScrollController _panelScroll = ScrollController();
  bool _transientShown = false;

  /// Bağlı tur görünümü. `room_resumed` aynı tur için yeni bir [RoundView]
  /// verir: nesne değişince interpolasyon tamponu temizlenir ve yetkili
  /// snapshot yeni başlangıç noktası olur.
  RoundView? _attached;

  // Çizim ölçümleri.
  int _framesInWindow = 0;
  Duration? _windowStart;
  final List<double> _buildMs = [];
  final List<double> _rasterMs = [];
  Duration? _lastLog;
  int _snapshotsInWindow = 0;
  Duration? _snapWindowStart;
  double? _snapshotHz;

  MultiplayerController get _c => widget.controller;
  Duration _now() => widget.bridge.clock();

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onFrame);
    // Veri akışı kesilip geri gelince (nadir) yerleşim sabitlenir/serbest kalır.
    _stale.addListener(_onStaleChanged);
    _c.addSnapshotListener(_onSnapshot);
    _c.addListener(_onControllerChanged);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _attachRound();
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _c.removeSnapshotListener(_onSnapshot);
    _c.removeListener(_onControllerChanged);
    _ticker.dispose();
    _panelScroll.dispose();
    _frame.dispose();
    _stats.dispose();
    _flags.dispose();
    _stale.dispose();
    super.dispose();
  }

  void _attachRound() {
    final round = _c.round;
    if (round == null) return;
    if (!identical(_attached, round)) {
      _attached = round;
      _interp.reset();
      _interp.add(round.snapshot, _now());
      _updateFlags(round.snapshot);
      _lastSnapshotAt = _now();
      _stale.value = false;
      _board = MazeBoardPainter(
        level: round.start.level,
        ballRadius: round.start.physics.ballRadius,
        inset: _kMazeInset,
      );
      _painter = MazePainter(
        level: round.start.level,
        ballRadius: round.start.physics.ballRadius,
        ballPosition: _ballPosition,
        active: _controlsActive,
        inset: _kMazeInset,
        repaint: _frame,
      );
    }
    final result = round.result;
    if (result != null) _interp.setFinal(result.ball);
    _updateTicker(round);
  }

  void _updateFlags(GameSnapshot s) {
    _flags.value = _ControlFlags(s.controlX.valid, s.controlY.valid);
  }

  void _updateTicker(RoundView round) {
    final animate = !round.isFinished && round.aborted == null;
    if (animate && !_ticker.isActive) {
      _ticker.start();
    } else if (!animate && _ticker.isActive) {
      _ticker.stop();
      _frame.value++; // kesin son konum bir kez çizilir
      _refreshDrawnAfterFrame();
    }
  }

  /// Ticker durduktan sonra son çizilen konumu tanılamaya yansıtır.
  void _refreshDrawnAfterFrame() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final s = _stats.value;
      _stats.value = _RenderStats(
        drawn: _painter.lastDrawnBall,
        fps: s.fps,
        avgBuildMs: s.avgBuildMs,
        avgRasterMs: s.avgRasterMs,
        maxTotalMs: s.maxTotalMs,
      );
    });
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _attachRound();
  }

  void _onStaleChanged() {
    if (mounted) setState(() {});
  }

  void _onSnapshot(GameSnapshot snapshot) {
    final now = _now();
    _interp.add(snapshot, now);
    _updateFlags(snapshot);
    _lastSnapshotAt = now;
    if (_stale.value) _stale.value = false;
    _snapshotsInWindow++;
    final start = _snapWindowStart ??= now;
    if (now - start >= const Duration(seconds: 2)) {
      _snapshotHz = (_snapshotsInWindow - 1) * 1e6 / (now - start).inMicroseconds;
      _snapshotsInWindow = 1;
      _snapWindowStart = now;
    }
    if (snapshot.phase.isTerminal) {
      _frame.value++;
      _refreshDrawnAfterFrame();
    }
  }

  Offset? _ballPosition() {
    final ball = _interp.sample(_now());
    return ball == null ? null : Offset(ball.x, ball.y);
  }

  bool _controlsActive() {
    final s = _c.latestSnapshot.value;
    // Kendi bağlantımız yokken veya veri akışı kesikken son snapshot bayattır:
    // top "aktif" çizilmez.
    return _c.isConnected &&
        !_stale.value &&
        s != null &&
        s.phase == GamePhase.playing &&
        s.controlX.valid &&
        s.controlY.valid;
  }

  /// Duraklatılmamış etkin turda snapshot akışı kesildi mi? Sunucu duraklamada
  /// snapshot göndermez; o durum ayrıca (duraklama katmanı) gösterilir.
  void _updateStale(Duration now) {
    final last = _lastSnapshotAt;
    final stale = last != null &&
        _c.isConnected &&
        !_c.isRoundPaused &&
        (_c.latestSnapshot.value?.phase.isActive ?? false) &&
        now - last > _kSnapshotStaleAfter;
    if (stale != _stale.value) _stale.value = stale;
  }

  void _onFrame(Duration _) {
    _frame.value++;
    final now = _now();
    _updateStale(now);
    _framesInWindow++;
    final start = _windowStart ??= now;
    final span = now - start;
    if (span >= const Duration(milliseconds: 200)) {
      final fps = (_framesInWindow - 1) * 1e6 / span.inMicroseconds;
      _framesInWindow = 1;
      _windowStart = now;
      double? avg(List<double> v) => v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;
      _stats.value = _RenderStats(
        drawn: _painter.lastDrawnBall,
        fps: fps,
        avgBuildMs: avg(_buildMs),
        avgRasterMs: avg(_rasterMs),
        maxTotalMs: _buildMs.isEmpty
            ? null
            : [for (var i = 0; i < _buildMs.length; i++) _buildMs[i] + _rasterMs[i]]
                .reduce((a, b) => a > b ? a : b),
      );
      _maybeLog(now);
    }
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _buildMs.add(t.buildDuration.inMicroseconds / 1000);
      _rasterMs.add(t.rasterDuration.inMicroseconds / 1000);
    }
    while (_buildMs.length > 240) {
      _buildMs.removeAt(0);
      _rasterMs.removeAt(0);
    }
  }

  /// 5 saniyede bir tek satırlık ölçüm özeti (her örnek loglanmaz).
  void _maybeLog(Duration now) {
    final log = widget.log;
    if (log == null) return;
    final last = _lastLog;
    if (last != null && now - last < const Duration(seconds: 5)) return;
    _lastLog = now;
    final s = _c.latestSnapshot.value;
    final view = widget.bridge.view.value;
    final sender = widget.bridge.sender;
    final st = _stats.value;
    String f(double? v, [int d = 1]) => v == null ? '-' : v.toStringAsFixed(d);
    log('olcum sensorHz=${f(view.measuredHz)} inputHz=${f(sender.measuredHz)} '
        'inputGonderilen=${sender.stats.sent} null=${sender.stats.sentNull} '
        'inputHata=${_c.inputErrors}${_c.lastInputErrorCode == null ? '' : '(${_c.lastInputErrorCode})'} '
        'snapshotHz=${f(_snapshotHz)} seq=${s?.seq} tick=${s?.tick} faz=${s?.phase.name} '
        'paused=${s?.paused} baglanti=${_c.isConnected ? 'cevrimici' : _c.reconnectStatus.name} '
        'seqGirdi=${sender.nextSeq} '
        'yetkili=(${f(s?.ball.x, 2)},${f(s?.ball.y, 2)}) '
        'cizilen=(${f(st.drawn?.dx, 2)},${f(st.drawn?.dy, 2)}) '
        'fps=${f(st.fps)} build=${f(st.avgBuildMs, 2)}ms raster=${f(st.avgRasterMs, 2)}ms '
        'maxKare=${f(st.maxTotalMs, 2)}ms kendiDeger=${f(sender.stats.lastValue, 3)}');
  }

  @override
  Widget build(BuildContext context) {
    final round = _c.round;
    if (round == null) return const SizedBox.shrink();
    MultiplayerGameScreen.debugBuildCount++;
    final role = round.start.roleOf(_c.playerId);
    // Veri akışı kesikken kontrol alanı tek satıra döner: labirent yine yerinde kalır.
    final transient = _BottomPanel.hasTransientContent(_c) || _stale.value;
    if (transient && !_transientShown) {
      // Yeni bant/bildirim panelin en üstünde: panel kaydırılmışsa görünür kılınır.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && _panelScroll.hasClients) _panelScroll.jumpTo(0);
      });
    }
    _transientShown = transient;
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = constraints.maxWidth < 360 ? DengeSpacing.sm : DengeSpacing.md;
        final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 800.0;
        return Padding(
          key: const Key('mp-game-screen'),
          padding: EdgeInsets.fromLTRB(side, DengeSpacing.xs, side, DengeSpacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Oyun içi kompakt gösterge: metin ölçeği en fazla 1,4× (labirent
              // küçük ekranda da büyük kalsın; bölüm ve rol lobide tam ölçekte).
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.4,
                child: _TopBar(controller: _c, round: round, role: role),
              ),
              const SizedBox(height: DengeSpacing.xs),
              Expanded(
                child: CustomMultiChildLayout(
                  delegate: _GameBodyLayout(
                    memo: _layoutMemo,
                    freeze: transient,
                    gap: DengeSpacing.xs,
                    // Labirent her zaman en az yarı yüksekliği korur; panel
                    // büyürse (büyük metin, teknik bilgiler) kendi içinde kayar.
                    panelCap: height * (height < 700 ? 0.36 : 0.44),
                  ),
                  children: [
                    LayoutId(
                      id: _BodySlot.maze,
                      child: Semantics(
                        container: true,
                        label: 'Labirent: ${round.start.level.name}',
                        child: Stack(
                          key: const Key('mp-maze-area'),
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: CustomPaint(
                                key: const Key('mp-maze-board'),
                                painter: _board,
                                isComplex: true,
                              ),
                            ),
                            RepaintBoundary(
                              child: CustomPaint(key: const Key('mp-maze'), painter: _painter),
                            ),
                            // Labirent üstü katmanlar kısa durum verir; büyük metinde
                            // dar labirentte kelime ortasından kırılmasın diye ölçek
                            // en fazla 1,15× (ayrıntılar alt panelde tam ölçekte).
                            MediaQuery.withClampedTextScaling(
                              maxScaleFactor: 1.15,
                              child: _SensorHint(controller: _c, round: round, bridge: widget.bridge),
                            ),
                            MediaQuery.withClampedTextScaling(
                              maxScaleFactor: 1.15,
                              child: _MazeOverlay(controller: _c, round: round),
                            ),
                          ],
                        ),
                      ),
                    ),
                    LayoutId(
                      id: _BodySlot.panel,
                      child: SingleChildScrollView(
                        key: const Key('mp-game-panel'),
                        controller: _panelScroll,
                        child: _BottomPanel(
                          controller: _c,
                          round: round,
                          role: role,
                          bridge: widget.bridge,
                          flags: _flags,
                          stale: _stale,
                          diagnosticsOpen: _diagnosticsOpen,
                          onToggleDiagnostics: () => setState(() => _diagnosticsOpen = !_diagnosticsOpen),
                          diagnostics: _Diagnostics(
                            controller: _c,
                            round: round,
                            bridge: widget.bridge,
                            stats: _stats,
                            snapshotHz: () => _snapshotHz,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String _difficultyCaps(LevelDifficulty d) => switch (d) {
      LevelDifficulty.easy => 'KOLAY',
      LevelDifficulty.medium => 'ORTA',
      LevelDifficulty.hard => 'ZOR',
    };

// ---------------------------------------------------------------------------
// Üst çubuk
// ---------------------------------------------------------------------------

class _TopBar extends StatelessWidget {
  const _TopBar({required this.controller, required this.round, required this.role});

  final MultiplayerController controller;
  final RoundView round;
  final PlayerRole? role;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final level = round.start.level;
    final role = this.role;
    final c = controller;
    // Aşama 4.4: dar çipte "Yeniden bağlanılıyor…" kırpılıyordu ("…bağlanılı…").
    // Çipte kısa etiket; tam açıklama bantta ve ekran okuyucu adında. Etiket
    // kısaltılmaz, gerekirse bütünüyle küçülür (üst çubuğun yüksekliği sabit).
    final (String label, String spoken, Color color, IconData icon, bool busy) = c.isConnected
        ? ('Bağlı', 'Bağlantı durumu: bağlı', DengeColors.goal, Icons.cloud_done_rounded, false)
        : c.isReconnecting
            ? ('Bağlanıyor…', 'Bağlantı durumu: yeniden bağlanılıyor', DengeColors.warning,
                Icons.cloud_sync_rounded, true)
            : ('Bağlantı yok', 'Bağlantı durumu: bağlantı yok', DengeColors.danger, Icons.cloud_off_rounded, false);
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'BÖLÜM · ${_difficultyCaps(level.difficulty)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelMedium?.copyWith(color: DengeColors.textMuted),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      level.name,
                      key: const Key('mp-round-level'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: DengeSpacing.xs),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.45),
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: DengeStatusLabel(
                    label: label,
                    semanticsLabel: spoken,
                    color: color,
                    icon: icon,
                    busy: busy,
                    textKey: const Key('mp-connection-chip'),
                    style: text.labelLarge,
                    scaleDown: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DengeSpacing.xs - 2),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _RoleChip(role: role),
          ),
        ],
      ),
    );
  }
}

class _RoleChip extends StatelessWidget {
  const _RoleChip({required this.role});

  final PlayerRole? role;

  @override
  Widget build(BuildContext context) {
    final role = this.role;
    final color = role == null ? DengeColors.textMuted : roleColor(role);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.sm, vertical: DengeSpacing.xxs),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(DengeRadii.pill),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            role == PlayerRole.y ? Icons.swap_vert_rounded : Icons.swap_horiz_rounded,
            size: 18,
            color: color,
          ),
          const SizedBox(width: DengeSpacing.xxs),
          Flexible(
            child: Text(
              role == null ? 'Rolün: —' : 'Rolün: ${role.wire} (${role.axisLabel})',
              key: const Key('mp-round-role'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Labirent üstü katmanlar
// ---------------------------------------------------------------------------

/// Kendi sensörüm kalibre ediliyorsa veya kalibrasyon geçersizse labirentin
/// üstünde sade bir uyarı (oynanırken veya geri sayımda).
class _SensorHint extends StatelessWidget {
  const _SensorHint({required this.controller, required this.round, required this.bridge});

  final MultiplayerController controller;
  final RoundView round;
  final MultiplayerSensorBridge bridge;

  @override
  Widget build(BuildContext context) {
    if (round.isFinished || round.aborted != null || controller.isRoundPaused) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<SensorControlView>(
      valueListenable: bridge.view,
      builder: (context, view, _) {
        final calibrating = view.calibrationStatus == TiltCalibrationStatus.calibrating;
        if (!calibrating && view.readyForPlay) return const SizedBox.shrink();
        return IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.all(_kMazeInset + DengeSpacing.xs),
              child: Container(
                key: const Key('mp-sensor-hint'),
                padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.sm, vertical: DengeSpacing.xs - 2),
                decoration: BoxDecoration(
                  color: DengeColors.background.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(DengeRadii.pill),
                  border: Border.all(color: DengeColors.warning.withValues(alpha: 0.8)),
                ),
                child: DengeStatusLabel(
                  label: calibrating ? 'Kalibre ediliyor · telefonu kıpırdatma' : 'Kalibrasyon gerekli · aşağıdan yenile',
                  color: DengeColors.warning,
                  icon: Icons.explore_rounded,
                  busy: calibrating,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Geri sayım, duraklama, sonuç ve iptal katmanı.
class _MazeOverlay extends StatelessWidget {
  const _MazeOverlay({required this.controller, required this.round});

  final MultiplayerController controller;
  final RoundView round;

  @override
  Widget build(BuildContext context) {
    final result = round.finalResult;
    if (round.aborted != null) {
      return const _Scrim(
        alpha: 0.55,
        child: _OverlayMessage(
          key: Key('mp-aborted-banner'),
          icon: Icons.block_rounded,
          color: DengeColors.warning,
          title: 'Tur iptal edildi',
        ),
      );
    }
    if (result != null) return _ResultOverlay(controller: controller, round: round, result: result);
    // Bağlantı kaynaklı duraklama: top sunucunun son yetkili konumunda durur.
    if (controller.isRoundPaused) return _PauseOverlay(controller: controller);
    return ValueListenableBuilder<GameSnapshot?>(
      valueListenable: controller.latestSnapshot,
      builder: (context, s, _) {
        if (s == null || s.phase != GamePhase.countdown) return const SizedBox.shrink();
        final seconds = (s.countdownRemainingMs / 1000).ceil().clamp(1, 99);
        return _Countdown(seconds: seconds);
      },
    );
  }
}

/// Labirenti ve topu gizlemeyen yarı saydam örtü.
class _Scrim extends StatelessWidget {
  const _Scrim({required this.alpha, required this.child});

  final double alpha;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(_kMazeInset),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: DengeColors.background.withValues(alpha: alpha),
          borderRadius: BorderRadius.circular(DengeRadii.sm),
        ),
        child: child,
      ),
    );
  }
}

class _Countdown extends StatelessWidget {
  const _Countdown({required this.seconds});

  final int seconds;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final d = constraints.biggest.shortestSide * 0.42;
          return Center(
            child: Semantics(
              container: true,
              liveRegion: true,
              label: 'Geri sayım: $seconds',
              excludeSemantics: true,
              child: Container(
                width: d,
                height: d,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: DengeColors.background.withValues(alpha: 0.82),
                  border: Border.all(color: DengeColors.textPrimary.withValues(alpha: 0.7), width: 3),
                ),
                padding: EdgeInsets.all(d * 0.12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      flex: 3,
                      child: FittedBox(
                        child: Text(
                          '$seconds',
                          key: const Key('mp-countdown'),
                          textScaler: TextScaler.noScaling,
                          style: const TextStyle(
                            fontSize: 72,
                            height: 1,
                            fontWeight: FontWeight.w900,
                            color: DengeColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    Flexible(
                      child: FittedBox(
                        child: Text(
                          'Hazırlanın',
                          textScaler: TextScaler.noScaling,
                          style: Theme.of(context).textTheme.labelLarge?.copyWith(color: DengeColors.textSecondary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Labirent üzerinde, gerekirse kendi içinde kayan bilgi kartı (taşmaz).
class _OverlayCard extends StatelessWidget {
  const _OverlayCard({super.key, required this.child, this.borderColor = DengeColors.outline});

  final Widget child;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 260;
        return SingleChildScrollView(
          padding: EdgeInsets.all(compact ? DengeSpacing.xxs + 2 : DengeSpacing.sm),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: DengeCard(
              padding: EdgeInsets.all(compact ? DengeSpacing.xs : DengeSpacing.sm + 2),
              borderColor: borderColor,
              borderWidth: 1.5,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

class _OverlayMessage extends StatelessWidget {
  const _OverlayMessage({super.key, required this.icon, required this.color, required this.title});

  final IconData icon;
  final Color color;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: _OverlayCard(
        borderColor: color,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: DengeSpacing.xs),
            Flexible(child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: color))),
          ],
        ),
      ),
    );
  }
}

/// Duraklama: labirent ve top görünür kalır; bağlantı bandı (yeniden
/// bağlanılıyor / diğer oyuncu kopuk, eylemleriyle) kartın içinde.
class _PauseOverlay extends StatelessWidget {
  const _PauseOverlay({required this.controller});

  final MultiplayerController controller;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return _Scrim(
      alpha: 0.5,
      child: Center(
        child: _OverlayCard(
          key: const Key('mp-pause-overlay'),
          borderColor: DengeColors.warning,
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.pause_circle_filled_rounded, color: DengeColors.warning),
                    const SizedBox(width: DengeSpacing.xs),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          'Oyun duraklatıldı.',
                          key: const Key('mp-paused-banner'),
                          maxLines: 1,
                          style: text.titleMedium,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DengeSpacing.xxs),
                Text(
                  controller.isReconnecting || controller.reconnectFailed
                      ? 'Bağlantın kesildi. Top yerinde bekliyor.'
                      : controller.isPeerOffline
                          ? 'Diğer oyuncunun bağlantısı kesildi. Top yerinde bekliyor.'
                          : 'Top yerinde bekliyor; bağlantı dönünce kaldığı yerden sürer.',
                  key: const Key('mp-paused-reason'),
                  style: text.bodySmall,
                ),
                const SizedBox(height: DengeSpacing.xxs),
                Text('Ayrıntılar ve seçenekler aşağıda.', style: text.bodySmall?.copyWith(color: DengeColors.textMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Sonuç: "Başardınız!" (yeşil) veya "Kaybettiniz" (tehlike rengi). Kart topun
/// bulunduğu yarının karşısına yerleşir; son konum görünür kalır.
class _ResultOverlay extends StatelessWidget {
  const _ResultOverlay({required this.controller, required this.round, required this.result});

  final MultiplayerController controller;
  final RoundView round;
  final GameResult result;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final won = result.status == ResultStatus.won;
    final color = won ? DengeColors.goal : DengeColors.danger;
    final ball = round.result?.ball ?? round.snapshot.ball;
    final field = round.start.level.fieldSize;
    final hz = round.start.timing.physicsHz;
    final seconds = hz > 0 ? result.step / hz : null;
    final alignment = ball.y > field / 2 ? Alignment.topCenter : Alignment.bottomCenter;
    return _Scrim(
      alpha: 0.3,
      child: Align(
        alignment: alignment,
        child: _OverlayCard(
          key: const Key('mp-result-banner'),
          borderColor: color,
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(won ? Icons.emoji_events_rounded : Icons.trip_origin_rounded, color: color, size: 30),
                    const SizedBox(width: DengeSpacing.xs),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          won ? 'Başardınız!' : 'Kaybettiniz',
                          key: const Key('mp-result-title'),
                          maxLines: 1,
                          style: text.headlineSmall?.copyWith(color: color),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DengeSpacing.xxs),
                Text(won ? 'Top hedefe ulaştı.' : 'Top deliğe düştü.', style: text.bodyMedium),
                if (seconds != null)
                  Text(
                    'Süre: ${seconds.toStringAsFixed(1)} sn · ${round.start.level.name}',
                    key: const Key('mp-result-time'),
                    style: text.bodySmall,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Alt panel
// ---------------------------------------------------------------------------

class _BottomPanel extends StatelessWidget {
  const _BottomPanel({
    required this.controller,
    required this.round,
    required this.role,
    required this.bridge,
    required this.flags,
    required this.stale,
    required this.diagnosticsOpen,
    required this.onToggleDiagnostics,
    required this.diagnostics,
  });

  final MultiplayerController controller;
  final RoundView round;
  final PlayerRole? role;
  final MultiplayerSensorBridge bridge;
  final ValueNotifier<_ControlFlags> flags;

  /// Etkin turda snapshot akışı kesildi (kontrol durumları bayat).
  final ValueNotifier<bool> stale;
  final bool diagnosticsOpen;
  final VoidCallback onToggleDiagnostics;
  final Widget diagnostics;

  /// Bağlantı bandı: kendi bağlantımızın kurtarılması veya diğer oyuncunun kopması.
  static bool showsConnectionBanner(MultiplayerController c) =>
      c.isReconnecting || c.reconnectFailed || c.isPeerOffline;

  /// Geçici içerik (bağlantı bandı, bildirim, hata). Görünürken labirent
  /// yerinde ve boyutunda kalır; panel kendi içinde kayar (Aşama 4.4).
  static bool hasTransientContent(MultiplayerController c) =>
      showsConnectionBanner(c) || c.notice != null || c.error != null;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final notice = c.notice;
    final error = c.error;
    // Bağlantı bandı (geri sayım, Vazgeç / Tekrar Dene) her zaman panelin en
    // üstünde; labirent üzerindeki duraklama katmanı yalnızca kısa durumu verir.
    final bannerHere = showsConnectionBanner(c);
    // Aşama 4.4: kendi bağlantımız yokken son snapshot'taki kontrol durumları
    // bayattır; güncelmiş gibi "aktif" / "kontrol yok" gösterilmez.
    final online = c.isConnected;
    final result = round.finalResult;
    final over = result != null || round.aborted != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result != null) ...[
          _ResultActions(controller: c, won: result.status == ResultStatus.won),
          const SizedBox(height: DengeSpacing.xs),
        ],
        if (bannerHere) ...[
          ConnectionStateBanner(controller: c),
          const SizedBox(height: DengeSpacing.xs),
        ],
        if (notice != null) ...[
          DengeNotice(
            key: const Key('mp-notice'),
            tone: switch (c.noticeKind) {
              NoticeKind.success => DengeNoticeTone.success,
              NoticeKind.info => DengeNoticeTone.info,
              NoticeKind.warning => DengeNoticeTone.warning,
            },
            message: notice,
            onDismiss: c.dismissNotice,
          ),
          const SizedBox(height: DengeSpacing.xs),
        ],
        if (error != null) ...[
          DengeNotice(key: const Key('mp-error'), tone: DengeNoticeTone.error, message: error),
          const SizedBox(height: DengeSpacing.xs),
        ],
        if (!over) DengeCard(
          padding: const EdgeInsets.all(DengeSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListenableBuilder(
                listenable: Listenable.merge([flags, stale]),
                builder: (context, _) {
                  final f = flags.value;
                  // Kendi bağlantımız yokken (veya veri akışı kesikken) iki göstergenin
                  // yerine tek, tam genişlikte durum satırı (dar ekranda kelime bölünmez).
                  if (!online) {
                    return const _OfflineControls(
                      icon: Icons.cloud_off_rounded,
                      message: 'Bağlantın yok; kontrol durumu bilinmiyor.',
                    );
                  }
                  if (stale.value) {
                    return const _OfflineControls(
                      icon: Icons.sync_problem_rounded,
                      message: 'Sunucudan veri gelmiyor; kontrol durumu bilinmiyor.',
                    );
                  }
                  final x = _ControlPill(role: PlayerRole.x, valid: f.x, mine: role == PlayerRole.x);
                  final y = _ControlPill(role: PlayerRole.y, valid: f.y, mine: role == PlayerRole.y);
                  // Büyük metinde yan yana sığmaz (kelime ortasından kırılırdı): alt alta.
                  if (MediaQuery.textScalerOf(context).scale(10) > 14) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [x, const SizedBox(height: DengeSpacing.xs - 2), y],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: x),
                      const SizedBox(width: DengeSpacing.xs),
                      Expanded(child: y),
                    ],
                  );
                },
              ),
              ValueListenableBuilder<SensorControlView>(
                valueListenable: bridge.view,
                builder: (context, view, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (role != null) ...[
                      const SizedBox(height: DengeSpacing.sm),
                      _OwnTiltMeter(role: role!, view: view),
                    ],
                    const SizedBox(height: DengeSpacing.sm),
                    _CalibrationLine(view: view, onCalibrate: bridge.calibrate),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: DengeSpacing.xxs),
        _DiagnosticsSection(
          key: const Key('mp-round-panel'),
          open: diagnosticsOpen,
          onToggle: onToggleDiagnostics,
          leave: TextButton.icon(
            key: const Key('mp-leave-game-button'),
            onPressed: c.canLeave ? c.leaveRoom : null,
            style: TextButton.styleFrom(foregroundColor: DengeColors.textSecondary),
            icon: const Icon(Icons.logout_rounded, size: 20),
            label: const Text('Odadan Ayrıl'),
          ),
          child: diagnostics,
        ),
      ],
    );
  }
}

/// Sonuçtan sonra: ev sahibi "Lobiye Dön" (yeniden deneme lobiden), misafir
/// bekleme metni. Sunucunun desteklemediği bir eylem (ör. anında yeniden
/// başlatma) yoktur.
class _ResultActions extends StatelessWidget {
  const _ResultActions({required this.controller, required this.won});

  final MultiplayerController controller;
  final bool won;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    if (!c.isHost) {
      return Container(
        padding: const EdgeInsets.all(DengeSpacing.sm),
        decoration: BoxDecoration(
          color: DengeColors.surface,
          borderRadius: BorderRadius.circular(DengeRadii.md),
          border: Border.all(color: DengeColors.outlineSoft),
        ),
        child: Row(
          children: [
            const Icon(Icons.hourglass_top_rounded, color: DengeColors.textSecondary, size: 20),
            const SizedBox(width: DengeSpacing.xs),
            Expanded(
              child: Text(
                won
                    ? 'Ev sahibinin lobiye dönmesi bekleniyor.'
                    : 'Ev sahibinin lobiye dönmesi bekleniyor; orada yeniden deneyebilirsiniz.',
                key: const Key('mp-wait-host'),
                style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DengePrimaryButton(
          buttonKey: const Key('mp-return-button'),
          compact: true,
          label: 'Lobiye Dön',
          icon: Icons.replay_rounded,
          busy: c.isBusy(MultiplayerAction.returnToLobby),
          onPressed: c.canReturnToLobby ? c.returnToLobby : null,
        ),
        if (!won) ...[
          const SizedBox(height: DengeSpacing.xxs),
          Text(
            'Tekrar denemek için lobiye dönün; ikiniz hazır olunca yeniden başlatabilirsiniz.',
            textAlign: TextAlign.center,
            style: text.bodySmall,
          ),
        ],
      ],
    );
  }
}

/// Kontrol durumları bilinmezken göstergelerin yerine (Aşama 4.4): kendi
/// bağlantımız yok ya da etkin turda snapshot akışı kesik.
///
/// Son snapshot bayattır: fiziksel testte bu sırada "X: aktif" görünüyordu.
/// Güncel durum bilinmediği için rol başına durum gösterilmez; kendi eğimimiz
/// de sunucuya ulaşmıyor olabilir. Simge + metin (yalnızca renge dayanmaz).
class _OfflineControls extends StatelessWidget {
  const _OfflineControls({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('mp-controls-offline'),
      padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.xs, vertical: DengeSpacing.xs - 2),
      decoration: BoxDecoration(
        color: DengeColors.surface,
        borderRadius: BorderRadius.circular(DengeRadii.md),
        border: Border.all(color: DengeColors.outlineSoft),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: DengeColors.textMuted),
          const SizedBox(width: DengeSpacing.xs),
          Expanded(
            child: Text(
              message,
              key: const Key('mp-controls-offline-text'),
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: DengeColors.textSecondary,
                    letterSpacing: 0,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Bir oyuncunun kontrol durumu: rol rozeti + metin + simge (yalnızca renge
/// dayanmaz).
class _ControlPill extends StatelessWidget {
  const _ControlPill({required this.role, required this.valid, required this.mine});

  final PlayerRole role;
  final bool valid;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final color = roleColor(role);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.xs, vertical: DengeSpacing.xs - 2),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: valid ? 0.14 : 0.04), DengeColors.surface),
        borderRadius: BorderRadius.circular(DengeRadii.md),
        border: Border.all(color: color.withValues(alpha: valid ? 0.75 : 0.25)),
      ),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: valid ? color : Colors.transparent,
              border: Border.all(color: color.withValues(alpha: valid ? 1 : 0.5), width: 1.5),
            ),
            child: Text(
              role.wire,
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                color: valid ? DengeColors.onAccent : color.withValues(alpha: 0.8),
              ),
            ),
          ),
          const SizedBox(width: DengeSpacing.xs - 2),
          Expanded(
            child: Text(
              '${role.wire}${mine ? ' (sen)' : ''}: ${valid ? 'aktif' : 'kontrol yok'}',
              key: Key('mp-control-${role.wire.toLowerCase()}'),
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: valid ? DengeColors.textPrimary : DengeColors.textMuted,
                    letterSpacing: 0,
                  ),
            ),
          ),
          Icon(
            valid ? Icons.check_circle_rounded : Icons.pause_circle_outline_rounded,
            size: 18,
            color: valid ? color : DengeColors.textMuted,
          ),
        ],
      ),
    );
  }
}

/// Kendi ekseninin eğimi: değer, yön okları ve ortası işaretli çubuk.
class _OwnTiltMeter extends StatelessWidget {
  const _OwnTiltMeter({required this.role, required this.view});

  final PlayerRole role;
  final SensorControlView view;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final color = roleColor(role);
    final value = axisValueForRole(view.control, role);
    final fraction = (value ?? 0.0).clamp(-1.0, 1.0);
    final x = role == PlayerRole.x;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Eğimin (${role.wire}, ${x ? 'sağ +' : 'aşağı +'}): ${value == null ? '—' : value.toStringAsFixed(2)}',
          key: const Key('mp-own-tilt'),
          style: text.titleSmall?.copyWith(color: color),
        ),
        const SizedBox(height: DengeSpacing.xxs + 2),
        Row(
          children: [
            Icon(x ? Icons.arrow_back_rounded : Icons.arrow_upward_rounded, size: 18, color: DengeColors.textMuted),
            const SizedBox(width: DengeSpacing.xxs),
            Expanded(
              child: SizedBox(
                height: 18,
                child: LayoutBuilder(
                  builder: (context, c) {
                    final w = c.maxWidth;
                    final half = w / 2;
                    final fill = half * fraction.abs();
                    final thumb = (half + half * fraction).clamp(9.0, w - 9.0);
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 5,
                          height: 8,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: DengeColors.surfaceHighest,
                              borderRadius: BorderRadius.circular(DengeRadii.pill),
                            ),
                          ),
                        ),
                        if (value != null)
                          Positioned(
                            left: fraction >= 0 ? half : half - fill,
                            width: fill,
                            top: 5,
                            height: 8,
                            child: DecoratedBox(
                              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(DengeRadii.pill)),
                            ),
                          ),
                        Positioned(
                          left: half - 1,
                          width: 2,
                          top: 1,
                          bottom: 1,
                          child: const ColoredBox(color: DengeColors.textMuted),
                        ),
                        if (value != null)
                          Positioned(
                            left: thumb - 9,
                            top: 0,
                            width: 18,
                            height: 18,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: color,
                                border: Border.all(color: DengeColors.background, width: 2),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
            const SizedBox(width: DengeSpacing.xxs),
            Icon(x ? Icons.arrow_forward_rounded : Icons.arrow_downward_rounded, size: 18, color: DengeColors.textMuted),
          ],
        ),
      ],
    );
  }
}

class _CalibrationLine extends StatelessWidget {
  const _CalibrationLine({required this.view, required this.onCalibrate});

  final SensorControlView view;
  final bool Function() onCalibrate;

  @override
  Widget build(BuildContext context) {
    final state = calibrationStateOf(view);
    final calibrating = view.calibrationStatus == TiltCalibrationStatus.calibrating;
    return Wrap(
      spacing: DengeSpacing.xs,
      runSpacing: DengeSpacing.xxs,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        DengeStatusLabel(
          label: state.text,
          color: state.color,
          icon: state.icon,
          busy: state.busy,
          textKey: const Key('mp-calibration-status'),
          style: Theme.of(context).textTheme.labelLarge,
        ),
        OutlinedButton.icon(
          key: const Key('mp-calibrate-button'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 40),
            padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.sm),
          ),
          onPressed: view.listening && !calibrating ? onCalibrate : null,
          icon: const Icon(Icons.my_location_rounded, size: 18),
          label: Text(view.isCalibrated ? 'Yeniden Kalibre Et' : 'Kalibre Et'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Teknik bilgiler (varsayılan kapalı)
// ---------------------------------------------------------------------------

class _DiagnosticsSection extends StatelessWidget {
  const _DiagnosticsSection({
    super.key,
    required this.open,
    required this.onToggle,
    required this.leave,
    required this.child,
  });

  final bool open;
  final VoidCallback onToggle;
  final Widget leave;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              expanded: open,
              child: TextButton.icon(
                key: const Key('mp-diagnostics-toggle'),
                onPressed: onToggle,
                style: TextButton.styleFrom(foregroundColor: DengeColors.textSecondary),
                icon: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20),
                label: const Text('Teknik bilgiler'),
              ),
            ),
            leave,
          ],
        ),
        if (open) child,
      ],
    );
  }
}

String _phaseLabel(GamePhase phase) => switch (phase) {
      GamePhase.lobby => 'Lobi',
      GamePhase.countdown => 'Geri sayım',
      GamePhase.playing => 'Oynanıyor',
      GamePhase.won => 'Kazanıldı',
      GamePhase.lost => 'Kaybedildi',
    };

class _Diagnostics extends StatelessWidget {
  const _Diagnostics({
    required this.controller,
    required this.round,
    required this.bridge,
    required this.stats,
    required this.snapshotHz,
  });

  final MultiplayerController controller;
  final RoundView round;
  final MultiplayerSensorBridge bridge;
  final ValueNotifier<_RenderStats> stats;
  final double? Function() snapshotHz;

  static String _f(double v) => v.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final mono = text.bodySmall?.copyWith(fontFamily: 'monospace', color: DengeColors.textSecondary);
    final result = round.finalResult;
    return Container(
      key: const Key('mp-diagnostics'),
      padding: const EdgeInsets.all(DengeSpacing.sm),
      decoration: BoxDecoration(
        color: DengeColors.surfaceLow,
        borderRadius: BorderRadius.circular(DengeRadii.md),
        border: Border.all(color: DengeColors.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ValueListenableBuilder<GameSnapshot?>(
            valueListenable: controller.latestSnapshot,
            builder: (context, live, _) {
              final s = live ?? round.snapshot;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Evre: ${_phaseLabel(round.phase)}',
                    key: const Key('mp-round-phase'),
                    style: text.titleSmall,
                  ),
                  Text(
                    s.phase == GamePhase.countdown
                        ? 'Kalan geri sayım: ${(s.countdownRemainingMs / 1000).toStringAsFixed(1)} sn'
                        : 'Kalan geri sayım: —',
                    key: const Key('mp-round-countdown'),
                    style: mono,
                  ),
                  Text('Snapshot #${s.seq} · adım ${s.tick}', key: const Key('mp-round-seq'), style: mono),
                  Text(
                    'Yetkili top (${_f(s.ball.x)}, ${_f(s.ball.y)}) · hız (${_f(s.ball.vx)}, ${_f(s.ball.vy)})',
                    key: const Key('mp-round-ball'),
                    style: mono,
                  ),
                ],
              );
            },
          ),
          ValueListenableBuilder<_RenderStats>(
            valueListenable: stats,
            builder: (context, st, _) {
              final drawn = st.drawn;
              final sender = bridge.sender;
              String f1(double? v) => v == null ? '–' : v.toStringAsFixed(1);
              String f2(double? v) => v == null ? '–' : v.toStringAsFixed(2);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    drawn == null
                        ? 'Çizilen top: —'
                        : 'Çizilen top (${_f(drawn.dx)}, ${_f(drawn.dy)}) · ${f1(st.fps)} kare/sn',
                    key: const Key('mp-drawn-ball'),
                    style: mono,
                  ),
                  Text(
                    'Kare: build ${f2(st.avgBuildMs)} ms · raster ${f2(st.avgRasterMs)} ms · en uzun ${f2(st.maxTotalMs)} ms',
                    key: const Key('mp-frame-stats'),
                    style: mono,
                  ),
                  Text(
                    'Girdi: ${sender.stats.sent} gönderildi · ${f1(sender.measuredHz)} Hz · '
                    'hata ${controller.inputErrors} · snapshot ${f1(snapshotHz())} Hz',
                    key: const Key('mp-input-stats'),
                    style: mono,
                  ),
                  Text(
                    'Sensör: ${f1(bridge.view.value.measuredHz)} Hz',
                    key: const Key('mp-sensor-stats'),
                    style: mono,
                  ),
                ],
              );
            },
          ),
          Builder(builder: (context) {
            // Token içermez: yalnızca sayaçlar ve süreler.
            final r = controller.reconnectStats;
            final outage = r.lastOutage;
            return Text(
              'Yeniden bağlanma: ${r.resumes} başarılı / ${r.interruptions} kopma · '
              'son kesinti ${outage == null ? '—' : '${(outage.inMilliseconds / 1000).toStringAsFixed(2)} sn'} · '
              'SESSION_ACTIVE ${r.sessionActive} · RATE_LIMITED ${r.rateLimited}',
              key: const Key('mp-reconnect-stats'),
              style: mono,
            );
          }),
          if (result != null)
            Text(
              result.status == ResultStatus.won
                  ? 'Sonuç: kazanıldı (adım ${result.step})'
                  : 'Sonuç: kaybedildi — delik ${result.holeIndex} (adım ${result.step})',
              key: const Key('mp-round-result'),
              style: text.titleSmall,
            ),
          const SizedBox(height: DengeSpacing.xxs),
          Text(
            'Top konumu ve sonuç sunucunundur; çizim yalnızca görsel '
            'interpolasyondur (yaklaşık 67 ms gecikmeli).',
            style: text.bodySmall?.copyWith(color: DengeColors.textMuted),
          ),
        ],
      ),
    );
  }
}
