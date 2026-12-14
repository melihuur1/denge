// Bağlantı kopması duraklaması (GameSession) — Aşama 3.4A.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { GameError, GameSession } from '../../src/game/gameSession.js';
import { LevelCatalog } from '../../src/levels/levelCatalog.js';
import type { LevelDefinition } from '../../src/levels/types.js';
import { fixtureInputs } from './fixtureInputs.js';

const catalog = LevelCatalog.loadBuiltIn();
const level = (id: string): LevelDefinition => catalog.get(id) as LevelDefinition;
const STEP = 1000 / 60;

class Clock {
  t = 0;
  seq = { X: 0, Y: 0 };
  constructor(readonly s: GameSession) {}
  input(role: 'X' | 'Y', value: number | null): 'accepted' | 'ignored' {
    return this.s.receiveInput(role, 'r1', this.seq[role]++, value, this.t);
  }
  step(n = 1): void {
    for (let i = 0; i < n; i++) {
      this.t += STEP;
      this.s.step(this.t);
    }
  }
  /** Girdileri 200 ms'de bir tazeleyerek n adım sürer. */
  drive(n: number, x: number, y: number): void {
    for (let done = 0; done < n; done += 12) {
      this.input('X', x);
      this.input('Y', y);
      this.step(Math.min(12, n - done));
    }
  }
}

function playing(levelId = 'level-01'): { s: GameSession; c: Clock } {
  const s = new GameSession('ABC234');
  s.setReady('X', true);
  s.setReady('Y', true);
  s.start(level(levelId), 'r1');
  const c = new Clock(s);
  c.step(180);
  assert.equal(s.phase, 'playing');
  return { s, c };
}

describe('GameSession duraklatma', () => {
  test('kopmada top anında durur, hız sıfır; fizik ve tick donar; girdiler yok sayılır', () => {
    const { s, c } = playing();
    c.drive(36, 1, 0);
    const moving = s.snapshot(c.t);
    assert.ok(moving.ball.vx > 0);
    assert.equal(s.pause('Y'), true);
    assert.equal(s.isPaused, true);
    assert.equal(s.phase, 'playing', 'evre değişmez');
    const paused = s.snapshot(c.t);
    assert.equal(paused.paused, true);
    assert.deepEqual([paused.ball.x, paused.ball.y, paused.ball.vx, paused.ball.vy], [moving.ball.x, moving.ball.y, 0, 0]);
    assert.equal(paused.controls.x.valid, false, 'eski girdiler geçersiz');
    assert.equal(paused.controls.y.valid, false);
    assert.equal(c.input('X', 1), 'ignored');
    c.step(300);
    const frozen = s.snapshot(c.t);
    assert.equal(frozen.tick, paused.tick, 'tick donuk');
    assert.deepEqual(frozen.ball, paused.ball);
  });

  test('dönüşte eski girdiler kullanılmaz; iki oyuncudan yeni girdi gelene kadar top durur; seq kuralları', () => {
    const { s, c } = playing();
    c.drive(36, 1, 0);
    s.pause('Y');
    const at = s.snapshot(c.t).ball;
    assert.equal(s.resume('Y'), true);
    assert.equal(s.isPaused, false);
    c.step(30);
    assert.deepEqual(s.snapshot(c.t).ball, { ...at, vx: 0, vy: 0 }, 'girdi yok → hareket yok');
    c.input('X', 1);
    c.step(10);
    assert.deepEqual(s.snapshot(c.t).ball.x, at.x, 'yalnız X yetmez');
    // Y yeni bağlantıdan 0'dan başlayabilir (sıra kaydı sıfırlandı); X'in sıra kaydı korunur.
    assert.equal(s.receiveInput('Y', 'r1', 0, 0, c.t), 'accepted');
    assert.throws(() => s.receiveInput('X', 'r1', 0, 1, c.t), (e: unknown) => e instanceof GameError && e.code === 'STALE_INPUT');
    c.input('X', 1);
    c.step(10);
    assert.ok(s.snapshot(c.t).ball.x > at.x, 'iki yeni girdiyle hareket');
  });

  test('geri sayım donar ve kaldığı yerden sürer', () => {
    const s = new GameSession('ABC234');
    s.setReady('X', true);
    s.setReady('Y', true);
    s.start(level('level-01'), 'r1');
    const c = new Clock(s);
    c.step(60);
    s.pause('X');
    c.step(500);
    const frozen = s.snapshot(c.t);
    assert.equal(frozen.phase, 'countdown');
    assert.equal(frozen.tick, 60);
    assert.equal(frozen.countdownRemainingMs, 120 * STEP);
    s.resume('X');
    c.step(119);
    assert.equal(s.phase, 'countdown');
    c.step(1);
    assert.equal(s.phase, 'playing');
    assert.equal(s.snapshot(c.t).tick, 180);
  });

  test('iki oyuncu da koptuğunda biri dönünce duraklama sürer', () => {
    const { s, c } = playing();
    s.pause('X');
    s.pause('Y');
    assert.equal(s.resume('X'), false);
    assert.equal(s.isPaused, true);
    assert.equal(s.resume('Y'), true);
    assert.equal(s.isPaused, false);
    void c;
  });

  test('bitmiş turda duraklama sonucu ve konumu değiştirmez', () => {
    const s = new GameSession('ABC234');
    s.setReady('X', true);
    s.setReady('Y', true);
    s.start(level('level-01'), 'r1');
    const c = new Clock(s);
    c.step(180);
    const { inputs } = fixtureInputs('level-01.solution.json');
    for (const { x, y } of inputs) {
      c.input('X', x);
      c.input('Y', y);
      c.step();
    }
    assert.equal(s.phase, 'won');
    const before = s.snapshot(c.t);
    assert.equal(s.pause('Y'), false);
    assert.equal(s.isPaused, false);
    const after = s.snapshot(c.t);
    assert.deepEqual([after.phase, after.result, after.ball], [before.phase, before.result, before.ball]);
    assert.equal(s.resume('Y'), false);
    assert.deepEqual(s.result, before.result);
  });

  test('lobiye dönüş duraklama kaydını temizler', () => {
    const { s } = playing();
    s.pause('Y');
    assert.equal(s.abort(), 'r1');
    assert.equal(s.isPaused, false);
    assert.deepEqual(s.offlineRoles, []);
  });
});
