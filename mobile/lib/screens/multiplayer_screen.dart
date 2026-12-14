import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../multiplayer/multiplayer_controller.dart';
import '../multiplayer/multiplayer_sensor_bridge.dart';
import '../network/denge_connection.dart' show TimerFactory;
import '../sensors/accelerometer_service.dart';
import 'multiplayer_connect_screen.dart';
import 'multiplayer_game_screen.dart';
import 'multiplayer_lobby_screen.dart';

/// Multiplayer akışının tek rotası. Kontrolcüyü (tek WebSocket bağlantısı) ve
/// sensör köprüsünü (tek sensör aboneliği) bu rota sahiplenir: bağlantı,
/// lobi ve oyun görünümleri arasında geçişte yeni bağlantı veya abonelik
/// açılmaz. Rotadan çıkılınca oda üyeliği sonlanır, bağlantı ve sensör
/// kapanır.
class MultiplayerScreen extends StatefulWidget {
  const MultiplayerScreen({
    super.key,
    required this.createController,
    required this.sensorSource,
    this.clock,
    this.timerFactory,
    this.log,
  });

  final MultiplayerControllerFactory createController;
  final AccelerometerSource sensorSource;

  /// Sensör, girdi ve çizim için monoton saat (testlerde sahte).
  final Duration Function()? clock;
  final TimerFactory? timerFactory;

  /// Periyodik ölçüm özeti (varsayılan: yalnızca debug derlemede debugPrint).
  final void Function(String message)? log;

  @override
  State<MultiplayerScreen> createState() => _MultiplayerScreenState();
}

class _MultiplayerScreenState extends State<MultiplayerScreen>
    with WidgetsBindingObserver {
  late final MultiplayerController _controller;
  late final MultiplayerSensorBridge _bridge;

  @override
  void initState() {
    super.initState();
    _controller = widget.createController();
    _bridge = MultiplayerSensorBridge(
      controller: _controller,
      source: widget.sensorSource,
      clock: widget.clock,
      timerFactory: widget.timerFactory,
    );
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Önce kontrolcü (hidden/paused'da bağlantıyı kapatır), sonra sensör.
    _controller.handleAppLifecycle(state);
    _bridge.handleAppLifecycle(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bridge.dispose();
    // Odadaysa yanıt beklemeden leave_room gönderilir, bağlantı kapanır.
    _controller.dispose();
    super.dispose();
  }

  static void _debugLog(String message) {
    if (kDebugMode) debugPrint('[DengeMP] $message');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final inRoom = _controller.room != null;
        final inRound = inRoom && _controller.round != null;
        return PopScope(
          // Lobide/oyunda geri tuşu önce odadan ayrılır (bağlantı açık kalır).
          canPop: !inRoom,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _controller.leaveRoom();
          },
          child: Scaffold(
            appBar: inRound
                ? null
                : AppBar(title: Text(inRoom ? 'Bekleme Odası' : 'Çok Oyunculu')),
            body: SafeArea(
              top: inRound,
              child: inRound
                  ? MultiplayerGameScreen(
                      key: ValueKey(_controller.round!.roundId),
                      controller: _controller,
                      bridge: _bridge,
                      log: widget.log ?? _debugLog,
                    )
                  : inRoom
                      ? MultiplayerLobbyScreen(controller: _controller, bridge: _bridge)
                      : MultiplayerConnectScreen(controller: _controller),
            ),
          ),
        );
      },
    );
  }
}
