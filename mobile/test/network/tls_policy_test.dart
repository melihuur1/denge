import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Aşama 8.5: TLS sertifika doğrulaması hiçbir koşulda kapatılmaz.
//
// Uygulama kaynaklarında doğrulamayı atlatan veya güven deposunu değiştiren
// hiçbir API kullanılmamalıdır. Bu test, ileride yanlışlıkla eklenmesini
// (ör. hata ayıklarken "geçici" bir badCertificateCallback) yakalar.
void main() {
  test('lib/ altında TLS doğrulamasını atlatan API kullanılmaz', () {
    final forbidden = <RegExp>[
      RegExp(r'badCertificateCallback'),
      RegExp(r'onBadCertificate'),
      RegExp(r'HttpOverrides'),
      RegExp(r'SecurityContext\s*\('),
      RegExp(r'setTrustedCertificates'),
      RegExp(r'withTrustedRoots\s*:\s*false'),
    ];
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        for (final pattern in forbidden) {
          if (pattern.hasMatch(code)) offenders.add('${entity.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('gerçek taşıma varsayılan HttpClient ile bağlanır ve release’te yalnızca wss açar', () {
    final source = File('lib/network/socket_transport.dart').readAsStringSync();
    expect(source, contains('HttpClient()'));
    expect(source, contains("kReleaseMode && uri.scheme != 'wss'"));
  });
}
