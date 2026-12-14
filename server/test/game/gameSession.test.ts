// Oyun oturumu (hazır olma, geri sayım, eksen girdileri, sonuç) — Aşama 3.2.
// Saat elle ilerletilir; beklentiler aynı girdilerle çalışan bağımsız bir
// BallSimulation ve Aşama 2.3 fixture'larıyla karşılaştırılır.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { GameError, GameSession, type GameErrorCode } from '../../src/game/gameSession.js';
import { LevelCatalog } from '../../src/levels/levelCatalog.js';
import type { LevelDefinition } from '../../src/levels/types.js';
import { BallSimulation } from '../../src/physics/ballSimulation.js';
import type { BallState } from '../../src/physics/types.js';
import { fixtureInputs } from './fixtureInputs.js';

const STEP = 1000 / 60;
const catalog = LevelCatalog.loadBuiltIn();
const level = (id: string): LevelDefinition => catalog.get(id) as LevelDefinition;

function expectGameError(fn: () => unknown, code: GameErrorCode): void {
  assert.throws(fn, (error: unknown) => error instanceof GameError && error.code === code);
}

class Driver {
  t = 0;
  #seq = { X: 0, Y: 0 };
  constructor(readonly session: GameSession, readonly roundId: string) {}
  input(role: 'X' | 'Y', value: number | null): 'accepted' | 'ignored' {
    return this.session.receiveInput(role, this.roundId, this.#seq[role]++, value, this.t);
  }
  step(n = 1): void {
    for (let i = 0; i < n; i++) {
      this.t += STEP;
      this.session.step(this.t);
    }
  }
  /** Her adımdan önce iki girdiyi de tazeleyerek n adım. */
  drive(n: number, x: number | null, y: number | null): void {
    for (let i = 0; i < n; i++) {
      this.input('X', x);
      this.input('Y', y);
      this.step();
    }
  }
  ball(): BallState {
    return this.session.snapshot(this.t).ball;
  }
}

function started(levelId = 'level-01', roundId = 'round-1'): Driver {
  const session = new GameSession('ABCDEF');
  session.setReady('X', true);
  session.setReady('Y', true);
  session.start(level(levelId), roundId);
  return new Driver(session, roundId);
}

function playing(levelId = 'level-01'): Driver {
  const d = started(levelId);
  d.step(180);
  assert.equal(d.session.phase, 'playing');
  return d;
}

function reference(levelId: string): BallSimulation {
  const l = level(levelId);
  return new BallSimulation({}, l.walls, l.spawn);
}

describe('hazır olma ve başlangıç', () => {
  test('başlangıçta lobide, kimse hazır değil; hazır olma yalnızca role göre değişir', () => {
    const s = new GameSession('ABCDEF');
    assert.deepEqual(s.lobbyInfo(), { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    s.setReady('Y', true);
    assert.deepEqual(s.lobbyInfo().ready, { X: false, Y: true });
    s.resetReady();
    assert.deepEqual(s.lobbyInfo().ready, { X: false, Y: false });
  });

  test('iki oyuncu hazır değilse başlamaz ve durum değişmez', () => {
    const s = new GameSession('ABCDEF');
    expectGameError(() => s.start(level('level-01'), 'r'), 'PLAYERS_NOT_READY');
    s.setReady('X', true);
    expectGameError(() => s.start(level('level-01'), 'r'), 'PLAYERS_NOT_READY');
    assert.deepEqual(s.lobbyInfo(), { phase: 'lobby', roundId: null, ready: { X: true, Y: false } });
  });

  test('başlayınca geri sayım ve roundId; hazır olma ve yeniden başlatma reddedilir', () => {
    const d = started('level-02', 'r-42');
    assert.deepEqual(d.session.lobbyInfo(), { phase: 'countdown', roundId: 'r-42', ready: { X: true, Y: true } });
    expectGameError(() => d.session.setReady('X', false), 'NOT_IN_LOBBY');
    expectGameError(() => d.session.start(level('level-01'), 'r-43'), 'NOT_IN_LOBBY');
    const snap = d.session.snapshot(0);
    assert.equal(snap.countdownRemainingMs, 3000);
    assert.deepEqual(snap.ball, { x: 32, y: 288, vx: 0, vy: 0 }, 'level-02 başlangıç konumu');
  });
});

describe('geri sayım', () => {
  test('180 sabit adım: top hareketsiz; 180. adımda playing; kontrol kayıtları temizlenir', () => {
    const d = started();
    const spawn = d.ball();
    for (let i = 1; i <= 179; i++) {
      d.input('X', 1);
      d.input('Y', 1);
      d.t += STEP;
      assert.equal(d.session.step(d.t), 'none');
      const snap = d.session.snapshot(d.t);
      assert.equal(snap.phase, 'countdown');
      assert.deepEqual(snap.ball, spawn);
      assert.ok(Math.abs(snap.countdownRemainingMs - (180 - i) * STEP) < 1e-9);
    }
    d.t += STEP;
    assert.equal(d.session.step(d.t), 'started_playing');
    const snap = d.session.snapshot(d.t);
    assert.equal(snap.phase, 'playing');
    assert.equal(snap.tick, 180);
    assert.deepEqual(snap.ball, spawn);
    assert.deepEqual(snap.controls, { x: { valid: false, value: null }, y: { valid: false, value: null } }, 'girdiler temizlendi');
    d.step(10);
    assert.deepEqual(d.ball(), spawn, 'yeni girdi gelene kadar hareket yok');
  });
});

describe('eksen bazlı kontrol', () => {
  for (const [name, x, y] of [
    ['X oyuncusu yalnızca yatay eksen', 1, 0],
    ['Y oyuncusu yalnızca dikey eksen', 0, 1],
    ['iki girdi birleşir (0,6; 0,8)', 0.6, 0.8],
    ['negatif değerler', -0.4, 0.3],
  ] as const) {
    test(`${name}: her adım bağımsız fizikle birebir aynı`, () => {
      const d = playing();
      const ref = reference('level-01');
      for (let i = 0; i < 40; i++) {
        d.drive(1, x, y);
        ref.step({ x, y });
        const ball = d.ball();
        const r = ref.getState();
        for (const k of ['x', 'y', 'vx', 'vy'] as const) assert.ok(Object.is(ball[k], r[k]), `${k} adım ${i}`);
      }
      const spawn = level('level-01').spawn;
      if (x === 0) assert.equal(d.ball().x, spawn.x, 'yatay eksen değişmez');
      if (y === 0) assert.equal(d.ball().y, spawn.y, 'dikey eksen değişmez');
    });
  }

  test('girdi mesajı fizik adımı çalıştırmaz', () => {
    const d = playing();
    const before = d.session.snapshot(d.t);
    for (let i = 0; i < 50; i++) {
      d.input('X', 1);
      d.input('Y', 1);
    }
    const after = d.session.snapshot(d.t);
    assert.deepEqual(after.ball, before.ball);
    assert.equal(after.tick, before.tick);
  });

  test('bir oyuncunun girdisi hiç gelmediyse top durur', () => {
    const d = playing();
    const spawn = d.ball();
    for (let i = 0; i < 30; i++) {
      d.input('X', 1);
      d.step();
    }
    assert.deepEqual(d.ball(), spawn);
  });
});

describe('eski ve geçersiz girdiler', () => {
  test('tekrarlanan/eski seq STALE_INPUT; başka tur ROUND_MISMATCH; tur yokken GAME_NOT_ACTIVE', () => {
    const d = playing();
    assert.equal(d.session.receiveInput('X', 'round-1', 5, 0.5, d.t), 'accepted');
    expectGameError(() => d.session.receiveInput('X', 'round-1', 5, 0.5, d.t), 'STALE_INPUT');
    expectGameError(() => d.session.receiveInput('X', 'round-1', 3, 0.5, d.t), 'STALE_INPUT');
    assert.equal(d.session.receiveInput('Y', 'round-1', 0, 0.5, d.t), 'accepted', 'roller bağımsız sıra numarası tutar');
    assert.equal(d.session.receiveInput('X', 'round-1', 6, 0.5, d.t), 'accepted');
    expectGameError(() => d.session.receiveInput('X', 'round-0', 7, 0.5, d.t), 'ROUND_MISMATCH');
    expectGameError(() => new GameSession('ZZZZZZ').receiveInput('X', 'round-1', 0, 0, 0), 'GAME_NOT_ACTIVE');
  });

  test('300 ms sonra eski girdi güvenli duruşa yol açar; güncel girdiyle hareket sürer', () => {
    const d = playing();
    d.drive(20, 1, 0);
    assert.ok(d.ball().vx > 0);
    d.input('X', 1);
    d.input('Y', 0);
    const receivedAt = d.t;
    d.step(17); // 283 ms: hâlâ geçerli
    assert.ok(d.t - receivedAt <= 300);
    assert.ok(d.ball().vx > 0);
    assert.equal(d.session.snapshot(d.t).controls.x.valid, true);
    d.step(2); // 317 ms: süresi doldu
    const stopped = d.ball();
    assert.deepEqual({ vx: stopped.vx, vy: stopped.vy }, { vx: 0, vy: 0 });
    assert.deepEqual(d.session.snapshot(d.t).controls, { x: { valid: false, value: null }, y: { valid: false, value: null } });
    d.step(30);
    assert.deepEqual(d.ball(), stopped, 'eski girdiyle sürüklenme yok');
    d.drive(5, 1, 0);
    assert.ok(d.ball().x > stopped.x && d.ball().vx > 0, 'güncel girdiyle hareket sürer');
  });

  test('null geçersizdir (anında duruş), 0 geçerli nötrdür (sürtünmeyle yavaşlama)', () => {
    const a = playing();
    const b = playing();
    a.drive(20, 1, 0);
    b.drive(20, 1, 0);
    const moving = a.ball();
    assert.deepEqual(b.ball(), moving);

    a.drive(1, null, 0);
    assert.deepEqual(a.ball(), { x: moving.x, y: moving.y, vx: 0, vy: 0 });
    assert.equal(a.session.snapshot(a.t).controls.x.valid, false);

    b.drive(1, 0, 0);
    const glide = b.ball();
    assert.ok(glide.x > moving.x && glide.vx > 0 && glide.vx < moving.vx);
    assert.deepEqual(b.session.snapshot(b.t).controls.x, { valid: true, value: 0 });
  });
});

describe('sonuç ve terminal durum', () => {
  test('gerçek fizikle kazanma (level-01 çözümü); sonuç bir kez; terminal durum değişmez', () => {
    const fx = fixtureInputs('level-01.solution.json');
    const d = playing('level-01');
    const events: string[] = [];
    for (const { x, y } of fx.inputs) {
      d.input('X', x);
      d.input('Y', y);
      d.t += STEP;
      events.push(d.session.step(d.t));
    }
    assert.equal(events.filter((e) => e === 'finished').length, 1);
    assert.equal(events.at(-1), 'finished');
    assert.equal(d.session.phase, 'won');
    assert.deepEqual(d.session.result, { status: 'won', reason: 'goal', holeIndex: null, step: fx.totalSteps });
    const final = d.session.snapshot(d.t);
    const goal = level('level-01').goal;
    assert.ok(Math.hypot(final.ball.x - goal.x, final.ball.y - goal.y) + 16 <= goal.radius);
    assert.deepEqual({ vx: final.ball.vx, vy: final.ball.vy }, { vx: 0, vy: 0 });

    assert.equal(d.input('X', -1), 'ignored');
    for (let i = 0; i < 60; i++) {
      d.t += STEP;
      assert.equal(d.session.step(d.t), 'none');
    }
    const later = d.session.snapshot(d.t);
    assert.deepEqual(later.ball, final.ball);
    assert.equal(later.tick, final.tick);
    assert.equal(later.result, final.result);
  });

  test('gerçek fizikle kaybetme (level-02 kaybetme fixture\'ı)', () => {
    const fx = fixtureInputs('level-02.loss.json');
    const d = playing('level-02');
    for (const { x, y } of fx.inputs) {
      d.input('X', x);
      d.input('Y', y);
      d.step();
    }
    assert.equal(d.session.phase, 'lost');
    assert.deepEqual(d.session.result, { status: 'lost', reason: 'hole', holeIndex: fx.expectedHoleIndex, step: fx.totalSteps });
  });

  test('lobiye dönüş yalnızca biten turdan; yeni roundId ile yeniden oyun; eski tur girdisi reddedilir', () => {
    const d = started();
    expectGameError(() => d.session.returnToLobby(), 'GAME_NOT_FINISHED');
    d.step(180);
    expectGameError(() => d.session.returnToLobby(), 'GAME_NOT_FINISHED');
    const fx = fixtureInputs('level-01.solution.json');
    for (const { x, y } of fx.inputs) {
      d.input('X', x);
      d.input('Y', y);
      d.step();
    }
    assert.equal(d.session.phase, 'won');
    d.session.returnToLobby();
    assert.deepEqual(d.session.lobbyInfo(), { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    expectGameError(() => d.session.receiveInput('X', 'round-1', 9999, 0, d.t), 'GAME_NOT_ACTIVE');
    expectGameError(() => d.session.start(level('level-01'), 'round-2'), 'PLAYERS_NOT_READY');
    d.session.setReady('X', true);
    d.session.setReady('Y', true);
    d.session.start(level('level-01'), 'round-2');
    assert.equal(d.session.roundId, 'round-2');
    expectGameError(() => d.session.receiveInput('X', 'round-1', 0, 0, d.t), 'ROUND_MISMATCH');
    assert.equal(d.session.receiveInput('X', 'round-2', 0, 0, d.t), 'accepted', 'yeni turda sıra numarası sıfırdan');
  });

  test('aktif tur iptali lobiye döner ve hazır olmayı sıfırlar; aktif değilken iptal yok', () => {
    const d = playing();
    d.drive(10, 1, 1);
    assert.equal(d.session.abort(), 'round-1');
    assert.deepEqual(d.session.lobbyInfo(), { phase: 'lobby', roundId: null, ready: { X: false, Y: false } });
    assert.equal(d.session.abort(), null);
    assert.throws(() => d.session.snapshot(d.t), GameError);
  });
});
