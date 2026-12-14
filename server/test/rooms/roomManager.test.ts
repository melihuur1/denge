// Bellekte çalışan oda yönetimi — Aşama 3.0.
// Ağ bağlantısı veya zaman beklemesi kullanılmaz.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { LevelCatalog } from '../../src/levels/levelCatalog.js';
import { ROOM_CODE_ALPHABET } from '../../src/rooms/roomCode.js';
import { RoomError } from '../../src/rooms/roomError.js';
import { DEFAULT_MAX_CODE_ATTEMPTS, DEFAULT_MAX_ROOMS, RoomManager, type RoomManagerOptions } from '../../src/rooms/roomManager.js';
import { ROOM_ERROR_CODES, type RoomErrorCode, type RoomState } from '../../src/rooms/types.js';
import { createLcg } from '../physics/lcg.js';

const catalog = LevelCatalog.loadBuiltIn();

/** Deterministik ve benzersiz kodlar: AAAAAA, AAAAAB, … */
function sequentialCodes(start = 0): () => string {
  let n = start;
  return () => {
    let v = n++;
    let code = '';
    for (let i = 0; i < 6; i++) {
      code = ROOM_CODE_ALPHABET.charAt(v % 32) + code;
      v = Math.floor(v / 32);
    }
    return code;
  };
}

function manager(options: RoomManagerOptions = {}): RoomManager {
  return new RoomManager({ catalog, generateCode: sequentialCodes(), ...options });
}

function expectError(fn: () => unknown, code: RoomErrorCode): void {
  assert.throws(fn, (error: unknown) => {
    assert.ok(error instanceof RoomError, String(error));
    assert.equal(error.code, code);
    assert.ok(error.message.startsWith(`[${code}] `), error.message);
    return true;
  });
}

/** Gözlenebilir tüm durum: odalar (sırayla) ve verilen oyuncuların üyelikleri. */
function snapshot(m: RoomManager, players: readonly string[]): unknown {
  return {
    rooms: m.listRooms(),
    count: m.roomCount,
    members: players.map((p) => [p, m.getPlayerRoom(p)?.roomCode ?? null]),
  };
}

const state = (
  roomCode: string,
  host: string,
  guest: string | null,
  levelId = 'level-01',
): RoomState => ({
  roomCode,
  levelId,
  host: { playerId: host, role: 'X', isHost: true },
  guest: guest === null ? null : { playerId: guest, role: 'Y', isHost: false },
  playerCount: guest === null ? 1 : 2,
  status: guest === null ? 'waiting' : 'full',
});

describe('oda oluşturma', () => {
  test('oluşturan ev sahibidir, X rolündedir; tek oyuncu, waiting, varsayılan level-01', () => {
    const m = manager();
    const room = m.createRoom('alice');
    assert.deepEqual(room, state('AAAAAA', 'alice', null));
    assert.deepEqual(m.getRoom('AAAAAA'), room);
    assert.deepEqual(m.getPlayerRoom('alice'), room);
    assert.equal(m.roomCount, 1);
    assert.deepEqual(Object.keys(room).sort(), ['guest', 'host', 'levelId', 'playerCount', 'roomCode', 'status']);
  });

  test('katalogdaki diğer bölümler seçilebilir; bilinmeyen bölüm reddedilir ve hiçbir şey değişmez', () => {
    const m = manager();
    assert.equal(m.createRoom('a', 'level-03').levelId, 'level-03');
    const before = snapshot(m, ['a', 'b']);
    for (const bad of ['level-99', '', ' level-01', 'LEVEL-01', 5, null]) {
      expectError(() => m.createRoom('b', bad as string), 'INVALID_LEVEL');
    }
    assert.deepEqual(snapshot(m, ['a', 'b']), before);
    // Başarısız denemeler kod üreticisini tüketmedi: sıradaki oda AAAAAB.
    assert.equal(m.createRoom('b', 'level-02').roomCode, 'AAAAAB');
  });

  test('varsayılan üretici crypto tabanlı geçerli kodlar verir', () => {
    const m = new RoomManager({ catalog });
    for (let i = 0; i < 20; i++) assert.match(m.createRoom(`p${i}`).roomCode, /^[A-HJ-NP-Z2-9]{6}$/);
    assert.equal(new Set(m.listRooms().map((r) => r.roomCode)).size, 20);
  });
});

