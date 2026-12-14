import 'dart:math' as math;

import 'package:denge/game/prototype/ball_simulation.dart';
import 'package:flutter_test/flutter_test.dart';

const double dt = 1 / 60;
final double damping = math.exp(-2.8 * dt);

/// [steps] sabit adım boyunca aynı girdiyi uygular.
void run(BallSimulation sim, double ix, double iy, int steps) {
  for (var i = 0; i < steps; i++) {
    sim.step(ix, iy);
  }
}

void main() {
  test('başlangıçta top merkezde ve hareketsizdir', () {
    final sim = BallSimulation();
    expect(sim.x, 160);
    expect(sim.y, 160);
    expect(sim.vx, 0);
    expect(sim.vy, 0);
    expect(sim.speed, 0);
    expect(sim.stepCount, 0);
  });

  test('tek adım: ivme → hız → üstel sürtünme → hız sınırı → konum', () {
    final sim = BallSimulation()..step(1, 0);
    final expectedV = 650 * dt * damping;
    expect(sim.vx, closeTo(expectedV, 1e-12));
    expect(sim.vy, 0);
    expect(sim.x, closeTo(160 + expectedV * dt, 1e-12));
    expect(sim.y, 160);
  });

  group('dört temel yön', () {
    final cases = <String, List<double>>{
      'sağ (+X)': [1, 0],
      'sol (−X)': [-1, 0],
      'aşağı (+Y)': [0, 1],
      'yukarı (−Y)': [0, -1],
    };
    cases.forEach((name, input) {
      test(name, () {
        final sim = BallSimulation();
        run(sim, input[0], input[1], 30); // 0.5 sn
        final dx = sim.x - 160;
        final dy = sim.y - 160;
        expect(dx.sign, input[0].sign);
        expect(dy.sign, input[1].sign);
        expect((input[0] == 0 ? dx : dy), 0, reason: 'diğer eksen değişmez');
        expect(math.max(dx.abs(), dy.abs()), greaterThan(20));
      });
    });
  });

  test('çapraz harekette yön 45°dir ve ivme büyüklüğü 650 ile sınırlıdır', () {
    final sim = BallSimulation()..step(1, 1);
    expect(sim.vx, closeTo(sim.vy, 1e-12));
    expect(sim.speed, closeTo(650 * dt * damping, 1e-9));
    run(sim, 1, 1, 20);
    expect(sim.x - 160, closeTo(sim.y - 160, 1e-9));
    expect(sim.x, greaterThan(160));
  });

  test('hız vektörü maksimum 260 ile sınırlandırılır (düz ve çapraz)', () {
    const noFriction = BallPhysicsConfig(friction: 0, fieldSize: 100000);
    for (final input in [
      [1.0, 0.0],
      [1.0, 1.0],
      [-0.7, 0.4],
    ]) {
      final sim = BallSimulation(config: noFriction);
      for (var i = 0; i < 180; i++) {
        sim.step(input[0], input[1]);
        expect(sim.speed, lessThanOrEqualTo(260 + 1e-9));
      }
      expect(sim.speed, closeTo(260, 1e-9), reason: 'girdi: $input');
    }
  });

  test('varsayılan ayarlarda limit hız sürtünmeyle ~226.8 birim/sn olur', () {
    final sim = BallSimulation(
      config: const BallPhysicsConfig(fieldSize: 100000),
    );
    run(sim, 1, 0, 600);
    final terminal = 650 * dt * damping / (1 - damping);
    expect(sim.speed, closeTo(terminal, 1e-6));
    expect(terminal, closeTo(226.8, 0.05));
  });

  test('geçerli nötr kontrolde top anında durmaz, sürtünmeyle yavaşlar', () {
    final sim = BallSimulation();
    run(sim, 1, 0, 20);
    final v0 = sim.vx;
    final x0 = sim.x;

    sim.advance(dt, GameControl.neutral);
    expect(sim.vx, closeTo(v0 * damping, 1e-9));
    expect(sim.x, greaterThan(x0), reason: 'kaymaya devam eder');

    for (var i = 0; i < 59; i++) {
      sim.advance(dt, GameControl.neutral);
    }
    expect(sim.vx, closeTo(v0 * math.exp(-2.8), 1e-6)); // 1 sn sonra ~%6
    expect(sim.vx, greaterThan(0));
  });

  group('dış sınırlar', () {
    final cases = <String, List<double>>{
      'sağ duvar': [1, 0, 304, 160],
      'sol duvar': [-1, 0, 16, 160],
      'alt duvar': [0, 1, 160, 304],
      'üst duvar': [0, -1, 160, 16],
    };
    cases.forEach((name, c) {
      test('$name: top alanda kalır, duvara doğru hız sıfırlanır', () {
        final sim = BallSimulation();
        for (var i = 0; i < 180; i++) {
          sim.step(c[0], c[1]);
          expect(sim.x, inInclusiveRange(16, 304));
          expect(sim.y, inInclusiveRange(16, 304));
        }
        expect(sim.x, c[2]);
        expect(sim.y, c[3]);
        expect(sim.vx, 0);
        expect(sim.vy, 0);
      });
    });
  });

  test('duvar boyunca hareket edebilir (yalnızca dik bileşen sıfırlanır)', () {
    final sim = BallSimulation();
    run(sim, 1, 0, 120); // sağ duvara yaslan
    expect(sim.x, 304);

    final y0 = sim.y;
    for (var i = 0; i < 30; i++) {
      sim.step(1, -1); // duvara ve yukarı doğru
      expect(sim.x, 304);
      expect(sim.vx, 0);
    }
    expect(sim.vy, lessThan(0));
    expect(sim.y, lessThan(y0 - 20));
  });

  test('geçersiz kontrolde top bulunduğu yerde anında durur', () {
    final sim = BallSimulation();
    run(sim, 1, 1, 20);
    final x = sim.x;
    final y = sim.y;
    expect(sim.speed, greaterThan(50));

    expect(sim.advance(dt, const GameControl.invalid()), 0);
    expect(sim.speed, 0);
    expect(sim.x, x);
    expect(sim.y, y);

    sim.advance(0.5, const GameControl.invalid());
    expect(sim.x, x, reason: 'geçersizken süre birikmez, hareket olmaz');

    // Geçerli nötre dönüşte hareketsiz başlar.
    sim.advance(dt, GameControl.neutral);
    expect(sim.speed, 0);
    expect(sim.x, x);
  });

  test('sıfırlama konumu merkeze, hızı sıfıra ve birikmiş süreyi sıfıra '
      'getirir', () {
    final sim = BallSimulation();
    run(sim, -1, 1, 40);
    sim.advance(dt * 0.9, const GameControl(x: 1, y: 0)); // birikmiş süre
    sim.reset();
    expect(sim.x, 160);
    expect(sim.y, 160);
    expect(sim.speed, 0);
    expect(sim.advance(dt * 0.5, const GameControl(x: 1, y: 0)), 0);
  });

  test('farklı ekran yenileme hızlarında aynı süre aynı sonucu verir', () {
    const control = GameControl(x: 0.6, y: -0.3);
    final schedules = <String, List<double>>{
      '30 Hz': List.filled(30, 1 / 30),
      '60 Hz': List.filled(60, 1 / 60),
      '120 Hz': List.filled(120, 1 / 120),
      '144 Hz': List.filled(144, 1 / 144),
      '240 Hz': List.filled(240, 1 / 240),
      'düzensiz': [...List.filled(142, 0.007), 0.006],
    };
    BallSimulation? reference;
    schedules.forEach((name, frames) {
      final sim = BallSimulation();
      for (final f in frames) {
        sim.advance(f, control);
      }
      expect(sim.stepCount, 60, reason: name);
      reference ??= sim;
      expect(sim.x, closeTo(reference!.x, 1e-9), reason: name);
      expect(sim.y, closeTo(reference!.y, 1e-9), reason: name);
      expect(sim.vx, closeTo(reference!.vx, 1e-9), reason: name);
    });
  });

  test('uzun kare gecikmesinde sınırsız catch-up yapılmaz', () {
    final sim = BallSimulation();
    const control = GameControl(x: 1, y: 0);
    expect(sim.advance(2.0, control), 5);
    expect(sim.stepCount, 5);
    expect(sim.droppedSeconds, closeTo(2.0 - 5 * dt, 1e-9));
    expect(sim.x - 160, lessThan(260 * 5 * dt));

    // Sonraki normal kareler yine birer adım çalışır.
    expect(sim.advance(dt, control), 1);
    expect(sim.advance(dt, control), 1);
  });

  test('geçersiz kare süreleri ve girdiler güvenle yok sayılır', () {
    final sim = BallSimulation();
    const control = GameControl(x: 1, y: 0);
    for (final f in [0.0, -0.1, double.nan, double.infinity]) {
      expect(sim.advance(f, control), 0);
    }
    expect(sim.stepCount, 0);

    sim.step(double.nan, double.infinity);
    expect(sim.x, 160);
    expect(sim.speed, 0);

    final a = BallSimulation()..step(5, 0);
    final b = BallSimulation()..step(1, 0);
    expect(a.vx, b.vx, reason: 'girdi ±1 ile sınırlanır');
  });

  test('rastgele girdilerde top hiçbir zaman alan dışına çıkmaz', () {
    final random = math.Random(42);
    final sim = BallSimulation(
      config: const BallPhysicsConfig(friction: 0, maxAcceleration: 5000),
    );
    for (var i = 0; i < 3000; i++) {
      sim.step(random.nextDouble() * 2 - 1, random.nextDouble() * 2 - 1);
      expect(sim.x, inInclusiveRange(16, 304));
      expect(sim.y, inInclusiveRange(16, 304));
      expect(sim.speed, lessThanOrEqualTo(260 + 1e-9));
    }
  });
}
