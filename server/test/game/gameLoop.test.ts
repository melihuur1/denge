// Merkezi oyun döngüsü — sahte monoton saat ve elle tick (Aşama 3.2).

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { GameLoop, type GameLoopListener } from '../../src/game/gameLoop.js';
import { GameSession, type GameResult, type GameSnapshot } from '../../src/game/gameSession.js';
import { LevelCatalog } from '../../src/levels/levelCatalog.js';
import type { LevelDefinition } from '../../src/levels/types.js';
import { createLcg } from '../physics/lcg.js';
import { fixtureInputs } from './fixtureInputs.js';

const STEP = 1000 / 60;
const catalog = LevelCatalog.loadBuiltIn();

interface Recorded {
  readonly kind: 'snapshot' | 'finished';
  readonly session: GameSession;
  readonly snapshot: GameSnapshot;
  readonly result?: GameResult;
}

function setup(countdownSteps = 100_000): { clock: { now: number }; loop: GameLoop; events: Recorded[]; session: () => GameSession } {
  const clock = { now: 1000 };
  const events: Recorded[] = [];
  const listener: GameLoopListener = {
    snapshot: (session, snapshot) => events.push({ kind: 'snapshot', session, snapshot }),
    finished: (session, snapshot, result) => events.push({ kind: 'finished', session, snapshot, result }),
  };
  const loop = new GameLoop({ clock: () => clock.now, listener, useTimer: false });
  let n = 0;
  const session = (): GameSession => {
    const s = new GameSession(`ROOM${String.fromCharCode(65 + n++)}A`.slice(0, 6), { stepMs: STEP, countdownSteps, inputTimeoutMs: 300 });
    s.setReady('X', true);
    s.setReady('Y', true);
    s.start(catalog.get('level-01') as LevelDefinition, `round-${n}`);
    return s;
  };
  return { clock, loop, events, session };
}

describe('sabit 60 Hz fizik adımı', () => {
  test('düzenli tiklerle 1 sn = 60 adım', () => {
    const { clock, loop, session } = setup();
    loop.add(session());
    for (let i = 0; i < 60; i++) {
      clock.now += STEP;
      loop.tick();
    }
    assert.equal(loop.stats.steps, 60);
    assert.equal(loop.stats.droppedMs, 0);
  });

  test('değişken zamanlama: düzensiz aralıklar toplamı kadar adım (setInterval kusursuz varsayılmaz)', () => {
    const { clock, loop, session } = setup();
    loop.add(session());
    const next = createLcg(11);
    let elapsed = 0;
    while (elapsed < 1000) {
      const delta = Math.min(1000 - elapsed, 1 + ((next() + 2) / 4) * 39); // 1–40 ms
      elapsed += delta;
      clock.now += delta;
      loop.tick();
    }
    assert.equal(loop.stats.steps, 60, '1000 ms / 16,67 ms');
    assert.equal(loop.stats.droppedMs, 0);
    assert.ok(loop.stats.ticks > 40);
  });

  test('uzun gecikme: turda en fazla 5 adım, fazla zaman borcu atılır ve ölçülür', () => {
    const { clock, loop, session } = setup();
    loop.add(session());
    clock.now += 1000; // 60 adımlık gecikme
    loop.tick();
    assert.equal(loop.stats.steps, 5);
    assert.ok(Math.abs(loop.stats.droppedMs - (1000 - 5 * STEP)) < 1e-6);
    assert.equal(loop.stats.maxStepsInTick, 5);
    clock.now += STEP;
    loop.tick();
    assert.equal(loop.stats.steps, 6, 'sonraki normal tur tek adım: sonsuz yakalama yok');
  });

  test('saat geri gitmez varsayılır: negatif fark adım üretmez', () => {
    const { clock, loop, session } = setup();
    loop.add(session());
    clock.now -= 500;
    loop.tick();
    assert.equal(loop.stats.steps, 0);
  });
});

