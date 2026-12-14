// Sunucu → istemci mesajlarının çalışma zamanı doğrulamalı ayrıştırılması.
//
// Gelen metin güvenilmeyen veridir: eksik alan, yanlış tip, sınır dışı veya
// sonlu olmayan sayı (ör. `1e999`), tutarsız alan (ör. `valid: true` ama
// `value: null`) mesajı reddeder; uygulama durumu değişmez. Bilinen alanların
// dışındaki ek alanlar ileriye uyumluluk için yok sayılır. Bilinmeyen mesaj
// türleri [UnknownServerMessage] olarak döner ve güvenle yok sayılabilir.

import 'dart:convert';

import '../multiplayer/models/room_models.dart';
import '../multiplayer/models/round_models.dart';
import 'protocol.dart';

/// Kabul edilen en uzun sunucu mesajı (karakter). Sunucunun en büyük mesajı
/// (`game_started`) ~1,2 KB'tır.
const int kMaxServerMessageChars = 64 * 1024;

/// Ayrıştırılmış sunucu mesajı.
sealed class ServerMessage {
  const ServerMessage({this.requestId});

  /// Yalnızca doğrudan istek yanıtlarında bulunur; olaylarda `null`.
  final String? requestId;

  /// Mesajdaki `type` değeri.
  String get type;
}

class WelcomeMessage extends ServerMessage {
  const WelcomeMessage({required this.playerId, required this.protocolVersion});

  final String playerId;
  final int protocolVersion;

  @override
  String get type => 'welcome';
}

enum RoomMessageKind { created, joined, state }

/// `room_created`, `room_joined` veya `room_state`.
class RoomUpdateMessage extends ServerMessage {
  const RoomUpdateMessage({
    required this.kind,
    required this.payload,
    this.resumeToken,
    super.requestId,
  });

  final RoomMessageKind kind;
  final RoomPayload payload;

  /// Yalnızca bu oyuncuya özel `room_created`/`room_joined` yanıtında (Aşama
  /// 3.4A). Eski sunucuda yoktur (`null`); `room_state`'te her zaman `null`.
  final ResumeToken? resumeToken;

  @override
  String get type => switch (kind) {
        RoomMessageKind.created => 'room_created',
        RoomMessageKind.joined => 'room_joined',
        RoomMessageKind.state => 'room_state',
      };
}

class RoomLeftMessage extends ServerMessage {
  const RoomLeftMessage({
    required this.roomCode,
    required this.closed,
    super.requestId,
  });

  final String roomCode;

  /// Ev sahibi ayrıldığında oda kapanır.
  final bool closed;

  @override
  String get type => 'room_left';
}

enum RoomClosedReason { hostLeft, hostDisconnected }

class RoomClosedMessage extends ServerMessage {
  const RoomClosedMessage({required this.roomCode, required this.reason});

  final String roomCode;
  final RoomClosedReason reason;

  @override
  String get type => 'room_closed';
}

class LevelListMessage extends ServerMessage {
  const LevelListMessage({required this.levels, super.requestId});

  final List<LevelSummary> levels;

  @override
  String get type => 'level_list';
}

class ErrorMessage extends ServerMessage {
  const ErrorMessage({
    required this.code,
    required this.message,
    super.requestId,
  });

  /// Sunucu hata kodu (ör. `ROOM_NOT_FOUND`). İstemci mantığı koda dayanır.
  final String code;

  /// Sunucunun kısa açıklaması (gösterim için istemci kendi metnini kullanır).
  final String message;

  @override
  String get type => 'error';
}

class GameStartedMessage extends ServerMessage {
  const GameStartedMessage({required this.start, super.requestId});

  final RoundStart start;

  @override
  String get type => 'game_started';
}

class GameSnapshotMessage extends ServerMessage {
  const GameSnapshotMessage({required this.snapshot});

  final GameSnapshot snapshot;

  @override
  String get type => 'game_snapshot';
}

class GameResultMessage extends ServerMessage {
  const GameResultMessage({required this.result});

  final RoundResult result;

  @override
  String get type => 'game_result';
}

class GameAbortedMessage extends ServerMessage {
  const GameAbortedMessage({required this.aborted});

  final RoundAborted aborted;

  @override
  String get type => 'game_aborted';
}