describe('katılma ve roller', () => {
  test('ikinci oyuncu Y rolünde misafir olur ve oda full olur; oyun başlamaz', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    const joined = m.joinRoom('bob', roomCode);
    assert.deepEqual(joined, state(roomCode, 'alice', 'bob'));
    assert.deepEqual(m.getPlayerRoom('bob'), joined);
    assert.deepEqual(m.getPlayerRoom('alice'), joined);
    assert.deepEqual(Object.keys(joined).sort(), ['guest', 'host', 'levelId', 'playerCount', 'roomCode', 'status']);
  });

  test('kod normalize edilerek katılınır (boşluk, küçük harf)', () => {
    const m = manager();
    m.createRoom('alice');
    assert.equal(m.joinRoom('bob', '  aaaaaa\n').guest?.playerId, 'bob');
  });

  test('üçüncü oyuncu reddedilir (ROOM_FULL); durum değişmez', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    m.joinRoom('bob', roomCode);
    const before = snapshot(m, ['alice', 'bob', 'carol']);
    expectError(() => m.joinRoom('carol', roomCode), 'ROOM_FULL');
    assert.deepEqual(snapshot(m, ['alice', 'bob', 'carol']), before);
  });

  test('aynı oyuncunun tekrar katılması ikinci kayıt oluşturmaz', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    const first = m.joinRoom('bob', roomCode);
    assert.deepEqual(m.joinRoom('bob', roomCode), first);
    assert.deepEqual(m.joinRoom('bob', roomCode.toLowerCase()), first);
    assert.deepEqual(m.joinRoom('alice', roomCode), first, 'ev sahibi kendi odasına "katılırsa" değişiklik yok');
    assert.equal(m.roomCount, 1);
    assert.equal(m.listRooms()[0]?.playerCount, 2);
  });

  test('oyuncular rol seçemez veya değiştiremez', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    const joinWithRole = m.joinRoom as unknown as (...args: unknown[]) => RoomState;
    const joined = joinWithRole.call(m, 'bob', roomCode, 'X');
    assert.equal(joined.guest?.role, 'Y');
    assert.equal(joined.host.role, 'X');
    assert.throws(() => {
      (joined.guest as { role: string }).role = 'X';
    }, TypeError);
    assert.equal(m.getRoom(roomCode)?.guest?.role, 'Y');
  });

  test('bir oyuncu aynı anda birden fazla odada bulunamaz (ALREADY_IN_ROOM)', () => {
    const m = manager();
    const a = m.createRoom('alice').roomCode;
    m.joinRoom('bob', a);
    const b = m.createRoom('carol').roomCode;
    const players = ['alice', 'bob', 'carol'];
    const before = snapshot(m, players);
    expectError(() => m.joinRoom('alice', b), 'ALREADY_IN_ROOM');
    expectError(() => m.joinRoom('bob', b), 'ALREADY_IN_ROOM');
    expectError(() => m.createRoom('carol'), 'ALREADY_IN_ROOM');
    expectError(() => m.createRoom('bob', 'level-02'), 'ALREADY_IN_ROOM');
    assert.deepEqual(snapshot(m, players), before);
  });

  test('geçersiz biçimli kod INVALID_ROOM_CODE, bulunmayan kod ROOM_NOT_FOUND', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    const before = snapshot(m, ['alice', 'bob']);
    for (const bad of ['', 'ABC', 'AAAAA0', 'AAAAAO', 'AAAA AA', 'AAAAAAA', 123456, null, undefined, {}, Object.create(null)]) {
      expectError(() => m.joinRoom('bob', bad as string), 'INVALID_ROOM_CODE');
      expectError(() => m.leaveRoom('alice', bad as string), 'INVALID_ROOM_CODE');
      expectError(() => m.selectLevel('alice', bad as string, 'level-02'), 'INVALID_ROOM_CODE');
      assert.equal(m.getRoom(bad as string), undefined);
    }
    expectError(() => m.joinRoom('bob', 'ZZZZZZ'), 'ROOM_NOT_FOUND');
    expectError(() => m.leaveRoom('alice', 'ZZZZZZ'), 'ROOM_NOT_FOUND');
    expectError(() => m.selectLevel('alice', 'zzzzzz', 'level-02'), 'ROOM_NOT_FOUND');
    assert.equal(m.getRoom('ZZZZZZ'), undefined);
    assert.deepEqual(snapshot(m, ['alice', 'bob']), before);
    assert.equal(m.getRoom(roomCode)?.host.playerId, 'alice');
  });
});

