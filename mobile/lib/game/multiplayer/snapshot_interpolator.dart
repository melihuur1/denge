// Sunucu snapshot'ları arasında yalnızca GÖRSEL interpolasyon.
//
// Topun gerçek konumu, çarpışmalar ve sonuç tamamen sunucudadır; burada
// fizik, tahmin (prediction) veya geleceğe doğru tahmin (extrapolation) yoktur.
//
// Zaman çizelgesi: her snapshot için `alımZamanı − tick·adım` farkı (ofset)
// hesaplanır. Ofset, en hızlı gelen snapshot'a göre (aşağı doğru hemen,
// yukarı doğru yavaş) izlenir. Çizim tick'i = (şimdi − gecikme − ofset)/adım.
// Bu tick tampondaki en yeni snapshot'ı aşamaz (extrapolation yok); iki
// snapshot arasında konum doğrusal interpole edilir.

import 'dart:collection';

import '../../multiplayer/models/round_models.dart';

class _Sample {
  const _Sample(this.seq, this.tick, this.x, this.y);

  final int seq;
  final int tick;
  final double x;
  final double y;
}

/// Çizilecek konum.
class InterpolatedBall {
  const InterpolatedBall(this.x, this.y, {required this.exact});

  final double x;
  final double y;

  /// Konum doğrudan bir yetkili snapshot'tan mı (interpolasyonsuz)?
  final bool exact;
}

class SnapshotInterpolator {
  SnapshotInterpolator({
    this.delay = const Duration(milliseconds: 67),
    this.capacity = 8,
    this.stepMs = 1000 / 60,
    this.resyncThreshold = const Duration(milliseconds: 250),
    this.offsetRiseRate = 0.02,
  }) : assert(capacity >= 2);

  /// Görsel gecikme (≈ iki snapshot aralığı).
  final Duration delay;

  /// Tampon üst sınırı.
  final int capacity;

  /// Sunucu fizik adımı (ms).
  final double stepMs;

  /// Bir snapshot bu kadardan geç gelirse eski kuyruk bırakılır ve zaman
  /// çizelgesi yeniden hizalanır (uzun duraklamadan sonra eski kuyruk
  /// oynatılmaz).
  final Duration resyncThreshold;

  /// Ofsetin yukarı yönde (gecikme artışı) izlenme hızı.
  final double offsetRiseRate;

  final ListQueue<_Sample> _buffer = ListQueue<_Sample>();
  String? _roundId;
  double? _offsetMs;
  BallState? _final;
  int _ignored = 0;
  int _resyncs = 0;

  String? get roundId => _roundId;
  int get length => _buffer.length;
  int get ignored => _ignored;
  int get resyncs => _resyncs;
  bool get isFinal => _final != null;

  /// Tamponu ve zaman çizelgesini temizler.
  void reset() {
    _buffer.clear();
    _roundId = null;
    _offsetMs = null;
    _final = null;
  }

  /// Snapshot ekler. Yeni turda tampon temizlenir. Eski/tekrarlanan seq veya
  /// geriye giden tick reddedilir (`false`). Terminal snapshot kesin son
  /// konumu sabitler.
  bool add(GameSnapshot snapshot, Duration receivedAt) {
    if (_roundId != snapshot.roundId) {
      reset();
      _roundId = snapshot.roundId;
    }
    if (_final != null) {
      _ignored++;
      return false;
    }
    if (_buffer.isNotEmpty &&
        (snapshot.seq <= _buffer.last.seq || snapshot.tick < _buffer.last.tick)) {
      _ignored++;
      return false;
    }
    final receivedMs = receivedAt.inMicroseconds / 1000;
    final sampleOffset = receivedMs - snapshot.tick * stepMs;
    final offset = _offsetMs;
    if (offset == null || sampleOffset < offset) {
      _offsetMs = sampleOffset;
    } else if (sampleOffset - offset > resyncThreshold.inMicroseconds / 1000) {
      // Uzun duraklama: eski kuyruk oynatılmaz, en yeni konuma geçilir.
      _buffer.clear();
      _offsetMs = sampleOffset;
      _resyncs++;
    } else {
      _offsetMs = offset + (sampleOffset - offset) * offsetRiseRate;
    }
    _buffer.addLast(_Sample(snapshot.seq, snapshot.tick, snapshot.ball.x, snapshot.ball.y));
    while (_buffer.length > capacity) {
      _buffer.removeFirst();
    }
    if (snapshot.phase.isTerminal) _final = snapshot.ball;
    return true;
  }

  /// Sunucunun kesin son konumunu sabitler (`game_result`); interpolasyon durur.
  void setFinal(BallState ball) {
    _final = ball;
  }

  /// [now] anında çizilecek konum; snapshot yoksa `null`.
  InterpolatedBall? sample(Duration now) {
    final terminal = _final;
    if (terminal != null) return InterpolatedBall(terminal.x, terminal.y, exact: true);
    if (_buffer.isEmpty) return null;
    final newest = _buffer.last;
    final offset = _offsetMs;
    if (_buffer.length == 1 || offset == null) {
      return InterpolatedBall(newest.x, newest.y, exact: true);
    }
    final renderTick =
        (now.inMicroseconds / 1000 - delay.inMicroseconds / 1000 - offset) / stepMs;
    // Extrapolation yok: en yeni snapshot'ın ötesine geçilmez.
    if (renderTick >= newest.tick) return InterpolatedBall(newest.x, newest.y, exact: true);
    final oldest = _buffer.first;
    if (renderTick <= oldest.tick) return InterpolatedBall(oldest.x, oldest.y, exact: true);
    _Sample a = oldest;
    for (final b in _buffer) {
      if (b.tick >= renderTick) {
        if (b.tick == a.tick) return InterpolatedBall(b.x, b.y, exact: true);
        final t = (renderTick - a.tick) / (b.tick - a.tick);
        return InterpolatedBall(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, exact: false);
      }
      a = b;
    }
    return InterpolatedBall(newest.x, newest.y, exact: true);
  }
}
