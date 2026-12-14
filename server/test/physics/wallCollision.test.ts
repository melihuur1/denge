// İç duvarlar ve daire–dikdörtgen çarpışması (Aşama 2.1).
//
// Beklentiler üretim kodundaki geometri yardımcılarından bağımsızdır:
// - `penetration` bu dosyada ayrıca yazılmış en yakın nokta hesabıdır.
// - Temas koordinatları elle hesaplanmış sabitlerdir (ör. 220 − 16 = 204).
// - Teğetsel hareket, Dart ile birebir doğrulanmış duvarsız kod yoluyla
//   (referans simülasyon) karşılaştırılır.

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { BallSimulation, NEUTRAL_CONTROL } from '../../src/physics/ballSimulation.js';
import { resolveContacts } from '../../src/physics/collision.js';
import type { BallPhysicsConfig, BallState, ControlInput, WallRect } from '../../src/physics/types.js';
import { DART_REFERENCE } from './dartReference.js';
import { createLcg } from './lcg.js';

const R = 16;
const dt = 1 / 60;
const damping = Math.exp(-2.8 * dt);
/** Bağımsız örtüşme kontrolü toleransı (birim). Üretimdeki tolerans 1e-9'dur. */
const PEN_TOL = 1e-8;
const FAST: Partial<BallPhysicsConfig> = { friction: 0, maxAcceleration: 200000, maxSpeed: 3000 };

/** Topun duvara girme derinliği (pozitifse örtüşme). Üretim kodundan bağımsız hesap. */
function penetration(s: BallState, w: WallRect): number {
  const nearestX = s.x < w.x ? w.x : s.x > w.x + w.width ? w.x + w.width : s.x;
  const nearestY = s.y < w.y ? w.y : s.y > w.y + w.height ? w.y + w.height : s.y;
  return R - Math.hypot(s.x - nearestX, s.y - nearestY);
}

function assertSafe(s: BallState, walls: readonly WallRect[], label: string, maxSpeed = 260): void {
  for (const v of [s.x, s.y, s.vx, s.vy]) assert.ok(Number.isFinite(v), `${label}: sonlu değil`);
  assert.ok(s.x >= 16 && s.x <= 304 && s.y >= 16 && s.y <= 304, `${label}: alan dışında (${s.x}, ${s.y})`);
  assert.ok(Math.hypot(s.vx, s.vy) <= maxSpeed + 1e-9, `${label}: hız sınırı aşıldı`);
  walls.forEach((w, i) => {
    const p = penetration(s, w);
    assert.ok(p <= PEN_TOL, `${label}: walls[${i}] içine ${p} birim girildi (${s.x}, ${s.y})`);
  });
}

function run(sim: BallSimulation, input: ControlInput | null, steps: number): void {
  for (let i = 0; i < steps; i++) sim.step(input);
}

function closeTo(actual: number, expected: number, tolerance: number, label: string): void {
  assert.ok(Math.abs(actual - expected) <= tolerance, `${label}: beklenen ${expected}, gerçek ${actual}`);
}

describe('dört yönden duvara çarpma', () => {
  const cases: ReadonlyArray<{
    name: string;
    input: ControlInput;
    wall: WallRect;
    axis: 'x' | 'y';
    contact: number;
    sign: 1 | -1;
  }> = [
    { name: 'sağdaki dikey duvar', input: { x: 1, y: 0 }, wall: { x: 220, y: 100, width: 10, height: 120 }, axis: 'x', contact: 204, sign: 1 },
    { name: 'soldaki dikey duvar', input: { x: -1, y: 0 }, wall: { x: 90, y: 100, width: 10, height: 120 }, axis: 'x', contact: 116, sign: -1 },
    { name: 'alttaki yatay duvar', input: { x: 0, y: 1 }, wall: { x: 100, y: 220, width: 120, height: 10 }, axis: 'y', contact: 204, sign: 1 },
    { name: 'üstteki yatay duvar', input: { x: 0, y: -1 }, wall: { x: 100, y: 90, width: 120, height: 10 }, axis: 'y', contact: 116, sign: -1 },
  ];
  for (const c of cases) {
    test(`${c.name}: top yüzeyde durur, içine girmez, sekmez`, () => {
      const sim = new BallSimulation({}, [c.wall]);
      const ref = new BallSimulation();
      const other = c.axis === 'x' ? 'y' : 'x';
      const vAxis = c.axis === 'x' ? 'vx' : 'vy';
      const vOther = c.axis === 'x' ? 'vy' : 'vx';
      let touched = false;
      for (let i = 0; i < 180; i++) {
        sim.step(c.input);
        ref.step(c.input);
        const s = sim.getState();
        const r = ref.getState();
        assertSafe(s, [c.wall], `adım ${i}`);
        assert.ok(c.sign * (s[c.axis] - c.contact) <= 0, `adım ${i}: temas çizgisi aşıldı (${s[c.axis]})`);
        assert.ok(c.sign * s[vAxis] >= 0, `adım ${i}: sekme (hız duvardan uzağa döndü)`);
        assert.equal(s[other], 160);
        assert.equal(s[vOther], 0);
        if (c.sign * (r[c.axis] - c.contact) < 0) {
          assert.deepEqual(s, r, `adım ${i}: temastan önce serbest hareketle aynı olmalı`);
        } else {
          touched = true;
        }
      }
      assert.ok(touched);
      const expected = c.axis === 'x'
        ? { x: c.contact, y: 160, vx: 0, vy: 0 }
        : { x: 160, y: c.contact, vx: 0, vy: 0 };
      assert.deepEqual(sim.getState(), expected);
      assert.equal(sim.collisionFallbacks, 0);
    });
  }
});