describe('odadan ayrılma', () => {
  test('misafir ayrılırsa Y boşalır, oda waiting olur, ev sahibi ve kod korunur; yeni misafir katılabilir', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice', 'level-02');
    m.joinRoom('bob', roomCode);
    const result = m.leaveRoom('bob', roomCode);
    assert.deepEqual(result, {
      roomCode,
      closed: false,
      room: state(roomCode, 'alice', null, 'level-02'),
      removedPlayerIds: ['bob'],
    });
    assert.equal(m.getPlayerRoom('bob'), undefined);
    assert.deepEqual(m.joinRoom('carol', roomCode), state(roomCode, 'alice', 'carol', 'level-02'));
    // Ayrılan misafir artık serbesttir.
    assert.equal(m.createRoom('bob').host.playerId, 'bob');
  });

  test('ev sahibi ayrılırsa oda kapanır, iki üyelik temizlenir, eski kodla katılınamaz', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    m.joinRoom('bob', roomCode);
    const result = m.leaveRoom('alice', roomCode);
    assert.deepEqual(result, { roomCode, closed: true, room: null, removedPlayerIds: ['alice', 'bob'] });
    assert.equal(m.getRoom(roomCode), undefined);
    assert.equal(m.getPlayerRoom('alice'), undefined);
    assert.equal(m.getPlayerRoom('bob'), undefined);
    assert.equal(m.roomCount, 0);
    expectError(() => m.joinRoom('dave', roomCode), 'ROOM_NOT_FOUND');
    expectError(() => m.leaveRoom('bob', roomCode), 'ROOM_NOT_FOUND');
    // Eski üyeler başka odaya geçebilir.
    const next = m.createRoom('bob').roomCode;
    assert.notEqual(next, roomCode);
    assert.equal(m.joinRoom('alice', next).guest?.playerId, 'alice');
  });

  test('tek başına bekleyen ev sahibi ayrılırsa oda kapanır', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    assert.deepEqual(m.leaveRoom('alice', roomCode), { roomCode, closed: true, room: null, removedPlayerIds: ['alice'] });
    assert.equal(m.roomCount, 0);
  });

  test('oda üyesi olmayan oyuncu odayı veya başka oyuncuyu etkileyemez', () => {
    const m = manager();
    const a = m.createRoom('alice').roomCode;
    m.joinRoom('bob', a);
    const b = m.createRoom('carol').roomCode;
    const players = ['alice', 'bob', 'carol', 'eve'];
    const before = snapshot(m, players);
    expectError(() => m.leaveRoom('eve', a), 'NOT_ROOM_MEMBER');
    expectError(() => m.selectLevel('eve', a, 'level-02'), 'NOT_ROOM_MEMBER');
    expectError(() => m.leaveRoom('carol', a), 'NOT_ROOM_MEMBER');
    expectError(() => m.selectLevel('carol', a, 'level-03'), 'NOT_ROOM_MEMBER');
    expectError(() => m.leaveRoom('bob', b), 'NOT_ROOM_MEMBER');
    expectError(() => m.leaveRoom('alice', b), 'NOT_ROOM_MEMBER');
    expectError(() => m.selectLevel('bob', a, 'level-02'), 'NOT_HOST');
    assert.deepEqual(snapshot(m, players), before);
  });
});

describe('bölüm seçimi', () => {
  test('ev sahibi waiting ve full lobide seçer; misafir seçemez; geçersiz bölümde mevcut bölüm korunur', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    assert.equal(m.selectLevel('alice', roomCode, 'level-02').levelId, 'level-02');
    m.joinRoom('bob', roomCode);
    assert.deepEqual(m.selectLevel('alice', ` ${roomCode.toLowerCase()} `, 'level-03'), state(roomCode, 'alice', 'bob', 'level-03'));

    expectError(() => m.selectLevel('bob', roomCode, 'level-01'), 'NOT_HOST');
    for (const bad of ['level-99', 'LEVEL-01', '', undefined, 3, Object.create(null)]) {
      expectError(() => m.selectLevel('alice', roomCode, bad as string), 'INVALID_LEVEL');
    }
    assert.equal(m.getRoom(roomCode)?.levelId, 'level-03');

    m.leaveRoom('bob', roomCode);
    assert.equal(m.getRoom(roomCode)?.levelId, 'level-03', 'misafirin ayrılması bölümü değiştirmez');
  });
});

