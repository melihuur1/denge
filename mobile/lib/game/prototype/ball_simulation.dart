// Yerel eğim kontrolü için basit top fiziği PROTOTİPİ. Saf Dart'tır.
//
// Bu nihai oyun motoru değildir: tek telefonun hem X hem Y eksenini
// kontrol ettiği yerel denemeler içindir. Gerçek multiplayer fiziği ileride
// TypeScript sunucusunda çalışacaktır.

import 'dart:math' as math;

/// Oyun koordinatlarında kontrol girdisi (−1…+1).
///
/// Oyun ekseni: +X sağ, −X sol, +Y aşağı, −Y yukarı (portre, ekran yukarı).
/// Geçersiz girdi güvenlik nedeniyle topu anında durdurur; geçerli nötr
/// girdi (0, 0) ise topun sürtünmeyle yavaşlamasına izin verir.
class GameControl {
  const GameControl({required this.x, required this.y}) : isValid = true;

  const GameControl.invalid() : x = 0, y = 0, isValid = false;

  static const GameControl neutral = GameControl(x: 0, y: 0);

  final double x;
  final double y;
  final bool isValid;

  @override
  bool operator ==(Object other) =>
      other is GameControl &&
      other.x == x &&
      other.y == y &&
      other.isValid == isValid;

  @override
  int get hashCode => Object.hash(x, y, isValid);

  @override
  String toString() =>
      isValid ? 'GameControl($x, $y)' : 'GameControl.invalid()';
}

/// Fizik parametreleri. Değerler ilk deneme içindir; gerçek telefon
/// testinden sonra ayarlanacaktır. Birimler mantıksal oyun birimidir ve
/// ekran çözünürlüğünden bağımsızdır.
class BallPhysicsConfig {
  const BallPhysicsConfig({
    this.fieldSize = 320,
    this.ballRadius = 16,
    this.maxAcceleration = 650,
    this.maxSpeed = 260,
    this.friction = 2.8,
    this.timeStep = 1 / 60,
    this.maxStepsPerAdvance = 5,
  }) : assert(fieldSize > 2 * ballRadius),
       assert(ballRadius > 0),
       assert(maxAcceleration >= 0),
       assert(maxSpeed > 0),
       assert(friction >= 0),
       assert(timeStep > 0),
       assert(maxStepsPerAdvance >= 1);

  /// Kare oyun alanının kenarı (birim).
  final double fieldSize;
  final double ballRadius;

  /// Tam (birim uzunlukta) kontrol girdisindeki ivme (birim/sn²).
  final double maxAcceleration;

  /// Hız vektörünün en büyük büyüklüğü (birim/sn).
  final double maxSpeed;

  /// Üstel sürtünme katsayısı (sn⁻¹): her adımda `v *= exp(-friction·dt)`.
  final double friction;

  /// Sabit fizik zaman adımı (sn).
  final double timeStep;

  /// Bir karede çalıştırılabilecek en fazla adım. Uzun kare gecikmelerinde
  /// fazla süre atılır (sınırsız catch-up yapılmaz).
  final int maxStepsPerAdvance;
}

/// Sabit zaman adımlı top simülasyonu.
class BallSimulation {
  BallSimulation({this.config = const BallPhysicsConfig()})
    : _x = config.fieldSize / 2,
      _y = config.fieldSize / 2;

  final BallPhysicsConfig config;

  /// Kayan nokta birikim hatasına karşı adım eşiği toleransı (sn).
  static const double _epsilon = 1e-9;

  double _x;
  double _y;
  double _vx = 0;
  double _vy = 0;
  double _accumulator = 0;
  double _droppedSeconds = 0;
  int _stepCount = 0;

  double get x => _x;
  double get y => _y;
  double get vx => _vx;
  double get vy => _vy;
  double get speed => math.sqrt(_vx * _vx + _vy * _vy);

  /// Şimdiye kadar çalıştırılan fizik adımı sayısı.
  int get stepCount => _stepCount;

  /// Catch-up sınırı nedeniyle atılan toplam süre (sn).
  double get droppedSeconds => _droppedSeconds;

  double get minPosition => config.ballRadius;
  double get maxPosition => config.fieldSize - config.ballRadius;

  /// Topu merkeze alır ve hızı sıfırlar.
  void reset() {
    _x = config.fieldSize / 2;
    _y = config.fieldSize / 2;
    halt();
  }

  /// Topu bulunduğu yerde anında durdurur (geçersiz kontrol, duraklatma).
  void halt() {
    _vx = 0;
    _vy = 0;
    _accumulator = 0;
  }

  /// Bir karelik süreyi ilerletir ve çalıştırılan adım sayısını döndürür.
  ///
  /// [control] geçersizse top anında durur ve süre biriktirilmez. Geçerliyse
  /// süre biriktirilir ve sabit [BallPhysicsConfig.timeStep] adımlarıyla
  /// tüketilir; bir karede en fazla [BallPhysicsConfig.maxStepsPerAdvance]
  /// adım çalışır.
  int advance(double frameSeconds, GameControl control) {
    if (!control.isValid) {
      halt();
      return 0;
    }
    if (!frameSeconds.isFinite || frameSeconds <= 0) return 0;

    _accumulator += frameSeconds;
    final maxBacklog = config.timeStep * config.maxStepsPerAdvance;
    if (_accumulator > maxBacklog) {
      _droppedSeconds += _accumulator - maxBacklog;
      _accumulator = maxBacklog;
    }
    var steps = 0;
    while (_accumulator >= config.timeStep - _epsilon) {
      step(control.x, control.y);
      _accumulator -= config.timeStep;
      steps++;
    }
    if (_accumulator < 0) _accumulator = 0;
    return steps;
  }

  /// Tek bir sabit fizik adımı. Girdi −1…+1 aralığına ve birim uzunluğa
  /// sınırlandırılır; sonlu olmayan girdi 0 sayılır.
  void step(double inputX, double inputY) {
    var ix = inputX.isFinite ? inputX.clamp(-1.0, 1.0) : 0.0;
    var iy = inputY.isFinite ? inputY.clamp(-1.0, 1.0) : 0.0;
    final inputLength = math.sqrt(ix * ix + iy * iy);
    if (inputLength > 1) {
      ix /= inputLength;
      iy /= inputLength;
    }
    final dt = config.timeStep;

    // 1. İvme (büyüklüğü en fazla maxAcceleration).
    final ax = ix * config.maxAcceleration;
    final ay = iy * config.maxAcceleration;

    // 2. Hız.
    _vx += ax * dt;
    _vy += ay * dt;

    // 3. Zamana bağlı üstel sürtünme.
    final damping = math.exp(-config.friction * dt);
    _vx *= damping;
    _vy *= damping;

    // 4. Hız vektörünün büyüklüğünü sınırla.
    final s = speed;
    if (s > config.maxSpeed) {
      final k = config.maxSpeed / s;
      _vx *= k;
      _vy *= k;
    }

    // 5. Konum.
    _x += _vx * dt;
    _y += _vy * dt;

    // 6. Sınırlar: yalnızca duvara doğru olan hız bileşeni sıfırlanır.
    if (_x < minPosition) {
      _x = minPosition;
      if (_vx < 0) _vx = 0;
    } else if (_x > maxPosition) {
      _x = maxPosition;
      if (_vx > 0) _vx = 0;
    }
    if (_y < minPosition) {
      _y = minPosition;
      if (_vy < 0) _vy = 0;
    } else if (_y > maxPosition) {
      _y = maxPosition;
      if (_vy > 0) _vy = 0;
    }
    _stepCount++;
  }
}
