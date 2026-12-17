// Multiplayer lobi ve tur durumunun tek yöneticisi.
//
// Oda ve oyun durumunun tek doğruluk kaynağı sunucu mesajlarıdır: istemci
// rol atamaz, odayı kendiliğinden dolu saymaz, oyunu başlatılmış saymaz.
//
// Aşama 3.4B — oda oturumu kurtarma (otomatik yeniden bağlanma):
// - `room_created`/`room_joined` yanıtındaki resume token yalnızca bellekte
//   ([_RoomSession]) tutulur; diske, günlüğe veya arayüze yazılmaz.
// - Beklenmedik kopmada oda/tur durumu ve token silinmez. Yeni WebSocket
//   açılır, `welcome` beklenir ve `resume_room` gönderilir. Başarılı yanıtta
//   geçici bağlantı kimliği yerine kurtarılan oyuncu kimliği kullanılır.
// - Aynı anda tek bağlantı (DengeConnection) ve tek kurtarma işlemi (tek
//   zamanlayıcı, döngü numarası) vardır; eski denemelerin sonuçları yok sayılır.
// - SESSION_ACTIVE: ≥ 2 sn sonra aynı bağlantıdan yeniden; RATE_LIMITED: artan
//   bekleme; RESUME_FAILED: denemeler durur, oturum sonlanır. Ağ hatası ve
//   yanıt zaman aşımında token korunur ve yeni bağlantıyla yeniden denenir
//   (yanıt kaybolmuş olabilir; token sabittir).
// - Denemeler yerel bir bütçeyle sınırlıdır ve iptal edilebilir. Yerel bütçe
//   sunucunun 30 sn'lik süresi DEĞİLDİR: "süre doldu" yalnızca sunucunun
//   RESUME_FAILED yanıtıyla veya süre dolumu olaylarıyla gösterilir.
// - Uygulama arka plandayken (hidden/paused) bağlantı leave_room
//   gönderilmeden kapatılır ve deneme yapılmaz; ön plana dönünce kurtarılır.
// - Bilinçli ayrılma (leave_room, vazgeçme, rotadan çıkış) oturumu siler;
//   ardından otomatik yeniden bağlanma yapılmaz.
//
// Aşama 4.1 — bildirimler ve adres:
// - Her bildirim türünü (başarı/bilgi/uyarı) ve ait olduğu odayı taşır.
//   Başka bir odaya girilince eski odanın bildirimleri temizlenir; bilinçli
//   ayrılmada eski başarı bildirimleri ve ayrılınan odanın bildirimleri
//   temizlenir; başarı bildirimleri sonraki kullanıcı işleminde kalkar.
//   Hatalar ([error]) ve bağlantı durumu bu kurallardan etkilenmez.
// - Sunucu `welcome` gönderince adres [ServerAddressBook]'a son başarılı
//   adres olarak yazılır (yalnızca bellek; uygulama açık kaldıkça).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

import '../network/denge_connection.dart';
import '../network/protocol.dart';
import '../network/server_endpoint.dart';
import '../network/server_message.dart';
import '../network/socket_transport.dart';
import 'models/room_models.dart';
import 'models/round_models.dart';

/// Kullanıcının başlatabileceği işlemler (bekleyen işlem göstergesi için).
enum MultiplayerAction {
  listLevels,
  createRoom,
  joinRoom,
  leaveRoom,
  selectLevel,
  setReady,
  startGame,
  returnToLobby,
}

/// Bilgilendirme türü (Aşama 4.1). Hatalar ayrı tutulur ([MultiplayerController.error]).
enum NoticeKind {
  /// Olumlu sonuç (ör. yeniden bağlanıldı). Kısa ömürlüdür.
  success,

  /// Nötr bilgi (ör. arka plan nedeniyle bağlantı kapandı).
  info,

  /// Dikkat gerektiren durum (ör. oda kapandı, tur iptal edildi).
  warning,
}

/// Oda oturumu kurtarma durumu.
enum ReconnectStatus {
  /// Kurtarma yok: çevrimiçi veya oturum yok.
  idle,

  /// Bir sonraki denemeden önce bekleniyor.
  waiting,

  /// Yeni WebSocket açılıyor / `welcome` bekleniyor.
  connecting,

  /// `resume_room` gönderildi; yanıt bekleniyor.
  resuming,

  /// Uygulama arka planda: bağlantı kapalı, oturum korunuyor, deneme yok.
  suspended,

  /// Yerel deneme bütçesi doldu: kullanıcı yeniden deneyebilir veya vazgeçebilir.
  failed;

  bool get isActive =>
      this == ReconnectStatus.waiting ||
      this == ReconnectStatus.connecting ||
      this == ReconnectStatus.resuming;
}

/// Yeniden deneme politikası (yerel; sunucunun yeniden bağlanma süresinden
/// bağımsızdır).
class ReconnectPolicy {
  const ReconnectPolicy({
    this.retryDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 3),
      Duration(seconds: 5),
    ],
    this.sessionActiveDelay = const Duration(milliseconds: 2500),
    this.rateLimitedDelays = const [
      Duration(seconds: 4),
      Duration(seconds: 7),
      Duration(seconds: 10),
    ],
    this.maxDuration = const Duration(seconds: 45),
    this.maxAttempts = 20,
  });

  /// Bağlantı hatası / yanıt zaman aşımı sonrası beklemeler; son değer tekrarlanır.
  final List<Duration> retryDelays;

  /// `SESSION_ACTIVE` sonrası bekleme. Sunucu ≥ 2 sn ister; yanıt vermeyen
  /// eski bağlantıyı yoklamayla ~3 sn'de kapatır.
  final Duration sessionActiveDelay;

  /// Ardışık `RATE_LIMITED` yanıtlarında artan beklemeler.
  final List<Duration> rateLimitedDelays;

  /// Bir kurtarma döngüsünün yerel üst süresi.
  final Duration maxDuration;

  /// Bir döngüdeki en fazla deneme (bağlantı + aynı bağlantıdan yeniden istek).
  final int maxAttempts;

  Duration retryDelay(int failures) =>
      retryDelays[(failures - 1).clamp(0, retryDelays.length - 1)];

  Duration rateLimitedDelay(int count) =>
      rateLimitedDelays[(count - 1).clamp(0, rateLimitedDelays.length - 1)];
}

/// Kurtarma tanılama sayaçları (token içermez).
class ReconnectStats {
  /// Beklenmedik kopmalar.
  int interruptions = 0;

  /// Başarılı `room_resumed`.
  int resumes = 0;
  int connectAttempts = 0;
  int resumeRequests = 0;
  int sessionActive = 0;
  int rateLimited = 0;
  int timeouts = 0;
  int failedCycles = 0;

  /// `RESUME_FAILED` (sunucuda oturum yok/süre doldu).
  int expired = 0;

  /// Son kopma (veya arka plana geçiş) → `room_resumed` süresi.
  Duration? lastOutage;
}

/// Diğer oyuncunun bağlantı kaybı (sunucunun `player_disconnected` olayı veya
/// `presence` alanı). [since] yerel monoton saattir; yalnızca yaklaşık kalan
/// süreyi göstermek içindir, sunucudaki üyeliği etkilemez.
class PeerConnectionLoss {
  const PeerConnectionLoss({required this.role, this.since, this.window});