describe('oda kapasitesi', () => {
  test('varsayılan sınır 100: 101. oda reddedilir; misafirler sınırı etkilemez; kapanan oda yer açar', () => {
    const m = manager();
    assert.equal(m.maxRooms, DEFAULT_MAX_ROOMS);
    assert.equal(DEFAULT_MAX_ROOMS, 100);
    const codes: string[] = [];
    for (let i = 0; i < 100; i++) codes.push(m.createRoom(`host${i}`).roomCode);
    assert.equal(m.roomCount, 100);
    expectError(() => m.createRoom('host100'), 'ROOM_LIMIT_REACHED');
    assert.equal(m.getPlayerRoom('host100'), undefined);
    assert.equal(m.roomCount, 100);
    assert.equal(m.joinRoom('guest0', codes[0] as string).status, 'full');
    m.leaveRoom('host1', codes[1] as string);
    assert.equal(m.roomCount, 99);
    assert.equal(m.createRoom('host100').host.playerId, 'host100');
    expectError(() => m.createRoom('host101'), 'ROOM_LIMIT_REACHED');
  });

  test('sınır yapılandırılabilir; geçersiz yapılandırma reddedilir', () => {
    const m = manager({ maxRooms: 2 });
    m.createRoom('a');
    m.createRoom('b');
    expectError(() => m.createRoom('c'), 'ROOM_LIMIT_REACHED');
    for (const maxRooms of [0, -1, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
      assert.throws(() => manager({ maxRooms }), RangeError, String(maxRooms));
    }
    assert.throws(() => manager({ maxCodeAttempts: 0 }), RangeError);
    const withoutDefault = LevelCatalog.fromLevels(catalog.list().filter((l) => l.id !== 'level-01'));
    assert.throws(() => new RoomManager({ catalog: withoutDefault }), RangeError);
  });
});

describe('kod çakışması ve yeniden deneme sınırı', () => {
  function scripted(codes: readonly string[], fallback: string): { next: () => string; calls: () => number } {
    let i = 0;
    return { next: () => codes[i++] ?? fallback, calls: () => i };
  }

  test('aktif kodla çakışmada yeniden üretilir', () => {
    const gen = scripted(['AAAAAA', 'AAAAAA', 'AAAAAA', 'BBBBBB'], 'CCCCCC');
    const m = manager({ generateCode: gen.next });
    assert.equal(m.createRoom('a').roomCode, 'AAAAAA');
    assert.equal(gen.calls(), 1);
    assert.equal(m.createRoom('b').roomCode, 'BBBBBB');
    assert.equal(gen.calls(), 4);
  });

  test('geçersiz biçimli üretici çıktısı da başarısız deneme sayılır', () => {
    const gen = scripted(['bad', 'aaaaaa', 'AAAA0A', 'CCCCCC'], 'DDDDDD');
    const m = manager({ generateCode: gen.next });
    assert.equal(m.createRoom('a').roomCode, 'CCCCCC');
    assert.equal(gen.calls(), 4);
  });

  test('sınırlı deneme: sonsuz döngü yok, durum değişmez, sonra yeniden kullanılabilir', () => {
    const gen = scripted([], 'AAAAAA');
    const m = manager({ generateCode: gen.next, maxCodeAttempts: 5 });
    const { roomCode } = m.createRoom('a');
    const before = snapshot(m, ['a', 'b']);
    const callsBefore = gen.calls();
    expectError(() => m.createRoom('b'), 'ROOM_CODE_UNAVAILABLE');
    assert.equal(gen.calls() - callsBefore, 5);
    assert.deepEqual(snapshot(m, ['a', 'b']), before);
    m.leaveRoom('a', roomCode);
    assert.equal(m.createRoom('b').roomCode, 'AAAAAA');
  });

  test('varsayılan deneme sınırı 10', () => {
    const gen = scripted([], 'AAAAAA');
    const m = manager({ generateCode: gen.next });
    m.createRoom('a');
    const callsBefore = gen.calls();
    expectError(() => m.createRoom('b'), 'ROOM_CODE_UNAVAILABLE');
    assert.equal(gen.calls() - callsBefore, DEFAULT_MAX_CODE_ATTEMPTS);
    assert.equal(DEFAULT_MAX_CODE_ATTEMPTS, 10);
  });
});

describe('bağımsızlık, değiştirilemezlik ve geçersiz girdiler', () => {
  test('farklı odalar birbirini etkilemez', () => {
    const m = manager();
    const a = m.createRoom('alice').roomCode;
    const b = m.createRoom('carol', 'level-03').roomCode;
    m.joinRoom('dave', b);
    const roomB = m.getRoom(b);
    m.joinRoom('bob', a);
    m.selectLevel('alice', a, 'level-02');
    m.leaveRoom('bob', a);
    m.joinRoom('erin', a);
    m.leaveRoom('alice', a);
    assert.deepEqual(m.getRoom(b), roomB);
    assert.deepEqual(m.listRooms(), [roomB]);
  });

  test('dışarı verilen durum nesneleri dondurulmuş ve iç kayıtlardan bağımsızdır', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    const room = m.joinRoom('bob', roomCode);
    for (const obj of [room, room.host, room.guest, m.listRooms()]) assert.ok(Object.isFrozen(obj));
    assert.throws(() => {
      (room as { levelId: string }).levelId = 'level-03';
    }, TypeError);
    assert.throws(() => {
      (room.host as { role: string }).role = 'Y';
    }, TypeError);
    assert.throws(() => {
      (room as { status: string }).status = 'waiting';
    }, TypeError);
    assert.throws(() => (m.listRooms() as RoomState[]).push(room), TypeError);
    assert.notEqual(m.getRoom(roomCode), room);
    assert.deepEqual(m.getRoom(roomCode), room);

    const left = m.leaveRoom('bob', roomCode);
    assert.ok(Object.isFrozen(left) && Object.isFrozen(left.removedPlayerIds));
    assert.throws(() => (left.removedPlayerIds as string[]).push('alice'), TypeError);
    assert.deepEqual(room, state(roomCode, 'alice', 'bob'), 'eski görüntü sonraki değişikliklerden etkilenmez');
    assert.deepEqual(Object.keys(m), [], 'iç kayıtlar dışarıdan görünmez');
  });

  test('geçersiz oyuncu kimlikleri reddedilir ve durum değişmez', () => {
    const m = manager();
    const { roomCode } = m.createRoom('alice');
    const before = snapshot(m, ['alice']);
    for (const bad of ['', ' ', 'a b', 'x'.repeat(65), 'ü', '../x', null, undefined, 5, {}]) {
      expectError(() => m.createRoom(bad as string), 'INVALID_PLAYER_ID');
      expectError(() => m.joinRoom(bad as string, roomCode), 'INVALID_PLAYER_ID');
      expectError(() => m.leaveRoom(bad as string, roomCode), 'INVALID_PLAYER_ID');
      expectError(() => m.selectLevel(bad as string, roomCode, 'level-02'), 'INVALID_PLAYER_ID');
      assert.equal(m.getPlayerRoom(bad as string), undefined);
    }
    assert.deepEqual(snapshot(m, ['alice']), before);
  });

  test('tüm hata kodları sabit listededir; RoomError bir Error alt sınıfıdır', () => {
    const m = manager({ maxRooms: 1 });
    const errors: RoomError[] = [];
    const capture = (fn: () => unknown): void => {
      try {
        fn();
      } catch (error) {
        assert.ok(error instanceof RoomError && error instanceof Error && error.name === 'RoomError');
        errors.push(error);
      }
    };
    const { roomCode } = m.createRoom('alice');
    capture(() => m.createRoom(''));
    capture(() => m.joinRoom('bob', 'x'));
    capture(() => m.joinRoom('bob', 'ZZZZZZ'));
    m.joinRoom('bob', roomCode);
    capture(() => m.joinRoom('carol', roomCode));
    capture(() => m.createRoom('bob'));
    capture(() => m.leaveRoom('carol', roomCode));
    capture(() => m.selectLevel('bob', roomCode, 'level-02'));
    capture(() => m.selectLevel('alice', roomCode, 'level-9'));
    capture(() => m.createRoom('carol'));
    const codes = errors.map((e) => e.code);
    assert.deepEqual(codes, [
      'INVALID_PLAYER_ID', 'INVALID_ROOM_CODE', 'ROOM_NOT_FOUND', 'ROOM_FULL', 'ALREADY_IN_ROOM',
      'NOT_ROOM_MEMBER', 'NOT_HOST', 'INVALID_LEVEL', 'ROOM_LIMIT_REACHED',
    ]);
    for (const code of codes) assert.ok((ROOM_ERROR_CODES as readonly string[]).includes(code));
  });
});