/// `room_resumed` (Aşama 3.4A): oda oturumu kurtarıldı. [playerId] ve [role]
/// kurtarılan oyuncunundur (yeni bağlantının `welcome` kimliği değil).
class RoomResumedMessage extends ServerMessage {
  const RoomResumedMessage({
    required this.playerId,
    required this.role,
    required this.resumeToken,
    required this.payload,
    required this.round,
    super.requestId,
  });

  final String playerId;
  final PlayerRole role;
  final ResumeToken resumeToken;
  final RoomPayload payload;

  /// Tur varsa `game_started` ile aynı biçimde (güncel snapshot dahil);
  /// yoksa `null`.
  final RoundStart? round;

  @override
  String get type => 'room_resumed';
}

/// `player_disconnected`: diğer oyuncunun bağlantısı beklenmedik biçimde koptu;
/// sunucu yerini [reconnectWindow] boyunca tutar.
class PlayerDisconnectedMessage extends ServerMessage {
  const PlayerDisconnectedMessage({
    required this.roomCode,
    required this.playerId,
    required this.role,
    required this.reconnectWindow,
  });

  final String roomCode;
  final String playerId;
  final PlayerRole role;
  final Duration reconnectWindow;

  @override
  String get type => 'player_disconnected';
}

/// `player_reconnected`: diğer oyuncu oturumunu kurtardı.
class PlayerReconnectedMessage extends ServerMessage {
  const PlayerReconnectedMessage({
    required this.roomCode,
    required this.playerId,
    required this.role,
  });

  final String roomCode;
  final String playerId;
  final PlayerRole role;

  @override
  String get type => 'player_reconnected';
}

/// Bu istemcinin tanımadığı mesaj türü; durum değiştirmeden yok sayılır.
class UnknownServerMessage extends ServerMessage {
  const UnknownServerMessage({required this.rawType, super.requestId});

  final String rawType;

  @override
  String get type => rawType;
}

/// Ayrıştırma hatası. [path] sorunlu alanın yoludur (ör. `payload.ball.x`).
class ProtocolFormatException implements Exception {
  const ProtocolFormatException(this.path, this.reason);

  final String path;
  final String reason;

  @override
  String toString() => 'ProtocolFormatException($path: $reason)';
}

/// Ayrıştırma sonucu: [message] veya [error] doludur.
class ServerMessageParseResult {
  const ServerMessageParseResult._(this.message, this.error);

  final ServerMessage? message;
  final ProtocolFormatException? error;

  bool get isValid => message != null;
}

/// Ham metin çerçeveyi doğrular ve ayrıştırır. Asla fırlatmaz.
ServerMessageParseResult parseServerMessage(String text) {
  try {
    return ServerMessageParseResult._(_parse(text), null);
  } on ProtocolFormatException catch (error) {
    return ServerMessageParseResult._(null, error);
  }
}