  final PlayerRole role;
  final Duration? since;
  final Duration? window;
}

/// Bellekteki oda oturumu. [toString] token içermez.
class _RoomSession {
  _RoomSession({
    required this.uri,
    required this.roomCode,
    required this.playerId,
    required this.token,
  });

  final Uri uri;
  final String roomCode;
  final String playerId;
  ResumeToken token;

  /// Bilinçli ayrılma veya sunucu kapanışı: sonraki kopmada kurtarma yapılmaz.
  bool endOnDisconnect = false;

  @override
  String toString() => '_RoomSession($roomCode, $playerId, token: <gizli>)';
}

/// Aktif turun istemcideki görünümü (sunucu mesajlarından türetilir).
///
/// Başarılı `room_resumed` sonrasında aynı tur için **yeni** bir nesne
/// oluşturulur; çizim tarafı nesne değişimini interpolasyon tamponunu
/// sıfırlama işareti olarak kullanır.
class RoundView {
  RoundView(this.start)
      : snapshot = start.snapshot,
        ignoredSnapshots = 0;

  final RoundStart start;

  /// Kabul edilen en güncel snapshot.
  GameSnapshot snapshot;

  /// `game_result` (bir kez).
  RoundResult? result;

  /// `game_aborted` (bir kez).
  RoundAborted? aborted;

  /// Eski, tekrarlanan veya başka tura ait olduğu için reddedilen snapshot'lar.
  int ignoredSnapshots;

  String get roomCode => start.roomCode;
  String get roundId => start.roundId;

  /// Sonuç veya terminal snapshot alındıysa tur bitmiştir.
  bool get isFinished => result != null || snapshot.phase.isTerminal;

  GamePhase get phase => result?.result.phase ?? snapshot.phase;

  /// Kesinleşen sonuç: `game_result` veya terminal snapshot'taki sonuç.
  GameResult? get finalResult => result?.result ?? snapshot.result;
}

/// Kontrolcü bağımlılıkları (testlerde sahte bağlantı ve saat verilir).
typedef MultiplayerControllerFactory = MultiplayerController Function();

Timer _defaultTimer(Duration duration, void Function() callback) =>
    Timer(duration, callback);

Duration Function() _monotonic() {
  final stopwatch = Stopwatch()..start();
  return () => stopwatch.elapsed;
}

class MultiplayerController extends ChangeNotifier {
  MultiplayerController({
    TransportConnector? connector,
    TimerFactory? timerFactory,
    Duration Function()? clock,
    String? initialAddress,
    ServerAddressBook? addressBook,
    Duration connectTimeout = const Duration(seconds: 8),
    Duration requestTimeout = const Duration(seconds: 5),
    this.reconnectPolicy = const ReconnectPolicy(),
    this.autoConnect = true,
    void Function(String message)? log,
  })  : _addressBook = addressBook,
        _address = initialAddress ?? addressBook?.initial.address ?? kDefaultServerAddress,
        _timers = timerFactory ?? _defaultTimer,
        _clock = clock ?? _monotonic(),
        _log = log ?? _noLog {
    _connection = DengeConnection(
      connector: connector,
      timerFactory: timerFactory,
      connectTimeout: connectTimeout,
      requestTimeout: requestTimeout,
      onStatusChanged: _onStatusChanged,
      onMessage: _onMessage,
    );
  }

  static void _noLog(String _) {}

  late final DengeConnection _connection;
  final TimerFactory _timers;
  final Duration Function() _clock;
  final void Function(String message) _log;
  final ReconnectPolicy reconnectPolicy;

  /// Bağlantı ekranı açılınca sunucuya kendiliğinden bağlanılsın mı (Aşama
  /// 8.5: kullanıcı "Bağlan"a basmaz). Yalnızca bağlantı sonrası akışı
  /// sınayan testler kapatır.
  final bool autoConnect;

  /// Şifresiz `ws://` bağlantısına izin var mı: adres defteri varsa onun
  /// politikası, yoksa derleme türü (release'te asla).
  bool get allowsInsecureAddress => _addressBook?.allowsInsecure ?? !kReleaseMode;

  /// Kullanıcı sunucu adresini değiştirebilir mi (yalnızca geliştirici derlemeleri).
  bool get allowsCustomAddress => _addressBook?.allowsCustomAddress ?? !kReleaseMode;

  /// En güncel kabul edilen snapshot. Snapshot'lar 30 Hz geldiği için ana
  /// [notifyListeners] yalnızca evre veya duraklama değişiminde tetiklenir;
  /// snapshot'a bağlı küçük göstergeler bu bildiriciyi dinler.
  final ValueNotifier<GameSnapshot?> latestSnapshot = ValueNotifier<GameSnapshot?>(null);
  final List<void Function(GameSnapshot snapshot)> _snapshotListeners = [];

  /// Kalibrasyon kapısı: `null` = kapı yok (sensörsüz kullanım/testler);
  /// `false` = hazır olunamaz; lobide hazırken false olursa hazır iptal edilir.
  bool? _controlReady;
  bool _autoUnreadySent = false;
  int _inputErrors = 0;
  String? _lastInputErrorCode;
  String _address;
  final ServerAddressBook? _addressBook;
  List<LevelSummary> _levels = const [];
  RoomInfo? _room;
  LobbyGameInfo? _game;
  PresenceInfo? _presence;
  PeerConnectionLoss? _peerLoss;
  RoundView? _round;
  final Set<MultiplayerAction> _busy = <MultiplayerAction>{};
  String? _error;
  String? _notice;
  NoticeKind _noticeKind = NoticeKind.info;

  /// Bildirimin ait olduğu oda (`null` = odadan bağımsız).
  String? _noticeRoom;
  bool _uncertain = false;
  int _ignoredMessages = 0;

  /// Bağlantı dönemi: eski bağlantının istek sonuçları yeni bağlantının
  /// durumunu değiştirmez.
  int _epoch = 0;
  bool _disposed = false;

  // Oturum kurtarma.
  _RoomSession? _session;

  /// Başarılı `resume_room` sunucuda bu bağlantıyı kurtarılan oyuncu
  /// kimliğine bağlar. Oturum bitse de (ör. leave_room) bağlantı açık kaldıkça
  /// sunucudaki kimlik budur; `welcome`'daki geçici kimlik değildir. Bağlantı
  /// kapanınca/değişince temizlenir.
  String? _reboundPlayerId;
  ReconnectStatus _reconnect = ReconnectStatus.idle;
  Timer? _reconnectTimer;

  /// Kurtarma döngüsü numarası: eski zamanlayıcı ve istek sonuçları yok sayılır.
  int _cycle = 0;
  Duration? _cycleStartedAt;
  Duration? _nextAttemptAt;
  Duration? _outageStartedAt;
  int _attemptsInCycle = 0;
  int _connectFailures = 0;
  int _rateLimitedCount = 0;
  bool _backgrounded = false;
  bool _closingIntentionally = false;
  final ReconnectStats reconnectStats = ReconnectStats();

