// Aşama 4.1: bildirim türü/kapsamı ve son başarılı sunucu adresi.
// Sunucu mesajları gerçek yakalamalardır (server_messages_reconnect.json).

import 'dart:io';

import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/network/server_endpoint.dart';
import 'package:denge/platform/device_kind.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

final rx = ServerFixtures.loadReconnect();
final fx = ServerFixtures.load();

Future<void> flush() => Future<void>.delayed(Duration.zero);
String roomCodeOf(String name) => (rx.payload(name)['room']! as Map)['roomCode']! as String;
String idOf(String welcome) => rx.payload(welcome)['playerId']! as String;

class Harness {
  Harness({ServerAddressBook? book}) {
    controller = MultiplayerController(
      connector: connector.call,
      timerFactory: timers.call,
      clock: () => timers.now,
      addressBook: book,
    );
  }

  final FakeConnector connector = FakeConnector();
  final FakeTimers timers = FakeTimers();
  late final MultiplayerController controller;

  MultiplayerController get c => controller;
  FakeTransport get t => connector.last;

  Future<void> server(String name) async {
    t.serverSend(rx.raw(name));
    await flush();
  }

  Future<void> send(String text) async {
    t.serverSend(text);
    await flush();
  }

  Future<void> reply(String name) async {
    t.serverSend(rx.withRequestId(name, t.lastRequestId));
    await flush();
  }

  Future<void> connectAs(String welcome, [String? address]) async {
    expect(c.connect(address), isNull);
    t.open();
    await server(welcome);
    t.serverSend(fx.withRequestId('level_list', t.lastRequestId));
    await flush();
  }

  Future<void> dropAndReconnect(String welcome) async {
    t.serverClose();
    await flush();
    expect(c.isReconnecting, isTrue);
    timers.advance(Duration.zero);
    await flush();
    t.open();
    await server(welcome);
    expect(t.lastSent['type'], 'resume_room');
  }

  void dispose() => controller.dispose();
}

