// Aşama 3.4B: gerçek taşımada (dart:io WebSocket, yerel sunucu) istemci
// canlılık yoklaması. Sessiz kopma (pong gelmeyen bağlantı) akış kapanışına
// dönüşür; veri çerçevesi gelmemesi (ör. sunucu duraklamasında snapshot
// olmaması) tek başına kopma sayılmaz.

import 'dart:async';
import 'dart:io';

import 'package:denge/network/socket_transport.dart';
import 'package:flutter_test/flutter_test.dart';

/// Yerel WebSocket sunucusu. [silent] ise el sıkışmadan sonra gelen
/// çerçeveleri işlemez (ping'e pong vermez): ağın sessizce gitmesine denk.
Future<HttpServer> startServer({required bool silent}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    final subscription = socket.listen((_) {});
    // dart:io, kullanıcı aboneliği duraklatılınca alt akışı da duraklatır:
    // gelen ping işlenmez, pong gönderilmez.
    if (silent) subscription.pause();
  });
  return server;
}

Future<Duration?> closedWithin(SocketTransport transport, Duration limit) async {
  final watch = Stopwatch()..start();
  final done = Completer<Duration>();
  transport.stream.listen((_) {}, onDone: () => done.complete(watch.elapsed), onError: (_) {});
  return done.future.timeout(limit, onTimeout: () => const Duration(days: 1)).then(
        (d) => d == const Duration(days: 1) ? null : d,
      );
}

void main() {
  test('varsayılan istemci ping aralığı 4 sn (sessiz kopma en geç ~8 sn)', () {
    expect(kClientPingInterval, const Duration(seconds: 4));
  });

  test('sessiz sunucu: pong gelmeyince bağlantı 2 aralık içinde kapanır', () async {
    final server = await startServer(silent: true);
    addTearDown(() => server.close(force: true));
    const interval = Duration(milliseconds: 250);
    final transport = WebSocketChannelTransport.connect(
      Uri.parse('ws://127.0.0.1:${server.port}/ws'),
      const Duration(seconds: 2),
      pingInterval: interval,
    );
    await transport.ready;
    final closedAfter = await closedWithin(transport, const Duration(seconds: 3));
    expect(closedAfter, isNotNull, reason: 'sessiz bağlantı tespit edilmeli');
    expect(closedAfter!, lessThan(interval * 2 + const Duration(milliseconds: 400)));
    expect(transport.closeCode, WebSocketStatus.goingAway);
    transport.close(kNormalClosure, 'test');
  });

  test('sağlıklı ama veri göndermeyen sunucu: bağlantı açık kalır (snapshot yokluğu kopma değil)', () async {
    final server = await startServer(silent: false);
    addTearDown(() => server.close(force: true));
    const interval = Duration(milliseconds: 250);
    final transport = WebSocketChannelTransport.connect(
      Uri.parse('ws://127.0.0.1:${server.port}/ws'),
      const Duration(seconds: 2),
      pingInterval: interval,
    );
    await transport.ready;
    final closedAfter = await closedWithin(transport, const Duration(milliseconds: 1500));
    expect(closedAfter, isNull, reason: '6 ping aralığı boyunca pong geldi, bağlantı açık');
    transport.close(kNormalClosure, 'test');
  });
}