test('duvara dik ve uzun süreli itmede top yüzeyde sabit kalır (10.000 adım)', () => {
  const wall = { x: 220, y: 100, width: 10, height: 120 };
  const sim = new BallSimulation({}, [wall]);
  let contactSteps = 0;
  for (let i = 0; i < 10_000; i++) {
    sim.step({ x: 1, y: 0 });
    const s = sim.getState();
    if (s.x === 204) {
      contactSteps++;
      assert.deepEqual(s, { x: 204, y: 160, vx: 0, vy: 0 }, `adım ${i}`);
    } else {
      assert.ok(s.x < 204, `adım ${i}: ${s.x}`);
    }
  }
  assert.ok(contactSteps > 9_900);
  assert.equal(sim.collisionFallbacks, 0);
});

test('duvar boyunca kayma: normal hız kalkar, teğetsel hareket serbest hareketteki gibi sürer', () => {
  const wall = { x: 20, y: 220, width: 280, height: 10 };
  const sim = new BallSimulation({}, [wall]);
  const ref = new BallSimulation(); // aynı girdilerle dış alt sınıra yaslanır; x ekseni bağımsızdır
  for (let i = 0; i < 120; i++) {
    sim.step({ x: 0, y: 1 });
    ref.step({ x: 0, y: 1 });
  }
  assert.deepEqual(sim.getState(), { x: 160, y: 204, vx: 0, vy: 0 });

  for (let i = 0; i < 60; i++) {
    sim.step({ x: 0.6, y: 0.8 });
    ref.step({ x: 0.6, y: 0.8 });
    const s = sim.getState();
    const r = ref.getState();
    assertSafe(s, [wall], `kayma adımı ${i}`);
    assert.equal(s.y, 204);
    assert.equal(s.vy, 0);
    closeTo(s.x, r.x, 1e-9, `adım ${i} x`);
    closeTo(s.vx, r.vx, 1e-9, `adım ${i} vx`);
  }
  assert.ok(sim.getState().x > 230 && sim.getState().vx > 100);
  assert.equal(sim.collisionFallbacks, 0);
});

test('duvara çapraz yaklaşma: dik bileşen durur, duvara paralel bileşen korunur', () => {
  const wall = { x: 220, y: 20, width: 10, height: 280 };
  const sim = new BallSimulation({}, [wall]);
  const ref = new BallSimulation();
  for (let i = 0; i < 60; i++) {
    sim.step({ x: 1, y: 1 });
    ref.step({ x: 1, y: 1 });
    const s = sim.getState();
    const r = ref.getState();
    assertSafe(s, [wall], `adım ${i}`);
    assert.ok(s.x <= 204);
    closeTo(s.y, r.y, 1e-9, `adım ${i} y`);
    closeTo(s.vy, r.vy, 1e-9, `adım ${i} vy`);
    if (r.x < 204) assert.deepEqual(s, r);
    else assert.equal(s.vx, 0);
  }
  const s = sim.getState();
  assert.equal(s.x, 204);
  assert.ok(s.vy > 100 && s.y < 284);
});

