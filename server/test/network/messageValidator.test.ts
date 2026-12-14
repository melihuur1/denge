// İstemci mesajı doğrulaması — Aşama 3.1.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { parseClientMessage } from '../../src/network/messageValidator.js';

const ok = (text: string): unknown => {
  const result = parseClientMessage(text);
  assert.ok(result.ok, JSON.stringify(result));
  return result.message;
};
const msg = (o: unknown): string => JSON.stringify(o);

describe('geçerli mesajlar', () => {
  test('beş mesaj türü yalnızca bilinen alanlarla yeniden oluşturulur', () => {
    assert.deepEqual(ok(msg({ v: 1, type: 'create_room', requestId: 'a1', payload: {} })), { v: 1, type: 'create_room', requestId: 'a1', payload: {} });
    assert.deepEqual(ok(msg({ v: 1, type: 'create_room', requestId: 'a2', payload: { levelId: 'level-02' } })), {
      v: 1, type: 'create_room', requestId: 'a2', payload: { levelId: 'level-02' },
    });
    assert.deepEqual(ok(msg({ v: 1, type: 'join_room', requestId: 'A_b-3', payload: { roomCode: ' k7m2pq ' } })), {
      v: 1, type: 'join_room', requestId: 'A_b-3', payload: { roomCode: ' k7m2pq ' },
    });
    assert.deepEqual(ok(msg({ v: 1, type: 'leave_room', requestId: 'x', payload: { roomCode: 'K7M2PQ' } })), {
      v: 1, type: 'leave_room', requestId: 'x', payload: { roomCode: 'K7M2PQ' },
    });
    assert.deepEqual(ok(msg({ v: 1, type: 'select_level', requestId: 'y'.repeat(64), payload: { roomCode: 'K7M2PQ', levelId: 'level-03' } })), {
      v: 1, type: 'select_level', requestId: 'y'.repeat(64), payload: { roomCode: 'K7M2PQ', levelId: 'level-03' },
    });
    assert.deepEqual(ok(msg({ type: 'list_levels', payload: {}, requestId: 'z', v: 1 })), { v: 1, type: 'list_levels', requestId: 'z', payload: {} });
  });
});