  // -------------------------------------------------------------------------
  // Durum
  // -------------------------------------------------------------------------

  DengeConnection get connection => _connection;
  String get address => _address;

  /// Uygulama ömrü boyunca son başarılı adresi tutan defter (testlerde yok).
  ServerAddressBook? get addressBook => _addressBook;
  DengeConnectionStatus get connectionStatus => _connection.status;

  /// Sunucuya bağlı ve (varsa) oda oturumu bu bağlantıda geçerli. Kurtarma
  /// sürerken (yeni bağlantının geçici kimliğiyle) `false`.
  bool get isConnected =>
      _connection.isConnected && _reconnect == ReconnectStatus.idle;

  /// Oyuncu kimliği: oda oturumu varsa oturumun kimliği; yoksa bu bağlantının
  /// sunucudaki kimliği (kurtarma sonrası bağlanan kimlik veya `welcome`).
  String? get playerId =>
      _session?.playerId ?? _reboundPlayerId ?? _connection.playerId;

  /// Son bağlantı hatası (Türkçe).
  String? get connectionError => _connection.failure?.message;

  /// Son bağlantı hatasının türü (ör. internet yok, sunucuya ulaşılamıyor).
  ConnectionFailureKind? get connectionFailureKind => _connection.failure?.kind;

  /// Bağlanılan (veya bağlanılacak) adres canlı sunucu mu.
  bool get usesProductionServer => _address == kProductionServerAddress;

  List<LevelSummary> get levels => _levels;
  RoomInfo? get room => _room;
  LobbyGameInfo? get game => _game;
  RoundView? get round => _round;

  /// Rol başına bağlantı durumu (sunucunun `presence` alanı).
  PresenceInfo? get presence => _presence;

  /// Son işlemin hatası (Türkçe).
  String? get error => _error;

  /// Bilgilendirme (oda kapandı, oyun iptal edildi, yeniden bağlanıldı…).
  String? get notice => _notice;

  /// Güncel bildirimin türü ([notice] null ise anlamsızdır).
  NoticeKind get noticeKind => _noticeKind;

  /// Bir istek zaman aşımına uğradı: sunucuda gerçekleşmiş olabilir.
  /// Kullanıcıya bağlantıyı yenileme önerilir.
  bool get isUncertain => _uncertain;

  /// Doğrulanamayan veya bu istemciyi içermeyen oda/oyun mesajları.
  int get ignoredMessages => _ignoredMessages;

  bool isBusy(MultiplayerAction action) => _busy.contains(action);

  /// Bellekte kurtarılabilir bir oda oturumu (token) var mı.
  bool get hasSession => _session != null;

  ReconnectStatus get reconnectStatus => _reconnect;

  /// "Bağlantı kesildi. Yeniden bağlanılıyor…" durumu.
  bool get isReconnecting => _reconnect.isActive;

  /// Yerel deneme bütçesi doldu (oturum hâlâ bellekte).
  bool get reconnectFailed => _reconnect == ReconnectStatus.failed;

  /// Geçerli kurtarma döngüsündeki deneme sayısı.
  int get reconnectAttempt => _attemptsInCycle;

  /// Bir sonraki denemeye kalan süre (yalnızca bekleme durumunda).
  Duration? get nextReconnectIn {
    final at = _nextAttemptAt;
    if (_reconnect != ReconnectStatus.waiting || at == null) return null;
    final left = at - _clock();
    return left.isNegative ? Duration.zero : left;
  }

  PeerConnectionLoss? get peerConnectionLoss => _peerLoss;
  bool get isPeerOffline => _peerLoss != null;

  /// Diğer oyuncunun dönmesi için yaklaşık kalan süre (yerel tahmin). Sunucu
  /// süresini bilmiyorsak `null`. Sıfıra inse bile üyelik yerelde sonlanmaz.
  Duration? get peerReconnectRemaining {
    final loss = _peerLoss;
    final since = loss?.since;
    final window = loss?.window;
    if (since == null || window == null) return null;
    final left = window - (_clock() - since);
    return left.isNegative ? Duration.zero : left;
  }

  /// Aktif tur bağlantı nedeniyle duruyor mu (sunucunun `paused` bayrağı,
  /// diğer oyuncunun kopukluğu veya kendi bağlantımızın kurtarılması).
  bool get isRoundPaused {
    final round = _round;
    if (round == null ||
        round.isFinished ||
        round.aborted != null ||
        !round.snapshot.phase.isActive) {
      return false;
    }
    return round.snapshot.paused || _peerLoss != null || !isConnected;
  }

  /// Sunucunun oda kaydındaki kendi kaydı.
  RoomPlayer? get me => _room?.memberOf(playerId);

  /// Kendi rolü: yalnızca sunucunun oda kaydından türetilir.
  PlayerRole? get myRole => me?.role;
  bool get isHost => me?.isHost ?? false;

  /// Aktif tur varsa tur evresi, yoksa lobi evresi.
  GamePhase get phase => _round?.phase ?? _game?.phase ?? GamePhase.lobby;

  bool get myReady {
    final role = myRole;
    final game = _game;
    return role != null && game != null && game.isReady(role);
  }

  LevelSummary? levelById(String id) {
    for (final level in _levels) {
      if (level.id == id) return level;
    }
    return null;
  }

  bool get canConnect =>
      _session == null &&
      (connectionStatus == DengeConnectionStatus.disconnected ||
          connectionStatus == DengeConnectionStatus.error);

  bool get _entryBusy =>
      isBusy(MultiplayerAction.createRoom) || isBusy(MultiplayerAction.joinRoom);

  bool get canCreateOrJoin => isConnected && _room == null && !_entryBusy;

  /// Çevrimiçiyken `leave_room`; kurtarma sürerken yerel vazgeçme.
  bool get canLeave =>
      _room != null &&
      !isBusy(MultiplayerAction.leaveRoom) &&
      (isConnected || _session != null);

  bool get canSelectLevel =>
      isConnected &&
      isHost &&
      phase == GamePhase.lobby &&
      !isBusy(MultiplayerAction.selectLevel) &&
      !isBusy(MultiplayerAction.startGame);

  /// Hazır olmayı iptal etmek her zaman serbesttir; hazır olmak için
  /// kalibrasyon kapısı (varsa) açık olmalıdır.
  bool get canToggleReady =>
      isConnected &&
      myRole != null &&
      phase == GamePhase.lobby &&
      !isBusy(MultiplayerAction.setReady) &&
      !isBusy(MultiplayerAction.startGame) &&
      (myReady || _controlReady != false);

  /// Kalibrasyon kapısı durumu (`null` = kapı yok).
  bool? get controlReady => _controlReady;

  /// Sunucunun hata ile yanıtladığı girdi sayısı (ACK yoktur; yalnızca hata).
  int get inputErrors => _inputErrors;
  String? get lastInputErrorCode => _lastInputErrorCode;