describe('dışbükey duvar köşesi', () => {
  test('köşeye tam çapraz çarpma: top köşeden tam yarıçap uzaklıkta durur', () => {
    const wall = { x: 200, y: 200, width: 60, height: 60 };
    const sim = new BallSimulation({}, [wall]);
    for (let i = 0; i < 120; i++) {
      sim.step({ x: 1, y: 1 });
      const s = sim.getState();
      assertSafe(s, [wall], `adım ${i}`);
      assert.equal(s.x, s.y, 'simetri korunur');
    }
    const s = sim.getState();
    const expected = 200 - 16 / Math.SQRT2; // 188,686…
    closeTo(s.x, expected, 1e-9, 'x');
    closeTo(Math.hypot(s.x - 200, s.y - 200), 16, 1e-9, 'köşe uzaklığı');
    assert.ok(Math.hypot(s.vx, s.vy) < 1e-9);
  });

  test('köşeye sıyırarak çarpma: top takılmadan köşenin üzerinden geçer', () => {
    const wall = { x: 200, y: 170, width: 60, height: 60 }; // üst kenar y=170; top y=160'tan ilerler
    const sim = new BallSimulation({}, [wall]);
    let contacted = false;
    for (let i = 0; i < 240; i++) {
      sim.step({ x: 1, y: 0 });
      const s = sim.getState();
      assertSafe(s, [wall], `adım ${i}`);
      if (penetration(s, wall) > -1e-9) contacted = true;
      if (s.x >= 200 && s.x <= 260) assert.ok(s.y <= 154 + 1e-9, `adım ${i}: üst yüzeyin altına indi`);
    }
    assert.ok(contacted, 'köşeye temas olmalı');
    assert.equal(sim.getState().x, 304, 'dış duvara kadar ilerler');
    assert.equal(sim.collisionFallbacks, 0);
  });
});

test('iki duvara aynı anda temas (bitişik L iç köşesi)', () => {
  const walls = [
    { x: 220, y: 100, width: 10, height: 120 },
    { x: 100, y: 220, width: 130, height: 10 }, // dikey duvarın altına kenarla temas eder
  ];
  const sim = new BallSimulation({}, walls);
  for (let i = 0; i < 300; i++) {
    sim.step({ x: 1, y: 1 });
    const s = sim.getState();
    assertSafe(s, walls, `adım ${i}`);
    assert.ok(s.x <= 204 && s.y <= 204);
  }
  assert.deepEqual(sim.getState(), { x: 204, y: 204, vx: 0, vy: 0 });
  assert.equal(sim.collisionFallbacks, 0);
});

describe('birbirine bitişik duvarlar (eklem)', () => {
  const cases: ReadonlyArray<[string, number, ControlInput]> = [
    ['sola kayarken x=140 eklemini geçer', 140, { x: -0.6, y: 0.8 }],
    ['sağa kayarken x=180 eklemini geçer', 180, { x: 0.6, y: 0.8 }],
  ];
  for (const [name, seam, input] of cases) {
    test(`${name}; eklemde takılma veya sıçrama olmaz`, () => {
      const walls = [
        { x: 20, y: 220, width: seam - 20, height: 10 },
        { x: seam, y: 220, width: 300 - seam, height: 10 },
      ];
      const sim = new BallSimulation({}, walls);
      const ref = new BallSimulation();
      run(sim, { x: 0, y: 1 }, 120);
      run(ref, { x: 0, y: 1 }, 120);
      for (let i = 0; i < 60; i++) {
        sim.step(input);
        ref.step(input);
        const s = sim.getState();
        const r = ref.getState();
        assertSafe(s, walls, `adım ${i}`);
        assert.equal(s.y, 204, `adım ${i}: yüzeyden ayrıldı veya içine girdi`);
        assert.equal(s.vy, 0);
        closeTo(s.x, r.x, 1e-9, `adım ${i} x`);
        closeTo(s.vx, r.vx, 1e-9, `adım ${i} vx`);
      }
      const end = sim.getState();
      assert.ok(Math.abs(end.x - seam) > 20, 'eklem geçildi');
      assert.equal(sim.collisionFallbacks, 0);
    });
  }

  test('duvarların listedeki sırası sonucu değiştirmez', () => {
    const a = { x: 20, y: 220, width: 160, height: 10 };
    const b = { x: 180, y: 220, width: 120, height: 10 };
    const s1 = new BallSimulation({}, [a, b]);
    const s2 = new BallSimulation({}, [b, a]);
    for (const sim of [s1, s2]) {
      run(sim, { x: 0, y: 1 }, 120);
      run(sim, { x: 0.6, y: 0.8 }, 60);
      run(sim, { x: -0.6, y: 0.8 }, 90);
    }
    assert.deepEqual(s1.getState(), s2.getState());
  });
});

