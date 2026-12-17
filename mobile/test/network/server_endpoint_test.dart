import 'package:denge/network/protocol.dart';
import 'package:denge/network/server_endpoint.dart';
import 'package:denge/platform/device_kind.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Aşama 4.1: sunucu adresi kaynağı, son başarılı adres ve cihaz türü.
// Aşama 8.5: canlı sunucu varsayılanı ve derleme türüne göre bağlantı politikası.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ServerAddressBook (debug/profile derleme)', () {
    ServerAddressBook debugBook(DeviceKind kind, {String configured = ''}) =>
        ServerAddressBook(deviceKind: kind, configuredAddress: configured, releaseMode: false);

    test('fiziksel/bilinmeyen cihaz ve yapılandırma yok: canlı sunucu (emülatör adresi önerilmez)', () {
      for (final kind in [DeviceKind.physical, DeviceKind.unknown]) {
        final book = debugBook(kind);
        expect(book.initial, (address: kProductionServerAddress, source: ServerAddressSource.production),
            reason: kind.name);
        expect(book.initial.address.contains('10.0.2.2'), isFalse);
      }
    });

    test('emülatörde bilgisayardaki yerel sunucu (10.0.2.2) önerilir', () {
      final book = debugBook(DeviceKind.emulator);
      expect(book.initial, (address: kEmulatorServerAddress, source: ServerAddressSource.emulator));
      expect(kEmulatorServerAddress, kDefaultServerAddress);
    });

    test('derleme yapılandırması (DENGE_SERVER_URL) emülatör ve fiziksel cihazda önceliklidir', () {
      for (final kind in DeviceKind.values) {
        final book = debugBook(kind, configured: ' wss://ornek.invalid/ws ');
        expect(book.initial, (address: 'wss://ornek.invalid/ws', source: ServerAddressSource.configured));
        expect(book.configuredAddressInvalid, isFalse);
      }
    });

    test('geçersiz yapılandırma yok sayılır, işaretlenir; canlı sunucuya düşülür', () {
      final book = debugBook(DeviceKind.physical, configured: 'http://x/ws');
      expect(book.initial.source, ServerAddressSource.production);
      expect(book.configuredAddress, isNull);
      expect(book.configuredAddressInvalid, isTrue);
    });

    test('derlemede ayrıca tanımlı sunucu adresi yok (varsayılan canlı sunucu kullanılır)', () {
      expect(kConfiguredServerAddress, isEmpty);
    });

    test('son başarılı adres en yüksek önceliktedir; geçersiz adres kaydedilmez', () {
      final book = debugBook(DeviceKind.emulator, configured: 'wss://ornek.invalid/ws');
      book.rememberSuccess('  ws://192.0.2.10:18080/ws ');
      expect(book.initial, (address: 'ws://192.0.2.10:18080/ws', source: ServerAddressSource.remembered));
      book.rememberSuccess('ftp://bozuk');
      expect(book.lastSuccessful, 'ws://192.0.2.10:18080/ws');
    });

    test('geliştirici derlemesi yerel ws:// ve elle adres girmeye izin verir', () {
      final book = debugBook(DeviceKind.physical);
      expect(book.allowsInsecure, isTrue);
      expect(book.allowsCustomAddress, isTrue);
      final local = debugBook(DeviceKind.physical, configured: 'ws://192.168.1.20:8080/ws');
      expect(local.initial, (address: 'ws://192.168.1.20:8080/ws', source: ServerAddressSource.configured));
    });
  });

  group('ServerAddressBook (release derleme, Aşama 8.5)', () {
    ServerAddressBook releaseBook(DeviceKind kind, {String configured = ''}) =>
        ServerAddressBook(deviceKind: kind, configuredAddress: configured, releaseMode: true);

    test('canlı sunucu sabiti: wss, denge.melihugur.com, /ws; güvenli doğrulamadan geçer', () {
      expect(kProductionServerAddress, 'wss://denge.melihugur.com/ws');
      final parsed = parseServerAddress(kProductionServerAddress, allowInsecure: false);
      expect(parsed.isValid, isTrue);
      expect(parsed.uri!.scheme, 'wss');
      expect(parsed.uri!.host, 'denge.melihugur.com');
      expect(parsed.uri!.path, '/ws');
      expect(parsed.uri!.hasPort, isFalse, reason: 'varsayılan 443');
    });

    test('her cihazda (emülatör dahil) varsayılan canlı sunucudur; yerel adres önerilmez', () {
      for (final kind in DeviceKind.values) {
        final book = releaseBook(kind);
        expect(book.initial, (address: kProductionServerAddress, source: ServerAddressSource.production),
            reason: kind.name);
      }
    });

    test('kullanıcı adres giremez ve şifresiz ws:// izinli değildir', () {
      final book = releaseBook(DeviceKind.physical);
      expect(book.allowsCustomAddress, isFalse);
      expect(book.allowsInsecure, isFalse);
    });

    test('derleme yapılandırmasındaki ws:// adres yok sayılır ve işaretlenir', () {
      final book = releaseBook(DeviceKind.emulator, configured: 'ws://10.0.2.2:8080/ws');
      expect(book.configuredAddress, isNull);
      expect(book.configuredAddressInvalid, isTrue);
      expect(book.initial, (address: kProductionServerAddress, source: ServerAddressSource.production));
    });

    test('derleme yapılandırmasındaki wss:// adres kullanılır', () {
      final book = releaseBook(DeviceKind.physical, configured: 'wss://deneme.example.com/ws');
      expect(book.initial, (address: 'wss://deneme.example.com/ws', source: ServerAddressSource.configured));
    });

    test('şifresiz adres "son başarılı" olarak da hatırlanmaz', () {
      final book = releaseBook(DeviceKind.physical);
      book.rememberSuccess('ws://192.0.2.10:18080/ws');
      expect(book.lastSuccessful, isNull);
      book.rememberSuccess(kProductionServerAddress);
      expect(book.initial, (address: kProductionServerAddress, source: ServerAddressSource.remembered));
    });
  });

  group('detectDeviceKind', () {
    const channel = MethodChannel('denge/device-test');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<DeviceKind> withReply(Object? Function(MethodCall call) reply) {
      messenger.setMockMethodCallHandler(channel, (call) async => reply(call));
      return detectDeviceKind(channel: channel, isAndroid: true);
    }

    test('Android dışında kanal sorulmaz: bilinmiyor', () async {
      var asked = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        asked = true;
        return true;
      });
      expect(await detectDeviceKind(channel: channel, isAndroid: false), DeviceKind.unknown);
      expect(asked, isFalse);
    });

    test('kanal yanıtı: true → emülatör, false → fiziksel, null → bilinmiyor', () async {
      expect(await withReply((call) {
        expect(call.method, 'isEmulator');
        return true;
      }), DeviceKind.emulator);
      expect(await withReply((_) => false), DeviceKind.physical);
      expect(await withReply((_) => null), DeviceKind.unknown);
    });

    test('kanal hatası veya eksik kanal: bilinmiyor (fiziksel gibi davranılır)', () async {
      expect(await withReply((_) => throw PlatformException(code: 'x')), DeviceKind.unknown);
      expect(await detectDeviceKind(channel: const MethodChannel('denge/yok'), isAndroid: true),
          DeviceKind.unknown);
      expect(DeviceKind.unknown.isEmulator, isFalse);
    });
  });
}
