import 'dart:convert';

import 'package:denge/multiplayer/models/room_models.dart';
import 'package:denge/multiplayer/models/round_models.dart';
import 'package:denge/network/server_message.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/server_fixtures.dart';

void main() {
  final fx = ServerFixtures.load();

  ServerMessage parseOk(String text) {
    final result = parseServerMessage(text);
    expect(result.error, isNull, reason: '${result.error} :: $text');
    return result.message!;
  }

  ProtocolFormatException parseFail(String text) {
    final result = parseServerMessage(text);
    expect(result.isValid, isFalse, reason: text);
    return result.error!;
  }

  /// Gerçek mesajın bir alanını değiştirir (yalnızca reddetme testleri için).
  String mutate(String name, String path, Object? value, {bool remove = false}) =>
      fx.mutated(name, (m) {
        final keys = path.split('.');
        Object? node = m;
        for (final key in keys.sublist(0, keys.length - 1)) {
          node = node is List ? node[int.parse(key)] : (node! as Map<String, Object?>)[key];
        }
        final last = keys.last;
        if (node is List) {
          node[int.parse(last)] = value;
        } else if (remove) {
          (node! as Map<String, Object?>).remove(last);
        } else {
          (node! as Map<String, Object?>)[last] = value;
        }
      });

  group('gerçek sunucu mesajları', () {
    test('yakalanan tüm mesajlar geçerli olarak ayrıştırılır', () {
      expect(fx.names.length, greaterThanOrEqualTo(40));
      for (final name in fx.names) {
        final message = parseOk(fx.raw(name));
        expect(message, isNot(isA<UnknownServerMessage>()), reason: name);
        expect(message.type, fx.json(name)['type'], reason: name);
        expect(message.requestId, fx.json(name)['requestId'], reason: name);
      }
    });

    test('welcome', () {
      final m = parseOk(fx.raw('welcome')) as WelcomeMessage;
      expect(m.playerId, fx.payload('welcome')['playerId']);
      expect(m.protocolVersion, 1);
      expect(m.requestId, isNull);
    });

    test('room_created ve room_joined: oyuncular, roller ve hazır olma', () {
      final created = parseOk(fx.raw('room_created')) as RoomUpdateMessage;
      expect(created.kind, RoomMessageKind.created);
      final room = created.payload.room;
      expect(room.roomCode, hasLength(6));
      expect(room.levelId, 'level-01');
      expect(room.host.role, PlayerRole.x);
      expect(room.host.isHost, isTrue);
      expect(room.guest, isNull);
      expect(room.playerCount, 1);
      expect(room.status, RoomStatus.waiting);
      expect(created.payload.game.phase, GamePhase.lobby);
      expect(created.payload.game.roundId, isNull);
      expect(created.payload.game.readyX, isFalse);
      expect(created.payload.game.readyY, isFalse);
      expect(room.memberOf(fx.payload('welcome')['playerId']! as String), same(room.host));

      final joined = parseOk(fx.raw('room_joined')) as RoomUpdateMessage;
      final full = joined.payload.room;
      expect(full.status, RoomStatus.full);
      expect(full.playerCount, 2);
      expect(full.guest!.role, PlayerRole.y);
      expect(full.guest!.isHost, isFalse);
      expect(full.memberOf(fx.payload('welcome_guest')['playerId']! as String), same(full.guest));
      expect(full.memberOf('baska-oyuncu'), isNull);
      expect(full.playerWithRole(PlayerRole.y), same(full.guest));

      final ready = parseOk(fx.raw('room_state_event_ready')) as RoomUpdateMessage;
      expect(ready.requestId, isNull);
      expect(ready.payload.game.readyY, isTrue);
      expect(ready.payload.game.isReady(PlayerRole.y), isTrue);
    });

    test('level_list', () {
      final m = parseOk(fx.raw('level_list')) as LevelListMessage;
      expect(m.levels.map((l) => l.id), ['level-01', 'level-02', 'level-03']);
      expect(m.levels.first.name, 'İlk Denge');
      expect(m.levels.first.difficulty, LevelDifficulty.easy);
    });

    test('game_started: geometri, fizik, zamanlama, roller ve başlangıç snapshot\'ı', () {
      final m = parseOk(fx.raw('game_started_response')) as GameStartedMessage;
      final s = m.start;
      expect(s.level.id, 'level-02');
      expect(s.level.fieldSize, 320);
      expect(s.level.walls, isNotEmpty);
      expect(s.level.holes, isNotEmpty);
      expect(s.level.goal.radius, greaterThan(0));
      expect(s.physics.ballRadius, 16);
      expect(s.physics.maxAcceleration, 650);
      expect(s.physics.maxSpeed, 260);
      expect(s.physics.friction, 2.8);
      expect(s.physics.timeStep, closeTo(1 / 60, 1e-12));
      expect(s.timing.physicsHz, 60);
      expect(s.timing.snapshotHz, 30);
      expect(s.timing.countdownSteps, 180);
      expect(s.timing.inputTimeoutMs, 300);
      expect(s.timing.recommendedInputHz, 30);
      // Yakalama sunucusunda fixture oynatımı için sınırlar yükseltildi;
      // varsayılan sunucu değeri ayrı fixture'dan doğrulanır.
      final defaults = (parseOk(fx.raw('game_started_default_limits')) as GameStartedMessage).start;
      expect(defaults.timing.maxInputHz, 45);
      expect(defaults.timing.recommendedInputHz, 30);
      expect(defaults.level.id, 'level-01');
      expect(s.snapshot.phase, GamePhase.countdown);
      expect(s.snapshot.countdownRemainingMs, 3000);
      expect(s.snapshot.controlX.valid, isFalse);
      expect(s.snapshot.controlX.value, isNull);
      expect(s.roleOf(fx.payload('welcome')['playerId']! as String), PlayerRole.x);
      expect(s.roleOf(fx.payload('welcome_guest')['playerId']! as String), PlayerRole.y);
      expect(s.roleOf('baska'), isNull);
      final event = parseOk(fx.raw('game_started_event')) as GameStartedMessage;
      expect(event.requestId, isNull);
      expect(event.start.roundId, s.roundId);
    });

    test('game_snapshot: seq, tick, top, kontroller ve sonuç', () {
      final moving = (parseOk(fx.raw('game_snapshot_moving')) as GameSnapshotMessage).snapshot;
      expect(moving.phase, GamePhase.playing);
      expect(moving.seq, greaterThan(0));
      expect(moving.tick, greaterThan(180));
      expect(moving.ball.vx, isNot(0));
      expect(moving.controlX.valid, isTrue);
      expect(moving.controlX.value, isNotNull);
      expect(moving.result, isNull);
      final lost = (parseOk(fx.raw('game_snapshot_lost')) as GameSnapshotMessage).snapshot;
      expect(lost.phase, GamePhase.lost);
      expect(lost.result!.status, ResultStatus.lost);
      expect(lost.result!.holeIndex, 2);
      expect(lost.result!.step, 563);
      expect(lost.seq, greaterThan(moving.seq));
    });

    test('game_result, game_aborted, room_left, room_closed, error', () {
      final won = (parseOk(fx.raw('game_result_won')) as GameResultMessage).result;
      expect(won.result.status, ResultStatus.won);
      expect(won.result.reason, 'goal');
      expect(won.result.holeIndex, isNull);
      expect(won.result.step, 676);
      final lost = (parseOk(fx.raw('game_result_lost')) as GameResultMessage).result;
      expect(lost.result.reason, 'hole');
      expect(lost.result.holeIndex, 2);

      expect((parseOk(fx.raw('game_aborted_player_disconnected')) as GameAbortedMessage).aborted.reason,
          AbortReason.playerDisconnected);
      expect((parseOk(fx.raw('game_aborted_player_left')) as GameAbortedMessage).aborted.reason,
          AbortReason.playerLeft);
      expect((parseOk(fx.raw('game_aborted_server_shutdown')) as GameAbortedMessage).aborted.reason,
          AbortReason.serverShutdown);

      expect((parseOk(fx.raw('room_left_guest')) as RoomLeftMessage).closed, isFalse);
      expect((parseOk(fx.raw('room_left_host_closed')) as RoomLeftMessage).closed, isTrue);
      expect((parseOk(fx.raw('room_closed_host_left')) as RoomClosedMessage).reason,
          RoomClosedReason.hostLeft);
      expect((parseOk(fx.raw('room_closed_host_disconnected')) as RoomClosedMessage).reason,
          RoomClosedReason.hostDisconnected);

      final notFound = parseOk(fx.raw('error_room_not_found')) as ErrorMessage;
      expect(notFound.code, 'ROOM_NOT_FOUND');
      expect(notFound.requestId, isNotNull);
      final noId = parseOk(fx.raw('error_invalid_json_no_request_id')) as ErrorMessage;
      expect(noId.code, 'INVALID_JSON');
      expect(noId.requestId, isNull);
    });
  });

  group('bozuk ve geçersiz mesajlar durumu bozmaz', () {
    test('bozuk JSON, kök tipi, büyük mesaj', () {
      parseFail('{bozuk');
      parseFail('');
      parseFail('[]');
      parseFail('"metin"');
      parseFail('null');
      parseFail('{"v":1,"type":"welcome","payload":{"playerId":"${'a' * 70000}","protocolVersion":1}}');
    });

    test('zarf: v, type, requestId, payload', () {
      parseFail(mutate('welcome', 'v', 2));
      parseFail(mutate('welcome', 'v', '1'));
      parseFail(mutate('welcome', 'v', null, remove: true));
      parseFail(mutate('welcome', 'type', 5));
      parseFail(mutate('welcome', 'payload', 'x'));
      parseFail(mutate('room_created', 'requestId', 'boşluklu id'));
      parseFail(mutate('room_created', 'requestId', 7));
      parseFail(mutate('welcome', 'payload.protocolVersion', 2));
    });

    test('eksik alan ve yanlış tip', () {
      parseFail(mutate('room_created', 'payload.room.roomCode', null, remove: true));
      parseFail(mutate('room_created', 'payload.room.host.role', 'Z'));
      parseFail(mutate('room_created', 'payload.room.host.isHost', 'true'));
      parseFail(mutate('room_created', 'payload.game.ready.X', 1));
      parseFail(mutate('room_created', 'payload.game.phase', 'paused'));
      parseFail(mutate('room_created', 'payload.room.roomCode', 'kgd qgp'));
      parseFail(mutate('game_snapshot_moving', 'payload.seq', -1));
      parseFail(mutate('game_snapshot_moving', 'payload.seq', 1.5));
      parseFail(mutate('game_snapshot_moving', 'payload.tick', '10'));
      parseFail(mutate('game_snapshot_moving', 'payload.ball.x', '40'));
      parseFail(mutate('game_snapshot_moving', 'payload.ball.vy', null));
      parseFail(mutate('game_snapshot_moving', 'payload.roundId', 'kötü id'));
      parseFail(mutate('game_started_response', 'payload.level.walls.0.width', 0));
      parseFail(mutate('game_started_response', 'payload.level.goal.radius', -3));
      parseFail(mutate('game_started_response', 'payload.physics.timeStep', 0));
      parseFail(mutate('game_started_response', 'payload.timing.physicsHz', 0));
      parseFail(mutate('game_started_response', 'payload.level.walls', {}));
      parseFail(mutate('level_list', 'payload.levels.0.difficulty', 'extreme'));
      parseFail(mutate('error_room_not_found', 'payload.code', 'küçük'));
    });

    test('sonlu olmayan sayılar reddedilir', () {
      final raw = fx.raw('game_snapshot_moving');
      final x = (fx.payload('game_snapshot_moving')['ball']! as Map<String, Object?>)['x'];
      final infinite = raw.replaceFirst('"x":${jsonEncode(x)}', '"x":1e999');
      expect(infinite, isNot(raw));
      expect(parseFail(infinite).path, 'payload.ball.x');
      parseFail(raw.replaceFirst('"seq":', '"seq":1e999,"_":'));
    });

    test('tutarsız alanlar reddedilir', () {
      parseFail(mutate('room_created', 'payload.room.playerCount', 2));
      parseFail(mutate('room_created', 'payload.room.status', 'full'));
      parseFail(mutate('room_joined', 'payload.room.guest.role', 'X'));
      parseFail(mutate('room_joined', 'payload.room.guest.isHost', true));
      parseFail(mutate('game_snapshot_moving', 'payload.controls.x.value', null));
      parseFail(mutate('game_snapshot_moving', 'payload.controls.x.value', 1.5));
      parseFail(mutate('game_snapshot_countdown', 'payload.controls.y.valid', true));
      parseFail(mutate('game_snapshot_lost', 'payload.result', null));
      parseFail(mutate('game_snapshot_moving', 'payload.result',
          fx.payload('game_snapshot_lost')['result']));
      parseFail(mutate('game_result_won', 'payload.holeIndex', 1));
      parseFail(mutate('game_result_lost', 'payload.holeIndex', null));
      parseFail(mutate('game_result_lost', 'payload.reason', 'goal'));
      parseFail(mutate('game_started_response', 'payload.roles.Y',
          (fx.payload('game_started_response')['roles']! as Map<String, Object?>)['X']));
      parseFail(mutate('game_started_response', 'payload.snapshot.roundId', 'baska-tur'));
    });

    test('bilinmeyen tür güvenle tanınır; ek alanlar yok sayılır', () {
      final unknown = parseOk('{"v":1,"type":"future_event","payload":{"a":1}}');
      expect(unknown, isA<UnknownServerMessage>());
      expect((unknown as UnknownServerMessage).rawType, 'future_event');
      final extra = parseOk(mutate('welcome', 'payload.extra', 42));
      expect(extra, isA<WelcomeMessage>());
    });
  });
}