describe('dış sınır ile iç duvarın birleştiği bölge', () => {
  test('sağ dış sınır boyunca aşağı kayan top, sınıra dayanan duvarın üstünde durur', () => {
    const walls = [{ x: 240, y: 220, width: 80, height: 10 }];
    const sim = new BallSimulation({}, walls);
    run(sim, { x: 1, y: 0 }, 120);
    assert.deepEqual(sim.getState(), { x: 304, y: 160, vx: 0, vy: 0 });
    for (let i = 0; i < 300; i++) {
      sim.step({ x: 0.3, y: 1 }); // hem dış sınıra hem duvara doğru
      const s = sim.getState();
      assertSafe(s, walls, `adım ${i}`);
      assert.equal(s.x, 304);
      assert.ok(s.y <= 204);
    }
    assert.deepEqual(sim.getState(), { x: 304, y: 204, vx: 0, vy: 0 });
    assert.equal(sim.collisionFallbacks, 0);
  });

  test('çapraz giden top duvarın ucuna çarpar, uç yüz boyunca kayıp altından geçer', () => {
    const walls = [{ x: 240, y: 220, width: 80, height: 10 }];
    const sim = new BallSimulation({}, walls);
    for (let i = 0; i < 400; i++) {
      sim.step({ x: 1, y: 1 });
      assertSafe(sim.getState(), walls, `adım ${i}`);
    }
    // Duvarın altında 90 birimlik boşluk var (çap 32): top sağ alt köşeye ulaşır.
    assert.deepEqual(sim.getState(), { x: 304, y: 304, vx: 0, vy: 0 });
    assert.equal(sim.collisionFallbacks, 0);
  });

  test('alt dış sınır boyunca kayan top, alt sınıra dayanan duvarda durur', () => {
    const walls = [{ x: 220, y: 280, width: 10, height: 40 }];
    const sim = new BallSimulation({}, walls);
    run(sim, { x: 0, y: 1 }, 120);
    assert.deepEqual(sim.getState(), { x: 160, y: 304, vx: 0, vy: 0 });
    for (let i = 0; i < 200; i++) {
      sim.step({ x: 1, y: 1 });
      const s = sim.getState();
      assertSafe(s, walls, `adım ${i}`);
      assert.equal(s.y, 304);
    }
    assert.deepEqual(sim.getState(), { x: 204, y: 304, vx: 0, vy: 0 });
    assert.equal(sim.collisionFallbacks, 0);
  });
});

describe('koridorlar', () => {
  const corridor = (gap: number): WallRect[] => {
    const top = 160 - gap / 2;
    const bottom = 160 + gap / 2;
    return [
      { x: 200, y: 100, width: 100, height: top - 100 },
      { x: 200, y: bottom, width: 100, height: 220 - bottom },
    ];
  };

  for (const gap of [40, 32]) {
    test(`${gap} birimlik koridordan (çap 32) top geçer; duvarlar hareketi bozmaz`, () => {
      const walls = corridor(gap);
      const sim = new BallSimulation({}, walls);
      const ref = new BallSimulation();
      for (let i = 0; i < 180; i++) {
        sim.step({ x: 1, y: 0 });
        ref.step({ x: 1, y: 0 });
        assertSafe(sim.getState(), walls, `adım ${i}`);
        assert.deepEqual(sim.getState(), ref.getState(), `adım ${i}`);
      }
      assert.deepEqual(sim.getState(), { x: 304, y: 160, vx: 0, vy: 0 });
    });
  }

  test('çaptan dar (30 birim) koridora top giremez ve girişte güvenle durur', () => {
    const walls = corridor(30); // köşeler (200, 145) ve (200, 175)
    const sim = new BallSimulation({}, walls);
    const xLimit = 200 - Math.sqrt(16 * 16 - 15 * 15); // iki köşeye de ≥16 uzaklıkta en ileri nokta
    for (let i = 0; i < 300; i++) {
      sim.step({ x: 1, y: 0 });
      const s = sim.getState();
      assertSafe(s, walls, `adım ${i}`);
      assert.ok(s.x <= xLimit + 1e-9, `adım ${i}: koridor girişi aşıldı (${s.x})`);
    }
    const s = sim.getState();
    assert.ok(s.x > xLimit - 0.5, `girişe kadar ilerler (${s.x})`);
    assert.deepEqual({ vx: s.vx, vy: s.vy }, { vx: 0, vy: 0 });
    // Kama içinde ardışık düzeltmeler yakınsamadığı için güvenli duruş devreye girer.
    assert.ok(sim.collisionFallbacks > 0);
  });

  test('dar koridora rastgele açılarla zorlama: top hiçbir adımda koridora girmez', () => {
    const walls = corridor(30);
    const sim = new BallSimulation({}, walls);
    const next = createLcg(4242);
    for (let i = 0; i < 3000; i++) {
      const u = (next() + 2) / 4; // 0…1
      const v = next() / 4; // −0,5…+0,5
      sim.step({ x: 0.5 + 0.5 * u, y: v });
      const s = sim.getState();
      assertSafe(s, walls, `adım ${i}`);
      const inCorridorBand = s.y > 129 && s.y < 191;
      assert.ok(!(inCorridorBand && s.x > 200 - Math.sqrt(31) + 1e-9), `adım ${i}: koridora girdi (${s.x}, ${s.y})`);
    }
  });
});

