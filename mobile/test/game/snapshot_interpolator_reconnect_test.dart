// Aşama 3.4B: duraklatma ve yeniden bağlanma snapshot'larında görsel
// interpolasyon. Snapshot'lar gerçek yakalamalardır.

import 'package:denge/game/multiplayer/snapshot_interpolator.dart';
import 'package:denge/multiplayer/models/round_models.dart';
import 'package:denge/network/server_message.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/server_fixtures.dart';

final ServerFixtures rx = ServerFixtures.loadReconnect();

GameSnapshot snap(String name) =>
    (parseServerMessage(rx.raw(name)).message! as GameSnapshotMessage).snapshot;

GameSnapshot resumedSnap(String name) =>
    (parseServerMessage(rx.raw(name)).message! as RoomResumedMessage).round!.snapshot;

const ms = Duration(milliseconds: 1);

void main() {
  test('aynı tick\'li duraklatma snapshot\'ı reddedilmez; top son yetkili konumda durur, extrapolation yok', () {
    final interp = SnapshotInterpolator();
    final before = snap('game_snapshot_before_pause');
    final paused = snap('game_snapshot_paused');
    expect(paused.tick, before.tick);
    expect(interp.add(before, ms * 1000), isTrue);
    expect(interp.add(paused, ms * 1003), isTrue, reason: 'seq büyük, tick aynı: kabul');
    expect(interp.ignored, 0);
    // Duraklama boyunca (snapshot yok) çizim yetkili konumda sabit kalır.
    for (final t in [1100, 2000, 10000, 31000]) {
      final ball = interp.sample(ms * t)!;
      expect([ball.x, ball.y], [paused.ball.x, paused.ball.y], reason: '$t ms');
    }
    // Aynı seq tekrar gelirse reddedilir (eskilik seq ile belirlenir).
    expect(interp.add(paused, ms * 31000), isFalse);
  });

  test('kurtarma: tampon temizlenir, yetkili snapshot başlangıç olur; sonraki aynı tick yayın kabul edilir', () {
    final interp = SnapshotInterpolator();
    interp.add(snap('game_snapshot_playing_moving'), ms * 0);
    interp.add(snap('game_snapshot_before_pause'), ms * 200);
    // Oyun ekranının room_resumed davranışı: reset + yetkili snapshot.
    final start = resumedSnap('room_resumed_playing');
    interp.reset();
    expect(interp.add(start, ms * 9000), isTrue);
    expect(interp.length, 1);
    final first = interp.sample(ms * 9001)!;
    expect([first.x, first.y, first.exact], [start.ball.x, start.ball.y, true]);
    final broadcast = snap('game_snapshot_resumed');
    expect(broadcast.tick, start.tick);
    expect(interp.add(broadcast, ms * 9010), isTrue);
    final moving = snap('game_snapshot_after_resume_moving');
    expect(interp.add(moving, ms * 9080), isTrue);
    // En yeni snapshot'ın ötesine geçilmez.
    final late = interp.sample(ms * 20000)!;
    expect([late.x, late.y], [moving.ball.x, moving.ball.y]);
  });

  test('kurtarılan terminal snapshot kesin son konumu sabitler', () {
    final interp = SnapshotInterpolator();
    final terminal = resumedSnap('room_resumed_terminal');
    expect(interp.add(terminal, ms * 0), isTrue);
    expect(interp.isFinal, isTrue);
    final ball = interp.sample(ms * 5000)!;
    expect([ball.x, ball.y, ball.exact], [terminal.ball.x, terminal.ball.y, true]);
  });
}