  /// Sensör köprüsü kalibrasyon/kontrol geçerliliğini bildirir. Lobide hazır
  /// iken geçersizleşirse hazır olma güvenle (bir kez) iptal edilir.
  void setControlReady(bool? ready) {
    if (_disposed) return;
    final changed = _controlReady != ready;
    _controlReady = ready;
    if (ready != false) _autoUnreadySent = false;
    if (ready == false &&
        !_autoUnreadySent &&
        myReady &&
        phase == GamePhase.lobby &&
        isConnected &&
        !isBusy(MultiplayerAction.setReady)) {
      _autoUnreadySent = true;
      _setNotice('Kalibrasyon geçersizleşti; hazır olma iptal edildi.', NoticeKind.warning,
          room: _room?.roomCode);
      setReady(false);
      return;
    }
    if (changed) _notify();
  }

  /// Kabul edilen her snapshot için (alım anında, senkron) çağrılır.
  void addSnapshotListener(void Function(GameSnapshot snapshot) listener) =>
      _snapshotListeners.add(listener);

  void removeSnapshotListener(void Function(GameSnapshot snapshot) listener) =>
      _snapshotListeners.remove(listener);

  /// Kontrol girdisini gönderir (yanıt beklenmez). Çevrimiçi değilse (kurtarma
  /// tamamlanmadıysa) gönderilmez ve `false` döner.
  bool transmitInput(ClientRequest input) =>
      !_disposed && isConnected && _connection.sendInput(input);

  /// Yalnızca ev sahibi, oda dolu, iki oyuncu hazır ve çevrimiçi, evre `lobby`.
  bool get canStart {
    final room = _room;
    final game = _game;
    final presence = _presence;
    return isConnected &&
        room != null &&
        game != null &&
        isHost &&
        room.status == RoomStatus.full &&
        game.readyX &&
        game.readyY &&
        !isPeerOffline &&
        (presence == null ||
            (presence.x == PresenceStatus.online && presence.y == PresenceStatus.online)) &&
        phase == GamePhase.lobby &&
        !isBusy(MultiplayerAction.startGame) &&
        !isBusy(MultiplayerAction.selectLevel) &&
        !isBusy(MultiplayerAction.setReady);
  }

  /// Yalnızca ev sahibi ve tur bittiyse (won/lost).
  bool get canReturnToLobby =>
      isConnected &&
      isHost &&
      phase.isTerminal &&
      !isBusy(MultiplayerAction.returnToLobby);

  // -------------------------------------------------------------------------
  // Bağlantı
  // -------------------------------------------------------------------------

  /// Adresi doğrular ve bağlanır. Geçersizse Türkçe hata döner (bağlanmaz).
  String? connect([String? address]) {
    if (_disposed) return null;
    final text = address ?? _address;
    // Aşama 8.5: release derlemede şifresiz ws:// hiçbir yoldan açılmaz.
    final parsed = parseServerAddress(text, allowInsecure: allowsInsecureAddress);
    if (!parsed.isValid) {
      _error = parsed.error;
      _notify();
      return parsed.error;
    }
    if (!canConnect) return null;
    _address = text.trim();
    _resetSession(clearNotice: true);
    _connection.connect(parsed.uri!);
    _notify();
    return null;
  }

  /// Bağlantıyı kullanıcı isteğiyle kapatır. Çevrimiçi odadaysa önce yanıt
  /// beklemeden `leave_room` gönderilir; oda oturumu silinir.
  void disconnect({String? notice}) {
    if (_disposed) return;
    _leaveWithoutResponse();
    _endSession();
    _closeIntentionally();
    _resetSession(clearNotice: false);
    if (notice == null) {
      _clearNotice();
    } else {
      _setNotice(notice, NoticeKind.info);
    }
    _notify();
  }

  /// Belirsiz durumda (zaman aşımı) bağlantıyı yeniden kurar. Odadan açıkça
  /// ayrılınır; yeni oda otomatik oluşturulmaz.
  void refreshConnection() {
    if (_disposed) return;
    disconnect();
    connect(_address);
  }

  /// Yerel deneme bütçesi dolduktan sonra kullanıcı isteğiyle yeniden dener.
  void retryReconnect() {
    if (_disposed || _session == null || _reconnect != ReconnectStatus.failed) return;
    _error = null;
    _log('yeniden baglanma: kullanici yeniden denedi');
    _beginReconnectCycle();
    _notify();
  }

  /// Kurtarmadan vazgeçer (çevrimdışı ayrılma): denemeler durur, yerel oturum
  /// ve token silinir. Sunucudaki üyelik yeniden bağlanma süresi dolunca
  /// sunucuda sonlanır. Çevrimiçiyken normal `leave_room` yapılır.
  void abandonSession() {
    if (_disposed || _session == null) return;
    if (isConnected) {
      leaveRoom();
      return;
    }
    _log('yeniden baglanmadan vazgecildi');
    final roomCode = _session?.roomCode;
    _endSession();
    _closeIntentionally();
    _resetSession(clearNotice: true);
    _setNotice(
      'Yeniden bağlanmadan vazgeçildi. Sunucudaki oda üyeliğiniz '
      'yeniden bağlanma süresi dolunca sonlanır.',
      NoticeKind.info,
      room: roomCode,
    );
    _notify();
  }

  /// Uygulama yaşam döngüsü (Aşama 3.4B).
  /// - `inactive`: bağlantı korunur (sensör köprüsü null gönderir).
  /// - `hidden`/`paused`/`detached`: odadaysa bağlantı `leave_room`
  ///   gönderilmeden kapatılır, oturum korunur, arka planda deneme yapılmaz.
  ///   Odada değilse (veya sunucu token vermediyse) bağlantı kapatılır.
  /// - `resumed`: korunan oturum kurtarılmaya çalışılır.
  void handleAppLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _backgrounded = true;
        final session = _session;
        if (session != null && _room != null && !session.endOnDisconnect) {
          if (_reconnect != ReconnectStatus.suspended) _suspend();
        } else if (_connection.isActive) {
          disconnect(
            notice: 'Uygulama arka plana geçtiği için bağlantı kapatıldı. '
                'Devam etmek için yeniden bağlanın.',
          );
        }
      case AppLifecycleState.resumed:
        _backgrounded = false;
        if (_session != null && _reconnect == ReconnectStatus.suspended) {
          _log('on plana donuldu; oturum kurtariliyor');
          _beginReconnectCycle();
          _notify();
        }
      case AppLifecycleState.inactive:
        break;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _leaveWithoutResponse();
    _endSession();
    _disposed = true;
    _connection.dispose();
    _snapshotListeners.clear();
    latestSnapshot.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // İşlemler
  // -------------------------------------------------------------------------

  Future<void> loadLevels() async {
    final response =
        await _run(MultiplayerAction.listLevels, ClientRequest.listLevels());
    if (response is LevelListMessage) _levels = response.levels;
  }

  Future<void> createRoom({String? levelId}) async {
    if (!canCreateOrJoin) return;
    await _run(MultiplayerAction.createRoom, ClientRequest.createRoom(levelId: levelId));
  }

  /// Oda koduyla katılır. Kod biçimi geçersizse istek gönderilmez.
  Future<void> joinRoom(String rawCode) async {
    if (!canCreateOrJoin) return;
    final code = normalizeRoomCode(rawCode);
    if (code == null) {
      _error = 'Oda kodu $kRoomCodeLength karakter olmalı (harf ve rakam).';
      _notify();
      return;
    }
    await _run(MultiplayerAction.joinRoom, ClientRequest.joinRoom(code));
  }

