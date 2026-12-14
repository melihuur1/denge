// Mevcut sensör hattını (AccelerometerService → TiltProcessor → GameAxisMapper)
// multiplayer'a bağlar. Yeni sensör algoritması içermez; parametreler
// değişmez (TiltConfig varsayılanları).
//
// - Sensör aboneliği yalnızca odadayken açıktır (tek abonelik); odadan
//   çıkınca veya dispose'da kapanır. Aşama 3.4B: oda oturumu kurtarılırken
//   (bağlantı geçici olarak yokken) abonelik ve kalibrasyon korunur; arka
//   planda abonelik kapalıdır ve kalibrasyon geçersizleşir (mevcut hat).
// - Girdi döngüsü yalnızca çevrimiçi (kurtarma tamamlanmış), playing evresinde
//   ve tur duraklatılmamışken çalışır: bağlantı kopukken, diğer oyuncu
//   kopukken veya sunucu `paused` bildirirken durur. Duraklama kalkınca aynı
//   turun seq numaralandırması sürer (sıfırlanmaz); sunucu dönen oyuncunun
//   seq kaydını sıfırladığı için artan seq her iki taraf için de geçerlidir.
// - Kalibrasyon geri sayım ve oyun boyunca korunur; oyunda yeniden kalibre
//   edilebilir (bu sırada kontrol geçersizdir → null gönderilir).
// - Rol yalnızca sunucunun oda/tur kayıtlarından gelir. X oyuncusu yalnızca
//   oyunX, Y oyuncusu yalnızca oyunY gönderir. Eşleme (oyunX = −kontrolX,
//   oyunY = +kontrolY) yalnızca GameAxisMapper'da, bir kez uygulanır.
// - Girdi döngüsü yalnızca playing evresinde çalışır.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

import '../game/prototype/ball_simulation.dart' show GameControl;
import '../game/prototype/game_axis_mapper.dart';
import '../network/denge_connection.dart' show TimerFactory;
import '../sensors/accelerometer_service.dart';
import '../sensors/tilt_reading.dart';
import 'input_sender.dart';
import 'models/room_models.dart';
import 'multiplayer_controller.dart';

/// Rolün eksenini seçer. Geçersiz kontrol → `null`; geçerli nötr → `0`.
/// [control] GameAxisMapper çıktısıdır (işaret dönüşümü orada yapılmıştır).
double? axisValueForRole(GameControl control, PlayerRole role) {
  if (!control.isValid) return null;
  return role == PlayerRole.x ? control.x : control.y;
}

/// Arayüzde gösterilen sensör durumu (10 Hz güncellenir).
@immutable
class SensorControlView {
  const SensorControlView({
    required this.listening,
    required this.calibrationStatus,
    required this.calibrationProgress,
    required this.invalidReason,
    required this.failure,
    required this.control,
    required this.measuredHz,
    required this.sampleCount,
  });

  static const SensorControlView idle = SensorControlView(
    listening: false,
    calibrationStatus: TiltCalibrationStatus.uncalibrated,
    calibrationProgress: 0,
    invalidReason: TiltInvalidReason.stopped,
    failure: null,
    control: GameControl.invalid(),
    measuredHz: null,
    sampleCount: 0,
  );

  final bool listening;
  final TiltCalibrationStatus calibrationStatus;
  final double calibrationProgress;
  final TiltInvalidReason? invalidReason;
  final TiltCalibrationFailure? failure;

  /// Oyun eksenindeki kontrol (GameAxisMapper çıktısı).
  final GameControl control;
  final double? measuredHz;
  final int sampleCount;

  bool get isCalibrated => calibrationStatus == TiltCalibrationStatus.calibrated;

  /// Hazır olmak için: kalibre ve güncel geçerli kontrol.
  bool get readyForPlay => isCalibrated && control.isValid;

  @override
  bool operator ==(Object other) =>
      other is SensorControlView &&
      other.listening == listening &&
      other.calibrationStatus == calibrationStatus &&
      other.calibrationProgress == calibrationProgress &&
      other.invalidReason == invalidReason &&
      other.failure == failure &&
      other.control == control &&
      other.measuredHz == measuredHz &&
      other.sampleCount == sampleCount;

  @override
  int get hashCode => Object.hash(listening, calibrationStatus, calibrationProgress,
      invalidReason, failure, control, measuredHz, sampleCount);
}

class MultiplayerSensorBridge {
  MultiplayerSensorBridge({
    required this.controller,
    required AccelerometerSource source,
    Duration Function()? clock,
    TimerFactory? timerFactory,
    this.mapper = const GameAxisMapper(),
    this.uiInterval = const Duration(milliseconds: 100),
    Duration inputInterval = const Duration(microseconds: 33333),
    void Function(String message)? log,
  })  : _clock = clock ?? _monotonic(),
        _timers = timerFactory ?? ((d, cb) => Timer(d, cb)) {
    service = AccelerometerService(source: source, clock: _clock, log: log);
    sender = InputSender(
      transmit: controller.transmitInput,
      readValue: _readOwnAxis,
      clock: _clock,
      timerFactory: _timers,
      interval: inputInterval,
    );
    controller.setControlReady(false);
    controller.addListener(_sync);
    _sync();
  }

