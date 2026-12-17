import 'dart:io' show SocketException;

import 'package:denge/multiplayer/models/room_models.dart';
import 'package:denge/multiplayer/models/round_models.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/network/denge_connection.dart';
import 'package:denge/network/server_endpoint.dart';
import 'package:denge/platform/device_kind.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;

import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

final ServerFixtures fx = ServerFixtures.load();

Future<void> flush() => Future<void>.delayed(Duration.zero);

/// Kontrolcü + sahte bağlantı + sahte saat. Sunucu mesajları gerçek
/// fixture'lardan gelir; yanıtlarda yalnızca requestId istemcininkiyle eşlenir.
class Harness {
  Harness() {
    controller = MultiplayerController(connector: connector.call, timerFactory: timers.call);
    controller.addListener(() => notifications++);
  }

  final FakeConnector connector = FakeConnector();
  final FakeTimers timers = FakeTimers();
  late final MultiplayerController controller;
  int notifications = 0;

  FakeTransport get t => connector.last;

  /// Bağlanır, `welcome` alır ve otomatik bölüm listesi isteğini yanıtlar.
  Future<void> connectAs(String welcome) async {
    expect(controller.connect(), isNull);
    t.open();
    t.serverSend(fx.raw(welcome));
    await flush();
    expect(controller.isConnected, isTrue);
    expect(t.lastSent['type'], 'list_levels');
    await reply('level_list');
    expect(controller.levels, hasLength(3));
  }

  /// Son gönderilen isteğe gerçek yanıt.
  Future<void> reply(String name) async {
    t.serverSend(fx.withRequestId(name, t.lastRequestId));
    await flush();
  }

  /// Gerçek sunucu mesajını aynen iletir.
  Future<void> server(String name) async {
    t.serverSend(fx.raw(name));
    await flush();
  }

  int sentOfType(String type) => t.sentJson.where((m) => m['type'] == type).length;

  void dispose() => controller.dispose();
}