  /// Bilinçli ayrılma. Çevrimiçiyken `leave_room`; kurtarma sürerken
  /// çevrimdışı ayrılma ([abandonSession]). Her iki durumda da otomatik
  /// yeniden bağlanma yapılmaz.
  Future<void> leaveRoom() async {
    final room = _room;
    if (room == null || !canLeave) return;
    if (!isConnected) {
      abandonSession();
      return;
    }
    final session = _session;
    session?.endOnDisconnect = true;
    // Bilinçli ayrılma: eski başarı bildirimleri (ör. "yeniden bağlanıldı") kalkar.
    if (_noticeKind == NoticeKind.success) _clearNotice();
    final response =
        await _run(MultiplayerAction.leaveRoom, ClientRequest.leaveRoom(room.roomCode));
    // Sunucu reddettiyse (yanıt geldi, oda sürüyor) kurtarma yeniden mümkündür.
    if (response == null && !_uncertain && _session == session && _room != null) {
      session?.endOnDisconnect = false;
    }
  }

  Future<void> selectLevel(String levelId) async {
    final room = _room;
    if (room == null || !canSelectLevel || room.levelId == levelId) return;
    await _run(
      MultiplayerAction.selectLevel,
      ClientRequest.selectLevel(room.roomCode, levelId),
    );
  }

  Future<void> setReady(bool ready) async {
    final room = _room;
    if (room == null || !canToggleReady) return;
    if (ready && _controlReady == false) return;
    await _run(
      MultiplayerAction.setReady,
      ClientRequest.setReady(room.roomCode, ready: ready),
    );
  }

  Future<void> toggleReady() => setReady(!myReady);

  Future<void> startGame() async {
    final room = _room;
    if (room == null || !canStart) return;
    await _run(MultiplayerAction.startGame, ClientRequest.startGame(room.roomCode));
  }

  Future<void> returnToLobby() async {
    final room = _room;
    if (room == null || !canReturnToLobby) return;
    await _run(
      MultiplayerAction.returnToLobby,
      ClientRequest.returnToLobby(room.roomCode),
    );
  }

  /// Hata ve bilgilendirme mesajlarını temizler.
  void clearMessages() {
    _error = null;
    _clearNotice();
    _notify();
  }

  /// Kullanıcı bildirimi kapattı.
  void dismissNotice() {
    if (_notice == null) return;
    _clearNotice();
    _notify();
  }

  void _setNotice(String text, NoticeKind kind, {String? room}) {
    _notice = text;
    _noticeKind = kind;
    _noticeRoom = room;
  }

  void _clearNotice() {
    _notice = null;
    _noticeRoom = null;
  }

  /// Aşama 4.2: yeni bir durum (kopma, tur sonu) başlayınca kısa ömürlü
  /// olumlu bildirim geçersizdir. Uyarılar ve hatalar korunur.
  void _clearSuccessNotice() {
    if (_notice != null && _noticeKind == NoticeKind.success) _clearNotice();
  }

  /// Başka bir odaya girildi: önceki bağlamın bildirimleri artık geçersiz.
  void _dropNoticesNotFor(String roomCode) {
    if (_notice != null && _noticeRoom != roomCode) _clearNotice();
  }

  // -------------------------------------------------------------------------

  /// İsteği gönderir; aynı işlem beklerken ikinci kez gönderilmez. Mutasyon
  /// istekleri hiçbir durumda otomatik tekrar gönderilmez.
  Future<ServerMessage?> _run(MultiplayerAction action, ClientRequest request) async {
    if (_disposed || !isConnected || _busy.contains(action)) return null;
    final epoch = _epoch;
    _busy.add(action);
    _error = null;
    if (action != MultiplayerAction.listLevels && _noticeKind == NoticeKind.success) {
      _clearNotice();
    }
    _notify();
    try {
      return await _connection.request(request);
    } on DengeRequestException catch (e) {
      if (epoch == _epoch && !_disposed) {
        _error = describeRequestFailure(e);
        if (e.kind == RequestFailureKind.timeout) _uncertain = true;
      }
      return null;
    } finally {
      if (epoch == _epoch && !_disposed) {
        _busy.remove(action);
        _notify();
      }
    }
  }

  void _leaveWithoutResponse() {
    final room = _room;
    if (room != null && isConnected) {
      _connection.sendWithoutResponse(ClientRequest.leaveRoom(room.roomCode));
    }
  }

  void _resetSession({required bool clearNotice}) {
    _epoch++;
    _busy.clear();
    _room = null;
    _game = null;
    _presence = null;
    _peerLoss = null;
    _round = null;
    latestSnapshot.value = null;
    _levels = const [];
    _uncertain = false;
    _error = null;
    _autoUnreadySent = false;
    if (clearNotice) _clearNotice();
  }

  /// Kendi isteğimizle kapatma: durum değişikliği kurtarma başlatmaz.
  void _closeIntentionally() {
    _closingIntentionally = true;
    try {
      _connection.close();
    } finally {
      _closingIntentionally = false;
    }
  }

  void _onStatusChanged() {
    // Bağlantı değiştiyse/kapandıysa sunucunun önceki bağlamı geçersizdir.
    if (_connection.status != DengeConnectionStatus.connected) _reboundPlayerId = null;
    if (_disposed || _closingIntentionally) return;
    switch (_connection.status) {
      case DengeConnectionStatus.connected:
        // welcome alındı: adres bu uygulama oturumunda hatırlanır (yalnızca bellek).
        _addressBook?.rememberSuccess(_address);
        if (_session != null && _reconnect == ReconnectStatus.connecting) {
          unawaited(_sendResume());
        } else if (_session == null) {
          // Bölüm listesi bağlantı hazır olunca alınır.
          loadLevels();
        }
      case DengeConnectionStatus.error:
      case DengeConnectionStatus.disconnected:
        _onConnectionLost();
      case DengeConnectionStatus.connecting:
        break;
    }
    _notify();
  }

  // -------------------------------------------------------------------------
  // Oturum kurtarma
  // -------------------------------------------------------------------------

  void _onConnectionLost() {
    final session = _session;
    if (session == null || session.endOnDisconnect || _room == null) {
      // Oturum yok (veya bilinçli ayrılma): sunucu üyeliği sonlandırır.
      if (session != null) _endSession();
      _resetSession(clearNotice: false);
      return;
    }
    switch (_reconnect) {
      case ReconnectStatus.suspended:
      case ReconnectStatus.failed:
      case ReconnectStatus.waiting:
        // Bekleme zamanlayıcısı bağlantının durumuna kendisi bakar.
        return;
      case ReconnectStatus.idle:
        reconnectStats.interruptions++;
        _outageStartedAt = _clock();
        _busy.clear();
        _uncertain = false;
        _clearSuccessNotice(); // "yeniden bağlandı" gibi eski olumlu bildirim çelişmesin
        _log('baglanti koptu (${_connection.failure?.kind.name ?? '-'}); oturum korunuyor');
        if (_backgrounded) {
          _reconnect = ReconnectStatus.suspended;
          return;
        }
        _beginReconnectCycle();
      case ReconnectStatus.connecting:
      case ReconnectStatus.resuming:
        _connectFailures++;
        _scheduleAttempt(reconnectPolicy.retryDelay(_connectFailures));
    }
  }

