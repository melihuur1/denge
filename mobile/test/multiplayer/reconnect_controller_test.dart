// Aşama 3.4B: MultiplayerController otomatik yeniden bağlanma. Sunucu
// mesajları gerçek yakalamalardır (server_messages_reconnect.json); bağlantı
// sahte taşıma, zaman sahte saat/zamanlayıcıdır.

import 'dart:convert';
import 'dart:io';

import 'package:denge/multiplayer/models/room_models.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;

import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

final ServerFixtures rx = ServerFixtures.loadReconnect();
final ServerFixtures fx = ServerFixtures.load();

Future<void> flush() => Future<void>.delayed(Duration.zero);

String roomCodeOf(String name) => (rx.payload(name)['room']! as Map)['roomCode']! as String;
String idOf(String welcome) => rx.payload(welcome)['playerId']! as String;
String tokenOf(String name) => rx.payload(name)['resumeToken']! as String;

class Harness {
  Harness() {
    controller = MultiplayerController(
      connector: connector.call,
      timerFactory: timers.call,
      clock: () => timers.now,
      log: logs.add,
    );
    controller.addListener(() => notifications++);
  }

  final FakeConnector connector = FakeConnector();
  final FakeTimers timers = FakeTimers();
  final List<String> logs = <String>[];
  late final MultiplayerController controller;
  int notifications = 0;

  MultiplayerController get c => controller;
  FakeTransport get t => connector.last;

  Future<void> server(String name) async {
    t.serverSend(rx.raw(name));
    await flush();
  }

  Future<void> reply(String name) async {
    t.serverSend(rx.withRequestId(name, t.lastRequestId));
    await flush();
  }

  Future<void> advance(Duration d) async {
    timers.advance(d);
    await flush();
  }

  Future<void> connectAs(String welcome) async {
    expect(c.connect(), isNull);
    t.open();
    await server(welcome);
    expect(t.lastSent['type'], 'list_levels');
    t.serverSend(fx.withRequestId('level_list', t.lastRequestId));
    await flush();
  }

  /// Oda A'da misafir (Y) ve tur "playing".
  Future<void> guestPlayingA() async {
    await connectAs('welcome_guest');
    c.joinRoom(roomCodeOf('room_joined'));
    await reply('room_joined');
    await server('game_started_event');
    await server('game_snapshot_countdown');
    await server('game_snapshot_playing_moving');
    expect(c.round!.snapshot.phase, GamePhase.playing);
  }

  /// Oda A'da ev sahibi (X) ve tur "playing".
  Future<void> hostPlayingA() async {
    await connectAs('welcome_host');
    c.createRoom();
    await reply('room_created');
    await server('room_state_event_guest_joined');
    await server('game_started_response');
    await server('game_snapshot_playing_moving');
    expect(c.round!.snapshot.phase, GamePhase.playing);
  }

  /// Bağlantı beklenmedik biçimde kopar; ilk deneme (gecikmesiz) çalışır ve
  /// yeni bağlantı welcome verir → resume_room gönderilir.
  Future<FakeTransport> dropAndReconnect(String welcome) async {
    final old = t;
    old.serverClose();
    await flush();
    expect(c.isReconnecting, isTrue);
    await advance(Duration.zero);
    expect(t, isNot(same(old)), reason: 'yeni bağlantı');
    t.open();
    await server(welcome);
    expect(t.lastSent['type'], 'resume_room');
    return old;
  }

  int sent(FakeTransport transport, String type) =>
      transport.sentJson.where((m) => m['type'] == type).length;

  int get openTransports => connector.created.where((x) => !x.closed).length;

  void dispose() => controller.dispose();
}