ServerMessage _parse(String text) {
  if (text.length > kMaxServerMessageChars) {
    throw const ProtocolFormatException('', 'mesaj çok büyük');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw const ProtocolFormatException('', 'geçerli JSON değil');
  }
  final root = _Obj.of(decoded, '');
  final v = root.integer('v', min: 0, max: kMaxSafeInteger);
  if (v != kProtocolVersion) {
    throw ProtocolFormatException('v', 'desteklenmeyen protokol sürümü $v');
  }
  final type = root.string('type', maxLength: 64);
  final requestId = root.has('requestId')
      ? root.string('requestId', pattern: kRequestIdPattern)
      : null;
  final p = root.object('payload');

  switch (type) {
    case 'welcome':
      final version = p.integer('protocolVersion', min: 0, max: kMaxSafeInteger);
      if (version != kProtocolVersion) {
        throw ProtocolFormatException(
            'payload.protocolVersion', 'desteklenmeyen sürüm $version');
      }
      return WelcomeMessage(
        playerId: p.string('playerId', pattern: _idPattern),
        protocolVersion: version,
      );
    case 'room_created':
      return RoomUpdateMessage(
        kind: RoomMessageKind.created,
        payload: _roomPayload(p),
        resumeToken: p.has('resumeToken') ? _resumeToken(p) : null,
        requestId: requestId,
      );
    case 'room_joined':
      return RoomUpdateMessage(
        kind: RoomMessageKind.joined,
        payload: _roomPayload(p),
        resumeToken: p.has('resumeToken') ? _resumeToken(p) : null,
        requestId: requestId,
      );
    case 'room_resumed':
      final payload = _roomPayload(p);
      final playerId = p.string('playerId', pattern: _idPattern);
      final role = p.choice('role', _roles);
      final member = payload.room.memberOf(playerId);
      if (member == null || member.role != role) {
        throw p.error('playerId', 'oda kaydıyla tutarsız');
      }
      if (payload.presence.of(role) != PresenceStatus.online) {
        throw p.error('presence', 'kurtarılan oyuncu çevrimiçi olmalı');
      }
      final round = p.isNull('round') ? null : _roundStart(p.object('round'));
      if (round != null &&
          (round.roomCode != payload.room.roomCode || round.roleOf(playerId) != role)) {
        throw p.error('round', 'oda veya rol ile tutarsız');
      }
      return RoomResumedMessage(
        playerId: playerId,
        role: role,
        resumeToken: _resumeToken(p),
        payload: payload,
        round: round,
        requestId: requestId,
      );
    case 'player_disconnected':
      return PlayerDisconnectedMessage(
        roomCode: _roomCode(p),
        playerId: p.string('playerId', pattern: _idPattern),
        role: p.choice('role', _roles),
        reconnectWindow: Duration(
          milliseconds: p.integer('reconnectWindowMs', min: 1, max: 10 * 60 * 1000),
        ),
      );
    case 'player_reconnected':
      return PlayerReconnectedMessage(
        roomCode: _roomCode(p),
        playerId: p.string('playerId', pattern: _idPattern),
        role: p.choice('role', _roles),
      );
    case 'room_state':
      return RoomUpdateMessage(
          kind: RoomMessageKind.state, payload: _roomPayload(p), requestId: requestId);
    case 'room_left':
      return RoomLeftMessage(
        roomCode: _roomCode(p),
        closed: p.boolean('closed'),
        requestId: requestId,
      );
    case 'room_closed':
      return RoomClosedMessage(
        roomCode: _roomCode(p),
        reason: p.choice('reason', const {
          'host_left': RoomClosedReason.hostLeft,
          'host_disconnected': RoomClosedReason.hostDisconnected,
        }),
      );
    case 'level_list':
      return LevelListMessage(
        levels: [
          for (final level in p.list('levels', maxLength: 100))
            LevelSummary(
              id: level.string('id', maxLength: kMaxLevelIdFieldLength),
              name: level.string('name', maxLength: 100),
              description: level.string('description', minLength: 0, maxLength: 500),
              difficulty: level.choice('difficulty', _difficulties),
            ),
        ],
        requestId: requestId,
      );
    case 'error':
      return ErrorMessage(
        code: p.string('code', pattern: RegExp(r'^[A-Z][A-Z_]{0,63}$')),
        message: p.string('message', minLength: 0, maxLength: 500),
        requestId: requestId,
      );
    case 'game_started':
      return GameStartedMessage(start: _roundStart(p), requestId: requestId);
    case 'game_snapshot':
      return GameSnapshotMessage(snapshot: _snapshot(p));
    case 'game_result':
      return GameResultMessage(
        result: RoundResult(
          roomCode: _roomCode(p),
          roundId: _roundId(p),
          result: _result(p),
          ball: _ball(p.object('ball')),
        ),
      );
    case 'game_aborted':
      return GameAbortedMessage(
        aborted: RoundAborted(
          roomCode: _roomCode(p),
          roundId: _roundId(p),
          reason: p.choice('reason', {
            for (final reason in AbortReason.values) reason.wire: reason,
          }),
        ),
      );
    default:
      return UnknownServerMessage(rawType: type, requestId: requestId);
  }
}

// ---------------------------------------------------------------------------
// Alan ayrıştırıcıları
// ---------------------------------------------------------------------------

/// Sunucunun oyuncu kimliği (UUID) ve benzeri kimlikler için güvenli biçim.
final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
final RegExp _roomCodePattern =
    RegExp('^[A-Z0-9]{1,$kMaxRoomCodeFieldLength}\$');

const Map<String, LevelDifficulty> _difficulties = {
  'easy': LevelDifficulty.easy,
  'medium': LevelDifficulty.medium,
  'hard': LevelDifficulty.hard,
};