  void _beginReconnectCycle() {
    _cycle++;
    _cycleStartedAt = _clock();
    _outageStartedAt ??= _cycleStartedAt;
    _attemptsInCycle = 0;
    _connectFailures = 0;
    _rateLimitedCount = 0;
    // İlk deneme hemen (ayrı olay döngüsü turunda: durum geri çağrısı içinde
    // yeni bağlantı açılmaz).
    _scheduleAttempt(Duration.zero);
  }

  /// Tek zamanlayıcıyla bir sonraki denemeyi planlar; yerel bütçe dolduysa
  /// kurtarma başarısız sayılır (oturum korunur).
  void _scheduleAttempt(Duration delay, {bool resumeOnly = false}) {
    _cancelReconnectTimer();
    final started = _cycleStartedAt ?? _clock();
    final elapsed = _clock() - started;
    if (_attemptsInCycle >= reconnectPolicy.maxAttempts ||
        elapsed + delay > reconnectPolicy.maxDuration) {
      _failReconnect();
      return;
    }
    _reconnect = ReconnectStatus.waiting;
    _nextAttemptAt = _clock() + delay;
    final cycle = _cycle;
    _reconnectTimer = _timers(delay, () {
      _reconnectTimer = null;
      if (_disposed || cycle != _cycle || _reconnect != ReconnectStatus.waiting) return;
      _nextAttemptAt = null;
      if (resumeOnly && _connection.isConnected) {
        _attemptsInCycle++;
        unawaited(_sendResume());
      } else {
        _connectNow();
      }
      _notify();
    });
  }

  void _connectNow() {
    final session = _session;
    if (session == null) return;
    _attemptsInCycle++;
    reconnectStats.connectAttempts++;
    _reconnect = ReconnectStatus.connecting;
    // Tek bağlantı: önceki (ör. yanıtı zaman aşımına uğramış) bağlantı kapanır.
    if (_connection.isActive) _closeIntentionally();
    _log('yeniden baglanma denemesi $_attemptsInCycle');
    _connection.connect(session.uri);
  }

  Future<void> _sendResume() async {
    final session = _session;
    if (session == null || !_connection.isConnected) return;
    final cycle = _cycle;
    _reconnect = ReconnectStatus.resuming;
    reconnectStats.resumeRequests++;
    _notify();
    try {
      await _connection.request(ClientRequest.resumeRoom(session.roomCode, session.token));
      // Başarı durumu `_onMessage` → `_applyResumed` içinde uygulanır.
    } on DengeRequestException catch (e) {
      if (_disposed ||
          cycle != _cycle ||
          _session != session ||
          _reconnect != ReconnectStatus.resuming) {
        return;
      }
      _onResumeFailure(e);
      _notify();
    }
  }

  void _onResumeFailure(DengeRequestException e) {
    switch (e.kind) {
      case RequestFailureKind.serverError:
        switch (e.code) {
          case 'SESSION_ACTIVE':
            // Sunucu eski bağlantıyı hâlâ etkin sanıyor; yoklayıp kapatacak.
            reconnectStats.sessionActive++;
            _log('SESSION_ACTIVE; ${reconnectPolicy.sessionActiveDelay.inMilliseconds} ms sonra yeniden');
            _scheduleAttempt(reconnectPolicy.sessionActiveDelay, resumeOnly: true);
          case 'RATE_LIMITED':
            reconnectStats.rateLimited++;
            _rateLimitedCount++;
            final delay = reconnectPolicy.rateLimitedDelay(_rateLimitedCount);
            _log('RATE_LIMITED; ${delay.inMilliseconds} ms sonra yeniden');
            _scheduleAttempt(delay, resumeOnly: true);
          case 'RESUME_FAILED':
            _expireSession();
          default:
            // Beklenmeyen ret (ör. ALREADY_IN_ROOM): yeni bağlantıyla yeniden.
            _log('resume_room reddedildi (${e.code}); yeni baglantiyla yeniden');
            _restartConnection();
        }
      case RequestFailureKind.timeout:
        // Yanıt kaybolmuş olabilir; token sabit olduğu için aynı token ile
        // yeni bağlantıdan yeniden denenir.
        reconnectStats.timeouts++;
        _log('resume_room yanit zaman asimi; yeni baglantiyla yeniden');
        _restartConnection();
      case RequestFailureKind.disconnected:
      case RequestFailureKind.notConnected:
        _connectFailures++;
        _scheduleAttempt(reconnectPolicy.retryDelay(_connectFailures));
      case RequestFailureKind.tooManyPending:
      case RequestFailureKind.unexpectedResponse:
        _restartConnection();
    }
  }

  void _restartConnection() {
    _closeIntentionally();
    _connectFailures++;
    _scheduleAttempt(reconnectPolicy.retryDelay(_connectFailures));
  }

  void _failReconnect() {
    _cancelReconnectTimer();
    _cycle++;
    if (_connection.isActive) _closeIntentionally();
    _reconnect = ReconnectStatus.failed;
    reconnectStats.failedCycles++;
    _error = 'Sunucuya yeniden bağlanılamadı. Bağlantınızı kontrol edip yeniden '
        'deneyin veya vazgeçin.';
    _log('yeniden baglanma: yerel deneme butcesi doldu ($_attemptsInCycle deneme)');
  }

  /// RESUME_FAILED: sunucuda oturum yok (süre doldu, oda kapandı veya ayrıldı).
  void _expireSession() {
    reconnectStats.expired++;
    _log('oturum kurtarilamadi (RESUME_FAILED)');
    final roomCode = _session?.roomCode;
    _endSession();
    _resetSession(clearNotice: true);
    _setNotice(
      'Yeniden bağlanma süresi doldu. Oda oturumu kurtarılamadı; yeni bir '
      'oda kurabilir veya yeniden katılabilirsiniz.',
      NoticeKind.warning,
      room: roomCode,
    );
    // Yeni bağlantı açık kalır (odasız); bölüm listesi yeniden alınır.
    if (_connection.isConnected) loadLevels();
  }

  /// Arka plan: leave_room göndermeden kapatır, oturumu korur, deneme yapmaz.
  void _suspend() {
    _cancelReconnectTimer();
    _cycle++;
    _reconnect = ReconnectStatus.suspended;
    _busy.clear();
    _outageStartedAt ??= _clock();
    if (_connection.isActive) _closeIntentionally();
    _log('arka plan: baglanti leave_room gonderilmeden kapatildi; oturum korunuyor');
    _notify();
  }

  void _endSession() {
    _cancelReconnectTimer();
    _cycle++;
    _session = null;
    _reconnect = ReconnectStatus.idle;
    _outageStartedAt = null;
    _cycleStartedAt = null;
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _nextAttemptAt = null;
  }

