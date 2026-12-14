import 'package:denge/game/prototype/ball_simulation.dart' show GameControl;
import 'package:denge/multiplayer/models/room_models.dart';
import 'package:denge/multiplayer/multiplayer_controller.dart';
import 'package:denge/multiplayer/multiplayer_sensor_bridge.dart';
import 'package:denge/network/denge_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;

import '../support/fake_accelerometer_source.dart';
import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

final ServerFixtures fx = ServerFixtures.load();

Future<void> flush() => Future<void>.delayed(Duration.zero);

/// Ölü bölge sonrası beklenen değer: |normalize| = 2.45/4.9 = 0.5 →
/// (0.5 − 0.08)/(1 − 0.08).
const double tiltHalf = (0.5 - 0.08) / (1 - 0.08);

/// Kontrolcü + sensör köprüsü; bağlantı, sensör, girdi ve arayüz zamanlayıcıları
/// aynı sahte saatle ilerler. Sunucu mesajları gerçek fixture'lardır.
class Harness {
  Harness() {
    controller = MultiplayerController(connector: connector.call, timerFactory: timers.call);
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

  /// Sahte ivmeölçer değeri (m/s²); varsayılan: düz telefon.
  double ax = 0, ay = 0, az = 9.80665;
  bool emitting = true;

  FakeTransport get t => connector.last;

  /// 20 ms adımlarla (≈50 Hz örnek) ilerler.
  Future<void> advance(Duration total) async {
    const step = Duration(milliseconds: 20);
    var left = total;
    while (left > Duration.zero) {
      final d = left < step ? left : step;
      timers.advance(d);
      if (emitting) source.emit(ax, ay, az);
      await flush();
      left -= d;
    }
  }

  Future<void> reply(String name) async {
    t.serverSend(fx.withRequestId(name, t.lastRequestId));
    await flush();
  }

  Future<void> server(String text) async {
    t.serverSend(text);
    await flush();
  }

  Future<void> connectAs(String welcome) async {
    controller.connect();
    t.open();
    await server(fx.raw(welcome));
    await reply('level_list');
  }

  Future<void> calibrate() async {
    expect(bridge.calibrate(), isTrue);
    await advance(const Duration(milliseconds: 1300));
    expect(bridge.view.value.readyForPlay, isTrue);
  }

  /// Ev sahibi (X) dolu odada.
  Future<void> hostInRoom() async {
    await connectAs('welcome');
    controller.createRoom();
    await reply('room_created');
    await server(fx.raw('room_state_event_guest_joined'));
  }

  List<Map<String, Object?>> inputs() =>
      [for (final m in t.sentJson) if (m['type'] == 'input') m['payload']! as Map<String, Object?>];

  int sentOfType(String type) => t.sentJson.where((m) => m['type'] == type).length;

  void dispose() {
    bridge.dispose();
    controller.dispose();
  }
}

void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.dispose());

  test('axisValueForRole: rol ekseni, geçerli nötr 0, geçersiz null', () {
    const c = GameControl(x: 0.3, y: -0.2);
    expect(axisValueForRole(c, PlayerRole.x), 0.3);
    expect(axisValueForRole(c, PlayerRole.y), -0.2);
    expect(axisValueForRole(GameControl.neutral, PlayerRole.x), 0.0);
    expect(axisValueForRole(const GameControl.invalid(), PlayerRole.y), isNull);
  });

  test('sensör yalnızca odadayken açılır; tek abonelik', () async {
    await h.connectAs('welcome');
    expect(h.source.activeListeners, 0, reason: 'bağlı ama odada değil');
    h.controller.createRoom();
    await h.reply('room_created');
    expect(h.source.activeListeners, 1);
    await h.advance(const Duration(milliseconds: 300));
    await h.calibrate();
    await h.server(fx.raw('game_started_response'));
    await h.advance(const Duration(milliseconds: 300));
    expect(h.source.totalListens, 1, reason: 'lobi → oyun geçişinde ikinci abonelik yok');
  });

  test('X oyuncusu yalnızca oyunX gönderir; işaret dönüşümü bir kez; ~30 Hz', () async {
    await h.hostInRoom();
    await h.calibrate();
    await h.server(fx.raw('game_started_response'));
    await h.advance(const Duration(seconds: 1));
    expect(h.inputs(), isEmpty, reason: 'geri sayımda girdi döngüsü çalışmaz');

    await h.server(fx.raw('game_snapshot_playing_idle'));
    h.ax = -2.45; // sağ kenar aşağı: kontrolX < 0 → oyunX > 0 (sağa)
    await h.advance(const Duration(seconds: 1));
    final first = h.inputs();
    expect(first.length, inInclusiveRange(29, 31), reason: '1 sn ≈ 30 mesaj');
    final last = first.last['value']! as double;
    expect(last, closeTo(tiltHalf, 2e-3));
    expect(last, greaterThan(0), reason: 'eşleme iki kez uygulansaydı negatif olurdu');
    final viaMapper = h.bridge.mapper.map(h.bridge.service.snapshot().tilt.control).x;
    expect(last, closeTo(viaMapper, 1e-3), reason: 'yalnızca GameAxisMapper dönüşümü');

    // X oyuncusu Y eğimini göndermez.
    h.ax = 0;
    h.ay = 2.45;
    await h.advance(const Duration(seconds: 1));
    expect(h.inputs().last['value'], 0.0);

    final seqs = [for (final p in h.inputs()) p['seq']! as int];
    expect(seqs.first, 0);
    for (var i = 1; i < seqs.length; i++) {
      expect(seqs[i], seqs[i - 1] + 1);
    }
    final roundId = fx.payload('game_started_response')['roundId'];
    for (final p in h.inputs()) {
      expect(p.keys.toSet(), {'roomCode', 'roundId', 'seq', 'value'});
      expect(p['roundId'], roundId);
    }
    expect(h.controller.connection.pendingRequestCount, 0, reason: 'input istek tablosuna girmez');
  });

  test('Y oyuncusu yalnızca oyunY gönderir', () async {
    await h.connectAs('welcome_guest');
    final code = (fx.payload('room_joined')['room'] as Map)['roomCode'] as String;
    h.controller.joinRoom(code);
    await h.reply('room_joined');
    await h.calibrate();
    await h.server(fx.raw('game_started_event'));
    await h.server(fx.raw('game_snapshot_playing_idle'));
    h.ay = 2.45; // üst kenar yukarı: kontrolY > 0 → oyunY > 0 (aşağı)
    await h.advance(const Duration(seconds: 1));
    expect(h.inputs().last['value'], closeTo(tiltHalf, 2e-3));
    h.ay = 0;
    h.ax = -2.45; // X eğimi Y oyuncusunun girdisini değiştirmez
    await h.advance(const Duration(seconds: 1));
    expect(h.inputs().last['value'], 0.0);
  });

  test('kalibrasyonsuz hazır olunamaz; lobide geçersizleşirse hazır bir kez iptal edilir', () async {
    await h.hostInRoom();
    await h.advance(const Duration(milliseconds: 300));
    expect(h.controller.controlReady, isFalse);
    expect(h.controller.canToggleReady, isFalse);
    await h.controller.setReady(true);
    expect(h.sentOfType('set_ready'), 0);

    await h.calibrate();
    expect(h.controller.controlReady, isTrue);
    expect(h.controller.canToggleReady, isTrue);
    h.controller.toggleReady();
    expect(h.t.lastSent['payload'], containsPair('ready', true));
    await h.reply('room_state_response_set_ready_host');
    expect(h.controller.myReady, isTrue);

    h.emitting = false; // sensör verisi kesildi → 500 ms sonra kalibrasyon düşer
    await h.advance(const Duration(milliseconds: 800));
    final unready = [
      for (final m in h.t.sentJson)
        if (m['type'] == 'set_ready' && (m['payload']! as Map)['ready'] == false) m,
    ];
    expect(unready, hasLength(1));
    expect(h.controller.notice, contains('Kalibrasyon geçersizleşti'));
    await h.advance(const Duration(milliseconds: 500));
    expect(h.sentOfType('set_ready'), 2, reason: 'tekrar tekrar gönderilmez');
  });

  test('eski sensör verisinde ve yeniden kalibrasyonda null; seq sıfırlanmaz', () async {
    await h.hostInRoom();
    await h.calibrate();
    await h.server(fx.raw('game_started_response'));
    await h.server(fx.raw('game_snapshot_playing_idle'));
    await h.advance(const Duration(milliseconds: 500));
    expect(h.inputs().last['value'], 0.0, reason: 'geçerli nötr 0');

    h.emitting = false;
    await h.advance(const Duration(milliseconds: 700));
    expect(h.inputs().last['value'], isNull, reason: 'güncel veri yok → null');
    h.emitting = true;
    await h.advance(const Duration(milliseconds: 300));
    expect(h.inputs().last['value'], isNull, reason: 'kalibrasyon düştü; yeniden gerekir');

    final before = h.inputs().length;
    expect(h.bridge.calibrate(), isTrue); // oyunda yeniden kalibrasyon
    await h.advance(const Duration(milliseconds: 600));
    final during = h.inputs().sublist(before);
    expect(during, isNotEmpty);
    expect(during.every((p) => p['value'] == null), isTrue, reason: 'kalibrasyon sürerken null');
    await h.advance(const Duration(milliseconds: 800));
    expect(h.inputs().last['value'], 0.0, reason: 'kalibrasyon sonrası geçerli');
    final seqs = [for (final p in h.inputs()) p['seq']! as int];
    for (var i = 1; i < seqs.length; i++) {
      expect(seqs[i], seqs[i - 1] + 1, reason: 'aynı turda seq sıfırlanmaz');
    }
  });

  test('sonuçtan sonra girdi döngüsü kapanır', () async {
    await h.hostInRoom();
    await h.calibrate();
    await h.server(fx.raw('game_started_response'));
    await h.server(fx.raw('game_snapshot_playing_idle'));
    await h.advance(const Duration(milliseconds: 300));
    expect(h.bridge.sender.isRunning, isTrue);
    await h.server(fx.raw('game_snapshot_lost'));
    await h.server(fx.raw('game_result_lost'));
    final count = h.inputs().length;
    await h.advance(const Duration(seconds: 1));
    expect(h.inputs().length, count);
    expect(h.bridge.sender.isRunning, isFalse);
  });

  test('iptal sonrası girdi döngüsü kapanır; lobide sensör açık kalır', () async {
    await h.hostInRoom();
    await h.calibrate();
    await h.server(fx.raw('game_started_response_round3'));
    final round3 = fx.payload('game_started_response_round3')['roundId'];
    // Test amaçlı: round3 için playing snapshot (gerçek mesajın roundId'si değiştirildi).
    await h.server(fx.mutated('game_snapshot_playing_idle', (m) {
      (m['payload']! as Map<String, Object?>)['roundId'] = round3;
    }));
    await h.advance(const Duration(milliseconds: 300));
    expect(h.bridge.sender.isRunning, isTrue);
    await h.server(fx.raw('game_aborted_player_disconnected'));
    expect(h.bridge.sender.isRunning, isFalse);
    final count = h.inputs().length;
    await h.server(fx.raw('room_state_event_guest_disconnected'));
    await h.advance(const Duration(milliseconds: 500));
    expect(h.inputs().length, count);
    expect(h.source.activeListeners, 1, reason: 'odada (lobi) kalındı');
  });

  test('odadan çıkış, bağlantı kopması ve dispose kaynakları temizler', () async {
    await h.hostInRoom();
    await h.calibrate();
    expect(h.source.activeListeners, 1);
    h.controller.leaveRoom();
    await h.reply('room_left_host_closed');
    await h.advance(const Duration(milliseconds: 200));
    expect(h.source.activeListeners, 0);
    expect(h.bridge.view.value.listening, isFalse);
    expect(h.timers.activeCount, 0, reason: 'arayüz ve girdi zamanlayıcısı yok');

    h.controller.createRoom();
    await h.reply('room_created');
    expect(h.source.activeListeners, 1);
    h.t.serverClose(1001);
    await flush();
    expect(h.controller.connectionStatus, DengeConnectionStatus.error);
    expect(h.source.activeListeners, 0);

    h.bridge.dispose();
    h.controller.dispose();
    expect(h.timers.activeCount, 0);
    expect(h.source.activeListeners, 0);
  });

  test('inactive: hemen null; resumed: geçerli. hidden/paused: bağlantı ve sensör kapanır, otomatik başlamaz',
      () async {
    await h.hostInRoom();
    await h.calibrate();
    await h.server(fx.raw('game_started_response'));
    await h.server(fx.raw('game_snapshot_playing_idle'));
    await h.advance(const Duration(milliseconds: 300));
    expect(h.inputs().last['value'], 0.0);

    await h.advance(const Duration(milliseconds: 30));
    h.bridge.handleAppLifecycle(AppLifecycleState.inactive);
    await h.advance(const Duration(milliseconds: 200));
    expect(h.inputs().last['value'], isNull);
    h.bridge.handleAppLifecycle(AppLifecycleState.resumed);
    await h.advance(const Duration(milliseconds: 200));
    expect(h.inputs().last['value'], 0.0);

    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      h.controller.handleAppLifecycle(s);
      h.bridge.handleAppLifecycle(s);
    }
    await flush();
    expect(h.t.closed, isTrue);
    expect(h.source.activeListeners, 0);
    expect(h.bridge.sender.isRunning, isFalse);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      h.controller.handleAppLifecycle(s);
      h.bridge.handleAppLifecycle(s);
    }
    await h.advance(const Duration(milliseconds: 500));
    expect(h.connector.created, hasLength(1), reason: 'otomatik bağlanma yok');
    expect(h.source.activeListeners, 0);
    expect(h.controller.round, isNull, reason: 'eski tur geri yüklenmez');
  });
}
