// Oyun turu modelleri: `game_started`, `game_snapshot`, `game_result` ve
// `game_aborted` yükleri. Koordinatlar sunucunun mantıksal oyun birimidir
// (alan 320×320, +X sağ, +Y aşağı). Bu aşamada yalnızca saklanır ve
// tanılama amacıyla gösterilir; çizim veya interpolasyon yapılmaz.

import 'room_models.dart';

class Vec2 {
  const Vec2(this.x, this.y);

  final double x;
  final double y;
}

class WallRect {
  const WallRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;
}

/// Delik veya hedef dairesi; (x, y) merkezdir.
class CircleArea {
  const CircleArea({required this.x, required this.y, required this.radius});

  final double x;
  final double y;
  final double radius;
}

/// `game_started.level`: doğrulanmış bölüm geometrisi.
class LevelGeometry {
  const LevelGeometry({
    required this.id,
    required this.name,
    required this.difficulty,
    required this.fieldSize,
    required this.spawn,
    required this.walls,
    required this.holes,
    required this.goal,
  });

  final String id;
  final String name;
  final LevelDifficulty difficulty;
  final double fieldSize;
  final Vec2 spawn;
  final List<WallRect> walls;
  final List<CircleArea> holes;
  final CircleArea goal;
}

/// `game_started.physics`: sunucunun fizik sabitleri (yalnızca bilgi amaçlı).
class PhysicsInfo {
  const PhysicsInfo({
    required this.fieldSize,
    required this.ballRadius,
    required this.maxAcceleration,
    required this.maxSpeed,
    required this.friction,
    required this.timeStep,
  });

  final double fieldSize;
  final double ballRadius;
  final double maxAcceleration;
  final double maxSpeed;
  final double friction;
  final double timeStep;
}

/// `game_started.timing`.
class TimingInfo {
  const TimingInfo({
    required this.physicsHz,
    required this.snapshotHz,
    required this.countdownSteps,
    required this.countdownMs,
    required this.inputTimeoutMs,
    required this.recommendedInputHz,
    required this.maxInputHz,
  });

  final int physicsHz;
  final int snapshotHz;
  final int countdownSteps;
  final int countdownMs;
  final int inputTimeoutMs;
  final int recommendedInputHz;
  final int maxInputHz;
}

class BallState {
  const BallState({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
  });

  final double x;
  final double y;
  final double vx;
  final double vy;
}

/// Bir eksenin sunucudaki kontrol durumu. Geçersizse [value] `null`.
class ControlStatus {
  const ControlStatus({required this.valid, required this.value});

  final bool valid;
  final double? value;
}

enum ResultStatus { won, lost }

/// Tur sonucu. [step], sonucun oluştuğu oyun adımıdır (1'den başlar).
class GameResult {
  const GameResult({
    required this.status,
    required this.holeIndex,
    required this.step,
  });

  final ResultStatus status;

  /// Yalnızca kayıpta dolu: topun düştüğü deliğin indisi.
  final int? holeIndex;
  final int step;

  /// Sunucudaki `reason`: kazanmada `goal`, kayıpta `hole`.
  String get reason => status == ResultStatus.won ? 'goal' : 'hole';

  GamePhase get phase =>
      status == ResultStatus.won ? GamePhase.won : GamePhase.lost;
}

/// `game_snapshot` yükü.
class GameSnapshot {
  const GameSnapshot({
    required this.roomCode,
    required this.roundId,
    required this.seq,
    required this.tick,
    required this.phase,
    required this.countdownRemainingMs,
    required this.ball,
    required this.controlX,
    required this.controlY,
    required this.result,
    this.paused = false,
  });

  final String roomCode;
  final String roundId;

  /// Tur içinde monoton artan snapshot sıra numarası. Sunucu her snapshot'a
  /// yeni bir numara verir; duraklatma snapshot'ı önceki ile aynı [tick]'e
  /// sahip olabilir, eskilik yalnızca [seq] ile belirlenir.
  final int seq;

  /// Turun başından beri fizik adımı (geri sayım dahil).
  final int tick;
  final GamePhase phase;
  final double countdownRemainingMs;
  final BallState ball;
  final ControlStatus controlX;
  final ControlStatus controlY;
  final GameResult? result;

  /// Aşama 3.4A: bir oyuncunun bağlantısı koptuğu için sunucu fiziği ve geri
  /// sayımı dondurdu (evre değişmez). Alan yoksa `false`.
  final bool paused;
}

/// `game_started` yükü.
class RoundStart {
  const RoundStart({
    required this.roomCode,
    required this.roundId,
    required this.rolePlayerX,
    required this.rolePlayerY,
    required this.level,
    required this.physics,
    required this.timing,
    required this.snapshot,
  });

  final String roomCode;
  final String roundId;

  /// `roles.X` ve `roles.Y`: rollerin sunucudaki oyuncu kimlikleri.
  final String rolePlayerX;
  final String rolePlayerY;
  final LevelGeometry level;
  final PhysicsInfo physics;
  final TimingInfo timing;
  final GameSnapshot snapshot;

  /// Bu oyuncu kimliğinin turdaki rolü; turda değilse `null`.
  PlayerRole? roleOf(String? playerId) {
    if (playerId == null) return null;
    if (playerId == rolePlayerX) return PlayerRole.x;
    if (playerId == rolePlayerY) return PlayerRole.y;
    return null;
  }
}

/// `game_result` yükü.
class RoundResult {
  const RoundResult({
    required this.roomCode,
    required this.roundId,
    required this.result,
    required this.ball,
  });

  final String roomCode;
  final String roundId;
  final GameResult result;
  final BallState ball;
}

enum AbortReason {
  playerLeft('player_left'),
  playerDisconnected('player_disconnected'),
  serverShutdown('server_shutdown');

  const AbortReason(this.wire);

  final String wire;
}

/// `game_aborted` yükü.
class RoundAborted {
  const RoundAborted({
    required this.roomCode,
    required this.roundId,
    required this.reason,
  });

  final String roomCode;
  final String roundId;
  final AbortReason reason;
}
