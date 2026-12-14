// Aşama 3.4B: yeniden bağlanma sırasında sensör ve girdi yönetimi. Kontrolcü,
// köprü, bağlantı ve sensör aynı sahte saatle ilerler; sunucu mesajları gerçek
// yakalamalardır (server_messages_reconnect.json).

import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/multiplayer/multiplayer_sensor_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;

import '../support/fake_accelerometer_source.dart';
import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

final ServerFixtures rx = ServerFixtures.loadReconnect();
final ServerFixtures fx = ServerFixtures.load();

Future<void> flush() => Future<void>.delayed(Duration.zero);

String roomCodeOf(String name) => (rx.payload(name)['room']! as Map)['roomCode']! as String;

class Harness {
  Harness() {
    controller = MultiplayerController(
      connector: connector.call,
      timerFactory: timers.call,
      clock: () => timers.now,
    );
    bridge = MultiplayerSensorBridge(
      controller: controller,
      source: source,
      clock: () => timers.now,
      timerFactory: timers.call,
      log: (_) {},
    );
  }

  final FakeConnector connector = FakeConnector();
  final FakeTimers timers = FakeTimers();
  final FakeAccelerometerSource source = FakeAccelerometerSource();
  late final MultiplayerController controller;
  late final MultiplayerSensorBridge bridge;
  bool emitting = true;

  FakeTransport get t => connector.last;

  /// 20 ms adımlarla (≈50 Hz düz telefon örneği) ilerler.
  Future<void> advance(Duration total) async {
    const step = Duration(milliseconds: 20);
    var left = total;
    while (left > Duration.zero) {
      final d = left < step ? left : step;
      timers.advance(d);
      if (emitting) source.emit(0, 0, 9.80665);
      await flush();
      left -= d;
    }
  }

  Future<void> server(String name) async {
    t.serverSend(rx.raw(name));
    await flush();
  }

  Future<void> reply(String name) async {
    t.serverSend(rx.withRequestId(name, t.lastRequestId));
    await flush();
  }

  Future<void> connectAs(String welcome) async {
    controller.connect();
    t.open();
    await server(welcome);
    t.serverSend(fx.withRequestId('level_list', t.lastRequestId));
    await flush();
  }

  Future<void> calibrate() async {
    expect(bridge.calibrate(), isTrue);
    await advance(const Duration(milliseconds: 1300));
    expect(bridge.view.value.readyForPlay, isTrue);
  }

  Future<void> guestPlayingA() async {
    await connectAs('welcome_guest');
    controller.joinRoom(roomCodeOf('room_joined'));
    await reply('room_joined');
    await calibrate();
    await server('game_started_event');
    await advance(const Duration(milliseconds: 200));
    expect(inputs(t), isEmpty, reason: 'geri sayımda girdi yok');
    await server('game_snapshot_playing_moving');
    await advance(const Duration(milliseconds: 300));
    expect(inputs(t), isNotEmpty);
  }

  Future<void> hostPlayingA() async {
    await connectAs('welcome_host');
    controller.createRoom();
    await reply('room_created');
    await server('room_state_event_guest_joined');
    await calibrate();
    await server('game_started_response');
    await server('game_snapshot_playing_moving');
    await advance(const Duration(milliseconds: 300));
    expect(inputs(t), isNotEmpty);
  }

  /// Kopma → ilk deneme → welcome → resume_room (yanıt henüz yok).
  Future<FakeTransport> dropUntilResumeSent(String welcome) async {
    final old = t;
    old.serverClose();
    await flush();
    await advance(const Duration(milliseconds: 20));
    expect(t, isNot(same(old)));
    t.open();
    await server(welcome);
    expect(t.lastSent['type'], 'resume_room');
    return old;
  }

  static List<Map<String, Object?>> inputs(FakeTransport transport) => [
        for (final m in transport.sentJson)
          if (m['type'] == 'input') m['payload']! as Map<String, Object?>,
      ];

  void dispose() {
    bridge.dispose();
    controller.dispose();
  }
}

