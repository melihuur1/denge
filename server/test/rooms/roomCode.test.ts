// Oda kodu üretimi/normalizasyonu ve oyuncu kimlikleri — Aşama 3.0.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { createPlayerId, isValidPlayerId } from '../../src/rooms/playerId.js';
import {
  ROOM_CODE_ALPHABET,
  ROOM_CODE_LENGTH,
  generateRoomCode,
  isRoomCode,
  normalizeRoomCode,
} from '../../src/rooms/roomCode.js';

// Bağımsız beklenti: A–Z (I, O hariç) + 2–9.
const EXPECTED_ALPHABET = [...'ABCDEFGHIJKLMNOPQRSTUVWXYZ'].filter((c) => c !== 'I' && c !== 'O').join('') + '23456789';
const CODE_PATTERN = /^[A-HJ-NP-Z2-9]{6}$/;

describe('oda kodu alfabesi', () => {
  test('32 benzersiz karakter; büyük harf ve rakam; O/0 ve I/1 yok', () => {
    assert.equal(ROOM_CODE_ALPHABET, EXPECTED_ALPHABET);
    assert.equal(ROOM_CODE_ALPHABET.length, 32);
    assert.equal(new Set(ROOM_CODE_ALPHABET).size, 32);
    for (const ambiguous of ['O', '0', 'I', '1']) assert.ok(!ROOM_CODE_ALPHABET.includes(ambiguous), ambiguous);
    assert.equal(ROOM_CODE_LENGTH, 6);
  });
});

describe('oda kodu üretimi', () => {
  test('crypto tabanlı kodlar 6 karakterli ve geçerli biçimde; tüm karakterler kullanılır', () => {
    const seen = new Set<string>();
    for (let i = 0; i < 3000; i++) {
      const code = generateRoomCode();
      assert.equal(code.length, 6);
      assert.match(code, CODE_PATTERN);
      assert.ok(isRoomCode(code));
      for (const c of code) seen.add(c);
    }
    assert.equal(seen.size, 32, 'her alfabe karakteri en az bir kez görülmeli');
  });

  test('Math.random kullanılmaz', () => {
    const original = Math.random;
    Math.random = () => {
      throw new Error('Math.random kullanılmamalı');
    };
    try {
      for (let i = 0; i < 100; i++) assert.match(generateRoomCode(), CODE_PATTERN);
    } finally {
      Math.random = original;
    }
  });

  test('bayt → karakter eşlemesi yansızdır (256 bayt değerinin her biri: karakter başına tam 8)', () => {
    const counts = new Map<string, number>();
    for (let b = 0; b < 256; b++) {
      const code = generateRoomCode((size) => new Uint8Array(size).fill(b));
      assert.equal(code, (code[0] ?? '').repeat(6));
      counts.set(code[0] ?? '', (counts.get(code[0] ?? '') ?? 0) + 1);
    }
    assert.equal(counts.size, 32);
    for (const [c, n] of counts) assert.equal(n, 8, c);
  });

  test('rastgele kaynak değiştirilebilir (deterministik üretim)', () => {
    assert.equal(generateRoomCode(() => Uint8Array.from([0, 1, 2, 3, 4, 5])), 'ABCDEF');
    assert.equal(generateRoomCode(() => Uint8Array.from([31, 32, 63, 64, 255, 128])), '9A9A9A');
    assert.throws(() => generateRoomCode(() => new Uint8Array(5)), RangeError);
  });
});

describe('oda kodu normalizasyonu', () => {
  test('boşluklar temizlenir, küçük harf büyütülür', () => {
    assert.equal(normalizeRoomCode('  k7m2pq  '), 'K7M2PQ');
    assert.equal(normalizeRoomCode('\tabcdef\n'), 'ABCDEF');
    assert.equal(normalizeRoomCode('K7m2Pq'), 'K7M2PQ');
    assert.equal(normalizeRoomCode('K7M2PQ'), 'K7M2PQ');
  });

  test('biçim olarak geçersiz kodlar reddedilir', () => {
    const invalid: unknown[] = [
      '', '   ', 'K7M2P', 'K7M2PQR', 'K7M 2PQ', 'K7M2P0', 'K7M2PO', 'K7M2P1', 'K7M2PI',
      'ık7m2p', 'K7M2P-', 'ＫＭ２３４５', 'K7M2PQ\u0000',
      null, undefined, 123456, ['K7M2PQ'], {}, Object.create(null),
    ];
    for (const value of invalid) assert.equal(normalizeRoomCode(value), null, String(JSON.stringify(value)));
  });

  test('isRoomCode yalnızca normalize edilmiş kodu kabul eder', () => {
    assert.equal(isRoomCode('K7M2PQ'), true);
    assert.equal(isRoomCode('k7m2pq'), false);
    assert.equal(isRoomCode(' K7M2PQ'), false);
  });
});

describe('oyuncu kimliği', () => {
  test('sunucu kimlikleri benzersiz, geçerli ve oda kodu biçiminden ayrıdır', () => {
    const ids = new Set<string>();
    for (let i = 0; i < 500; i++) {
      const id = createPlayerId();
      assert.ok(isValidPlayerId(id));
      assert.match(id, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
      assert.equal(normalizeRoomCode(id), null);
      ids.add(id);
    }
    assert.equal(ids.size, 500);
  });

  test('kimlik biçimi: 1–64 karakter, harf/rakam/_/-', () => {
    for (const ok of ['p1', 'player_01-a', 'x'.repeat(64)]) assert.equal(isValidPlayerId(ok), true, ok);
    for (const bad of ['', ' ', 'a b', 'x'.repeat(65), 'ü', '../x', 5, null, undefined, {}]) {
      assert.equal(isValidPlayerId(bad), false, String(JSON.stringify(bad)));
    }
  });
});
