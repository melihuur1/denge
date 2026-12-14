import 'package:denge/multiplayer/input_sender.dart';
import 'package:denge/network/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_timers.dart';

void main() {
  late FakeTimers timers;
  late List<(Duration, ClientRequest)> sent;
  late double? value;
  late bool transmitOk;
  late InputSender sender;

  setUp(() {
    timers = FakeTimers();
    sent = [];
    value = 0.5;
    transmitOk = true;
    sender = InputSender(
      transmit: (r) {
        if (!transmitOk) return false;
        sent.add((timers.now, r));
        return true;
      },
      readValue: () => value,
      clock: () => timers.now,
      timerFactory: timers.call,
    );
  });

  tearDown(() => sender.dispose());

  List<int> seqs() => [for (final (_, r) in sent) r.payload['seq']! as int];
  List<Object?> values() => [for (final (_, r) in sent) r.payload['value']];

  test('yaklaşık 30 Hz ve değişmeyen değer düzenli gönderilir', () {
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    timers.advance(const Duration(seconds: 2));
    // 0 anında bir gönderim + 2 sn boyunca 33,3 ms'de bir.
    expect(sent.length, inInclusiveRange(60, 61));
    expect(values().toSet(), {0.5}, reason: 'değer değişmese de gönderilir');
    expect(sender.measuredHz, closeTo(30, 0.6));
    for (final (_, r) in sent) {
      expect(r.type, ClientMessageType.input);
      expect(r.payload.keys.toSet(), {'roomCode', 'roundId', 'seq', 'value'});
    }
    final gaps = [for (var i = 1; i < sent.length; i++) sent[i].$1 - sent[i - 1].$1];
    expect(gaps.every((g) => g >= const Duration(milliseconds: 33)), isTrue);
  });

  test('seq kesin artar; aynı turda durdur/başlat sıfırlamaz; yeni turda 0', () {
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    timers.advance(const Duration(milliseconds: 200));
    sender.stop();
    timers.advance(const Duration(milliseconds: 500));
    final stoppedCount = sent.length;
    expect(sent.length, stoppedCount, reason: 'durdurulunca gönderim yok');
    sender.start(roomCode: 'ABC234', roundId: 'r1'); // geçici duruş sonrası
    timers.advance(const Duration(milliseconds: 200));
    final s = seqs();
    for (var i = 1; i < s.length; i++) {
      expect(s[i], s[i - 1] + 1, reason: 'kesin artan, aynı turda sıfırlanmaz');
    }
    expect(s.first, 0);
    sender.start(roomCode: 'ABC234', roundId: 'r2');
    timers.advance(const Duration(milliseconds: 100));
    final r2 = [for (final (_, r) in sent) if (r.payload['roundId'] == 'r2') r.payload['seq']];
    expect(r2.first, 0, reason: 'yeni tur 0 ile başlar');
    expect(r2, [0, 1, 2]);
  });

  test('gecikme sonrası birikmiş girdiler toplu gönderilmez', () {
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    timers.advance(const Duration(milliseconds: 100));
    final before = sent.length;
    timers.stall(const Duration(milliseconds: 600)); // olay döngüsü takıldı
    timers.advance(Duration.zero);
    expect(sent.length - before, 1, reason: 'kaçırılan ~18 aralık telafi edilmez');
    final resumeAt = timers.now;
    timers.advance(const Duration(milliseconds: 100));
    final after = [for (final (t, _) in sent) if (t > resumeAt) t];
    expect(after.length, 3, reason: 'normal 30 Hz takvime dönülür');
  });

  test('geçersiz kontrol null, geçerli nötr 0 olarak gönderilir; aralık dışı kırpılır', () {
    value = null;
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    expect(values().last, isNull);
    value = 0;
    timers.advance(const Duration(milliseconds: 34));
    expect(values().last, 0.0);
    value = -0.0;
    timers.advance(const Duration(milliseconds: 34));
    expect(values().last, 0.0);
    expect((values().last! as double).isNegative, isFalse, reason: '−0.0 gönderilmez');
    value = 1.7;
    timers.advance(const Duration(milliseconds: 34));
    expect(values().last, 1.0);
    value = double.nan;
    timers.advance(const Duration(milliseconds: 34));
    expect(values().last, isNull);
    expect(sender.stats.sentNull, 2);
  });

  test('anlık gönderim en kısa aralığa uyar; hiçbir durumda 40/sn aşılmaz', () {
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    expect(sender.sendNow(), isFalse, reason: '25 ms dolmadı');
    timers.advance(const Duration(milliseconds: 26));
    value = null;
    expect(sender.sendNow(), isTrue, reason: 'geçersizliğe geçişte hemen null');
    expect(values().last, isNull);
    // Kötü durum: her 1 ms'de sendNow + düzenli tur, 1 saniye.
    final start = sent.length;
    for (var i = 0; i < 1000; i++) {
      timers.advance(const Duration(milliseconds: 1));
      sender.sendNow();
    }
    expect(sent.length - start, lessThanOrEqualTo(40));
    final gaps = [for (var i = 1; i < sent.length; i++) sent[i].$1 - sent[i - 1].$1];
    expect(gaps.every((g) => g >= const Duration(milliseconds: 25)), isTrue);
  });

  test('durdurma zamanlayıcıyı temizler; iletim başarısızsa seq ilerlemez', () {
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    expect(timers.activeCount, 1);
    sender.stop();
    expect(timers.activeCount, 0);
    expect(sender.isRunning, isFalse);
    transmitOk = false;
    sender.start(roomCode: 'ABC234', roundId: 'r1');
    timers.advance(const Duration(milliseconds: 100));
    expect(sender.stats.transmitFailures, greaterThan(0));
    final next = sender.nextSeq;
    transmitOk = true;
    timers.advance(const Duration(milliseconds: 34));
    expect(seqs().last, next);
    sender.dispose();
    expect(timers.activeCount, 0);
  });
}