const Map<String, GamePhase> _phases = {
  'lobby': GamePhase.lobby,
  'countdown': GamePhase.countdown,
  'playing': GamePhase.playing,
  'won': GamePhase.won,
  'lost': GamePhase.lost,
};

const Map<String, PlayerRole> _roles = {'X': PlayerRole.x, 'Y': PlayerRole.y};

String _roomCode(_Obj o) => o.string('roomCode', pattern: _roomCodePattern);

String _roundId(_Obj o) => o.string('roundId', pattern: kRoundIdPattern);

/// Biçim hatası mesajı token değerini içermez (yalnızca alan yolu).
ResumeToken _resumeToken(_Obj o) => ResumeToken(
      o.string('resumeToken', minLength: 43, maxLength: 43, pattern: kResumeTokenPattern),
    );

const Map<String, PresenceStatus> _presenceValues = {
  'online': PresenceStatus.online,
  'reconnecting': PresenceStatus.reconnecting,
};

/// `presence`: dolu rol için durum zorunlu, boş rol için `null`.
PresenceInfo _presence(_Obj o, RoomInfo room) {
  PresenceStatus? status(PlayerRole role) {
    final present = room.playerWithRole(role) != null;
    if (o.isNull(role.wire)) {
      if (present) throw o.error(role.wire, 'odadaki oyuncunun durumu eksik');
      return null;
    }
    if (!present) throw o.error(role.wire, 'boş rol için null olmalı');
    return o.choice(role.wire, _presenceValues);
  }

  return PresenceInfo(x: status(PlayerRole.x), y: status(PlayerRole.y));
}

RoomPayload _roomPayload(_Obj p) {
  final r = p.object('room');
  final host = _player(r.object('host'));
  final guest = r.isNull('guest') ? null : _player(r.object('guest'));
  final playerCount = r.integer('playerCount', min: 1, max: 2);
  final status = r.choice('status', const {
    'waiting': RoomStatus.waiting,
    'full': RoomStatus.full,
  });
  if (!host.isHost) throw r.error('host.isHost', 'ev sahibi kaydı isHost=true olmalı');
  if (guest != null && guest.isHost) {
    throw r.error('guest.isHost', 'misafir kaydı isHost=false olmalı');
  }
  if (guest != null && guest.role == host.role) {
    throw r.error('guest.role', 'iki oyuncu aynı role sahip olamaz');
  }
  if (guest != null && guest.playerId == host.playerId) {
    throw r.error('guest.playerId', 'iki oyuncu aynı kimliğe sahip olamaz');
  }
  final expectedCount = guest == null ? 1 : 2;
  if (playerCount != expectedCount) {
    throw r.error('playerCount', 'oyuncu kayıtlarıyla tutarsız');
  }
  if ((status == RoomStatus.full) != (expectedCount == 2)) {
    throw r.error('status', 'oyuncu sayısıyla tutarsız');
  }
  final room = RoomInfo(
    roomCode: _roomCode(r),
    levelId: r.string('levelId', maxLength: kMaxLevelIdFieldLength),
    host: host,
    guest: guest,
    playerCount: playerCount,
    status: status,
  );

  final g = p.object('game');
  final ready = g.object('ready');
  return RoomPayload(
    room: room,
    game: LobbyGameInfo(
      phase: g.choice('phase', _phases),
      roundId: g.isNull('roundId') ? null : _roundId(g),
      readyX: ready.boolean('X'),
      readyY: ready.boolean('Y'),
    ),
    // Aşama 3.4A öncesi sunucuda alan yoktur: herkes çevrimiçi sayılır.
    presence: p.has('presence')
        ? _presence(p.object('presence'), room)
        : PresenceInfo.allOnline(room),
  );
}

RoomPlayer _player(_Obj o) => RoomPlayer(
      playerId: o.string('playerId', pattern: _idPattern),
      role: o.choice('role', _roles),
      isHost: o.boolean('isHost'),
    );