describe('ince duvar ve tunneling', () => {
  const thin = { x: 250, y: 40, width: 0.5, height: 240 };

  test('varsayılan ayarlarla en yüksek hızda (260) ince duvara yaklaşma', () => {
    const sim = new BallSimulation({ friction: 0 }, [thin]);
    let maxSpeedBeforeContact = 0;
    for (let i = 0; i < 120; i++) {
      sim.step({ x: 1, y: 0 });
      const s = sim.getState();
      assertSafe(s, [thin], `adım ${i}`);
      assert.ok(s.x <= 234, `adım ${i}: ${s.x}`);
      if (s.x < 234) maxSpeedBeforeContact = Math.max(maxSpeedBeforeContact, s.vx);
    }
    closeTo(maxSpeedBeforeContact, 260, 1e-9, 'temastan önce en yüksek hız');
    assert.deepEqual(sim.getState(), { x: 234, y: 160, vx: 0, vy: 0 });
  });

  const fastCases: ReadonlyArray<[string, WallRect, ControlInput, 'x' | 'y', number, number]> = [
    ['dikey ince duvar, soldan', thin, { x: 1, y: 0 }, 'x', 234, 1],
    ['dikey ince duvar, sağdan', { x: 70, y: 40, width: 0.5, height: 240 }, { x: -1, y: 0 }, 'x', 86.5, -1],
    ['yatay ince duvar, yukarıdan', { x: 40, y: 250, width: 240, height: 0.5 }, { x: 0, y: 1 }, 'y', 234, 1],
  ];
  for (const [name, wall, input, axis, contact, sign] of fastCases) {
    test(`adım başına 50 birim yolda (> 2r + kalınlık) ${name}: karşı tarafa geçilmez`, () => {
      const sim = new BallSimulation(FAST, [wall]);
      let maxTravel = 0;
      let prev = sim.getState()[axis];
      for (let i = 0; i < 20; i++) {
        sim.step(input);
        const s = sim.getState();
        assertSafe(s, [wall], `adım ${i}`, 3000);
        assert.ok(sign * (s[axis] - contact) <= 0, `adım ${i}: duvar geçildi (${s[axis]})`);
        maxTravel = Math.max(maxTravel, Math.abs(s[axis] - prev));
        prev = s[axis];
      }
      // Tek bir ayrık kontrolün duvarı atlayabileceği hız gerçekten kullanıldı.
      assert.ok(maxTravel >= 2 * R + 0.5, `adım başına yol ${maxTravel}`);
      assert.equal(sim.getState()[axis], contact);
    });
  }

  test('yüksek hızda ince duvarın ucuna çapraz yaklaşma: örtüşme yok', () => {
    const wall = { x: 250, y: 60, width: 0.5, height: 100 };
    const sim = new BallSimulation(FAST, [wall]);
    for (let i = 0; i < 120; i++) {
      sim.step({ x: 1, y: i < 60 ? 0.35 : -0.35 });
      assertSafe(sim.getState(), [wall], `adım ${i}`, 3000);
    }
  });

  test('alt adım sınırını aşacak hız, duvarlı yapılandırmada reddedilir', () => {
    const tooFast = { friction: 0, maxSpeed: 10000 }; // adım başına 166,7 > 16 × 8
    assert.throws(() => new BallSimulation(tooFast, [thin]), RangeError);
    assert.doesNotThrow(() => new BallSimulation(tooFast));
  });
});

