import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'design/denge_theme.dart';
import 'multiplayer/multiplayer_controller.dart';
import 'network/server_endpoint.dart';
import 'platform/device_kind.dart';
import 'screens/home_screen.dart';
import 'sensors/accelerometer_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Sensör eksenleri cihaza bağlıdır; ekranın dönmemesi için portre sabitlenir.
  await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
    DeviceOrientation.portraitUp,
  ]);
  // Aşama 4.1: emülatöre özel adres yalnızca emülatörde önerilir. Defter
  // uygulama açık kaldığı sürece yaşar (son başarılı adres; disk yok).
  final deviceKind = await detectDeviceKind();
  runApp(DengeApp(serverAddresses: ServerAddressBook(deviceKind: deviceKind)));
}

class DengeApp extends StatelessWidget {
  const DengeApp({
    super.key,
    this.source = const SensorsPlusAccelerometerSource(),
    this.clock,
    this.createMultiplayerController,
    this.serverAddresses,
  });

  /// Testlerde sahte kaynak verilebilir.
  final AccelerometerSource source;
  final Duration Function()? clock;

  /// Multiplayer kontrolcüsü fabrikası (testlerde sahte bağlantı verilir).
  /// Verilmezse gerçek bağlantı ve [serverAddresses] kullanılır.
  final MultiplayerControllerFactory? createMultiplayerController;

  /// Uygulama ömrü boyunca sunucu adresi kaynağı ve son başarılı adres.
  final ServerAddressBook? serverAddresses;

  /// Yeniden bağlanma geçişleri yalnızca debug derlemede loglanır (token
  /// içermez).
  static void _debugLog(String message) {
    if (kDebugMode) debugPrint('[DengeMP] $message');
  }

  MultiplayerController _defaultMultiplayerController() =>
      MultiplayerController(log: _debugLog, addressBook: serverAddresses);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Denge',
      // Aşama 4.0: ortak tasarım sistemi (tüm ekranlar bu temayı kullanır).
      theme: DengeTheme.dark(),
      // Aşama 4.0: ana menü. "Oyna" multiplayer akışını açar; yerel kontrol
      // prototipi (ve oradan sensör ekranı) ikincil geliştirici erişimidir.
      // Rotalar ve yaşam döngüleri birbirinden bağımsızdır.
      home: HomeScreen(
        source: source,
        clock: clock,
        createMultiplayerController:
            createMultiplayerController ?? _defaultMultiplayerController,
      ),
    );
  }
}