RoundStart _roundStart(_Obj p) {
  final roomCode = _roomCode(p);
  final roundId = _roundId(p);
  final roles = p.object('roles');
  final rolePlayerX = roles.string('X', pattern: _idPattern);
  final rolePlayerY = roles.string('Y', pattern: _idPattern);
  if (rolePlayerX == rolePlayerY) {
    throw roles.error('Y', 'X ve Y aynı oyuncuya atanamaz');
  }

  final l = p.object('level');
  final fieldSize = l.number('fieldSize', min: 1, max: 100000);
  final geometry = LevelGeometry(
    id: l.string('id', maxLength: kMaxLevelIdFieldLength),
    name: l.string('name', maxLength: 100),
    difficulty: l.choice('difficulty', _difficulties),
    fieldSize: fieldSize,
    spawn: _vec(l.object('spawn')),
    walls: [
      for (final w in l.list('walls', maxLength: 500))
        WallRect(
          x: w.number('x'),
          y: w.number('y'),
          width: w.number('width', min: 0, exclusiveMin: true),
          height: w.number('height', min: 0, exclusiveMin: true),
        ),
    ],
    holes: [for (final h in l.list('holes', maxLength: 500)) _circle(h)],
    goal: _circle(l.object('goal')),
  );

  final ph = p.object('physics');
  final physics = PhysicsInfo(
    fieldSize: ph.number('fieldSize', min: 0, exclusiveMin: true),
    ballRadius: ph.number('ballRadius', min: 0, exclusiveMin: true),
    maxAcceleration: ph.number('maxAcceleration', min: 0, exclusiveMin: true),
    maxSpeed: ph.number('maxSpeed', min: 0, exclusiveMin: true),
    friction: ph.number('friction', min: 0),
    timeStep: ph.number('timeStep', min: 0, exclusiveMin: true, max: 1),
  );

  final t = p.object('timing');
  int positive(String key) => t.integer(key, min: 1, max: 1000000);
  final timing = TimingInfo(
    physicsHz: positive('physicsHz'),
    snapshotHz: positive('snapshotHz'),
    countdownSteps: t.integer('countdownSteps', min: 0, max: 1000000),
    countdownMs: t.integer('countdownMs', min: 0, max: 1000000),
    inputTimeoutMs: positive('inputTimeoutMs'),
    recommendedInputHz: positive('recommendedInputHz'),
    maxInputHz: positive('maxInputHz'),
  );

  final snapshot = _snapshot(p.object('snapshot'));
  if (snapshot.roomCode != roomCode || snapshot.roundId != roundId) {
    throw p.error('snapshot', 'başlangıç snapshot\'ı başka tura ait');
  }
  return RoundStart(
    roomCode: roomCode,
    roundId: roundId,
    rolePlayerX: rolePlayerX,
    rolePlayerY: rolePlayerY,
    level: geometry,
    physics: physics,
    timing: timing,
    snapshot: snapshot,
  );
}

GameSnapshot _snapshot(_Obj s) {
  final phase = s.choice('phase', _phases);
  final controls = s.object('controls');
  final result = s.isNull('result') ? null : _result(s.object('result'));
  if (phase.isTerminal != (result != null)) {
    throw s.error('result', 'yalnızca bitmiş turda sonuç bulunur');
  }
  if (result != null && result.phase != phase) {
    throw s.error('result.status', 'evreyle tutarsız');
  }
  final paused = s.has('paused') ? s.boolean('paused') : false;
  if (paused && !phase.isActive) {
    throw s.error('paused', 'yalnızca aktif turda (geri sayım/oynanıyor) duraklatılabilir');
  }
  return GameSnapshot(
    roomCode: _roomCode(s),
    roundId: _roundId(s),
    seq: s.integer('seq', min: 0, max: kMaxSafeInteger),
    tick: s.integer('tick', min: 0, max: kMaxSafeInteger),
    phase: phase,
    countdownRemainingMs: s.number('countdownRemainingMs', min: 0, max: 1e7),
    ball: _ball(s.object('ball')),
    controlX: _control(controls.object('x')),
    controlY: _control(controls.object('y')),
    result: result,
    paused: paused,
  );
}

ControlStatus _control(_Obj c) {
  final valid = c.boolean('valid');
  final value = c.isNull('value') ? null : c.number('value', min: -1, max: 1);
  if (valid != (value != null)) {
    throw c.error('value', 'geçerli kontrolde değer, geçersizde null olmalı');
  }
  return ControlStatus(valid: valid, value: value);
}