  void _startSession(RoomPayload payload, ResumeToken token) {
    final uri = _connection.uri;
    // Bağlantının sunucudaki kimliği (kurtarılmış bağlantıda welcome değil).
    final id = _reboundPlayerId ?? _connection.playerId;
    if (uri == null || id == null || payload.room.memberOf(id) == null) return;
    _session = _RoomSession(
      uri: uri,
      roomCode: payload.room.roomCode,
      playerId: id,
      token: token,
    );
    _log('oda oturumu basladi: ${payload.room.roomCode} (token yalnizca bellekte)');
  }

  void _applyResumed(RoomResumedMessage m) {
    final session = _session;
    if (session == null ||
        _reconnect != ReconnectStatus.resuming ||
        m.payload.room.roomCode != session.roomCode ||
        m.playerId != session.playerId) {
      _ignoredMessages++;
      return;
    }
    // Sözleşme: token üyelik boyunca sabittir. Farklı gelirse güncel değer saklanır.
    if (m.resumeToken != session.token) session.token = m.resumeToken;
    _cancelReconnectTimer();
    _cycle++;
    _reconnect = ReconnectStatus.idle;
    _reboundPlayerId = m.playerId;
    _room = m.payload.room;
    _game = m.payload.game;
    _presence = m.payload.presence;
    _syncPeerLossWithPresence();
    final start = m.round;
    if (start == null) {
      _round = null;
      latestSnapshot.value = null;
    } else {
      // Yeni görünüm nesnesi: çizim tamponu yetkili snapshot'tan yeniden başlar.
      _round = RoundView(start);
      latestSnapshot.value = start.snapshot;
    }
    _busy.clear();
    _error = null;
    _uncertain = false;
    final outageStart = _outageStartedAt;
    final outage = outageStart == null ? null : _clock() - outageStart;
    _outageStartedAt = null;
    _cycleStartedAt = null;
    reconnectStats.resumes++;
    reconnectStats.lastOutage = outage;
    _setNotice('Bağlantı yeniden kuruldu.', NoticeKind.success, room: m.payload.room.roomCode);
    final s = start?.snapshot;
    _log('yeniden baglanildi: kesinti ${outage?.inMilliseconds ?? '-'} ms, '
        'deneme $_attemptsInCycle, tur ${s == null ? 'yok' : '${s.phase.name} tick ${s.tick} '
            'top (${s.ball.x.toStringAsFixed(2)}, ${s.ball.y.toStringAsFixed(2)}) paused=${s.paused}'}');
    if (_levels.isEmpty) loadLevels();
  }

  /// `presence` ile diğer oyuncunun kopukluk kaydını uyumlu tutar.
  void _syncPeerLossWithPresence() {
    final me = myRole;
    final presence = _presence;
    if (me == null || presence == null) {
      _peerLoss = null;
      return;
    }
    final peer = me == PlayerRole.x ? PlayerRole.y : PlayerRole.x;
    if (presence.isReconnecting(peer)) {
      if (_peerLoss?.role != peer) _peerLoss = PeerConnectionLoss(role: peer);
    } else {
      _peerLoss = null;
    }
  }

  bool _isPeerEvent(String roomCode, String peerId) {
    final room = _room;
    return room != null &&
        room.roomCode == roomCode &&
        peerId != playerId &&
        room.memberOf(peerId) != null;
  }

  // -------------------------------------------------------------------------
  // Sunucu mesajları
  // -------------------------------------------------------------------------

  void _onMessage(ServerMessage message) {
    if (_disposed) return;
    switch (message) {
      case RoomUpdateMessage(:final kind, :final payload, :final resumeToken):
        _applyRoom(payload);
        if (kind != RoomMessageKind.state && resumeToken != null && _room != null) {
          _startSession(payload, resumeToken);
        }
      case final RoomResumedMessage resumed:
        _applyResumed(resumed);
      case PlayerDisconnectedMessage(:final roomCode, :final playerId, :final role, :final reconnectWindow):
        if (_isPeerEvent(roomCode, playerId)) {
          _peerLoss = PeerConnectionLoss(role: role, since: _clock(), window: reconnectWindow);
          _clearSuccessNotice();
          _log('diger oyuncu koptu (${role.wire}); sunucu ${reconnectWindow.inSeconds} sn bekliyor');
        } else {
          _ignoredMessages++;
        }
      case PlayerReconnectedMessage(:final roomCode, :final playerId, :final role):
        if (_isPeerEvent(roomCode, playerId)) {
          _peerLoss = null;
          _setNotice('Diğer oyuncu yeniden bağlandı.', NoticeKind.success, room: roomCode);
          _log('diger oyuncu dondu (${role.wire})');
        } else {
          _ignoredMessages++;
        }
      case RoomLeftMessage(:final roomCode):
        if (_room?.roomCode == roomCode) {
          _clearRoom();
          // Bilinçli ayrılma: ayrılınan odanın bildirimleri artık geçersiz.
          if (_noticeRoom == roomCode) _clearNotice();
        }
      case RoomClosedMessage(:final roomCode, :final reason):
        if (_room?.roomCode == roomCode) {
          final roundAborted = _round?.aborted != null;
          _clearRoom();
          final cause = switch (reason) {
            RoomClosedReason.hostLeft => 'ev sahibi ayrıldı.',
            RoomClosedReason.hostDisconnected =>
              'ev sahibinin bağlantısı koptu ve yeniden bağlanma süresi doldu.',
          };
          _setNotice(
            roundAborted ? 'Oyun iptal edildi ve oda kapandı: $cause' : 'Oda kapandı: $cause',
            NoticeKind.warning,
            room: roomCode,
          );
        } else {
          _ignoredMessages++;
        }
      case LevelListMessage(:final levels):
        _levels = levels;
      case GameStartedMessage(:final start):
        _applyStarted(start);
      case GameSnapshotMessage(:final snapshot):
        _applySnapshot(snapshot);
        return; // _applySnapshot kendi bildirimini yapar
      case GameResultMessage(:final result):
        _applyResult(result);
      case GameAbortedMessage(:final aborted):
        _applyAborted(aborted);
      case ErrorMessage(:final requestId, :final code):
        // requestId'li hatalar ilgili isteği tamamlar; girdi hataları
        // (`i` önekli) sayılır; requestId'siz hatalar bilgi olarak gösterilir.
        if (requestId != null && requestId.startsWith('i')) {
          _inputErrors++;
          _lastInputErrorCode = code;
          return; // 30 Hz girdi hataları tüm ekranı yeniden kurmaz
        }
        if (requestId == null) _error = describeServerError(code);
      case WelcomeMessage():
      case UnknownServerMessage():
        _ignoredMessages++;
    }
    _notify();
  }

  void _applyRoom(RoomPayload payload) {
    // Bu istemciyi içermeyen oda kaydı kabul edilmez.
    if (payload.room.memberOf(playerId) == null) {
      _ignoredMessages++;
      return;
    }
    final previousCode = _room?.roomCode;
    _room = payload.room;
    _game = payload.game;
    _presence = payload.presence;
    _syncPeerLossWithPresence();
    if (previousCode != payload.room.roomCode) _dropNoticesNotFor(payload.room.roomCode);
    final round = _round;
    if (round != null &&
        (payload.game.phase == GamePhase.lobby ||
            payload.game.roundId != round.roundId)) {
      _round = null;
      latestSnapshot.value = null;
    }
  }