describe('duvardan uzaklaşma', () => {
  test('duvara yaslanmış top, ters girdide ilk adımdan itibaren serbestçe uzaklaşır', () => {
    const wall = { x: 220, y: 100, width: 10, height: 120 };
    const sim = new BallSimulation({}, [wall]);
    run(sim, { x: 1, y: 0 }, 120);
    assert.deepEqual(sim.getState(), { x: 204, y: 160, vx: 0, vy: 0 });

    sim.step({ x: -1, y: 0 });
    const expectedVx = -650 * dt * damping;
    assert.deepEqual(sim.getState(), { x: 204 + expectedVx * dt, y: 160, vx: expectedVx, vy: 0 });

    let prevX = sim.getState().x;
    for (let i = 0; i < 30; i++) {
      sim.step({ x: -1, y: 0 });
      const s = sim.getState();
      assert.ok(s.vx < 0 && s.x < prevX, `adım ${i}: yapışma`);
      prevX = s.x;
    }
    assert.ok(prevX < 204 - 20);
  });

  test('nötr girdide temas hâlindeki top kıpırdamaz', () => {
    const wall = { x: 220, y: 100, width: 10, height: 120 };
    const sim = new BallSimulation({}, [wall]);
    run(sim, { x: 1, y: 0 }, 120);
    for (let i = 0; i < 60; i++) {
      sim.step(NEUTRAL_CONTROL);
      assert.deepEqual(sim.getState(), { x: 204, y: 160, vx: 0, vy: 0 });
    }
  });

  test('zemin üzerinde kayan top, yukarı açılı girdide yüzeyden ayrılır', () => {
    const wall = { x: 20, y: 220, width: 280, height: 10 };
    const sim = new BallSimulation({}, [wall]);
    run(sim, { x: 0, y: 1 }, 120);
    run(sim, { x: 1, y: 0.3 }, 20);
    assert.equal(sim.getState().y, 204);
    let prevY = 204;
    for (let i = 0; i < 20; i++) {
      sim.step({ x: 0.6, y: -0.8 });
      const s = sim.getState();
      assert.ok(s.vy < 0 && s.y < prevY, `adım ${i}: yüzeye yapıştı`);
      prevY = s.y;
    }
  });
});

test('reset sonrası top geçerli başlangıç konumundadır ve aynı dizi aynı sonucu verir', () => {
  const walls = [
    { x: 220, y: 100, width: 10, height: 120 },
    { x: 100, y: 220, width: 130, height: 10 },
  ];
  const sim = new BallSimulation({}, walls);
  run(sim, { x: 1, y: 1 }, 200);
  assert.deepEqual(sim.getState(), { x: 204, y: 204, vx: 0, vy: 0 });
  sim.reset();
  assert.deepEqual(sim.getState(), { x: 160, y: 160, vx: 0, vy: 0 });
  assert.deepEqual(sim.walls, walls);

  const fresh = new BallSimulation({}, walls);
  const n1 = createLcg(31);
  const n2 = createLcg(31);
  for (let i = 0; i < 2000; i++) {
    sim.step({ x: n1(), y: n1() });
    fresh.step({ x: n2(), y: n2() });
  }
  assert.deepEqual(sim.getState(), fresh.getState());
});