void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.dispose());

  group('bildirim kapsamı', () {
    test('regresyon: önceki odanın "Bağlantı yeniden kuruldu." bildirimi bilinçli ayrılmada kalkar, yeni odada görünmez', () async {
      final c = h.c;
      await h.connectAs('welcome_guest_b');
      c.joinRoom(roomCodeOf('room_joined_b'));
      await h.reply('room_joined_b');
      await h.dropAndReconnect('welcome_guest_b_resume2');
      await h.reply('room_resumed_lobby');
      expect(c.notice, 'Bağlantı yeniden kuruldu.');
      expect(c.noticeKind, NoticeKind.success);

      c.leaveRoom();
      await flush();
      expect(c.notice, isNull, reason: 'bilinçli ayrılma: eski başarı bildirimi kalkar');
      await h.reply('room_left_guest_after_resume');
      expect(c.room, isNull);
      expect(c.notice, isNull);

      c.createRoom();
      await flush();
      await h.reply('room_created_after_resume_leave');
      expect(c.room?.roomCode, roomCodeOf('room_created_after_resume_leave'));
      expect(c.room?.roomCode, isNot(roomCodeOf('room_joined_b')));
      expect(c.notice, isNull, reason: 'yeni odada eski oda bildirimi yok');
    });

    test('süre doldu uyarısı bağlantı ekranında kalır; başka bir odaya girilince kalkar', () async {
      final c = h.c;
      await h.connectAs('welcome_guest_c4');
      c.joinRoom(roomCodeOf('room_joined_c4'));
      await h.reply('room_joined_c4');
      await h.dropAndReconnect('welcome_guest_c4_resume');
      await h.reply('error_resume_failed_expired');
      expect(c.room, isNull);
      expect(c.notice, startsWith('Yeniden bağlanma süresi doldu.'));
      expect(c.noticeKind, NoticeKind.warning);

      // Kullanıcı işlemi uyarıyı silmez (yalnızca başarı bildirimleri kalkar).
      c.createRoom();
      await flush();
      expect(c.notice, startsWith('Yeniden bağlanma süresi doldu.'));
      final me = idOf('welcome_guest_c4_resume');
      await h.send(rx.mutated('room_created_c5', (m) {
        m['requestId'] = h.t.lastRequestId;
        final room = (m['payload']! as Map)['room']! as Map;
        (room['host']! as Map)['playerId'] = me;
      }));
      expect(c.room?.roomCode, roomCodeOf('room_created_c5'));
      expect(c.notice, isNull, reason: 'yeni oda: önceki odanın uyarısı geçersiz');
    });

    test('güncel bildirim ve hata kaybolmaz: aynı odanın oda güncellemeleri ve kullanıcı işlemleri uyarıyı silmez', () async {
      final c = h.c;
      await h.connectAs('welcome_host_b');
      c.createRoom();
      await h.reply('room_created_b');
      await h.server('room_state_event_guest_joined_b');
      c.setControlReady(true);
      c.setReady(true);
      await flush();
      await h.reply('room_state_response_set_ready_host_b');
      expect(c.myReady, isTrue);

      c.setControlReady(false); // kalibrasyon geçersizleşti → hazır otomatik iptal
      await flush();
      expect(h.t.lastSent['type'], 'set_ready');
      expect(c.notice, 'Kalibrasyon geçersizleşti; hazır olma iptal edildi.');
      expect(c.noticeKind, NoticeKind.warning);

      await h.server('room_state_event_ready_guest_b'); // aynı oda
      expect(c.notice, 'Kalibrasyon geçersizleşti; hazır olma iptal edildi.');
      await h.send(fx.raw('error_invalid_json_no_request_id'));
      expect(c.error, isNotNull);
      await h.server('room_state_event_ready_guest_b');
      expect(c.error, isNotNull, reason: 'oda güncellemesi hatayı silmez');
      expect(c.notice, isNotNull);
    });

    test('başarı bildirimi sonraki kullanıcı işleminde kalkar; kullanıcı kapatabilir', () async {
      final c = h.c;
      await h.connectAs('welcome_host');
      c.createRoom();
      await h.reply('room_created');
      await h.server('room_state_event_guest_joined');
      await h.server('player_disconnected_guest');
      await h.server('player_reconnected_guest');
      expect(c.notice, 'Diğer oyuncu yeniden bağlandı.');
      expect(c.noticeKind, NoticeKind.success);
      c.selectLevel('level-02');
      await flush();
      expect(h.t.lastSent['type'], 'select_level');
      expect(c.notice, isNull);

      await h.server('player_disconnected_guest');
      await h.server('player_reconnected_guest');
      expect(c.notice, isNotNull);
      var notified = 0;
      c.addListener(() => notified++);
      c.dismissNotice();
      expect(c.notice, isNull);
      expect(notified, 1);
      c.dismissNotice();
      expect(notified, 1, reason: 'bildirim yoksa gereksiz yeniden çizim yok');
    });
  });

  test('emülatörde bulundu: lobideki başarı bildirimi tur başlayınca oyun ekranına taşınmaz', () async {
    final c = h.c;
    await h.connectAs('welcome_guest_b');
    c.joinRoom(roomCodeOf('room_joined_b'));
    await h.reply('room_joined_b');
    await h.server('player_disconnected_host');
    await h.server('player_reconnected_host');
    expect(c.notice, 'Diğer oyuncu yeniden bağlandı.');
    await h.server('game_started_event_b');
    expect(c.round, isNotNull);
    expect(c.notice, isNull);
  });

  group('Aşama 4.2: eski olumlu bildirim yeni durumla çelişmez', () {
    test('kendi bağlantım koparsa önceki "yeniden kuruldu" bildirimi kalkar; uyarı kalırdı', () async {
      final c = h.c;
      await h.connectAs('welcome_guest_b');
      c.joinRoom(roomCodeOf('room_joined_b'));
      await h.reply('room_joined_b');
      await h.dropAndReconnect('welcome_guest_b_resume2');
      await h.reply('room_resumed_lobby');
      expect(c.notice, 'Bağlantı yeniden kuruldu.');
      h.t.serverClose();
      await flush();
      expect(c.isReconnecting, isTrue);
      expect(c.notice, isNull, reason: 'kopma sırasında "yeniden kuruldu" gösterilmez');
    });

    /// Ana fixture odası (VUW8BU) için diğer oyuncu olayı (gerçek mesajın oda/kimlik alanları uyarlanır).
    String peerEvent(String name) => rx.mutated(name, (m) {
          final p = m['payload']! as Map;
          p['roomCode'] = (fx.payload('room_created')['room']! as Map)['roomCode'];
          p['playerId'] = ((fx.payload('room_state_event_guest_joined')['room']! as Map)['guest']! as Map)['playerId'];
          p['role'] = 'Y';
        });

    Future<void> hostInRound() async {
      expect(h.c.connect(), isNull);
      h.t.open();
      await h.send(fx.raw('welcome')); // ana fixture'lar (connectAs yeniden bağlanma setini kullanır)
      h.t.serverSend(fx.withRequestId('level_list', h.t.lastRequestId));
      await flush();
      h.c.createRoom();
      await flush();
      h.t.serverSend(fx.withRequestId('room_created', h.t.lastRequestId));
      await flush();
      await h.send(fx.raw('room_state_event_guest_joined'));
      await h.send(fx.raw('game_started_event'));
      await h.send(fx.raw('game_snapshot_playing_idle'));
      expect(h.c.round, isNotNull);
    }

    test('diğer oyuncu yeniden koparsa önceki "yeniden bağlandı" bildirimi kalkar', () async {
      await hostInRound();
      await h.send(peerEvent('player_disconnected_guest'));
      await h.send(peerEvent('player_reconnected_guest'));
      expect(h.c.notice, 'Diğer oyuncu yeniden bağlandı.');
      await h.send(peerEvent('player_disconnected_guest'));
      expect(h.c.isPeerOffline, isTrue);
      expect(h.c.notice, isNull);
    });

    test('tur bitince tur içi olumlu bildirim sonuç ekranına taşınmaz', () async {
      await hostInRound();
      await h.send(peerEvent('player_disconnected_guest'));
      await h.send(peerEvent('player_reconnected_guest'));
      expect(h.c.notice, isNotNull);
      await h.send(fx.raw('game_snapshot_lost'));
      expect(h.c.notice, isNull, reason: 'terminal snapshot');
      await h.send(fx.raw('game_result_lost'));
      expect(h.c.round?.result, isNotNull);
      expect(h.c.notice, isNull);
    });
  });

  group('son başarılı sunucu adresi (yalnızca bellek)', () {
    test('welcome sonrası hatırlanır; yeni kontrolcü (ekrana yeniden giriş) bu adresle başlar; başarısız deneme yazılmaz', () async {
      final book = ServerAddressBook(deviceKind: DeviceKind.physical, configuredAddress: '');
      final first = Harness(book: book);
      expect(first.c.address, kProductionServerAddress,
          reason: 'fiziksel cihaz: emülatör adresi önerilmez; Aşama 8.5: canlı sunucu varsayılan');
      await first.connectAs('welcome_host', 'ws://192.0.2.10:18080/ws');
      expect(book.lastSuccessful, 'ws://192.0.2.10:18080/ws');
      first.dispose();

      final second = Harness(book: book);
      expect(second.c.address, 'ws://192.0.2.10:18080/ws');
      expect(second.c.connect('ws://192.0.2.99:18080/ws'), isNull);
      second.t.failToConnect(const SocketException('Connection refused'));
      await flush();
      expect(book.lastSuccessful, 'ws://192.0.2.10:18080/ws', reason: 'başarısız adres hatırlanmaz');
      second.dispose();

      final third = Harness(book: book);
      expect(third.c.address, 'ws://192.0.2.10:18080/ws');
      third.dispose();
    });

    test('defter yoksa (testler/eski kullanım) varsayılan adres korunur', () {
      expect(h.c.addressBook, isNull);
      expect(h.c.address, 'ws://10.0.2.2:8080/ws');
    });
  });
}
