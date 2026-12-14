// Aşama 4.1: cihaz türü (emülatör / fiziksel). Emülatöre özel sunucu adresi
// (10.0.2.2) yalnızca emülatörde önerilir; fiziksel cihazda bu adres doğru
// bağlantı adresiymiş gibi gösterilmez.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

enum DeviceKind {
  emulator,
  physical,

  /// Algılanamadı (Android dışı platform, kanal yok veya zaman aşımı).
  /// Güvenli taraf: fiziksel cihaz gibi davranılır.
  unknown;

  bool get isEmulator => this == DeviceKind.emulator;
}

/// Android'de `MainActivity` içindeki `denge/device` kanalını sorar.
/// Hiçbir durumda istisna fırlatmaz.
Future<DeviceKind> detectDeviceKind({
  MethodChannel channel = const MethodChannel('denge/device'),
  Duration timeout = const Duration(seconds: 1),
  bool? isAndroid,
}) async {
  if (!(isAndroid ?? Platform.isAndroid)) return DeviceKind.unknown;
  try {
    final result = await channel.invokeMethod<bool>('isEmulator').timeout(timeout);
    if (result == null) return DeviceKind.unknown;
    return result ? DeviceKind.emulator : DeviceKind.physical;
  } on PlatformException {
    return DeviceKind.unknown;
  } on MissingPluginException {
    return DeviceKind.unknown;
  } on TimeoutException {
    return DeviceKind.unknown;
  }
}