  void _applyStarted(RoundStart start) {
    final room = _room;
    if (room == null ||
        start.roomCode != room.roomCode ||
        start.roleOf(playerId) == null ||
        _round?.roundId == start.roundId) {
      _ignoredMessages++;
      return;
    }
    _round = RoundView(start);
    _game = _game?.copyWith(phase: start.snapshot.phase, roundId: start.roundId);
    // Lobideki kısa ömürlü başarı bildirimleri (ör. "yeniden bağlandı") tura taşınmaz.
    if (_notice != null && _noticeKind == NoticeKind.success) _clearNotice();
    latestSnapshot.value = start.snapshot;
    for (final listener in List.of(_snapshotListeners)) {
      listener(start.snapshot);
    }
  }

  void _applySnapshot(GameSnapshot snapshot) {
    final round = _round;
    if (round == null) {
      _ignoredMessages++;
      return;
    }
    if (snapshot.roomCode != round.roomCode ||
        snapshot.roundId != round.roundId ||
        round.isFinished ||
        round.aborted != null ||
        snapshot.seq <= round.snapshot.seq) {
      // Eski/tekrarlanan seq, başka tur veya kesinleşmiş sonuç: durum geri
      // alınmaz; bitmiş tur gecikmiş snapshot ile yeniden playing olmaz.
      // Eskilik yalnızca seq ile belirlenir: duraklatma snapshot'ı aynı
      // tick'le (daha büyük seq) gelir ve kabul edilir.
      round.ignoredSnapshots++;
      return;
    }
    final phaseChanged = round.snapshot.phase != snapshot.phase;
    if (phaseChanged && snapshot.phase.isTerminal) _clearSuccessNotice();
    final pausedChanged = round.snapshot.paused != snapshot.paused;
    round.snapshot = snapshot;
    _game = _game?.copyWith(phase: snapshot.phase);
    latestSnapshot.value = snapshot;
    for (final listener in List.of(_snapshotListeners)) {
      listener(snapshot);
    }
    // Tüm ekran yalnızca evre veya duraklama değişince yeniden kurulur.
    if (phaseChanged || pausedChanged) _notify();
  }

  void _applyResult(RoundResult result) {
    final round = _round;
    if (round == null ||
        result.roomCode != round.roomCode ||
        result.roundId != round.roundId ||
        round.result != null ||
        round.aborted != null) {
      _ignoredMessages++;
      return;
    }
    round.result = result;
    _clearSuccessNotice(); // sonuç ekranına tur içi olumlu bildirim taşınmaz
    _game = _game?.copyWith(phase: result.result.phase);
  }

  void _applyAborted(RoundAborted aborted) {
    final round = _round;
    if (round == null ||
        aborted.roomCode != round.roomCode ||
        aborted.roundId != round.roundId ||
        round.aborted != null) {
      _ignoredMessages++;
      return;
    }
    round.aborted = aborted;
    if (aborted.reason == AbortReason.serverShutdown) {
      // Sunucu kapanıyor: tüm oturumlar kaybolur, kurtarma denenmez.
      _session?.endOnDisconnect = true;
    }
    _setNotice(
      switch (aborted.reason) {
        AbortReason.playerLeft => 'Oyun iptal edildi: diğer oyuncu ayrıldı.',
        AbortReason.playerDisconnected =>
          'Oyun iptal edildi: diğer oyuncunun bağlantısı koptu ve yeniden '
              'bağlanma süresi doldu.',
        AbortReason.serverShutdown => 'Oyun iptal edildi: sunucu kapanıyor.',
      },
      NoticeKind.warning,
      room: aborted.roomCode,
    );
  }

  void _clearRoom() {
    _room = null;
    _game = null;
    _presence = null;
    _peerLoss = null;
    _round = null;
    latestSnapshot.value = null;
    _endSession();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

/// İstek hatasının kullanıcı metni.
String describeRequestFailure(DengeRequestException e) => switch (e.kind) {
      RequestFailureKind.serverError => describeServerError(e.code),
      RequestFailureKind.timeout =>
        'Sunucu zamanında yanıt vermedi. İşlem sunucuda gerçekleşmiş olabilir; '
            'durumdan emin olmak için bağlantıyı yenileyin.',
      RequestFailureKind.disconnected => 'Yanıt beklenirken bağlantı kapandı.',
      RequestFailureKind.notConnected => 'Sunucuya bağlı değilsiniz.',
      RequestFailureKind.tooManyPending =>
        'Çok fazla bekleyen istek var; biraz bekleyin.',
      RequestFailureKind.unexpectedResponse => 'Sunucudan beklenmeyen yanıt alındı.',
    };

/// Sunucu hata kodunun kullanıcı metni (sunucu metnine güvenilmez).
String describeServerError(String? code) => switch (code) {
      'ROOM_NOT_FOUND' => 'Oda bulunamadı. Kodu kontrol edin.',
      'ROOM_FULL' => 'Oda dolu.',
      'INVALID_ROOM_CODE' => 'Oda kodu biçimi geçersiz.',
      'ALREADY_IN_ROOM' => 'Zaten bir odadasınız.',
      'NOT_ROOM_MEMBER' => 'Bu odanın üyesi değilsiniz.',
      'NOT_HOST' => 'Bu işlemi yalnızca ev sahibi yapabilir.',
      'INVALID_LEVEL' => 'Bilinmeyen bölüm.',
      'ROOM_LIMIT_REACHED' => 'Sunucudaki oda sınırına ulaşıldı.',
      'ROOM_CODE_UNAVAILABLE' => 'Oda kodu üretilemedi; yeniden deneyin.',
      'NOT_IN_LOBBY' => 'Bu işlem yalnızca lobide yapılabilir.',
      'NOT_ENOUGH_PLAYERS' => 'Oyun için iki oyuncu gerekir.',
      'PLAYERS_NOT_READY' => 'İki oyuncu da hazır olmalı.',
      'PLAYER_OFFLINE' => 'Diğer oyuncunun bağlantısı kopuk; dönmesi bekleniyor.',
      'GAME_NOT_ACTIVE' => 'Aktif oyun turu yok.',
      'GAME_NOT_FINISHED' => 'Lobiye yalnızca biten turdan dönülebilir.',
      'RESUME_FAILED' => 'Oda oturumu kurtarılamadı (süre doldu veya oda kapandı).',
      'SESSION_ACTIVE' => 'Oturumun hâlâ etkin bir bağlantısı var.',
      'RATE_LIMITED' => 'Çok fazla istek; biraz bekleyip yeniden deneyin.',
      'INVALID_MESSAGE' ||
      'INVALID_JSON' ||
      'UNSUPPORTED_VERSION' ||
      'UNKNOWN_MESSAGE_TYPE' =>
        'Sunucu isteği geçersiz buldu ($code).',
      'INTERNAL_ERROR' => 'Sunucu hatası.',
      _ => 'Sunucu hatası (${code ?? 'bilinmeyen'}).',
    };