void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.dispose());

  test('başarılı otomatik yeniden bağlanma: aynı oda, kimlik, rol, bölüm ve tur; tampon için yeni tur nesnesi', () async {
    await h.guestPlayingA();
    final c = h.c;
    final before = c.round!;
    final first = h.t;
    first.serverClose();
    await flush();

    // Oda/tur ve token silinmez; girdi yok; leave_room gönderilmedi.
    expect(c.reconnectStatus, ReconnectStatus.waiting);
    expect(c.isConnected, isFalse);
    expect(c.room!.roomCode, roomCodeOf('room_joined'));
    expect(c.round, same(before));
    expect(c.isRoundPaused, isTrue);
    expect(c.hasSession, isTrue);
    expect(h.sent(first, 'leave_room'), 0);
    expect(c.canStart, isFalse);
    expect(c.canToggleReady, isFalse);

    await h.advance(Duration.zero);
    expect(h.connector.created, hasLength(2));
    expect(c.reconnectStatus, ReconnectStatus.connecting);
    h.t.open();
    await h.server('welcome_guest_resume');
    expect(c.reconnectStatus, ReconnectStatus.resuming);
    expect(h.t.lastSent['payload'], {
      'roomCode': roomCodeOf('room_joined'),
      'resumeToken': tokenOf('room_joined'),
    });
    expect(c.playerId, idOf('welcome_guest'), reason: 'geçici welcome kimliği kullanılmaz');
    expect(c.connection.playerId, idOf('welcome_guest_resume'));

    await h.advance(const Duration(milliseconds: 40));
    await h.reply('room_resumed_playing');
    expect(c.reconnectStatus, ReconnectStatus.idle);
    expect(c.isConnected, isTrue);
    expect(c.playerId, idOf('welcome_guest'));
    expect(c.myRole, PlayerRole.y);
    expect(c.room!.levelId, 'level-01');
    expect(c.round, isNot(same(before)), reason: 'yeni görünüm: çizim tamponu sıfırlanır');
    expect(c.round!.roundId, before.roundId);
    final resumedSnapshot = (rx.payload('room_resumed_playing')['round']! as Map)['snapshot']! as Map;
    expect(c.round!.snapshot.seq, resumedSnapshot['seq']);
    expect(c.round!.snapshot.ball.x, (resumedSnapshot['ball']! as Map)['x']);
    expect(c.latestSnapshot.value, same(c.round!.snapshot));
    expect(c.isRoundPaused, isFalse);
    expect(c.notice, 'Bağlantı yeniden kuruldu.');
    expect(c.reconnectStats.resumes, 1);
    expect(c.reconnectStats.interruptions, 1);
    expect(c.reconnectStats.lastOutage, const Duration(milliseconds: 40));
    expect(h.openTransports, 1, reason: 'aynı anda tek bağlantı');
    expect(h.timers.activeCount, 0, reason: 'bekleyen kurtarma zamanlayıcısı yok');
  });

  test('SESSION_ACTIVE: ≥ 2 sn bekler, aynı bağlantıdan yeniden dener', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    final second = h.t;
    await h.reply('error_session_active');
    expect(h.c.reconnectStatus, ReconnectStatus.waiting);
    expect(h.c.nextReconnectIn, const Duration(milliseconds: 2500));
    await h.advance(const Duration(milliseconds: 1999));
    expect(h.sent(second, 'resume_room'), 1, reason: '2 sn dolmadan yeniden istek yok');
    await h.advance(const Duration(milliseconds: 501));
    expect(h.sent(second, 'resume_room'), 2);
    expect(h.connector.created, hasLength(2), reason: 'yeni bağlantı açılmadı');
    await h.reply('room_resumed_playing');
    expect(h.c.isConnected, isTrue);
    expect(h.c.reconnectStats.sessionActive, 1);
    expect(h.c.reconnectAttempt, 2);
  });

  test('RATE_LIMITED: bekleme aralığı artar (4 sn, 7 sn)', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    final transport = h.t;
    await h.reply('error_rate_limited');
    expect(h.c.nextReconnectIn, const Duration(seconds: 4));
    await h.advance(const Duration(seconds: 4));
    expect(h.sent(transport, 'resume_room'), 2);
    await h.reply('error_rate_limited');
    expect(h.c.nextReconnectIn, const Duration(seconds: 7));
    await h.advance(const Duration(milliseconds: 6999));
    expect(h.sent(transport, 'resume_room'), 2);
    await h.advance(const Duration(milliseconds: 1));
    expect(h.sent(transport, 'resume_room'), 3);
    await h.reply('room_resumed_playing');
    expect(h.c.isConnected, isTrue);
    expect(h.c.reconnectStats.rateLimited, 2);
  });

  test('RESUME_FAILED: denemeler durur, oturum silinir, anlaşılır mesaj; yeni bağlantı odasız açık kalır', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    await h.reply('error_resume_failed_expired');
    final c = h.c;
    expect(c.hasSession, isFalse);
    expect(c.room, isNull);
    expect(c.round, isNull);
    expect(c.reconnectStatus, ReconnectStatus.idle);
    expect(c.notice, contains('Yeniden bağlanma süresi doldu'));
    expect(c.isConnected, isTrue);
    expect(c.playerId, idOf('welcome_guest_resume'), reason: 'artık yeni bağlantının kimliği');
    expect(h.t.lastSent['type'], 'list_levels');
    expect(c.canCreateOrJoin, isTrue);
    await h.advance(const Duration(seconds: 90));
    expect(h.connector.created, hasLength(2), reason: 'yeniden deneme yok');
    expect(c.reconnectStats.expired, 1);
  });

  test('yanıt kaybı (zaman aşımı): aynı token ile yeni bağlantıdan yeniden; eski bağlantının geç yanıtı yok sayılır', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    final lost = h.t;
    final lostRequestId = lost.lastRequestId;
    await h.advance(const Duration(seconds: 5)); // requestTimeout
    expect(lost.closed, isTrue, reason: 'yanıt vermeyen bağlantı kapatıldı');
    expect(h.c.reconnectStatus, ReconnectStatus.waiting);
    expect(h.c.hasSession, isTrue, reason: 'token korunur');
    expect(h.c.reconnectStats.timeouts, 1);
    // Geç gelen yanıt eski bağlantıdadır: durumu değiştirmez.
    lost.serverSend(rx.withRequestId('room_resumed_playing', lostRequestId));
    await flush();
    expect(h.c.isConnected, isFalse);

    await h.advance(const Duration(seconds: 1));
    expect(h.connector.created, hasLength(3));
    h.t.open();
    await h.server('welcome_resume_attempt');
    expect(h.t.lastSent['type'], 'resume_room');
    expect((h.t.lastSent['payload']! as Map)['resumeToken'], tokenOf('room_joined'), reason: 'aynı token');
    await h.reply('room_resumed_playing');
    expect(h.c.isConnected, isTrue);
    expect(h.c.round!.roundId, rx.payload('game_started_response')['roundId']);
    expect(h.openTransports, 1);
  });

  test('yanıt kaybı (bağlantı yanıttan önce koptu): elde kalan aynı token ile yeniden; SESSION_ACTIVE sonrası başarı', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    // Sunucu isteği işledi ama room_resumed istemciye ulaşmadan bağlantı koptu.
    h.t.serverClose();
    await flush();
    expect(h.c.reconnectStatus, ReconnectStatus.waiting);
    await h.advance(const Duration(seconds: 1));
    h.t.open();
    await h.server('welcome_resume_attempt');
    expect((h.t.lastSent['payload']! as Map)['resumeToken'], tokenOf('room_joined'));
    await h.reply('error_session_active'); // sunucu kopmayı henüz görmedi
    await h.advance(const Duration(milliseconds: 2500));
    await h.reply('room_resumed_playing');
    expect(h.c.isConnected, isTrue);
    expect(h.c.playerId, idOf('welcome_guest'));
  });

  test('ağ hatalarında geri çekilme 1-2-3-5 sn; yerel bütçe dolunca durur, token korunur; Tekrar Dene ile kurtarılır', () async {
    await h.guestPlayingA();
    h.t.serverClose();
    await flush();
    await h.advance(Duration.zero);
    final delays = <Duration>[];
    while (true) {
      expect(h.openTransports, lessThanOrEqualTo(1));
      h.t.failToConnect(const SocketException('Network is unreachable'));
      await flush();
      if (h.c.reconnectFailed) break;
      final next = h.c.nextReconnectIn!;
      delays.add(next);
      await h.advance(next);
    }
    expect(delays.take(5).toList(), const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 3),
      Duration(seconds: 5),
      Duration(seconds: 5),
    ]);
    expect(delays.fold(Duration.zero, (a, b) => a + b), lessThanOrEqualTo(const Duration(seconds: 45)));
    final c = h.c;
    expect(c.hasSession, isTrue);
    expect(c.room, isNotNull);
    expect(c.error, contains('yeniden bağlanılamadı'));
    expect(c.notice, isNot(contains('süre doldu')), reason: 'yerel bütçe sunucu süresi sayılmaz');
    final attempts = h.connector.created.length;
    await h.advance(const Duration(seconds: 60));
    expect(h.connector.created.length, attempts, reason: 'bütçe dolunca deneme yok');
    expect(h.timers.activeCount, 0);

    c.retryReconnect();
    await h.advance(Duration.zero);
    h.t.open();
    await h.server('welcome_resume_attempt');
    await h.reply('room_resumed_playing');
    expect(c.isConnected, isTrue);
    expect(c.error, isNull);
  });

  test('eski bağlantıdan gecikmiş mesajlar ve eski seq snapshot güncel durumu değiştirmez', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    final old = h.t; // yanıtı zaman aşımına uğrayacak, akışı hâlâ açık bağlantı
    await h.advance(const Duration(seconds: 5));
    expect(old.closed, isTrue);
    await h.advance(const Duration(seconds: 1));
    h.t.open();
    await h.server('welcome_resume_attempt');
    await h.reply('room_resumed_playing');
    final round = h.c.round!;
    final seq = round.snapshot.seq;
    old.serverSend(rx.raw('game_snapshot_paused'));
    old.serverSend(rx.raw('room_state_event_guest_reconnecting'));
    old.serverSend(rx.raw('player_disconnected_host'));
    await flush();
    expect(h.c.isPeerOffline, isFalse);
    expect(h.c.round, same(round));
    expect(round.snapshot.seq, seq);
    expect(h.c.presence!.y, PresenceStatus.online);
    await h.server('game_snapshot_playing_moving'); // yeni bağlantıda ama eski seq
    expect(round.snapshot.seq, seq);
    expect(round.ignoredSnapshots, 1);
  });

  test('duraklatma snapshot\'ı aynı tick ile kabul edilir; diğer oyuncunun kopukluğu ve yaklaşık süre', () async {
    await h.hostPlayingA();
    final c = h.c;
    await h.server('game_snapshot_before_pause');
    final round = c.round!;
    final tick = round.snapshot.tick;
    final notified = h.notifications;
    await h.server('player_disconnected_guest');
    await h.server('room_state_event_guest_reconnecting');
    await h.server('game_snapshot_paused');
    expect(round.snapshot.paused, isTrue);
    expect(round.snapshot.tick, tick, reason: 'aynı tick, daha büyük seq: kabul');
    expect(round.ignoredSnapshots, 0);
    expect(h.notifications, greaterThan(notified));
    expect(c.isPeerOffline, isTrue);
    expect(c.peerConnectionLoss!.role, PlayerRole.y);
    expect(c.isRoundPaused, isTrue);
    expect(c.isConnected, isTrue, reason: 'ev sahibinin bağlantısı sağlam');
    expect(c.peerReconnectRemaining, const Duration(seconds: 30));
    await h.advance(const Duration(seconds: 12));
    expect(c.peerReconnectRemaining, const Duration(seconds: 18));
    await h.advance(const Duration(seconds: 40));
    expect(c.peerReconnectRemaining, Duration.zero);
    expect(c.room!.guest, isNotNull, reason: 'yerel sayaç üyeliği sonlandırmaz');
    expect(h.connector.created, hasLength(1));

    await h.server('player_reconnected_guest');
    expect(c.isPeerOffline, isFalse);
    expect(c.notice, 'Diğer oyuncu yeniden bağlandı.');
    await h.server('room_state_event_guest_online');
    await h.server('game_snapshot_resumed');
    expect(round.snapshot.paused, isFalse);
    expect(c.isRoundPaused, isFalse);
  });

  test('misafir kopukken ev sahibi başlatamaz (presence); PLAYER_OFFLINE anlaşılır', () async {
    await h.connectAs('welcome_host_b');
    final c = h.c;
    c.createRoom();
    await h.reply('room_created_b');
    await h.server('room_state_event_guest_joined_b');
    await h.server('room_state_event_ready_guest_b');
    await h.server('room_state_response_set_ready_host_b');
    expect(c.canStart, isTrue, reason: 'iki oyuncu hazır ve çevrimiçi');
    // Sunucu kopan misafirin hazırını zaten sıfırlar; istemci ek olarak
    // presence'a bakar (savunma amaçlı: hazır + reconnecting yapay durum).
    final offline = rx.mutated('room_state_response_set_ready_host_b', (m) {
      m.remove('requestId');
      ((m['payload']! as Map)['presence']! as Map)['Y'] = 'reconnecting';
    });
    h.t.serverSend(offline);
    await flush();
    expect(c.isPeerOffline, isTrue);
    expect(c.canStart, isFalse);
    expect(describeServerError('PLAYER_OFFLINE'), contains('bağlantısı kopuk'));
    // Gerçek olay sırası: misafir kopar (hazır sıfırlanır).
    await h.server('player_disconnected_guest_terminal');
    await h.server('room_state_event_guest_reconnecting_terminal');
    expect(c.isPeerOffline, isTrue);
    expect(c.peerReconnectRemaining, const Duration(seconds: 30));
    expect(c.canStart, isFalse);
  });

  test('misafirin süresi dolunca ev sahibi: tur iptal, süre doldu mesajı, lobi', () async {
    await h.connectAs('welcome_host_c4');
    final c = h.c;
    c.createRoom();
    await h.reply('room_created_c4');
    await h.server('room_state_event_guest_joined_c4');
    await h.server('game_started_response_c4');
    await h.server('player_disconnected_guest_c4');
    await h.server('room_state_event_guest_reconnecting_c4');
    await h.server('game_snapshot_paused_c4');
    expect(c.isRoundPaused, isTrue);
    await h.server('game_aborted_guest_expired');
    expect(c.round!.aborted, isNotNull);
    expect(c.notice, contains('yeniden bağlanma süresi doldu'));
    await h.server('room_state_event_guest_expired');
    expect(c.round, isNull);
    expect(c.room!.guest, isNull);
    expect(c.isPeerOffline, isFalse);
    expect(c.hasSession, isTrue, reason: 'ev sahibinin oturumu sürer');
  });

  test('ev sahibinin süresi dolunca misafir: oda kapandı, süre doldu mesajı, oturum silinir', () async {
    await h.connectAs('welcome_guest_c5');
    final c = h.c;
    c.joinRoom(roomCodeOf('room_joined_c5'));
    await h.reply('room_joined_c5');
    await h.server('player_disconnected_host_c5');
    await h.server('room_state_event_host_reconnecting_c5');
    expect(c.peerConnectionLoss!.role, PlayerRole.x);
    await h.server('room_closed_host_expired');
    expect(c.room, isNull);
    expect(c.hasSession, isFalse);
    expect(c.notice, 'Oda kapandı: ev sahibinin bağlantısı koptu ve yeniden bağlanma süresi doldu.');
  });

  test('geri sayım ve terminal sonuç ve lobi doğru geri yüklenir', () async {
    // Geri sayımda kopan ev sahibi.
    await h.connectAs('welcome_host_b');
    h.c.createRoom();
    await h.reply('room_created_b');
    await h.server('room_state_event_guest_joined_b');
    await h.server('game_started_response_b');
    await h.dropAndReconnect('welcome_host_b_resume');
    await h.reply('room_resumed_countdown');
    final s = h.c.round!.snapshot;
    expect([h.c.myRole, h.c.isHost, s.phase, s.tick, s.paused], [PlayerRole.x, true, GamePhase.countdown, 60, false]);
    expect(s.countdownRemainingMs, closeTo(2000, 1e-6));
    h.dispose();

    // Terminal turda kopan misafir.
    h = Harness();
    await h.connectAs('welcome_guest_b');
    h.c.joinRoom(roomCodeOf('room_joined_b'));
    await h.reply('room_joined_b');
    await h.server('game_started_event_b');
    await h.server('game_snapshot_lost_level03');
    await h.server('game_result_lost_level03');
    final result = h.c.round!.finalResult!;
    await h.dropAndReconnect('welcome_guest_b_resume');
    await h.reply('room_resumed_terminal');
    final terminal = h.c.round!;
    expect(terminal.isFinished, isTrue);
    expect(terminal.phase, GamePhase.lost);
    expect([terminal.finalResult!.holeIndex, terminal.finalResult!.step], [result.holeIndex, result.step]);
    expect(h.c.isRoundPaused, isFalse);

    // Lobide kopan misafir: tur yok, hazır durumu sıfır.
    await h.dropAndReconnect('welcome_guest_b_resume2');
    await h.reply('room_resumed_lobby');
    expect(h.c.round, isNull);
    expect(h.c.phase, GamePhase.lobby);
    expect(h.c.myReady, isFalse);
    expect(h.c.isConnected, isTrue);
  });

  test('arka plan: leave_room göndermeden kapatır, arka planda deneme yok; ön plana dönünce kurtarır', () async {
    await h.guestPlayingA();
    final c = h.c;
    final first = h.t;
    c.handleAppLifecycle(AppLifecycleState.inactive);
    expect(first.closed, isFalse, reason: 'inactive gerçek arka plan değildir');
    c.handleAppLifecycle(AppLifecycleState.hidden);
    c.handleAppLifecycle(AppLifecycleState.paused);
    expect(first.closed, isTrue);
    expect(h.sent(first, 'leave_room'), 0);
    expect(c.reconnectStatus, ReconnectStatus.suspended);
    expect(c.room, isNotNull);
    expect(c.hasSession, isTrue);
    await h.advance(const Duration(seconds: 20));
    expect(h.connector.created, hasLength(1), reason: 'arka planda deneme yok');
    expect(h.timers.activeCount, 0);

    c.handleAppLifecycle(AppLifecycleState.hidden);
    c.handleAppLifecycle(AppLifecycleState.inactive);
    c.handleAppLifecycle(AppLifecycleState.resumed);
    await h.advance(Duration.zero);
    expect(h.connector.created, hasLength(2));
    h.t.open();
    await h.server('welcome_guest_resume');
    await h.reply('room_resumed_playing');
    expect(c.isConnected, isTrue);
    expect(c.reconnectStats.lastOutage, const Duration(seconds: 20));
  });

  test('bilinçli ayrılma: leave_room sonrası kopmada yeniden bağlanma yok; yanıt öncesi kopmada da yok', () async {
    await h.connectAs('welcome_guest_b');
    final c = h.c;
    c.joinRoom(roomCodeOf('room_joined_b'));
    await h.reply('room_joined_b');
    c.leaveRoom();
    await flush();
    expect(h.t.lastSent['type'], 'leave_room');
    await h.reply('room_left_guest_after_resume');
    expect(c.room, isNull);
    expect(c.hasSession, isFalse);
    h.t.serverClose();
    await h.advance(const Duration(seconds: 10));
    expect(h.connector.created, hasLength(1));

    h.dispose();
    h = Harness();
    await h.connectAs('welcome_guest_b');
    h.c.joinRoom(roomCodeOf('room_joined_b'));
    await h.reply('room_joined_b');
    h.c.leaveRoom();
    await flush();
    h.t.serverClose(); // leave_room yanıtı gelmeden koptu
    await h.advance(const Duration(seconds: 10));
    expect(h.c.room, isNull);
    expect(h.c.hasSession, isFalse);
    expect(h.connector.created, hasLength(1), reason: 'bilinçli ayrılmada kurtarma yok');
  });

  test('regresyon (emülatörde bulundu): kurtarılmış bağlantı ayrıldıktan sonra yeni oda kayıtları kabul edilir', () async {
    // Sunucu, başarılı resume_room ile bağlantıyı kurtarılan kimliğe bağlar.
    // Oturum bitince istemci welcome'daki geçici kimliğe dönerse sonraki
    // room_created/room_joined "bu istemciyi içermiyor" diye yok sayılırdı.
    await h.connectAs('welcome_guest_b');
    final c = h.c;
    c.joinRoom(roomCodeOf('room_joined_b'));
    await h.reply('room_joined_b');
    await h.dropAndReconnect('welcome_guest_b_resume2');
    await h.reply('room_resumed_lobby');
    expect(c.playerId, idOf('welcome_guest_b'));
    expect(c.connection.playerId, idOf('welcome_guest_b_resume2'), reason: 'welcome kimliği farklı');
    c.leaveRoom();
    await flush();
    await h.reply('room_left_guest_after_resume');
    expect(c.room, isNull);
    expect(c.hasSession, isFalse);
    expect(c.playerId, idOf('welcome_guest_b'), reason: 'bağlantının sunucudaki kimliği');
    c.createRoom();
    await flush();
    await h.reply('room_created_after_resume_leave');
    expect(c.room, isNotNull, reason: 'yeni oda kaydı yok sayılmamalı');
    expect(c.isHost, isTrue);
    expect(c.hasSession, isTrue, reason: 'yeni odanın oturumu (token) başladı');
    // Bağlantı değişince önceki bağ temizlenir.
    h.t.serverClose();
    await flush();
    await h.advance(Duration.zero);
    expect(c.connection.playerId, isNull);
  });

  test('vazgeçme: denemeler durur, yerel oturum silinir, zamanlayıcı ve bağlantı kalmaz', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    await h.reply('error_session_active');
    expect(h.timers.activeCount, 1);
    h.c.abandonSession();
    expect(h.c.hasSession, isFalse);
    expect(h.c.room, isNull);
    expect(h.c.notice, contains('vazgeçildi'));
    expect(h.timers.activeCount, 0);
    expect(h.openTransports, 0);
    await h.advance(const Duration(seconds: 60));
    expect(h.connector.created, hasLength(2));
    expect(h.c.canConnect, isTrue);
  });

  test('dispose kurtarma sırasında: zamanlayıcı, bağlantı ve bekleyen istek kalmaz', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    expect(h.c.connection.pendingRequestCount, 1);
    final t = h.t;
    h.c.dispose();
    expect(h.timers.activeCount, 0);
    expect(t.closed, isTrue);
    expect(h.sent(t, 'leave_room'), 0, reason: 'çevrimiçi değildi');
    await flush();
  });

  test('sunucu kapanışı (server_shutdown) sonrası kopmada kurtarma denenmez', () async {
    await h.guestPlayingA();
    final aborted = rx.mutated('game_aborted_guest_expired', (m) {
      final p = m['payload']! as Map;
      p['roomCode'] = roomCodeOf('room_joined');
      p['roundId'] = rx.payload('game_started_response')['roundId'];
      p['reason'] = 'server_shutdown';
    });
    h.t.serverSend(aborted);
    await flush();
    h.t.serverClose(1001);
    await h.advance(const Duration(seconds: 10));
    expect(h.c.room, isNull);
    expect(h.c.hasSession, isFalse);
    expect(h.connector.created, hasLength(1));
  });

  test('token günlüklerde, hata/bilgi metinlerinde ve tanılamada bulunmaz', () async {
    await h.guestPlayingA();
    await h.dropAndReconnect('welcome_guest_resume');
    await h.reply('error_session_active');
    await h.advance(const Duration(milliseconds: 2500));
    await h.advance(const Duration(seconds: 5)); // zaman aşımı
    await h.advance(const Duration(seconds: 1));
    h.t.open();
    await h.server('welcome_resume_attempt');
    await h.reply('room_resumed_playing');
    expect(h.c.isConnected, isTrue);
    final token = tokenOf('room_joined');
    final texts = [
      ...h.logs,
      h.c.error ?? '',
      h.c.notice ?? '',
      h.c.connectionError ?? '',
      h.c.toString(),
      '${h.c.reconnectStats.resumes} ${h.c.reconnectStats.lastOutage}',
    ];
    expect(h.logs, isNotEmpty);
    for (final text in texts) {
      expect(text.contains(token), isFalse, reason: text);
      expect(text.contains('FIXTURE_TOKEN'), isFalse, reason: text);
    }
    // Token yalnızca resume_room isteğinde ağa gider.
    final carriers = <Object?>{
      for (final transport in h.connector.created)
        for (final text in transport.sent)
          if (text.contains(token)) (jsonDecode(text) as Map)['type'],
    };
    expect(carriers, {'resume_room'});
  });
}
