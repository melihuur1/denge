import 'package:denge/game/multiplayer/snapshot_interpolator.dart';
import 'package:denge/multiplayer/models/room_models.dart';
import 'package:denge/multiplayer/models/round_models.dart';
import 'package:flutter_test/flutter_test.dart';

const double step = 1000 / 60;

GameSnapshot snap(int seq, int tick, double x, double y,
    {String roundId = 'r1', GamePhase phase = GamePhase.playing}) {
  const valid = ControlStatus(valid: true, value: 0);
  return GameSnapshot(
    roomCode: 'ABC234',
    roundId: roundId,
    seq: seq,
    tick: tick,
    phase: phase,
    countdownRemainingMs: 0,
    ball: BallState(x: x, y: y, vx: 0, vy: 0),
    controlX: valid,
    controlY: valid,
    result: phase.isTerminal
        ? GameResult(
            status: phase == GamePhase.won ? ResultStatus.won : ResultStatus.lost,
            holeIndex: phase == GamePhase.won ? null : 0,
            step: tick)
        : null,
  );
}

/// tick'e göre sabit gecikmeli (latency) alım zamanı.
Duration at(int tick, {double latencyMs = 40}) =>
    Duration(microseconds: ((tick * step + latencyMs) * 1000).round());

void main() {
  test('iki snapshot arasında doğrusal interpolasyon (sayısal doğruluk)', () {
    final i = SnapshotInterpolator();
    i.add(snap(1, 100, 10, 50), at(100));
    i.add(snap(2, 102, 20, 70), at(102));
    i.add(snap(3, 104, 40, 90), at(104));
    // Çizim tick'i = (şimdi − 67 ms − ofset)/adım; ofset = 40 ms gecikme.
    // tick 103 için şimdi = 103·adım + 40 + 67.
    final now = Duration(microseconds: ((103 * step + 40 + 67) * 1000).round());
    final b = i.sample(now)!;
    expect(b.exact, isFalse);
    // Duration mikrosaniye çözünürlüklü: 1 µs ≈ 0,0006 birim (10 birim/adım).
    expect(b.x, closeTo(30, 1e-3), reason: '20 ile 40 arasının ortası');
    expect(b.y, closeTo(80, 1e-3));
    final quarter = Duration(microseconds: ((100.5 * step + 40 + 67) * 1000).round());
    expect(i.sample(quarter)!.x, closeTo(12.5, 1e-3));
  });

  test('extrapolation yok: uzun snapshot boşluğunda son yetkili konum tutulur', () {
    final i = SnapshotInterpolator();
    i.add(snap(1, 10, 0, 0), at(10));
    i.add(snap(2, 12, 6, 0), at(12));
    for (final ms in [200, 1000, 10000]) {
      final b = i.sample(at(12) + Duration(milliseconds: ms))!;
      expect(b.x, 6, reason: '$ms ms sonra bile ileri tahmin yok');
      expect(b.exact, isTrue);
    }
    // Tamponun gerisinde: en eski konum.
    expect(i.sample(Duration.zero)!.x, 0);
  });

  test('tek snapshot ve boş tampon', () {
    final i = SnapshotInterpolator();
    expect(i.sample(Duration.zero), isNull);
    i.add(snap(1, 0, 32, 288, phase: GamePhase.countdown), at(0));
    final b = i.sample(at(0) + const Duration(seconds: 1))!;
    expect((b.x, b.y, b.exact), (32.0, 288.0, true));
  });

  test('eski ve tekrarlanan seq reddedilir; farklı tur tamponu sıfırlar', () {
    final i = SnapshotInterpolator();
    expect(i.add(snap(5, 10, 1, 1), at(10)), isTrue);
    expect(i.add(snap(5, 10, 9, 9), at(10)), isFalse, reason: 'tekrarlanan');
    expect(i.add(snap(4, 12, 9, 9), at(12)), isFalse, reason: 'eski seq');
    expect(i.add(snap(6, 8, 9, 9), at(12)), isFalse, reason: 'geri giden tick');
    expect(i.ignored, 3);
    expect(i.length, 1);
    expect(i.add(snap(1, 0, 100, 100, roundId: 'r2'), at(0)), isTrue);
    expect(i.roundId, 'r2');
    expect(i.length, 1, reason: 'yeni turda tampon temizlendi');
    expect(i.sample(at(50))!.x, 100);
  });

  test('tampon sınırlıdır', () {
    final i = SnapshotInterpolator(capacity: 8);
    for (var k = 0; k < 100; k++) {
      i.add(snap(k + 1, k * 2, k.toDouble(), 0), at(k * 2));
    }
    expect(i.length, 8);
  });

  test('uzun duraklamadan sonra eski kuyruk oynatılmaz (yeniden hizalama)', () {
    final i = SnapshotInterpolator();
    i.add(snap(1, 10, 0, 0), at(10));
    i.add(snap(2, 12, 2, 0), at(12));
    // Ağ 1 sn takıldı; ardından gecikmiş iki snapshot gelir.
    i.add(snap(3, 14, 4, 0), at(14, latencyMs: 1040));
    expect(i.resyncs, 1);
    expect(i.length, 1, reason: 'eski kuyruk bırakıldı');
    i.add(snap(4, 16, 6, 0), at(16, latencyMs: 1040));
    // Yeni zaman çizelgesinde ~67 ms gecikme ile oynatılır, saniyelerce geride kalmaz.
    final now = at(16, latencyMs: 1040) + const Duration(milliseconds: 30);
    final b = i.sample(now)!;
    expect(b.x, greaterThanOrEqualTo(4));
  });

  test('terminal durumda interpolasyon durur, kesin son konum gösterilir', () {
    final i = SnapshotInterpolator();
    i.add(snap(1, 10, 0, 0), at(10));
    i.add(snap(2, 12, 10, 0), at(12));
    i.add(snap(3, 14, 12.5, 3.25, phase: GamePhase.lost), at(14));
    expect(i.isFinal, isTrue);
    for (final t in [at(11), at(13), at(14), at(400)]) {
      final b = i.sample(t)!;
      expect((b.x, b.y, b.exact), (12.5, 3.25, true));
    }
    expect(i.add(snap(4, 16, 99, 99), at(16)), isFalse, reason: 'sonuçtan sonra kabul yok');
    i.setFinal(const BallState(x: 12.75, y: 3.5, vx: 0, vy: 0));
    expect(i.sample(at(500))!.x, 12.75, reason: 'game_result kesin konumu');
  });

  test('geri sayımda (sabit konum) çizilen konum değişmez', () {
    final i = SnapshotInterpolator();
    for (var k = 0; k < 10; k++) {
      i.add(snap(k + 1, k * 2, 32, 288, phase: GamePhase.countdown), at(k * 2));
    }
    for (var ms = 0; ms < 400; ms += 7) {
      final b = i.sample(at(0) + Duration(milliseconds: ms))!;
      expect((b.x, b.y), (32.0, 288.0));
    }
  });
}