void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.dispose());

  test('rol istemcide atanmaz: bağlıyken bile oda kaydı gelene kadar rol yok', () async {
    await h.connectAs('welcome');
    final c = h.controller;
    expect(c.playerId, fx.payload('welcome')['playerId']);
    expect(c.room, isNull);
    expect(c.myRole, isNull);
    expect(c.isHost, isFalse);
    expect(c.canStart, isFalse);
    expect(c.canCreateOrJoin, isTrue);
  });

  test('ev sahibi akışı: oda oluşturma, katılım olayı, bölüm, hazır, başlatma', () async {
    await h.connectAs('welcome');
    final c = h.controller;

    final creating = c.createRoom();
    expect(c.isBusy(MultiplayerAction.createRoom), isTrue);
    expect(c.canCreateOrJoin, isFalse);
    await c.createRoom(); // hızlı ikinci dokunuş
    await c.joinRoom('ABC234');
    expect(h.sentOfType('create_room'), 1, reason: 'çift işlem oluşmaz');
    expect(h.sentOfType('join_room'), 0);
    expect(c.room, isNull, reason: 'yanıt gelmeden oda kabul edilmez');
    await h.reply('room_created');
    await creating;
    final code = fx.payload('room_created')['room'] as Map;
    expect(c.room!.roomCode, code['roomCode']);
    expect(c.myRole, PlayerRole.x, reason: 'sunucunun oda kaydından');
    expect(c.isHost, isTrue);
    expect(c.room!.status, RoomStatus.waiting);
    expect(c.isBusy(MultiplayerAction.createRoom), isFalse);
    expect(c.canStart, isFalse, reason: 'tek oyuncu');

    await h.server('room_state_event_guest_joined');
    expect(c.room!.status, RoomStatus.full);
    expect(c.room!.playerCount, 2);
    expect(c.room!.guest!.role, PlayerRole.y);
    expect(c.canStart, isFalse, reason: 'hazır değiller');

    expect(c.canSelectLevel, isTrue);
    final selecting = c.selectLevel('level-02');
    expect((h.t.lastSent['payload']! as Map)['levelId'], 'level-02');
    expect(c.canStart, isFalse);
    await h.reply('room_state_response_select_level');
    await selecting;
    expect(c.room!.levelId, 'level-02');
    expect(c.levelById('level-02')!.name, isNotEmpty);

    await h.server('room_state_event_ready');
    expect(c.game!.readyY, isTrue);
    expect(c.game!.readyX, isFalse);
    expect(c.canStart, isFalse, reason: 'ev sahibi hazır değil');

    final readying = c.toggleReady();
    expect(h.t.lastSent['payload'], {'roomCode': c.room!.roomCode, 'ready': true});
    expect(c.canToggleReady, isFalse, reason: 'bekleyen istek');
    await h.reply('room_state_response_set_ready_host');
    await readying;
    expect(c.myReady, isTrue);
    expect(c.canStart, isTrue);

    final starting = c.startGame();
    await c.startGame();
    expect(h.sentOfType('start_game'), 1);
    expect(c.round, isNull, reason: 'game_started gelmeden oyun başlamış sayılmaz');
    await h.reply('game_started_response');
    await starting;
    final round = c.round!;
    expect(round.roundId, fx.payload('game_started_response')['roundId']);
    expect(round.start.level.id, 'level-02');
    expect(round.start.level.walls, isNotEmpty);
    expect(round.snapshot.phase, GamePhase.countdown);
    expect(c.phase, GamePhase.countdown);
    expect(c.canStart, isFalse);
    expect(c.canToggleReady, isFalse);
    expect(c.canSelectLevel, isFalse);
    expect(round.start.roleOf(c.playerId), PlayerRole.x);
    expect(h.sentOfType('input'), 0, reason: 'bu aşamada sensör girdisi gönderilmez');
  });

  group('tur durumu', () {
    late MultiplayerController c;

    setUp(() async {
      await h.connectAs('welcome');
      c = h.controller;
      c.createRoom();
      await h.reply('room_created');
      await h.server('room_state_event_guest_joined');
      await h.server('game_started_response');
      expect(c.round, isNotNull);
    });

    test('snapshot seq: eski ve tekrarlanan snapshot güncel durumu geri almaz', () async {
      await h.server('game_snapshot_countdown');
      await h.server('game_snapshot_playing_idle');
      await h.server('game_snapshot_moving');
      final moving = c.round!.snapshot;
      expect(moving.phase, GamePhase.playing);
      expect(c.phase, GamePhase.playing);
      await h.server('game_snapshot_countdown'); // eski seq
      await h.server('game_snapshot_moving'); // tekrarlanan seq
      expect(c.round!.snapshot, same(moving));
      expect(c.round!.ignoredSnapshots, 2);
      expect(c.phase, GamePhase.playing);
    });

    test('terminal sonuç korunur: gecikmiş snapshot playing\'e döndürmez', () async {
      await h.server('game_snapshot_moving');
      await h.server('game_snapshot_lost');
      await h.server('game_result_lost');
      expect(c.phase, GamePhase.lost);
      final result = c.round!.result!;
      expect(result.result.holeIndex, 2);
      expect(c.round!.finalResult!.step, 563);
      await h.server('game_snapshot_moving');
      // Test amaçlı: daha büyük seq'li bir playing snapshot (sunucu üretmez).
      h.t.serverSend(fx.mutated('game_snapshot_moving', (m) {
        (m['payload']! as Map<String, Object?>)['seq'] = 1000000;
      }));
      await flush();
      await h.server('game_result_lost'); // tekrar
      expect(c.phase, GamePhase.lost);
      expect(c.round!.snapshot.phase, GamePhase.lost);
      expect(c.round!.result, same(result));
      expect(c.canReturnToLobby, isTrue);
      expect(c.canToggleReady, isFalse);
    });

    test('lobiye dönüş, yeni tur ve eski roundId\'li mesajların reddi', () async {
      await h.server('game_snapshot_lost');
      await h.server('game_result_lost');
      final returning = c.returnToLobby();
      await h.reply('room_state_response_return_to_lobby');
      await returning;
      expect(c.round, isNull);
      expect(c.phase, GamePhase.lobby);
      expect(c.game!.readyX, isFalse);
      expect(c.game!.readyY, isFalse);

      // Eski turun gecikmiş mesajları yok sayılır.
      await h.server('game_snapshot_moving');
      await h.server('game_result_lost');
      expect(c.round, isNull);
      expect(c.phase, GamePhase.lobby);

      await h.server('game_started_response_round2');
      final round2 = c.round!;
      expect(round2.roundId, isNot(fx.payload('game_started_response')['roundId']));
      final initial = round2.snapshot;
      await h.server('game_snapshot_moving'); // tur 1'e ait
      expect(c.round!.snapshot, same(initial));
      expect(round2.ignoredSnapshots, 1);
      await h.server('game_snapshot_won');
      await h.server('game_result_won');
      expect(c.phase, GamePhase.won);
      expect(round2.result!.result.step, 676);
      await h.server('game_started_response_round2'); // tekrar game_started
      expect(c.round, same(round2));
    });

    test('oyun iptali ve ardından gelen waiting lobi durumu', () async {
      await h.server('game_started_response_round3');
      final round3 = c.round!;
      await h.server('game_aborted_player_left'); // başka tura ait
      expect(round3.aborted, isNull);
      await h.server('game_aborted_player_disconnected');
      expect(round3.aborted!.reason, AbortReason.playerDisconnected);
      expect(c.notice, contains('iptal'));
      await h.server('game_snapshot_won'); // iptal sonrası snapshot
      expect(c.round, same(round3));
      expect(round3.snapshot.phase, isNot(GamePhase.won));
      await h.server('room_state_event_guest_disconnected');
      expect(c.round, isNull);
      expect(c.room!.status, RoomStatus.waiting);
      expect(c.room!.guest, isNull);
      expect(c.phase, GamePhase.lobby);
      expect(c.canStart, isFalse);
      expect(c.notice, contains('bağlantısı koptu'));
    });
  });

  test('misafir akışı: koda göre katılma, rol Y, hazır olma, başlatma yetkisi yok', () async {
    await h.connectAs('welcome_guest');
    final c = h.controller;
    final code = (fx.payload('room_joined')['room'] as Map)['roomCode'] as String;
    final joining = c.joinRoom('  ${code.toLowerCase()} ');
    expect(h.t.lastSent['payload'], {'roomCode': code}, reason: 'kırpılır ve büyük harfe çevrilir');
    await h.reply('room_joined');
    await joining;
    expect(c.myRole, PlayerRole.y);
    expect(c.isHost, isFalse);
    expect(c.room!.status, RoomStatus.full);
    expect(c.canSelectLevel, isFalse);

    await h.server('room_state_event_level_selected');
    expect(c.room!.levelId, 'level-02');

    final readying = c.setReady(true);
    await h.reply('room_state_response_set_ready');
    await readying;
    expect(c.myReady, isTrue);
    await h.server('room_state_event_host_ready');
    expect(c.game!.readyX && c.game!.readyY, isTrue);
    expect(c.canStart, isFalse, reason: 'yalnızca ev sahibi başlatır');
    await c.startGame();
    expect(h.sentOfType('start_game'), 0);

    await h.server('game_started_event');
    expect(c.round!.start.roleOf(c.playerId), PlayerRole.y);
    expect(c.canReturnToLobby, isFalse);
  });

  test('geçersiz kod gönderilmez; sunucu hatası anlaşılır gösterilir', () async {
    await h.connectAs('welcome_guest');
    final c = h.controller;
    await c.joinRoom('AB');
    expect(h.sentOfType('join_room'), 0);
    expect(c.error, contains('6 karakter'));
    final joining = c.joinRoom('ZZZZZZ');
    await h.reply('error_room_not_found');
    await joining;
    expect(c.error, contains('Oda bulunamadı'));
    expect(c.room, isNull);
    expect(c.isBusy(MultiplayerAction.joinRoom), isFalse);
    expect(c.canCreateOrJoin, isTrue);
  });

  test('bu istemciyi içermeyen oda kaydı kabul edilmez', () async {
    await h.connectAs('welcome_guest2');
    final c = h.controller;
    await h.server('room_created'); // başka oyuncunun odası
    expect(c.room, isNull);
    expect(c.ignoredMessages, 1);
  });

  test('odadan ayrılma ve oda kapanışı', () async {
    await h.connectAs('welcome_guest2');
    final c = h.controller;
    final code = (fx.payload('room_joined_guest2')['room'] as Map)['roomCode'] as String;
    c.joinRoom(code);
    await h.reply('room_joined_guest2');
    await h.server('game_started_event_guest2');
    expect(c.round, isNotNull);
    final leaving = c.leaveRoom();
    expect(c.canLeave, isFalse);
    await h.reply('room_left_guest');
    await leaving;
    expect(c.room, isNull);
    expect(c.round, isNull);
    expect(c.canCreateOrJoin, isTrue);

    c.joinRoom(code);
    await h.reply('room_joined_guest2_rejoin');
    expect(c.room, isNotNull);
    await h.server('room_closed_host_disconnected'); // başka oda
    expect(c.room, isNotNull);
    await h.server('room_closed_host_left');
    expect(c.room, isNull);
    expect(c.notice, 'Oda kapandı: ev sahibi ayrıldı.');
    expect(c.isConnected, isTrue, reason: 'bağlantı açık kalır');
  });

  test('zaman aşımı belirsizliği: otomatik tekrar yok, bağlantı yenilenebilir', () async {
    await h.connectAs('welcome');
    final c = h.controller;
    final creating = c.createRoom();
    h.timers.advance(const Duration(seconds: 5));
    await creating;
    expect(c.isUncertain, isTrue);
    expect(c.error, contains('gerçekleşmiş olabilir'));
    expect(h.sentOfType('create_room'), 1);
    final old = h.t;
    c.refreshConnection();
    expect(old.closed, isTrue);
    expect(h.connector.created, hasLength(2));
    expect(c.isUncertain, isFalse);
    expect(c.room, isNull);
    expect(c.connectionStatus, DengeConnectionStatus.connecting);
  });

  test('bağlantı koparsa oda durumu temizlenir ve hata gösterilir', () async {
    await h.connectAs('welcome');
    final c = h.controller;
    c.createRoom();
    await h.reply('room_created');
    h.t.serverClose(1001);
    await flush();
    expect(c.connectionStatus, DengeConnectionStatus.error);
    expect(c.room, isNull);
    expect(c.connectionError, contains('Bağlantı kesildi'));
    expect(c.canConnect, isTrue);
  });

  test('geçersiz adres bağlantı denemesi yapmaz', () {
    final c = h.controller;
    expect(c.connect('http://10.0.2.2:8080/ws'), contains('ws://'));
    expect(c.error, contains('ws://'));
    expect(h.connector.created, isEmpty);
    expect(c.connectionStatus, DengeConnectionStatus.disconnected);
  });

  // Aşama 8.5: release politikası (canlı sunucu varsayılan, şifresiz ws:// yok).
  test('release politikasında varsayılan canlı sunucu; ws:// hiçbir yoldan açılmaz', () {
    final connector = FakeConnector();
    final c = MultiplayerController(
      connector: connector.call,
      timerFactory: FakeTimers().call,
      addressBook: ServerAddressBook(deviceKind: DeviceKind.emulator, configuredAddress: '', releaseMode: true),
    );
    addTearDown(c.dispose);
    expect(c.address, kProductionServerAddress);
    expect(c.usesProductionServer, isTrue);
    expect(c.allowsInsecureAddress, isFalse);
    expect(c.allowsCustomAddress, isFalse);
    expect(c.autoConnect, isTrue, reason: 'kullanıcı Bağlan’a basmaz');

    expect(c.connect('ws://10.0.2.2:8080/ws'), contains('wss://'));
    expect(connector.created, isEmpty);
    expect(c.connectionStatus, DengeConnectionStatus.disconnected);

    expect(c.connect(), isNull);
    expect(connector.created, hasLength(1));
    expect(connector.last.uri, Uri.parse('wss://denge.melihugur.com/ws'));
  });

  test('geliştirici politikası yerel ws:// sunucuya izin verir', () {
    final connector = FakeConnector();
    final c = MultiplayerController(
      connector: connector.call,
      timerFactory: FakeTimers().call,
      addressBook: ServerAddressBook(deviceKind: DeviceKind.emulator, configuredAddress: '', releaseMode: false),
    );
    addTearDown(c.dispose);
    expect(c.address, kEmulatorServerAddress);
    expect(c.allowsInsecureAddress, isTrue);
    expect(c.connect(), isNull);
    expect(connector.last.uri.scheme, 'ws');
  });

  test('bağlantı hatasının türü arayüze açılır (internet yok)', () async {
    final c = h.controller;
    c.connect();
    h.t.failToConnect(const SocketException("Failed host lookup: 'denge.melihugur.com'"));
    await flush();
    expect(c.connectionStatus, DengeConnectionStatus.error);
    expect(c.connectionFailureKind, ConnectionFailureKind.offline);
    expect(c.connectionError, contains('İnternete bağlanılamıyor'));
  });

  group('yaşam döngüsü', () {
    test('arka plana geçince odadan ayrılır ve bağlantıyı kapatır; geri dönünce bağlanmaz', () async {
      await h.connectAs('welcome');
      final c = h.controller;
      c.createRoom();
      await h.reply('room_created');
      c.handleAppLifecycle(AppLifecycleState.inactive);
      expect(c.isConnected, isTrue, reason: 'inactive gerçek arka plan değildir');
      c.handleAppLifecycle(AppLifecycleState.hidden);
      expect(h.t.lastSent['type'], 'leave_room');
      expect(h.t.closed, isTrue);
      expect(c.connectionStatus, DengeConnectionStatus.disconnected);
      expect(c.room, isNull);
      expect(c.notice, contains('arka plana'));
      c.handleAppLifecycle(AppLifecycleState.paused);
      c.handleAppLifecycle(AppLifecycleState.resumed);
      expect(h.connector.created, hasLength(1), reason: 'otomatik yeniden bağlanma yok');
      expect(c.room, isNull, reason: 'eski oda geri yüklenmez');
    });

    test('dispose: oda üyeliği sonlanır, abonelik ve zamanlayıcı kalmaz', () async {
      await h.connectAs('welcome');
      final c = h.controller;
      c.createRoom();
      await h.reply('room_created');
      c.toggleReady(); // bekleyen istek + zamanlayıcı
      expect(h.timers.activeCount, 1);
      final t = h.t;
      c.dispose();
      expect(t.lastSent['type'], 'leave_room');
      expect(t.closed, isTrue);
      expect(t.cancelCount, 1);
      expect(h.timers.activeCount, 0);
      await flush();
    });
  });
}