GameResult _result(_Obj r) {
  final status = r.choice('status', const {
    'won': ResultStatus.won,
    'lost': ResultStatus.lost,
  });
  final reason = r.choice('reason', const {'goal': 'goal', 'hole': 'hole'});
  final holeIndex =
      r.isNull('holeIndex') ? null : r.integer('holeIndex', min: 0, max: 10000);
  if (status == ResultStatus.won && (reason != 'goal' || holeIndex != null)) {
    throw r.error('reason', 'kazanma nedeni goal ve holeIndex null olmalı');
  }
  if (status == ResultStatus.lost && (reason != 'hole' || holeIndex == null)) {
    throw r.error('reason', 'kaybetme nedeni hole ve holeIndex dolu olmalı');
  }
  return GameResult(
    status: status,
    holeIndex: holeIndex,
    step: r.integer('step', min: 1, max: kMaxSafeInteger),
  );
}

BallState _ball(_Obj b) => BallState(
      x: b.number('x'),
      y: b.number('y'),
      vx: b.number('vx'),
      vy: b.number('vy'),
    );

Vec2 _vec(_Obj o) => Vec2(o.number('x'), o.number('y'));

CircleArea _circle(_Obj o) => CircleArea(
      x: o.number('x'),
      y: o.number('y'),
      radius: o.number('radius', min: 0, exclusiveMin: true),
    );

// ---------------------------------------------------------------------------
// Tip denetimli JSON okuyucu
// ---------------------------------------------------------------------------

class _Obj {
  _Obj(this._map, this._path);

  factory _Obj.of(Object? value, String path) {
    if (value is Map<String, Object?>) return _Obj(value, path);
    throw ProtocolFormatException(path, 'nesne olmalı');
  }

  final Map<String, Object?> _map;
  final String _path;

  String _at(String key) => _path.isEmpty ? key : '$_path.$key';

  ProtocolFormatException error(String key, String reason) =>
      ProtocolFormatException(_at(key), reason);

  bool has(String key) => _map.containsKey(key);

  Object? _required(String key) {
    if (!_map.containsKey(key)) throw error(key, 'eksik');
    return _map[key];
  }

  bool isNull(String key) => _required(key) == null;

  String string(
    String key, {
    int minLength = 1,
    int maxLength = 256,
    RegExp? pattern,
  }) {
    final value = _required(key);
    if (value is! String) throw error(key, 'metin olmalı');
    if (value.length < minLength || value.length > maxLength) {
      throw error(key, 'uzunluk $minLength–$maxLength olmalı');
    }
    if (pattern != null && !pattern.hasMatch(value)) {
      throw error(key, 'biçim geçersiz');
    }
    return value;
  }

  bool boolean(String key) {
    final value = _required(key);
    if (value is! bool) throw error(key, 'true/false olmalı');
    return value;
  }

  /// Sonlu sayı. Koordinat ve hızlar için varsayılan sınır ±1e6.
  double number(
    String key, {
    double min = -1e6,
    double max = 1e6,
    bool exclusiveMin = false,
  }) {
    final value = _required(key);
    if (value is! num) throw error(key, 'sayı olmalı');
    final d = value.toDouble();
    if (!d.isFinite) throw error(key, 'sonlu olmalı');
    if (d < min || d > max || (exclusiveMin && d == min)) {
      throw error(key, 'sınır dışı');
    }
    return d;
  }

  /// Tam sayı (JSON'da ondalıksız; `3.0` gibi tam değerli sayılar da kabul).
  int integer(String key, {required int min, required int max}) {
    final value = _required(key);
    if (value is int) {
      if (value < min || value > max) throw error(key, 'sınır dışı');
      return value;
    }
    if (value is double && value.isFinite && value == value.truncateToDouble()) {
      if (value < min || value > max) throw error(key, 'sınır dışı');
      return value.toInt();
    }
    throw error(key, 'tam sayı olmalı');
  }

  _Obj object(String key) => _Obj.of(_required(key), _at(key));

  List<_Obj> list(String key, {required int maxLength}) {
    final value = _required(key);
    if (value is! List<Object?>) throw error(key, 'dizi olmalı');
    if (value.length > maxLength) throw error(key, 'en fazla $maxLength öğe');
    return [
      for (var i = 0; i < value.length; i++) _Obj.of(value[i], '${_at(key)}[$i]'),
    ];
  }

  T choice<T>(String key, Map<String, T> values) {
    final value = _required(key);
    if (value is! String || !values.containsKey(value)) {
      throw error(key, 'izin verilen değerlerden biri olmalı');
    }
    return values[value] as T;
  }
}