describe('duvar doğrulaması', () => {
  const ok = { x: 20, y: 20, width: 40, height: 10 };
  const rejected: ReadonlyArray<[string, unknown, typeof TypeError | typeof RangeError, RegExp]> = [
    ['dizi olmayan değer', { 0: ok }, TypeError, /walls bir dizi olmalı/],
    ['null eleman', [null], TypeError, /walls\[0\] bir nesne olmalı/],
    ['sayı eleman', [5], TypeError, /walls\[0\] bir nesne olmalı/],
    ['boşluklu dizi', [, ok], TypeError, /walls\[0\] bir nesne olmalı/],
    ['eksik alan', [{ x: 1, y: 1, width: 5 }], TypeError, /walls\[0\]\.height bir sayı olmalı/],
    ['metin değer', [{ ...ok, x: '10' }], TypeError, /walls\[0\]\.x bir sayı olmalı/],
    ['NaN', [{ ...ok, y: Number.NaN }], RangeError, /walls\[0\]\.y sonlu olmalı/],
    ['Infinity', [{ ...ok, width: Number.POSITIVE_INFINITY }], RangeError, /walls\[0\]\.width sonlu olmalı/],
    ['sıfır genişlik', [{ ...ok, width: 0 }], RangeError, /pozitif olmalı/],
    ['negatif yükseklik', [{ ...ok, height: -5 }], RangeError, /pozitif olmalı/],
    ['sol dış sınır taşması', [{ ...ok, x: -1 }], RangeError, /oyun alanının \(0…320\) dışına taşıyor/],
    ['sağ dış sınır taşması', [{ x: 300, y: 20, width: 21, height: 10 }], RangeError, /dışına taşıyor/],
    ['alt dış sınır taşması', [{ x: 20, y: 300, width: 10, height: 20.5 }], RangeError, /dışına taşıyor/],
    ['başlangıç konumunu içeren duvar', [{ x: 150, y: 150, width: 20, height: 20 }], RangeError, /başlangıç konumuyla örtüşüyor/],
    ['topun yarıçapı içindeki duvar', [{ x: 170, y: 100, width: 10, height: 100 }], RangeError, /başlangıç konumuyla örtüşüyor/],
    ['kısmi örtüşen duvarlar', [{ x: 20, y: 20, width: 50, height: 50 }, { x: 60, y: 60, width: 50, height: 50 }], RangeError, /walls\[1\] ve walls\[0\] örtüşüyor/],
    ['aynı duvar iki kez', [ok, ok], RangeError, /walls\[1\] ve walls\[0\] örtüşüyor/],
    ['içerilen duvar', [{ x: 20, y: 20, width: 100, height: 40 }, { x: 30, y: 30, width: 10, height: 10 }], RangeError, /örtüşüyor/],
    ['ikinci elemanda hata', [ok, { ...ok, x: 100, height: Number.NaN }], RangeError, /walls\[1\]\.height sonlu olmalı/],
  ];
  for (const [name, walls, errorType, message] of rejected) {
    test(`reddedilir: ${name}`, () => {
      assert.throws(() => new BallSimulation({}, walls as readonly WallRect[]), (error: unknown) => {
        assert.ok(error instanceof errorType, `hata türü: ${String(error)}`);
        assert.match((error as Error).message, message);
        return true;
      });
    });
  }

  test('kabul edilir: boş liste, kenar/köşe teması, dış sınıra ve başlangıç topuna tam temas', () => {
    const accepted: ReadonlyArray<readonly WallRect[]> = [
      [],
      [{ x: 20, y: 20, width: 50, height: 10 }, { x: 70, y: 20, width: 50, height: 10 }],
      [{ x: 20, y: 20, width: 50, height: 50 }, { x: 70, y: 70, width: 20, height: 20 }],
      [{ x: 0, y: 0, width: 320, height: 10 }, { x: 310, y: 10, width: 10, height: 310 }],
      [{ x: 176, y: 100, width: 10, height: 120 }], // sol yüzü başlangıç topuna tam 16 uzaklıkta
    ];
    for (const walls of accepted) {
      assert.doesNotThrow(() => new BallSimulation({}, walls), JSON.stringify(walls));
    }
    const touching = new BallSimulation({}, [{ x: 176, y: 100, width: 10, height: 120 }]);
    run(touching, { x: 1, y: 0 }, 30);
    assert.deepEqual(touching.getState(), { x: 160, y: 160, vx: 0, vy: 0 });
  });
});

test('verilen duvar listesi ve nesneleri sonradan değişse de simülasyon etkilenmez', () => {
  const original = { x: 220, y: 100, width: 10, height: 120 };
  const list: WallRect[] = [{ ...original }];
  const sim = new BallSimulation({}, list);
  const pristine = new BallSimulation({}, [{ ...original }]);

  (list[0]! as { x: number }).x = 100;
  list.push({ x: 20, y: 20, width: 10, height: 10 });

  assert.deepEqual(sim.walls, [original]);
  assert.ok(Object.isFrozen(sim.walls));
  const [first] = sim.walls;
  assert.ok(first && Object.isFrozen(first));
  assert.throws(() => (sim.walls as WallRect[]).push(original), TypeError);
  assert.throws(() => {
    (first as { x: number }).x = 0;
  }, TypeError);
  assert.deepEqual(Object.keys(sim), ['config'], 'iç alanlar dışarıdan görünmez');

  for (let i = 0; i < 120; i++) {
    sim.step({ x: 1, y: 0.2 });
    pristine.step({ x: 1, y: 0.2 });
  }
  assert.deepEqual(sim.getState(), pristine.getState());
});

const MAZE: readonly WallRect[] = [
  { x: 40, y: 40, width: 80, height: 12 },
  { x: 200, y: 40, width: 12, height: 90 },
  { x: 212, y: 118, width: 60, height: 12 }, // önceki duvara kenarla bitişik
  { x: 40, y: 200, width: 0.5, height: 100 }, // ince; alt dış sınırla arasında 20 birimlik dar kama
  { x: 260, y: 220, width: 60, height: 10 }, // sağ dış sınıra dayanır
  { x: 100, y: 250, width: 30, height: 30 },
];

