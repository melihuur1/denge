// Aşama 3.4B: yeniden bağlanma protokol alanları ve mesajları. Sunucu
// mesajları gerçek yakalamalardır (server_messages_reconnect.json).

import 'dart:convert';

import 'package:denge/multiplayer/models/room_models.dart';
import 'package:denge/network/protocol.dart';
import 'package:denge/network/server_message.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/server_fixtures.dart';

final ServerFixtures rx = ServerFixtures.loadReconnect();
final ServerFixtures fx = ServerFixtures.load();

T parse<T extends ServerMessage>(String text) {
  final result = parseServerMessage(text);
  expect(result.error, isNull, reason: '${result.error}');
  return result.message! as T;
}

String tokenOf(String name) => rx.payload(name)['resumeToken']! as String;

void main() {
  test('tüm yeniden bağlanma fixture mesajları ayrıştırılır (bilinmeyen tür yok)', () {
    for (final name in rx.names) {
      final message = parse<ServerMessage>(rx.raw(name));
      expect(message, isNot(isA<UnknownServerMessage>()), reason: name);
    }
  });

  test('ResumeToken: biçim denetimi; toString ve hata mesajı değeri göstermez', () {
    final value = tokenOf('room_created');
    final token = ResumeToken(value);
    expect(token.toString(), isNot(contains(value)));
    expect(token.toString(), contains('gizli'));
    expect(token, ResumeToken(value));
    for (final bad in ['kisa', '${value}x', 'A' * 42, '${'A' * 42}!']) {
      try {
        ResumeToken(bad);
        fail('kabul edilmemeliydi: $bad');
      } on ArgumentError catch (e) {
        expect(e.toString(), isNot(contains(bad)), reason: 'hata metni değeri içermez');
      }
    }
  });

  test('room_created/room_joined resumeToken taşır; room_state taşımaz; eski sunucuda alan yok', () {
    final created = parse<RoomUpdateMessage>(rx.raw('room_created'));
    expect(created.resumeToken, ResumeToken(tokenOf('room_created')));
    final joined = parse<RoomUpdateMessage>(rx.raw('room_joined'));
    expect(joined.resumeToken, ResumeToken(tokenOf('room_joined')));
    expect(joined.resumeToken, isNot(created.resumeToken));
    expect(parse<RoomUpdateMessage>(rx.raw('room_state_event_guest_joined')).resumeToken, isNull);
    expect(parse<RoomUpdateMessage>(fx.raw('room_created')).resumeToken, isNull,
        reason: 'Aşama 3.4A öncesi sunucu mesajı');
  });

  test('biçimsiz resumeToken mesajı reddeder; hata yolu değeri içermez', () {
    final text = rx.mutated('room_created', (m) => (m['payload']! as Map)['resumeToken'] = '@' * 43);
    final result = parseServerMessage(text);
    expect(result.isValid, isFalse);
    expect(result.error!.path, 'payload.resumeToken');
    expect(result.error.toString(), isNot(contains('@' * 43)));
  });

  test('presence: dolu rol için durum, boş rol null; alan yoksa herkes çevrimiçi', () {
    final created = parse<RoomUpdateMessage>(rx.raw('room_created')).payload.presence;
    expect([created.x, created.y], [PresenceStatus.online, null]);
    final reconnecting =
        parse<RoomUpdateMessage>(rx.raw('room_state_event_guest_reconnecting')).payload.presence;
    expect([reconnecting.x, reconnecting.y], [PresenceStatus.online, PresenceStatus.reconnecting]);
    expect(reconnecting.isReconnecting(PlayerRole.y), isTrue);
    final hostOff =
        parse<RoomUpdateMessage>(rx.raw('room_state_event_host_reconnecting')).payload.presence;
    expect(hostOff.isReconnecting(PlayerRole.x), isTrue);
    final old = parse<RoomUpdateMessage>(fx.raw('room_state_event_guest_joined')).payload.presence;
    expect([old.x, old.y], [PresenceStatus.online, PresenceStatus.online]);

    for (final change in <void Function(Map<String, Object?>)>[
      (p) => p['Y'] = 'online', // boş rol için durum
      (p) => p['X'] = null, // dolu rol için null
      (p) => p['X'] = 'away', // bilinmeyen değer
      (p) => p.remove('X'),
    ]) {
      final text = rx.mutated('room_created', (m) {
        change(((m['payload']! as Map)['presence']! as Map).cast<String, Object?>());
      });
      expect(parseServerMessage(text).isValid, isFalse);
    }
  });

  test('paused snapshot: aynı tick, daha büyük seq; alan yoksa false; lobi/terminalde reddedilir', () {
    final before = parse<GameSnapshotMessage>(rx.raw('game_snapshot_before_pause')).snapshot;
    final paused = parse<GameSnapshotMessage>(rx.raw('game_snapshot_paused')).snapshot;
    expect(paused.paused, isTrue);
    expect(before.paused, isFalse);
    expect(paused.tick, before.tick, reason: 'gerçek yakalamada duraklatma aynı tick ile gelir');
    expect(paused.seq, greaterThan(before.seq));
    expect([paused.ball.vx, paused.ball.vy], [0, 0]);
    expect([paused.controlX.valid, paused.controlY.valid], [false, false]);
    expect(parse<GameSnapshotMessage>(fx.raw('game_snapshot_moving')).snapshot.paused, isFalse);
    final countdown = parse<GameSnapshotMessage>(rx.raw('game_snapshot_paused_countdown')).snapshot;
    expect([countdown.paused, countdown.tick], [true, 60]);
    final lostPaused = rx.mutated('game_snapshot_lost_level03', (m) => (m['payload']! as Map)['paused'] = true);
    expect(parseServerMessage(lostPaused).isValid, isFalse);
  });

  test('room_resumed: kurtarılan kimlik ve rol, aynı token, tur yükü (oyun/geri sayım/terminal/lobi)', () {
    final playing = parse<RoomResumedMessage>(rx.raw('room_resumed_playing'));
    expect(playing.playerId, rx.payload('welcome_guest')['playerId']);
    expect(playing.playerId, isNot(rx.payload('welcome_guest_resume')['playerId']),
        reason: 'yeni bağlantının geçici kimliği değil');
    expect(playing.role, PlayerRole.y);
    expect(playing.resumeToken, ResumeToken(tokenOf('room_joined')), reason: 'token sabit');
    expect(playing.round!.roundId, rx.payload('game_started_response')['roundId']);
    expect(playing.round!.snapshot.paused, isFalse);
    expect(playing.round!.level.walls, isNotEmpty);

    final countdown = parse<RoomResumedMessage>(rx.raw('room_resumed_countdown'));
    expect(countdown.role, PlayerRole.x);
    expect(countdown.round!.snapshot.tick, 60, reason: 'geri sayım donmuştu');

    final terminal = parse<RoomResumedMessage>(rx.raw('room_resumed_terminal'));
    expect(terminal.round!.snapshot.phase, GamePhase.lost);
    expect(terminal.round!.snapshot.result, isNotNull);

    final lobby = parse<RoomResumedMessage>(rx.raw('room_resumed_lobby'));
    expect(lobby.round, isNull);
    expect(lobby.payload.game.phase, GamePhase.lobby);
  });

  test('room_resumed tutarsızsa reddedilir (üye değil, rol uyuşmaz, kendisi reconnecting)', () {
    for (final change in <void Function(Map<String, Object?>)>[
      (p) => p['playerId'] = 'yabanci-oyuncu',
      (p) => p['role'] = 'X',
      (p) => (p['presence']! as Map)['Y'] = 'reconnecting',
      (p) => p.remove('resumeToken'),
    ]) {
      final text = rx.mutated('room_resumed_playing', (m) => change((m['payload']! as Map).cast<String, Object?>()));
      expect(parseServerMessage(text).isValid, isFalse);
    }
  });

  test('player_disconnected / player_reconnected', () {
    final lost = parse<PlayerDisconnectedMessage>(rx.raw('player_disconnected_guest'));
    expect(lost.role, PlayerRole.y);
    expect(lost.reconnectWindow, const Duration(seconds: 30));
    expect(lost.playerId, rx.payload('welcome_guest')['playerId']);
    final back = parse<PlayerReconnectedMessage>(rx.raw('player_reconnected_guest'));
    expect([back.role, back.playerId], [PlayerRole.y, lost.playerId]);
    expect(parse<PlayerDisconnectedMessage>(rx.raw('player_disconnected_host')).role, PlayerRole.x);
  });

  test('yeni hata kodları ve süre dolumu nedenleri', () {
    expect(parse<ErrorMessage>(rx.raw('error_session_active')).code, 'SESSION_ACTIVE');
    expect(parse<ErrorMessage>(rx.raw('error_rate_limited')).code, 'RATE_LIMITED');
    expect(parse<ErrorMessage>(rx.raw('error_resume_failed')).code, 'RESUME_FAILED');
    expect(parse<ErrorMessage>(rx.raw('error_resume_failed_expired')).code, 'RESUME_FAILED');
    expect(parse<ErrorMessage>(rx.raw('error_player_offline')).code, 'PLAYER_OFFLINE');
    expect(parse<RoomClosedMessage>(rx.raw('room_closed_host_expired')).reason,
        RoomClosedReason.hostDisconnected);
  });

  test('resume_room isteği: yalnızca roomCode ve resumeToken; başarı yanıtı room_resumed', () {
    final token = ResumeToken(tokenOf('room_joined'));
    final request = ClientRequest.resumeRoom('B3KDBF', token);
    expect(request.successResponseTypes, {'room_resumed'});
    final json = jsonDecode(request.encode('r7')) as Map<String, Object?>;
    expect(json, {
      'v': 1,
      'type': 'resume_room',
      'requestId': 'r7',
      'payload': {'roomCode': 'B3KDBF', 'resumeToken': tokenOf('room_joined')},
    });
  });
}