  final MultiplayerController controller;
  final GameAxisMapper mapper;
  final Duration uiInterval;
  final Duration Function() _clock;
  final TimerFactory _timers;

  late final AccelerometerService service;
  late final InputSender sender;

  /// 10 Hz arayüz görünümü (girdi döngüsü bunu değil, güncel durumu okur).
  final ValueNotifier<SensorControlView> view =
      ValueNotifier<SensorControlView>(SensorControlView.idle);

  Timer? _uiTimer;
  bool _inactive = false;
  bool _background = false;
  bool _disposed = false;

  Duration Function() get clock => _clock;

  /// Kendi rolü (sunucunun oda kaydından; yoksa tur kaydından).
  PlayerRole? get role =>
      controller.myRole ?? controller.round?.start.roleOf(controller.playerId);

  /// Kalibrasyonu başlatır (mevcut abonelik üzerinden). Oyun sırasındaysa
  /// geçersiz kontrol (null) hemen gönderilir.
  bool calibrate() {
    if (_disposed) return false;
    final started = service.calibrate();
    if (started) {
      sender.sendNow();
      _refreshView();
    }
    return started;
  }

  /// `inactive`: abonelik sürer, girdi null gönderilir. `resumed`: normal.
  /// `hidden/paused`: abonelik kapanır (kalibrasyon geçersizleşir), girdi
  /// durur; bağlantı kontrolcüde kapatılır (oturum korunabilir). Ön plana
  /// dönünce yeniden kalibre edilene kadar kontrol geçersizdir → null.
  void handleAppLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      case AppLifecycleState.inactive:
        if (!_inactive) {
          _inactive = true;
          sender.sendNow();
        }
      case AppLifecycleState.resumed:
        _inactive = false;
        _background = false;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _inactive = true;
        _background = true;
        sender.stop();
        service.pauseForBackground();
    }
    if (state == AppLifecycleState.resumed) service.resumeFromBackground();
    _sync();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    controller.removeListener(_sync);
    _uiTimer?.cancel();
    _uiTimer = null;
    sender.dispose();
    service.dispose();
    view.dispose();
  }

  /// Girdi döngüsünün okuduğu güncel değer (UI önbelleği kullanılmaz).
  double? _readOwnAxis() {
    if (_inactive) return null;
    final role = this.role;
    if (role == null) return null;
    final snapshot = service.snapshot();
    return axisValueForRole(mapper.map(snapshot.tilt.control), role);
  }

  /// Oda (veya kurtarılmakta olan oda oturumu) varken sensör hattı açık kalır.
  bool get _inRoom => controller.room != null;

  /// Kontrolcü durumuna göre sensör ve girdi döngüsünü açar/kapatır.
  void _sync() {
    if (_disposed) return;
    final inRoom = _inRoom;
    if (inRoom) {
      // Arka planda abonelik açılmaz (servis arka plan duraklamasını korur).
      if (!service.isRunRequested) service.start();
      if (_background) {
        _uiTimer?.cancel();
        _uiTimer = null;
      } else {
        _ensureUiTimer();
      }
    } else {
      if (service.isRunRequested) service.stop();
      _uiTimer?.cancel();
      _uiTimer = null;
      _refreshView();
    }

    final round = controller.round;
    final shouldSend = inRoom &&
        controller.isConnected &&
        !_inactive &&
        round != null &&
        round.aborted == null &&
        !round.isFinished &&
        round.snapshot.phase == GamePhase.playing &&
        !controller.isRoundPaused &&
        role != null;
    if (shouldSend) {
      sender.start(roomCode: round.roomCode, roundId: round.roundId);
    } else {
      sender.stop();
    }
  }

  void _ensureUiTimer() {
    if (_uiTimer != null) return;
    // Önce zamanlayıcı atanır: yenileme kontrolcü bildirimi tetikleyip
    // [_sync]'i yeniden çağırsa bile ikinci bir zamanlayıcı zinciri açılmaz
    // (Aşama 3.4B: ön plana dönüşte kalibrasyon kapısı değişirken görüldü).
    _uiTimer = _timers(uiInterval, _onUiTick);
    _refreshView();
  }

  void _onUiTick() {
    if (_disposed) return;
    // _uiTimer (süresi dolmuş) yenileme boyunca dolu kalır: yenileme
    // bildirim tetikleyip _sync'i çağırsa bile ikinci zamanlayıcı açılmaz.
    _refreshView();
    if (_disposed) return;
    _uiTimer = (_inRoom && !_background) ? _timers(uiInterval, _onUiTick) : null;
  }

  void _refreshView() {
    if (_disposed) return;
    final s = service.snapshot();
    final next = SensorControlView(
      listening: service.isListening,
      calibrationStatus: s.tilt.calibrationStatus,
      calibrationProgress: s.tilt.calibrationProgress,
      invalidReason: s.tilt.control.invalidReason,
      failure: s.tilt.failure,
      control: mapper.map(s.tilt.control),
      measuredHz: s.measuredHz,
      sampleCount: s.sampleCount,
    );
    view.value = next;
    controller.setControlReady(next.readyForPlay);
  }

  static Duration Function() _monotonic() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }
}
