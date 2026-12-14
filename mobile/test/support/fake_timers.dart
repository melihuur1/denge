import 'dart:async';

/// Elle ilerletilen sahte zamanlayıcılar ([TimerFactory] olarak kullanılır).
class FakeTimers {
  Duration now = Duration.zero;
  final List<_FakeTimer> _timers = <_FakeTimer>[];
  int created = 0;

  Timer call(Duration duration, void Function() callback) {
    created++;
    final timer = _FakeTimer(now + duration, callback);
    _timers.add(timer);
    return timer;
  }

  /// Etkin (iptal edilmemiş ve çalışmamış) zamanlayıcı sayısı.
  int get activeCount => _timers.where((t) => t.isActive).length;

  /// Olay döngüsü takılması: süre ilerler ama zamanlayıcılar çalışmaz; bir
  /// sonraki [advance] çağrısında vadesi geçenler gecikmeli çalışır.
  void stall(Duration duration) => now += duration;

  /// Süreyi ilerletir; vadesi gelen zamanlayıcılar sırayla çalışır.
  void advance(Duration duration) {
    final target = now + duration;
    while (true) {
      final due = _timers.where((t) => t.isActive && t.due <= target).toList()
        ..sort((a, b) => a.due.compareTo(b.due));
      if (due.isEmpty) break;
      final timer = due.first;
      // Gecikmiş (vadesi geçmiş) zamanlayıcı "şimdi" çalışır; zaman geri gitmez.
      if (timer.due > now) now = timer.due;
      timer.fire();
    }
    now = target;
    _timers.removeWhere((t) => !t.isActive);
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this.due, this._callback);

  final Duration due;
  final void Function() _callback;
  bool _active = true;

  void fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}