describe('geçersiz mesajlar', () => {
  const cases: ReadonlyArray<[string, string, string, string | undefined]> = [
    ['geçersiz JSON', '{"v":1,', 'INVALID_JSON', undefined],
    ['boş metin', '', 'INVALID_JSON', undefined],
    ['dizi kök', '[1,2]', 'INVALID_MESSAGE', undefined],
    ['sayı kök', '42', 'INVALID_MESSAGE', undefined],
    ['null kök', 'null', 'INVALID_MESSAGE', undefined],
    ['v eksik', msg({ type: 'list_levels', requestId: 'r', payload: {} }), 'INVALID_MESSAGE', 'r'],
    ['v metin', msg({ v: '1', type: 'list_levels', requestId: 'r', payload: {} }), 'INVALID_MESSAGE', 'r'],
    ['v ondalık', msg({ v: 1.5, type: 'list_levels', requestId: 'r', payload: {} }), 'INVALID_MESSAGE', 'r'],
    ['bilinmeyen sürüm', msg({ v: 2, type: 'list_levels', requestId: 'r', payload: {} }), 'UNSUPPORTED_VERSION', 'r'],
    ['sürüm 0', msg({ v: 0, type: 'join_room', requestId: 'r', payload: {}, extra: 1 }), 'UNSUPPORTED_VERSION', 'r'],
    ['zarfta playerId taklidi', msg({ v: 1, type: 'create_room', requestId: 'r', payload: {}, playerId: 'p' }), 'INVALID_MESSAGE', 'r'],
    ['zarfta role taklidi', msg({ v: 1, type: 'join_room', requestId: 'r', payload: { roomCode: 'K7M2PQ' }, role: 'X' }), 'INVALID_MESSAGE', 'r'],
    ['type metin değil', msg({ v: 1, type: 5, requestId: 'r', payload: {} }), 'INVALID_MESSAGE', 'r'],
    // Aşama 3.2: 'start_game' artık geçerli bir tür; bilinmeyen tür örneği değiştirildi.
    ['bilinmeyen tür', msg({ v: 1, type: 'teleport', requestId: 'r', payload: {} }), 'UNKNOWN_MESSAGE_TYPE', 'r'],
    ['requestId eksik', msg({ v: 1, type: 'list_levels', payload: {} }), 'INVALID_MESSAGE', undefined],
    ['requestId boş', msg({ v: 1, type: 'list_levels', requestId: '', payload: {} }), 'INVALID_MESSAGE', undefined],
    ['requestId çok uzun', msg({ v: 1, type: 'list_levels', requestId: 'x'.repeat(65), payload: {} }), 'INVALID_MESSAGE', undefined],
    ['requestId boşluklu', msg({ v: 1, type: 'list_levels', requestId: 'a b', payload: {} }), 'INVALID_MESSAGE', undefined],
    ['requestId sayı', msg({ v: 1, type: 'list_levels', requestId: 7, payload: {} }), 'INVALID_MESSAGE', undefined],
    ['payload eksik', msg({ v: 1, type: 'list_levels', requestId: 'r' }), 'INVALID_MESSAGE', 'r'],
    ['payload dizi', msg({ v: 1, type: 'list_levels', requestId: 'r', payload: [] }), 'INVALID_MESSAGE', 'r'],
    ['payload null', msg({ v: 1, type: 'list_levels', requestId: 'r', payload: null }), 'INVALID_MESSAGE', 'r'],
    ['payload içinde playerId', msg({ v: 1, type: 'create_room', requestId: 'r', payload: { playerId: 'p' } }), 'INVALID_MESSAGE', 'r'],
    ['payload içinde role', msg({ v: 1, type: 'join_room', requestId: 'r', payload: { roomCode: 'K7M2PQ', role: 'X' } }), 'INVALID_MESSAGE', 'r'],
    ['payload içinde isHost', msg({ v: 1, type: 'select_level', requestId: 'r', payload: { roomCode: 'K7M2PQ', levelId: 'level-02', isHost: true } }), 'INVALID_MESSAGE', 'r'],
    ['list_levels boş olmayan payload', msg({ v: 1, type: 'list_levels', requestId: 'r', payload: { x: 1 } }), 'INVALID_MESSAGE', 'r'],
    ['roomCode eksik', msg({ v: 1, type: 'join_room', requestId: 'r', payload: {} }), 'INVALID_MESSAGE', 'r'],
    ['roomCode sayı', msg({ v: 1, type: 'join_room', requestId: 'r', payload: { roomCode: 123456 } }), 'INVALID_MESSAGE', 'r'],
    ['roomCode boş', msg({ v: 1, type: 'leave_room', requestId: 'r', payload: { roomCode: '' } }), 'INVALID_MESSAGE', 'r'],
    ['roomCode 17 karakter', msg({ v: 1, type: 'join_room', requestId: 'r', payload: { roomCode: 'A'.repeat(17) } }), 'INVALID_MESSAGE', 'r'],
    ['levelId eksik', msg({ v: 1, type: 'select_level', requestId: 'r', payload: { roomCode: 'K7M2PQ' } }), 'INVALID_MESSAGE', 'r'],
    ['levelId null', msg({ v: 1, type: 'create_room', requestId: 'r', payload: { levelId: null } }), 'INVALID_MESSAGE', 'r'],
    ['levelId 33 karakter', msg({ v: 1, type: 'create_room', requestId: 'r', payload: { levelId: 'l'.repeat(33) } }), 'INVALID_MESSAGE', 'r'],
    ['__proto__ anahtarı', '{"v":1,"type":"list_levels","requestId":"r","payload":{},"__proto__":{"isHost":true}}', 'INVALID_MESSAGE', 'r'],
  ];
  for (const [name, text, code, requestId] of cases) {
    test(name, () => {
      const result = parseClientMessage(text);
      assert.equal(result.ok, false);
      if (result.ok) return;
      assert.equal(result.code, code);
      assert.equal(result.requestId, requestId);
      assert.ok(result.message.length > 0 && result.message.length < 160, result.message);
    });
  }

  test('hata açıklaması istemci girdisini sınırsız yansıtmaz', () => {
    const longKey = 'k'.repeat(500);
    const result = parseClientMessage(msg({ v: 1, type: 'list_levels', requestId: 'r', payload: {}, [longKey]: 1 }));
    assert.ok(!result.ok);
    if (!result.ok) assert.ok(result.message.length < 120, result.message);
  });
});