describe('çok sayıda işlemden sonra kayıt tutarlılığı (bağımsız başvuru modeli)', () => {
  const LEVELS = new Set(['level-01', 'level-02', 'level-03']);
  const PLAYER_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
  const CODE_PATTERN = /^[A-HJ-NP-Z2-9]{6}$/;

  interface ModelRoom {
    levelId: string;
    host: string;
    guest: string | null;
  }

  type Outcome = 'ok' | RoomErrorCode;

  class Model {
    readonly rooms = new Map<string, ModelRoom>();
    readonly member = new Map<string, string>();
    constructor(readonly maxRooms: number) {}

    static code(value: unknown): string | null {
      if (typeof value !== 'string') return null;
      const c = value.trim().toUpperCase();
      return CODE_PATTERN.test(c) ? c : null;
    }

    roomFor(player: unknown, code: unknown): { error: RoomErrorCode } | { code: string; room: ModelRoom; player: string } {
      if (typeof player !== 'string' || !PLAYER_PATTERN.test(player)) return { error: 'INVALID_PLAYER_ID' };
      const c = Model.code(code);
      if (c === null) return { error: 'INVALID_ROOM_CODE' };
      const room = this.rooms.get(c);
      if (!room) return { error: 'ROOM_NOT_FOUND' };
      return { code: c, room, player };
    }

    create(player: unknown, level: unknown): Outcome {
      if (typeof player !== 'string' || !PLAYER_PATTERN.test(player)) return 'INVALID_PLAYER_ID';
      if (this.member.has(player)) return 'ALREADY_IN_ROOM';
      if (typeof level !== 'string' || !LEVELS.has(level)) return 'INVALID_LEVEL';
      if (this.rooms.size >= this.maxRooms) return 'ROOM_LIMIT_REACHED';
      return 'ok';
    }

    join(player: unknown, code: unknown): Outcome {
      const r = this.roomFor(player, code);
      if ('error' in r) return r.error;
      if (r.room.host === r.player || r.room.guest === r.player) return 'ok';
      if (this.member.has(r.player)) return 'ALREADY_IN_ROOM';
      if (r.room.guest !== null) return 'ROOM_FULL';
      r.room.guest = r.player;
      this.member.set(r.player, r.code);
      return 'ok';
    }

    leave(player: unknown, code: unknown): Outcome {
      const r = this.roomFor(player, code);
      if ('error' in r) return r.error;
      if (r.room.host !== r.player && r.room.guest !== r.player) return 'NOT_ROOM_MEMBER';
      if (r.room.host === r.player) {
        this.rooms.delete(r.code);
        this.member.delete(r.room.host);
        if (r.room.guest !== null) this.member.delete(r.room.guest);
      } else {
        r.room.guest = null;
        this.member.delete(r.player);
      }
      return 'ok';
    }

    select(player: unknown, code: unknown, level: unknown): Outcome {
      const r = this.roomFor(player, code);
      if ('error' in r) return r.error;
      if (r.room.host !== r.player && r.room.guest !== r.player) return 'NOT_ROOM_MEMBER';
      if (r.room.host !== r.player) return 'NOT_HOST';
      if (typeof level !== 'string' || !LEVELS.has(level)) return 'INVALID_LEVEL';
      r.room.levelId = level;
      return 'ok';
    }

    expectedRooms(): RoomState[] {
      return [...this.rooms.entries()].map(([code, r]) => state(code, r.host, r.guest, r.levelId));
    }
  }

  function run(fn: () => unknown): { outcome: Outcome; value: unknown } {
    try {
      return { outcome: 'ok', value: fn() };
    } catch (error) {
      assert.ok(error instanceof RoomError, String(error));
      return { outcome: error.code, value: undefined };
    }
  }

  test('4000 rastgele oluşturma/katılma/ayrılma/bölüm seçimi; her adımda model ile birebir aynı', (t) => {
    const MAX_ROOMS = 6;
    const m = manager({ maxRooms: MAX_ROOMS });
    const model = new Model(MAX_ROOMS);
    const players = Array.from({ length: 24 }, (_, i) => `p${String(i).padStart(2, '0')}`);
    const knownCodes: string[] = [];
    const next = createLcg(3001);
    const pick = <T>(list: readonly T[]): T => list[Math.floor(((next() + 2) / 4) * list.length) % list.length] as T;
    const chance = (p: number): boolean => (next() + 2) / 4 < p;

    const randomPlayer = (): unknown => (chance(0.03) ? pick(['', 'bad id', null]) : pick(players));
    const randomCode = (): unknown => {
      if (chance(0.05)) return pick(['', 'AB', 'AAAAA0', 42, null]);
      if (chance(0.05)) return 'ZZZZZZ';
      const active = [...model.rooms.keys()];
      const pool = active.length > 0 && chance(0.8) ? active : knownCodes;
      if (pool.length === 0) return 'ZZZZZZ';
      const code = pick(pool);
      return chance(0.2) ? `  ${code.toLowerCase()} ` : code;
    };
    const randomLevel = (): unknown => (chance(0.1) ? pick(['level-99', '', 7]) : pick(['level-01', 'level-02', 'level-03', undefined]));

    const counts = new Map<string, number>();
    for (let i = 0; i < 4000; i++) {
      const kind = pick(['create', 'join', 'join', 'leave', 'select'] as const);
      const player = randomPlayer();
      let expected: Outcome;
      let actual: { outcome: Outcome; value: unknown };
      if (kind === 'create') {
        const level = randomLevel();
        expected = model.create(player, level ?? 'level-01');
        actual = run(() => m.createRoom(player as string, level as string));
        if (expected === 'ok' && actual.outcome === 'ok') {
          const created = actual.value as RoomState;
          assert.match(created.roomCode, CODE_PATTERN);
          assert.ok(!model.rooms.has(created.roomCode), 'kod aktif odalar arasında benzersiz olmalı');
          model.rooms.set(created.roomCode, { levelId: (level ?? 'level-01') as string, host: player as string, guest: null });
          model.member.set(player as string, created.roomCode);
          knownCodes.push(created.roomCode);
        }
      } else if (kind === 'join') {
        const code = randomCode();
        expected = model.join(player, code);
        actual = run(() => m.joinRoom(player as string, code as string));
      } else if (kind === 'leave') {
        const code = chance(0.7) && typeof player === 'string' && model.member.has(player) ? model.member.get(player) : randomCode();
        expected = model.leave(player, code);
        actual = run(() => m.leaveRoom(player as string, code as string));
      } else {
        const code = chance(0.7) && typeof player === 'string' && model.member.has(player) ? model.member.get(player) : randomCode();
        const level = randomLevel();
        expected = model.select(player, code, level);
        actual = run(() => m.selectLevel(player as string, code as string, level as string));
      }
      assert.equal(actual.outcome, expected, `işlem ${i}: ${kind}`);
      counts.set(`${kind}:${actual.outcome}`, (counts.get(`${kind}:${actual.outcome}`) ?? 0) + 1);

      // Tam durum karşılaştırması ve değişmezler.
      assert.deepEqual(m.listRooms(), model.expectedRooms(), `işlem ${i}: odalar`);
      assert.equal(m.roomCount, model.rooms.size);
      assert.ok(m.roomCount <= MAX_ROOMS);
      for (const p of players) {
        assert.equal(m.getPlayerRoom(p)?.roomCode, model.member.get(p), `işlem ${i}: ${p} üyeliği`);
      }
      for (const room of m.listRooms()) {
        assert.equal(m.getPlayerRoom(room.host.playerId)?.roomCode, room.roomCode);
        if (room.guest) {
          assert.notEqual(room.guest.playerId, room.host.playerId);
          assert.equal(m.getPlayerRoom(room.guest.playerId)?.roomCode, room.roomCode);
        }
      }
    }

    const outcomes = new Set([...counts.keys()].map((k) => k.split(':')[1]));
    for (const code of ['ok', 'INVALID_PLAYER_ID', 'INVALID_ROOM_CODE', 'ROOM_NOT_FOUND', 'ROOM_FULL', 'ALREADY_IN_ROOM', 'NOT_ROOM_MEMBER', 'NOT_HOST', 'INVALID_LEVEL', 'ROOM_LIMIT_REACHED']) {
      assert.ok(outcomes.has(code), `${code} senaryosu oluşmalı`);
    }
    t.diagnostic([...counts.entries()].sort().map(([k, v]) => `${k}=${v}`).join(' '));
  });
});
