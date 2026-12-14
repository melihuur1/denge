import 'package:denge/network/protocol.dart';
import 'package:denge/network/server_endpoint.dart';
import 'package:denge/platform/device_kind.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Aşama 4.1: sunucu adresi kaynağı, son başarılı adres ve cihaz türü.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ServerAddressBook', () {
    test('fiziksel/bilinmeyen cihaz ve yapılandırma yok: adres boş (emülatör adresi önerilmez)', () {
      for (final kind in [DeviceKind.physical, DeviceKind.unknown]) {
        final book = ServerAddressBook(deviceKind: kind, configuredAddress: '');
        expect(book.initial, (address: '', source: ServerAddressSource.none), reason: kind.name);
        expect(book.initial.address.contains('10.0.2.2'), isFalse);
      }
    });

    test('emülatörde bilgisayardaki sunucu (10.0.2.2) önerilir', () {
      final book = ServerAddressBook(deviceKind: DeviceKind.emulator, configuredAddress: '');
      expect(book.initial, (address: kEmulatorServerAddress, source: ServerAddressSource.emulator));
      expect(kEmulatorServerAddress, kDefaultServerAddress);
    });

    test('derleme yapılandırması (DENGE_SERVER_URL) emülatör ve fiziksel cihazda önceliklidir', () {
      for (final kind in DeviceKind.values) {
        final book = ServerAddressBook(deviceKind: kind, configuredAddress: ' wss://ornek.invalid/ws ');
        expect(book.initial, (address: 'wss://ornek.invalid/ws', source: ServerAddressSource.configured));
        expect(book.configuredAddressInvalid, isFalse);
      }
    });

    test('geçersiz yapılandırma yok sayılır ve işaretlenir', () {
      final book = ServerAddressBook(deviceKind: DeviceKind.physical, configuredAddress: 'http://x/ws');
      expect(book.initial.source, ServerAddressSource.none);
      expect(book.configuredAddress, isNull);
      expect(book.configuredAddressInvalid, isTrue);
    });

    test('derlemede tanımlı gerçek sunucu adresi yok (bu aşamada belirlenmedi)', () {
      expect(kConfiguredServerAddress, isEmpty);
    });

    test('son başarılı adres en yüksek önceliktedir; geçersiz adres kaydedilmez', () {
      final book = ServerAddressBook(deviceKind: DeviceKind.emulator, configuredAddress: 'wss://ornek.invalid/ws');
      book.rememberSuccess('  ws://192.0.2.10:18080/ws ');
      expect(book.initial, (address: 'ws://192.0.2.10:18080/ws', source: ServerAddressSource.remembered));
      book.rememberSuccess('ftp://bozuk');
      expect(book.lastSuccessful, 'ws://192.0.2.10:18080/ws');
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
