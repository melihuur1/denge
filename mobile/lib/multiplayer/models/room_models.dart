// Lobi (oda) modelleri. Tamamı sunucu mesajlarından oluşturulur; istemci
// rol atamaz, odayı kendiliğinden dolu saymaz.

/// Oyuncunun kontrol ettiği eksen. Sunucuda ev sahibi X, misafir Y'dir; istemci
/// bu kuralı varsaymaz, rolü sunucunun oda kaydından okur.
enum PlayerRole {
  x('X'),
  y('Y');

  const PlayerRole(this.wire);

  final String wire;

  /// Kullanıcıya gösterilen eksen açıklaması.
  String get axisLabel => this == PlayerRole.x ? 'yatay' : 'dikey';
}

/// Oda kapasitesi: tek oyuncu (`waiting`) veya iki oyuncu (`full`).
enum RoomStatus { waiting, full }

/// Oyun evresi (sunucudaki `GamePhase`). Kapasiteden ayrı bir kavramdır.
enum GamePhase {
  lobby,
  countdown,
  playing,
  won,
  lost;

  bool get isActive => this == GamePhase.countdown || this == GamePhase.playing;
  bool get isTerminal => this == GamePhase.won || this == GamePhase.lost;
}

/// Odadaki bir oyuncunun sunucu kaydı.
class RoomPlayer {
  const RoomPlayer({
    required this.playerId,
    required this.role,
    required this.isHost,
  });

  final String playerId;
  final PlayerRole role;
  final bool isHost;
}

/// Odanın sunucudaki anlık görüntüsü (`room`).
class RoomInfo {
  const RoomInfo({
    required this.roomCode,
    required this.levelId,
    required this.host,
    required this.guest,
    required this.playerCount,
    required this.status,
  });

  final String roomCode;
  final String levelId;
  final RoomPlayer host;
  final RoomPlayer? guest;
  final int playerCount;
  final RoomStatus status;

  /// Bu oyuncu kimliğinin odadaki kaydı; üye değilse `null`.
  RoomPlayer? memberOf(String? playerId) {
    if (playerId == null) return null;
    if (host.playerId == playerId) return host;
    final guest = this.guest;
    if (guest != null && guest.playerId == playerId) return guest;
    return null;
  }

  /// Bu role sahip oyuncu; yoksa `null`.
  RoomPlayer? playerWithRole(PlayerRole role) {
    if (host.role == role) return host;
    final guest = this.guest;
    if (guest != null && guest.role == role) return guest;
    return null;
  }
}

/// Lobi oyun bilgisi (`game`): evre, tur kimliği ve hazır olma durumları.
class LobbyGameInfo {
  const LobbyGameInfo({
    required this.phase,
    required this.roundId,
    required this.readyX,
    required this.readyY,
  });

  final GamePhase phase;
  final String? roundId;
  final bool readyX;
  final bool readyY;

  bool isReady(PlayerRole role) => role == PlayerRole.x ? readyX : readyY;

  LobbyGameInfo copyWith({GamePhase? phase, String? roundId}) => LobbyGameInfo(
        phase: phase ?? this.phase,
        roundId: roundId ?? this.roundId,
        readyX: readyX,
        readyY: readyY,
      );
}

/// Bir rolün sunucudaki bağlantı durumu (Aşama 3.4A `presence`).
enum PresenceStatus { online, reconnecting }

/// `presence`: rol başına bağlantı durumu; boş rol `null`.
class PresenceInfo {
  const PresenceInfo({required this.x, required this.y});

  /// `presence` alanı olmayan (eski) sunucu mesajı: odadaki herkes çevrimiçi.
  factory PresenceInfo.allOnline(RoomInfo room) => PresenceInfo(
        x: room.playerWithRole(PlayerRole.x) == null ? null : PresenceStatus.online,
        y: room.playerWithRole(PlayerRole.y) == null ? null : PresenceStatus.online,
      );

  final PresenceStatus? x;
  final PresenceStatus? y;

  PresenceStatus? of(PlayerRole role) => role == PlayerRole.x ? x : y;

  bool isReconnecting(PlayerRole role) => of(role) == PresenceStatus.reconnecting;
}

/// `room_created`, `room_joined`, `room_state` ve `room_resumed` oda yükü.
class RoomPayload {
  const RoomPayload({required this.room, required this.game, required this.presence});

  final RoomInfo room;
  final LobbyGameInfo game;
  final PresenceInfo presence;
}

enum LevelDifficulty {
  easy('Kolay'),
  medium('Orta'),
  hard('Zor');

  const LevelDifficulty(this.label);

  final String label;
}

/// `level_list` içindeki bölüm özeti.
class LevelSummary {
  const LevelSummary({
    required this.id,
    required this.name,
    required this.description,
    required this.difficulty,
  });

  final String id;
  final String name;
  final String description;
  final LevelDifficulty difficulty;
}