test('duvarlarla aynı girdi dizisi birebir aynı sonucu verir', () => {
  const a = new BallSimulation({}, MAZE);
  const b = new BallSimulation({}, MAZE);
  const na = createLcg(2026);
  const nb = createLcg(2026);
  for (let i = 0; i < 5000; i++) {
    a.step({ x: na(), y: na() });
    b.step({ x: nb(), y: nb() });
    if (i % 500 === 0) assert.deepEqual(a.getState(), b.getState());
  }
  const sa = a.getState();
  const sb = b.getState();
  for (const key of ['x', 'y', 'vx', 'vy'] as const) assert.ok(Object.is(sa[key], sb[key]), key);
  assert.equal(a.collisionFallbacks, b.collisionFallbacks);
});

describe('uzun rastgele girdi dizisi', () => {
  const extremeInput = (i: number, next: () => number): ControlInput | null => {
    if (i % 7 === 0) return { x: Number.NaN, y: 1 };
    if (i % 11 === 0) return { x: 1e308, y: -1e308 };
    if (i % 17 === 0) return null;
    return { x: next(), y: next() };
  };

  test('varsayılan ayarlar, 100.000 adım: sonlu, alan içinde, duvarlara girmeden', (t) => {
    const sim = new BallSimulation({}, MAZE);
    const next = createLcg(77);
    for (let i = 0; i < 100_000; i++) {
      sim.step(extremeInput(i, next));
      assertSafe(sim.getState(), MAZE, `adım ${i}`);
    }
    t.diagnostic(`güvenli duruş sayısı: ${sim.collisionFallbacks}`);
  });

  test('alt adımlı yüksek hız (adım başına ≤ 50 birim), 30.000 adım', (t) => {
    const sim = new BallSimulation(FAST, MAZE);
    const next = createLcg(78);
    for (let i = 0; i < 30_000; i++) {
      sim.step(extremeInput(i, next));
      assertSafe(sim.getState(), MAZE, `adım ${i}`, 3000);
    }
    t.diagnostic(`güvenli duruş sayısı: ${sim.collisionFallbacks}`);
  });
});

describe('duvarsız fizik korunur', () => {
  test('boş duvar listesi ile duvarsız simülasyon birebir aynıdır', () => {
    const a = new BallSimulation({}, []);
    const b = new BallSimulation();
    const na = createLcg(5);
    const nb = createLcg(5);
    for (let i = 0; i < 3000; i++) {
      a.step({ x: na(), y: na() });
      b.step({ x: nb(), y: nb() });
    }
    const sa = a.getState();
    const sb = b.getState();
    for (const key of ['x', 'y', 'vx', 'vy'] as const) assert.ok(Object.is(sa[key], sb[key]), key);
  });

  test('temas edilmeyen bir duvar varken sonuç Dart referansıyla birebir aynıdır', () => {
    const scenario = DART_REFERENCE.find((s) => s.name === 'right60Half');
    assert.ok(scenario);
    const sim = new BallSimulation({}, [{ x: 0, y: 0, width: 10, height: 10 }]);
    const ref = new BallSimulation();
    for (let i = 0; i < 60; i++) {
      sim.step({ x: 0.5, y: 0 });
      ref.step({ x: 0.5, y: 0 });
      assert.deepEqual(sim.getState(), ref.getState());
    }
    assert.deepEqual({ ...sim.getState() }, { ...scenario.expected });
  });
});

describe('resolveContacts yardımcı fonksiyonu', () => {
  const wall = { x: 220, y: 100, width: 10, height: 120 };

  test('yüzey örtüşmesini temas noktasına taşır, yalnızca normal hızı kaldırır', () => {
    const body = { x: 205, y: 160, vx: 50, vy: 7 };
    assert.equal(resolveContacts(body, R, [wall], 16, 304), true);
    assert.deepEqual(body, { x: 204, y: 160, vx: 0, vy: 7 });
  });

  test('merkez duvarın içinde veya sınırındaysa güvenli değildir (false)', () => {
    assert.equal(resolveContacts({ x: 225, y: 160, vx: 5, vy: 0 }, R, [wall], 16, 304), false);
    assert.equal(resolveContacts({ x: 220, y: 160, vx: 5, vy: 0 }, R, [wall], 16, 304), false);
  });
});