void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.dispose());

  test('kopmada girdi durur; kurtarma bitmeden gönderilmez; sonra aynı tur seq sürer; sensör aboneliği ve kalibrasyon korunur', () async {
    await h.guestPlayingA();
    final first = h.t;
    final lastSeq = Harness.inputs(first).last['seq']! as int;
    final sentBefore = Harness.inputs(first).length;

    await h.dropUntilResumeSent('welcome_guest_resume');
    expect(h.bridge.sender.isRunning, isFalse);
    await h.advance(const Duration(milliseconds: 500)); // resume yanıtı gecikiyor
    expect(Harness.inputs(first).length, sentBefore, reason: 'kapanan bağlantıya girdi yok');
    expect(Harness.inputs(h.t), isEmpty, reason: 'room_resumed öncesi girdi yok');
    expect(h.source.activeListeners, 1);
    expect(h.source.totalListens, 1, reason: 'tek abonelik; yeniden abonelik yok');
    expect(h.bridge.view.value.isCalibrated, isTrue, reason: 'kısa ağ kesintisinde kalibrasyon korunur');

    await h.reply('room_resumed_playing');
    await h.advance(const Duration(milliseconds: 300));
    final sent = Harness.inputs(h.t);
    expect(sent, isNotEmpty);
    expect(sent.first['seq'], lastSeq + 1, reason: 'aynı turda seq sürer (sıfırlanmaz)');
    expect(sent.first['roundId'], rx.payload('game_started_response')['roundId']);
    for (var i = 1; i < sent.length; i++) {
      expect(sent[i]['seq'], (sent[i - 1]['seq']! as int) + 1);
    }
    expect(sent.every((m) => m['value'] != null), isTrue, reason: 'kalibrasyon geçerli');
    expect(sent.length, lessThanOrEqualTo(11), reason: 'tek girdi zamanlayıcısı (30 Hz)');
    expect(h.source.activeListeners, 1);
  });

  test('sunucuda kalan oyuncu: diğer oyuncu kopunca ve paused gelince girdi durur; dönünce seq sıfırlanmadan sürer', () async {
    await h.hostPlayingA();
    final transport = h.t;
    await h.server('player_disconnected_guest');
    await h.server('room_state_event_guest_reconnecting');
    await h.server('game_snapshot_paused');
    final stoppedAt = Harness.inputs(transport).length;
    final lastSeq = Harness.inputs(transport).last['seq']! as int;
    expect(h.bridge.sender.isRunning, isFalse);
    await h.advance(const Duration(seconds: 2));
    expect(Harness.inputs(transport).length, stoppedAt, reason: 'duraklamada girdi yok');

    await h.server('player_reconnected_guest');
    await h.server('room_state_event_guest_online');
    await h.advance(const Duration(milliseconds: 100));
    expect(Harness.inputs(transport).length, stoppedAt,
        reason: 'paused:false snapshot gelene kadar girdi yok');
    await h.server('game_snapshot_resumed');
    await h.advance(const Duration(milliseconds: 200));
    final after = Harness.inputs(transport).skip(stoppedAt).toList();
    expect(after, isNotEmpty);
    expect(after.first['seq'], lastSeq + 1, reason: 'kalan oyuncunun seq kaydı sıfırlanmaz');
    expect(h.connector.created, hasLength(1), reason: 'ev sahibinin bağlantısı hiç kopmadı');
  });

  test('arka plan: abonelik kapanır, girdi durur; dönüşte kurtarılır ve yeniden kalibre edilene kadar null gider', () async {
    await h.guestPlayingA();
    final first = h.t;
    await h.advance(const Duration(milliseconds: 30)); // mevcut 3.3B testiyle aynı zamanlama
    h.controller.handleAppLifecycle(AppLifecycleState.inactive);
    h.bridge.handleAppLifecycle(AppLifecycleState.inactive);
    await h.advance(const Duration(milliseconds: 200));
    expect(Harness.inputs(first).last['value'], isNull, reason: 'inactive: güvenli null');
    expect(first.closed, isFalse, reason: 'inactive bağlantıyı kapatmaz');
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      h.controller.handleAppLifecycle(s);
      h.bridge.handleAppLifecycle(s);
    }
    expect(h.source.activeListeners, 0);
    expect(first.closed, isTrue);
    expect(first.sentJson.where((m) => m['type'] == 'leave_room'), isEmpty);
    h.emitting = false;
    await h.advance(const Duration(seconds: 3));
    expect(h.connector.created, hasLength(1), reason: 'arka planda deneme yok');

    h.emitting = true;
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      h.controller.handleAppLifecycle(s);
      h.bridge.handleAppLifecycle(s);
    }
    expect(h.source.activeListeners, 1);
    await h.advance(const Duration(milliseconds: 20));
    h.t.open();
    await h.server('welcome_guest_resume');
    await h.reply('room_resumed_playing');
    await h.advance(const Duration(milliseconds: 300));
    final sent = Harness.inputs(h.t);
    expect(sent, isNotEmpty);
    expect(sent.every((m) => m['value'] == null), isTrue,
        reason: 'arka plandan dönünce kalibrasyon geçersiz → null');
    expect(h.bridge.view.value.isCalibrated, isFalse);

    await h.calibrate();
    await h.advance(const Duration(milliseconds: 200));
    expect(Harness.inputs(h.t).last['value'], isNotNull);
  });

  test('kurtarılan tur geri sayımdaysa veya lobideyse girdi gönderilmez', () async {
    await h.connectAs('welcome_host_b');
    h.controller.createRoom();
    await h.reply('room_created_b');
    await h.server('room_state_event_guest_joined_b');
    await h.calibrate();
    await h.server('game_started_response_b');
    await h.dropUntilResumeSent('welcome_host_b_resume');
    await h.reply('room_resumed_countdown');
    await h.server('game_snapshot_resumed_countdown');
    await h.advance(const Duration(milliseconds: 500));
    expect(Harness.inputs(h.t), isEmpty);
    expect(h.controller.round!.snapshot.phase.name, 'countdown');
  });
}
