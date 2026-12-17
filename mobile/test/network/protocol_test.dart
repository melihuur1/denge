import 'dart:convert';
import 'dart:io';

import 'package:denge/network/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final fixture = (jsonDecode(File('test/fixtures/client_messages.json').readAsStringSync())
      as Map<String, Object?>)['messages']! as Map<String, Object?>;
  String expected(String name) => fixture[name]! as String;
  const round = '5b7d142b-4328-4ca2-a383-7a53a254d89e';

  group('istemci mesajları (sunucu doğrulayıcısıyla sınanmış fixture)', () {
    test('tüm türler birebir beklenen metni üretir', () {
      final cases = <String, String>{
        'create_room': ClientRequest.createRoom().encode('r1'),
        'create_room_level': ClientRequest.createRoom(levelId: 'level-02').encode('r2'),
        'join_room': ClientRequest.joinRoom('ABC234').encode('r3'),
        'leave_room': ClientRequest.leaveRoom('ABC234').encode('r4'),
        'select_level': ClientRequest.selectLevel('ABC234', 'level-03').encode('r5'),
        'list_levels': ClientRequest.listLevels().encode('r6'),
        'set_ready_true': ClientRequest.setReady('ABC234', ready: true).encode('r7'),
        'set_ready_false': ClientRequest.setReady('ABC234', ready: false).encode('r8'),
        'start_game': ClientRequest.startGame('ABC234').encode('r9'),
        'return_to_lobby': ClientRequest.returnToLobby('ABC234').encode('r10'),
        'input_value': ClientRequest.input(roomCode: 'ABC234', roundId: round, seq: 42, value: 0.5).encode('i1'),
        'input_negative': ClientRequest.input(roomCode: 'ABC234', roundId: round, seq: 43, value: -1).encode('i2'),
        'input_zero': ClientRequest.input(roomCode: 'ABC234', roundId: round, seq: 44, value: 0).encode('i3'),
        'input_null': ClientRequest.input(roomCode: 'ABC234', roundId: round, seq: 0, value: null).encode('i4'),
      };
      expect(cases.keys.toSet(), fixture.keys.toSet());
      for (final entry in cases.entries) {
        expect(entry.value, expected(entry.key), reason: entry.key);
      }
    });

    test('zarf yalnızca v, type, requestId, payload içerir; kimlik/rol alanı yok', () {
      for (final request in [
        ClientRequest.setReady('ABC234', ready: true),
        ClientRequest.input(roomCode: 'ABC234', roundId: round, seq: 1, value: 1),
      ]) {
        final json = jsonDecode(request.encode('r1')) as Map<String, Object?>;
        expect(json.keys.toList(), ['v', 'type', 'requestId', 'payload']);
        final payload = json['payload']! as Map<String, Object?>;
        for (final forbidden in ['playerId', 'role', 'isHost', 'x', 'y', 'vx', 'vy']) {
          expect(payload.containsKey(forbidden), isFalse);
        }
      }
    });

    test('her tür için doğru başarı yanıtı türü; input yanıtsızdır', () {
      expect(ClientRequest.createRoom().successResponseTypes, {'room_created'});
      expect(ClientRequest.joinRoom('A').successResponseTypes, {'room_joined'});
      expect(ClientRequest.leaveRoom('A').successResponseTypes, {'room_left'});
      expect(ClientRequest.selectLevel('A', 'l').successResponseTypes, {'room_state'});
      expect(ClientRequest.setReady('A', ready: true).successResponseTypes, {'room_state'});
      expect(ClientRequest.returnToLobby('A').successResponseTypes, {'room_state'});
      expect(ClientRequest.listLevels().successResponseTypes, {'level_list'});
      expect(ClientRequest.startGame('A').successResponseTypes, {'game_started'});
      expect(
        ClientRequest.input(roomCode: 'A', roundId: 'r', seq: 0, value: 0).successResponseTypes,
        isEmpty,
      );
    });

    test('sunucu kurallarına aykırı alanlar oluşturulamaz', () {
      expect(() => ClientRequest.joinRoom(''), throwsArgumentError);
      expect(() => ClientRequest.joinRoom('A' * 17), throwsArgumentError);
      expect(() => ClientRequest.selectLevel('ABC234', 'l' * 33), throwsArgumentError);
      expect(() => ClientRequest.createRoom(levelId: ''), throwsArgumentError);
      ClientRequest input({String roundId = round, int seq = 0, double? value = 0}) =>
          ClientRequest.input(roomCode: 'ABC234', roundId: roundId, seq: seq, value: value);
      expect(() => input(roundId: 'boşluk var'), throwsArgumentError);
      expect(() => input(roundId: ''), throwsArgumentError);
      expect(() => input(seq: -1), throwsArgumentError);
      expect(() => input(seq: kMaxSafeInteger + 1), throwsArgumentError);
      expect(input(seq: kMaxSafeInteger).payload['seq'], kMaxSafeInteger);
      expect(() => input(value: 1.0001), throwsArgumentError);
      expect(() => input(value: -1.5), throwsArgumentError);
      expect(() => input(value: double.nan), throwsArgumentError);
      expect(() => input(value: double.infinity), throwsArgumentError);
      expect(() => ClientRequest.listLevels().encode('geçersiz id'), throwsArgumentError);
      expect(() => ClientRequest.listLevels().encode('a' * 65), throwsArgumentError);
    });
  });

  group('sunucu adresi', () {
    test('ws ve wss kabul edilir', () {
      expect(parseServerAddress(kDefaultServerAddress).uri, Uri.parse('ws://10.0.2.2:8080/ws'));
      expect(parseServerAddress('  wss://denge.example:443/ws  ').uri.toString(),
          'wss://denge.example:443/ws');
      expect(parseServerAddress('WS://127.0.0.1:8080/ws').uri!.scheme, 'ws');
      expect(parseServerAddress('ws://[::1]:8080/ws').isValid, isTrue);
    });

    test('geçersiz adresler anlaşılır hatayla reddedilir', () {
      final cases = <String, String>{
        '': 'boş',
        '   ': 'boş',
        'http://10.0.2.2:8080/ws': 'ws://',
        'https://example.com': 'ws://',
        '10.0.2.2:8080': '',
        'ws://user:parola@10.0.2.2:8080/ws': 'Kullanıcı adı',
        'ws://user@10.0.2.2/ws': 'Kullanıcı adı',
        'ws://@10.0.2.2/ws': 'Kullanıcı adı',
        'ws:///ws': 'ana makine',
        'ws://10.0.2.2:8080/ws#bolum': '#',
        'ws://10.0.2.2:0/ws': 'Port',
        'ws://10.0.2.2:99999/ws': '',
        'ws://10.0 .2.2/ws': 'boşluk',
        'ws://[::1': '',
      };
      for (final entry in cases.entries) {
        final result = parseServerAddress(entry.key);
        expect(result.isValid, isFalse, reason: entry.key);
        expect(result.error, contains(entry.value), reason: entry.key);
      }
      expect(parseServerAddress('ws://${'a' * 600}').error, contains('uzun'));
    });

    test('güvenli kip (release, Aşama 8.5): yalnızca wss://, şifresiz ws:// reddedilir', () {
      final insecure = parseServerAddress('ws://10.0.2.2:8080/ws', allowInsecure: false);
      expect(insecure.isValid, isFalse);
      expect(insecure.error, contains('wss://'));
      expect(parseServerAddress('WS://denge.melihugur.com/ws', allowInsecure: false).isValid, isFalse);
      expect(parseServerAddress('wss://denge.melihugur.com/ws', allowInsecure: false).isValid, isTrue);
      // Diğer kurallar güvenli kipte de geçerli.
      expect(parseServerAddress('https://denge.melihugur.com/ws', allowInsecure: false).error, contains('ws://'));
      // Varsayılan (geliştirici) davranış değişmedi.
      expect(parseServerAddress('ws://10.0.2.2:8080/ws').isValid, isTrue);
    });
  });

  test('oda kodu sunucu gibi normalleştirilir ve denetlenir', () {
    expect(normalizeRoomCode(' abc234 '), 'ABC234');
    expect(normalizeRoomCode('KGDQGP'), 'KGDQGP');
    expect(normalizeRoomCode('ABC23'), isNull);
    expect(normalizeRoomCode('ABC2345'), isNull);
    expect(normalizeRoomCode('AB-234'), isNull);
    expect(normalizeRoomCode(''), isNull);
  });
}
