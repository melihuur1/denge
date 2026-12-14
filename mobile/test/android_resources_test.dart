// Aşama 5.0: Android görsel kimliği ve yayın yapılandırması. Kaynak dosyaları
// metin olarak denetlenir (derleme gerektirmez); renkler uygulama temasıyla
// (DengeColors) eşleşmelidir. Testler paket kökünden (mobile/) çalışır.

import 'dart:io';
import 'dart:typed_data';

import 'package:denge/design/denge_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _res = 'android/app/src/main/res';

String _read(String path) => File(path).readAsStringSync();

/// `#AARRGGBB` / `#RRGGBB` (büyük harf) biçiminde renk.
String _hex(Color c, {bool alpha = false}) {
  final v = c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase();
  return '#${alpha ? v : v.substring(2)}';
}

/// PNG başlığından (IHDR) genişlik × yükseklik.
(int, int) _pngSize(String path) {
  final b = ByteData.sublistView(File(path).readAsBytesSync());
  expect(b.getUint32(0), 0x89504E47, reason: '$path PNG değil');
  return (b.getUint32(16), b.getUint32(20));
}

void main() {
  test('uygulama adı "Denge"; simge mipmap/ic_launcher; application ID değişmedi', () {
    final manifest = _read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('android:label="Denge"'));
    expect(manifest, contains('android:icon="@mipmap/ic_launcher"'));
    expect(manifest, contains('android.permission.INTERNET'), reason: 'release dahil WebSocket');
    final gradle = _read('android/app/build.gradle.kts');
    expect(gradle, contains('applicationId = "com.melihuur1.denge"'));
    expect(gradle, contains('namespace = "com.melihuur1.denge"'));
  });

  test('adaptive icon: lacivert arka plan, logo ön katmanı, temalı (tek renkli) katman', () {
    final xml = _read('$_res/mipmap-anydpi-v26/ic_launcher.xml');
    expect(xml, contains('<adaptive-icon'));
    expect(xml, contains('<background android:drawable="@color/denge_background"'));
    expect(xml, contains('<foreground android:drawable="@drawable/ic_launcher_foreground"'));
    expect(xml, contains('<monochrome android:drawable="@drawable/ic_launcher_monochrome"'));
    expect(_read('$_res/values/colors.xml'),
        contains('<color name="denge_background">${_hex(DengeColors.background, alpha: true)}</color>'));
  });

  test('logo ön katmanı uygulama logosunun renklerini kullanır ve 108 dp tuvaldedir', () {
    final fg = _read('$_res/drawable/ic_launcher_foreground.xml');
    expect(fg, contains('android:viewportWidth="108"'));
    for (final c in [
      DengeColors.surface,
      DengeColors.textPrimary,
      DengeColors.playerX,
      DengeColors.playerY,
      DengeColors.goal,
    ]) {
      expect(fg, contains(_hex(c)), reason: '${_hex(c)} logoda kullanılmalı');
    }
    final mono = _read('$_res/drawable/ic_launcher_monochrome.xml');
    expect(RegExp(r'#[0-9A-F]{6,8}').allMatches(mono).map((m) => m[0]).toSet(), {'#FFFFFFFF'},
        reason: 'temalı simge tek renk');
  });

  test('eski Android (7.x) için PNG simgeler doğru boyutlarda', () {
    const sizes = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192};
    for (final MapEntry(key: density, value: px) in sizes.entries) {
      expect(_pngSize('$_res/mipmap-$density/ic_launcher.png'), (px, px), reason: density);
    }
  });

  test('açılış ekranı: lacivert zemin + logo; Android 12+ sistem açılış ekranı; beyaz pencere yok', () {
    for (final path in ['$_res/drawable/launch_background.xml', '$_res/drawable-v21/launch_background.xml']) {
      final xml = _read(path);
      expect(xml, contains('@color/denge_background'), reason: path);
      expect(xml, contains('@drawable/ic_launcher_foreground'), reason: path);
      expect(xml, isNot(contains('white')), reason: path);
    }
    final styles = _read('$_res/values/styles.xml');
    expect(styles, contains('<item name="android:windowBackground">@drawable/launch_background</item>'));
    expect(styles, contains('<item name="android:windowBackground">@color/denge_background</item>'),
        reason: 'NormalTheme: Flutter başlarken lacivert');
    expect(styles, isNot(contains('Theme.Light')));
    final v31 = _read('$_res/values-v31/styles.xml');
    expect(v31, contains('<item name="android:windowSplashScreenBackground">@color/denge_background</item>'));
    expect(v31, contains('<item name="android:windowSplashScreenAnimatedIcon">@drawable/ic_launcher_foreground</item>'));
    // values-night, values-v31'deki açılış ekranı özniteliklerini gölgelerdi.
    expect(Directory('$_res/values-night').existsSync(), isFalse);
  });
}