describe('snapshot yayın politikası', () => {
  test('8 ms tiklerle 1 sn: oturum başına ~30 snapshot', () => {
    const { clock, loop, events, session } = setup();
    const s = session();
    loop.add(s);
    for (let i = 0; i < 125; i++) {
      clock.now += 8;
      loop.tick();
    }
    const snaps = events.filter((e) => e.kind === 'snapshot');
    assert.ok(snaps.length >= 29 && snaps.length <= 30, `snapshot sayısı ${snaps.length}`);
    assert.deepEqual(snaps.map((e) => e.snapshot.seq), snaps.map((_, i) => i + 1), 'sıra numarası monoton artar');
  });

  test('gecikmeden sonra birikmiş eski snapshotlar gönderilmez; tek güncel snapshot', () => {
    const { clock, loop, events, session } = setup();
    loop.add(session());
    clock.now += 40;
    loop.tick();
    const before = events.length;
    clock.now += 500; // 15 snapshot aralığı
    loop.tick();
    assert.equal(events.length - before, 1);
    clock.now += 10;
    loop.tick();
    assert.equal(events.length - before, 1, 'hemen ardından yeniden gönderilmez');
  });

  test('geri sayım bitince anında snapshot (aynı turda çift snapshot yok)', () => {
    const { clock, loop, events, session } = setup(3);
    loop.add(session());
    for (let i = 0; i < 3; i++) {
      clock.now += STEP;
      loop.tick();
    }
    const last = events.at(-1);
    assert.equal(last?.snapshot.phase, 'playing');
    const inLastTick = events.filter((e) => e.snapshot.tick === 3);
    assert.equal(inLastTick.length, 1);
  });

  test('sonuç: son snapshot ve sonuç bir kez; biten oturum döngüden çıkar ve snapshot üretmez', () => {
    const { clock, loop, events, session } = setup(1);
    const s = session();
    loop.add(s);
    clock.now += STEP;
    loop.tick();
    assert.equal(s.phase, 'playing');
    const fx = fixtureInputs('level-01.solution.json');
    let seq = 0;
    for (const { x, y } of fx.inputs) {
      s.receiveInput('X', s.roundId as string, seq, x, clock.now);
      s.receiveInput('Y', s.roundId as string, seq++, y, clock.now);
      clock.now += STEP;
      loop.tick();
    }
    const finished = events.filter((e) => e.kind === 'finished');
    assert.equal(finished.length, 1);
    assert.equal(finished[0]?.result?.status, 'won');
    assert.equal(finished[0]?.snapshot.phase, 'won');
    assert.equal(loop.activeCount, 0);
    const count = events.length;
    for (let i = 0; i < 60; i++) {
      clock.now += STEP;
      loop.tick();
    }
    assert.equal(events.length, count);
  });
});

describe('oturumlar ve zamanlayıcı', () => {
  test('iki oturum aynı döngüde bağımsız ilerler', () => {
    const { clock, loop, session } = setup(1);
    const a = session();
    const b = session();
    loop.add(a);
    loop.add(b);
    clock.now += STEP;
    loop.tick();
    let seq = 0;
    for (let i = 0; i < 30; i++) {
      a.receiveInput('X', a.roundId as string, seq, 1, clock.now);
      a.receiveInput('Y', a.roundId as string, seq++, 0, clock.now);
      clock.now += STEP;
      loop.tick();
    }
    const spawn = (catalog.get('level-01') as LevelDefinition).spawn;
    assert.ok(a.snapshot(clock.now).ball.x > spawn.x);
    assert.deepEqual(b.snapshot(clock.now).ball, { x: spawn.x, y: spawn.y, vx: 0, vy: 0 });
  });

  test('zamanlayıcı yalnızca aktif oturum varken çalışır; stop temizler', () => {
    const clock = { now: 0 };
    const loop = new GameLoop({ clock: () => clock.now, listener: { snapshot() {}, finished() {} } });
    assert.equal(loop.timerRunning, false);
    const s = new GameSession('ABCDEF');
    s.setReady('X', true);
    s.setReady('Y', true);
    s.start(catalog.get('level-01') as LevelDefinition, 'r');
    loop.add(s);
    assert.equal(loop.timerRunning, true);
    loop.remove(s);
    assert.equal(loop.timerRunning, false);
    loop.add(s);
    loop.stop();
    assert.equal(loop.timerRunning, false);
    assert.equal(loop.activeCount, 0);
  });

  test('aktif oturum yokken tick hiçbir şey yapmaz', () => {
    const { clock, loop } = setup();
    clock.now += 1000;
    loop.tick();
    assert.deepEqual(loop.stats, { ticks: 0, steps: 0, droppedMs: 0, periodicSnapshotRounds: 0, maxStepsInTick: 0 });
  });
});
