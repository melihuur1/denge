import 'dart:async';
import 'dart:io';

import 'package:denge/network/denge_connection.dart';
import 'package:denge/network/protocol.dart';
import 'package:denge/network/server_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart' show WebSocketChannelException;

import '../support/fake_timers.dart';
import '../support/fake_transport.dart';
import '../support/server_fixtures.dart';

void main() {
  final fx = ServerFixtures.load();
  final uri = Uri.parse('ws://10.0.2.2:8080/ws');

  late FakeConnector connector;
  late FakeTimers timers;
  late DengeConnection connection;
  late List<ServerMessage> messages;
  late List<DengeConnectionStatus> statuses;

  setUp(() {
    connector = FakeConnector();
    timers = FakeTimers();
    messages = [];
    statuses = [];
    connection = DengeConnection(connector: connector.call, timerFactory: timers.call);
    connection.onMessage = messages.add;
    connection.onStatusChanged = () => statuses.add(connection.status);
  });

  tearDown(() => connection.dispose());

  /// Mikro görevlerin (future tamamlanmaları, akış olayları) işlenmesi.
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  Future<FakeTransport> connected() async {
    connection.connect(uri);
    final t = connector.last;
    t.open();
    t.serverSend(fx.raw('welcome'));
    await flush();
    expect(connection.status, DengeConnectionStatus.connected);
    return t;
  }

  group('bağlantı yaşam döngüsü', () {
    test('connecting → welcome → connected; welcome öncesi hazır sayılmaz', () async {
      expect(connection.status, DengeConnectionStatus.disconnected);
      expect(connection.connect(uri), isTrue);
      expect(connection.status, DengeConnectionStatus.connecting);
      final t = connector.last;
      expect(t.uri, uri);
      expect(t.connectTimeout, connection.connectTimeout);
      t.open();
      await flush();
      expect(connection.status, DengeConnectionStatus.connecting,
          reason: 'soket açık ama welcome yok');
      expect(connection.isConnected, isFalse);
      expect(connection.playerId, isNull);
      await expectLater(
        connection.request(ClientRequest.listLevels()),
        throwsA(isA<DengeRequestException>()
            .having((e) => e.kind, 'kind', RequestFailureKind.notConnected)),
      );
      expect(connection.sendInput(ClientRequest.input(
          roomCode: 'ABC234', roundId: 'r', seq: 0, value: 0)), isFalse);
      expect(t.sent, isEmpty, reason: 'welcome öncesi hiçbir şey gönderilmez');

      t.serverSend(fx.raw('welcome'));
      await flush();
      expect(connection.status, DengeConnectionStatus.connected);
      expect(connection.playerId, fx.payload('welcome')['playerId']);
      expect(statuses, [DengeConnectionStatus.connecting, DengeConnectionStatus.connected]);
      expect(messages, isEmpty, reason: 'welcome dinleyiciye iletilmez');
      expect(timers.activeCount, 0, reason: 'bağlantı zamanlayıcısı iptal edildi');
    });

    test('tek bağlantı ve tek akış aboneliği', () async {
      final t = await connected();
      expect(connection.connect(uri), isFalse);
      expect(connection.connect(Uri.parse('ws://baska:1/ws')), isFalse);
      expect(connector.created, hasLength(1));
      expect(t.listenCount, 1);
      expect(connection.connectAttempts, 1);
    });

    test('bağlantı zaman aşımı: welcome gelmezse hata ve temizlik', () async {
      connection.connect(uri);
      final t = connector.last;
      t.open();
      timers.advance(connection.connectTimeout - const Duration(milliseconds: 1));
      expect(connection.status, DengeConnectionStatus.connecting);
      timers.advance(const Duration(milliseconds: 1));
      expect(connection.status, DengeConnectionStatus.error);
      expect(connection.failure!.kind, ConnectionFailureKind.timeout);
      expect(connection.failure!.message, contains('zamanında yanıt vermedi'));
      expect(t.closed, isTrue);
      expect(t.cancelCount, 1);
      // Geç gelen welcome yeni durumu değiştirmez.
      t.serverSend(fx.raw('welcome'));
      await flush();
      expect(connection.status, DengeConnectionStatus.error);
    });

    test('sunucuya ulaşılamazsa anlaşılır hata; uygulama çökmez', () async {
      connection.connect(uri);
      connector.last.failToConnect(const SocketException('Connection refused'));
      await flush();
      expect(connection.status, DengeConnectionStatus.error);
      expect(connection.failure!.kind, ConnectionFailureKind.unreachable);
      expect(connection.failure!.message, contains('sunucusuna ulaşılamıyor'));
      expect(timers.activeCount, 0);
    });

    test('internet yokken (ad çözümlenemedi) ayrı ve anlaşılır hata (Aşama 8.5)', () async {
      connection.connect(uri);
      connector.last.failToConnect(const SocketException(
        "Failed host lookup: 'denge.melihugur.com'",
        osError: OSError('No address associated with hostname', 7),
      ));
      await flush();
      expect(connection.status, DengeConnectionStatus.error);
      expect(connection.failure!.kind, ConnectionFailureKind.offline);
      expect(connection.failure!.message, contains('İnternete bağlanılamıyor'));
    });

    test('bağlantı fabrikası fırlatırsa hata durumuna geçilir', () {
      connector.throwOnConnect = ArgumentError('kötü adres');
      expect(connection.connect(uri), isTrue);
      expect(connection.status, DengeConnectionStatus.error);
    });

    test('protokol dışı ilk mesaj bağlantıyı hatayla kapatır', () async {
      connection.connect(uri);
      final t = connector.last;
      t.serverSend(fx.raw('room_created'));
      await flush();
      expect(connection.status, DengeConnectionStatus.error);
      expect(connection.failure!.kind, ConnectionFailureKind.protocol);
      expect(t.closed, isTrue);
    });

    test('sunucu kapanış kodları anlaşılır mesaja çevrilir', () async {
      for (final (code, text) in [
        (1001, 'sunucu yeniden başlıyor olabilir'),
        (1008, 'çok fazla mesaj'),
        (1013, 'dolu'),
        (null, 'koptu'),
      ]) {
        final t = await connected();
        t.serverClose(code);
        await flush();
        expect(connection.status, DengeConnectionStatus.error);
        expect(connection.failure!.closeCode, code);
        expect(connection.failure!.message, contains(text));
      }
    });

    test('kullanıcı kapatınca durum disconnected; tekrar bağlanılabilir', () async {
      final first = await connected();
      connection.close();
      expect(connection.status, DengeConnectionStatus.disconnected);
      expect(connection.playerId, isNull);
      expect(first.closed, isTrue);
      expect(first.localCloseCode, 1000);
      expect(first.cancelCount, 1);
      expect(connection.failure, isNull);
      final second = await connected();
      expect(second, isNot(same(first)));
      expect(connector.created, hasLength(2));
    });

    test('eski bağlantıdan gecikmeli gelen olaylar yeni bağlantıyı etkilemez', () async {
      final old = await connected();
      connection.close();
      final fresh = await connected();
      final before = connection.stats.framesReceived;
      old.serverSend(fx.raw('room_created'));
      old.failToConnect(const SocketException('geç hata'));
      old.serverClose(1001);
      await flush();
      expect(connection.status, DengeConnectionStatus.connected);
      expect(connection.stats.framesReceived, before);
      expect(messages, isEmpty);
      fresh.serverSend(fx.raw('room_created'));
      await flush();
      expect(messages, hasLength(1));
    });

    test('dispose: abonelik, zamanlayıcı ve bekleyen istek kalmaz', () async {
      final t = await connected();
      final pending = connection.request(ClientRequest.listLevels());
      expect(timers.activeCount, 1);
      connection.dispose();
      await expectLater(
        pending,
        throwsA(isA<DengeRequestException>()
            .having((e) => e.kind, 'kind', RequestFailureKind.disconnected)),
      );
      expect(timers.activeCount, 0);
      expect(t.cancelCount, 1);
      expect(t.closed, isTrue);
      expect(connection.pendingRequestCount, 0);
      expect(() => connection.connect(uri), throwsStateError);
    });
  });

  group('istek ve yanıt', () {
    test('benzersiz requestId ve doğru eşleştirme (sıra dışı yanıtlar)', () async {
      final t = await connected();
      final a = connection.request(ClientRequest.listLevels());
      final b = connection.request(ClientRequest.createRoom());
      final ids = t.sentJson.map((m) => m['requestId']).toList();
      expect(ids.toSet(), hasLength(2));
      for (final id in ids) {
        expect(kRequestIdPattern.hasMatch(id! as String), isTrue);
      }
      t.serverSend(fx.withRequestId('room_created', ids[1]! as String));
      t.serverSend(fx.withRequestId('level_list', ids[0]! as String));
      expect(await b, isA<RoomUpdateMessage>());
      expect(await a, isA<LevelListMessage>());
      expect(connection.pendingRequestCount, 0);
      expect(timers.activeCount, 0);
      expect(messages.map((m) => m.type), ['room_created', 'level_list'],
          reason: 'yanıtlar durum için dinleyiciye de iletilir');
    });

    test('requestId içermeyen olaylar istek yanıtı sayılmaz', () async {
      final t = await connected();
      var done = false;
      final pending = connection.request(ClientRequest.setReady('ABC234', ready: true))
        ..then((_) => done = true, onError: (_) => done = true);
      t.serverSend(fx.raw('room_state_event_ready'));
      await flush();
      expect(done, isFalse);
      expect(messages.single.requestId, isNull);
      t.serverSend(fx.withRequestId('room_state_response_set_ready', t.lastRequestId));
      expect(await pending, isA<RoomUpdateMessage>());
    });

    test('hata yanıtı ilgili isteği hata koduyla tamamlar', () async {
      final t = await connected();
      final pending = connection.request(ClientRequest.joinRoom('ZZZZZZ'));
      t.serverSend(fx.withRequestId('error_room_not_found', t.lastRequestId));
      await expectLater(
        pending,
        throwsA(isA<DengeRequestException>()
            .having((e) => e.kind, 'kind', RequestFailureKind.serverError)
            .having((e) => e.code, 'code', 'ROOM_NOT_FOUND')),
      );
    });

    test('beklenmeyen yanıt türü istek hatasıdır', () async {
      final t = await connected();
      final pending = connection.request(ClientRequest.createRoom());
      t.serverSend(fx.withRequestId('level_list', t.lastRequestId));
      await expectLater(
        pending,
        throwsA(isA<DengeRequestException>()
            .having((e) => e.kind, 'kind', RequestFailureKind.unexpectedResponse)),
      );
    });

    test('zaman aşımı yaklaşık 5 sn; geç yanıt durumu yine iletir', () async {
      final t = await connected();
      final pending = connection.request(ClientRequest.createRoom());
      final id = t.lastRequestId;
      timers.advance(const Duration(milliseconds: 4999));
      expect(connection.pendingRequestCount, 1);
      timers.advance(const Duration(milliseconds: 1));
      await expectLater(
        pending,
        throwsA(isA<DengeRequestException>()
            .having((e) => e.kind, 'kind', RequestFailureKind.timeout)),
      );
      expect(connection.pendingRequestCount, 0);
      // Sunucuda işlem gerçekleşmiş olabilir: geç yanıt istek tamamlamaz ama
      // oda durumu için dinleyiciye iletilir.
      t.serverSend(fx.withRequestId('room_created', id));
      await flush();
      expect(messages.single, isA<RoomUpdateMessage>());
      expect(connection.stats.unmatchedResponses, 1);
      expect(t.sentJson.where((m) => m['type'] == 'create_room'), hasLength(1),
          reason: 'otomatik tekrar gönderim yok');
    });

    test('bağlantı kapanınca tüm bekleyen istekler temizlenir', () async {
      final t = await connected();
      final futures = [
        connection.request(ClientRequest.listLevels()),
        connection.request(ClientRequest.createRoom()),
      ];
      t.serverClose(1001);
      for (final f in futures) {
        await expectLater(
          f,
          throwsA(isA<DengeRequestException>()
              .having((e) => e.kind, 'kind', RequestFailureKind.disconnected)),
        );
      }
      expect(connection.pendingRequestCount, 0);
      expect(timers.activeCount, 0);
    });

    test('bekleyen istek üst sınırı', () async {
      await connected();
      final futures = [
        for (var i = 0; i < connection.maxPendingRequests; i++)
          connection.request(ClientRequest.listLevels()),
      ];
      await expectLater(
        connection.request(ClientRequest.listLevels()),
        throwsA(isA<DengeRequestException>()
            .having((e) => e.kind, 'kind', RequestFailureKind.tooManyPending)),
      );
      connection.close();
      for (final f in futures) {
        await expectLater(f, throwsA(isA<DengeRequestException>()));
      }
    });

    test('input bekleyen istek tablosuna eklenmez; hatası yanıt sayılmaz', () async {
      final t = await connected();
      expect(
        () => connection.request(
            ClientRequest.input(roomCode: 'ABC234', roundId: 'r', seq: 0, value: 0)),
        throwsArgumentError,
      );
      expect(
        connection.sendInput(
            ClientRequest.input(roomCode: 'ABC234', roundId: 'r1', seq: 3, value: 0.25)),
        isTrue,
      );
      expect(connection.pendingRequestCount, 0);
      expect(timers.activeCount, 0, reason: 'girdi için zaman aşımı yok');
      final sent = t.lastSent;
      expect(sent['type'], 'input');
      expect((sent['payload']! as Map)['value'], 0.25);
      t.serverSend(fx.withRequestId('error_round_mismatch_input', sent['requestId']! as String));
      await flush();
      expect(connection.stats.unmatchedResponses, 1);
      expect(connection.stats.inputsSent, 1);
    });

    test('bozuk, ikili ve bilinmeyen mesajlar bağlıyken durumu bozmaz', () async {
      final t = await connected();
      t.serverSend('{bozuk');
      t.serverSendBinary([1, 2, 3]);
      t.serverSend('{"v":1,"type":"future_event","payload":{}}');
      t.serverSend(fx.raw('welcome'));
      await flush();
      expect(connection.status, DengeConnectionStatus.connected);
      expect(connection.stats.invalidMessages, 1);
      expect(connection.stats.binaryFrames, 1);
      expect(connection.stats.unknownMessages, 2);
      expect(messages.single, isA<UnknownServerMessage>());
    });
  });

  test('taşımanın TimeoutException hatası zaman aşımı olarak raporlanır', () async {
    connection.connect(uri);
    connector.last.failToConnect(TimeoutException('tcp'));
    await flush();
    expect(connection.status, DengeConnectionStatus.error);
    expect(connection.failure!.kind, ConnectionFailureKind.timeout);
  });

  // Aşama 8.5: gerçek taşımanın hataları kullanıcıya anlaşılır nedenlerle gösterilir.
  group('bağlantı hatası sınıflandırması (describeConnectError)', () {
    test('internet yok: ad çözümlenemedi veya ağ erişilemez', () {
      for (final error in [
        const SocketException("Failed host lookup: 'denge.melihugur.com'"),
        const SocketException('x', osError: OSError('No address associated with hostname', 7)),
        const SocketException('Connection failed', osError: OSError('Network is unreachable', 101)),
      ]) {
        final f = describeConnectError(error);
        expect(f.kind, ConnectionFailureKind.offline, reason: '$error');
        expect(f.message, contains('Wi‑Fi veya mobil veri'));
      }
    });

    test('internet var, sunucuya ulaşılamıyor: ret, sıfırlama, yol yok', () {
      for (final error in [
        const SocketException('Connection refused', osError: OSError('Connection refused', 111)),
        const SocketException('Connection reset by peer', osError: OSError('Connection reset by peer', 104)),
        const SocketException('x', osError: OSError('No route to host', 113)),
        StateError('beklenmeyen'),
      ]) {
        final f = describeConnectError(error);
        expect(f.kind, ConnectionFailureKind.unreachable, reason: '$error');
        expect(f.message, contains('ulaşılamıyor'));
      }
    });

    test('TLS: sertifika doğrulanamadı → güvenli bağlantı hatası (atlanmaz)', () {
      for (final error in [
        const HandshakeException('CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate'),
        const CertificateException('kötü sertifika'),
        const TlsException('el sıkışması'),
      ]) {
        final f = describeConnectError(error);
        expect(f.kind, ConnectionFailureKind.tls, reason: '$error');
        expect(f.message, contains('Güvenli bağlantı kurulamadı'));
        expect(f.message, contains('tarih ve saat'));
      }
    });

    test('sunucunun HTTP reddi: 503 dolu, 429 hız sınırı, diğerleri kodla', () {
      expect(describeConnectError(const WebSocketException('not upgraded', 503)).message, contains('dolu'));
      expect(describeConnectError(const WebSocketException('not upgraded', 429)).message, contains('Bir dakika'));
      final other = describeConnectError(const WebSocketException('not upgraded', 403));
      expect(other.kind, ConnectionFailureKind.rejected);
      expect(other.httpStatus, 403);
      expect(other.message, contains('HTTP 403'));
    });

    test('zaman aşımı ve web_socket_channel sarmalı açılır', () {
      expect(describeConnectError(TimeoutException('tcp')).kind, ConnectionFailureKind.timeout);
      final wrapped = WebSocketChannelException.from(
          const SocketException("Failed host lookup: 'denge.melihugur.com'"));
      expect(describeConnectError(wrapped).kind, ConnectionFailureKind.offline);
      final wrappedTls = WebSocketChannelException.from(const HandshakeException('CERTIFICATE_VERIFY_FAILED'));
      expect(describeConnectError(wrappedTls).kind, ConnectionFailureKind.tls);
    });
  });
}
