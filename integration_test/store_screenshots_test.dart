// Gera as capturas de tela da App Store / Google Play com aparelhos de
// demonstração (nenhuma TV real é contatada).
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/store_screenshots_test.dart -d <simulador>
//
// As imagens saem em build/store_screenshots/<plataforma>/.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kremote/app/app.dart';
import 'package:kremote/app/app_scope.dart';
import 'package:kremote/application/device_service.dart';
import 'package:kremote/application/network_scanner.dart';
import 'package:kremote/application/settings_service.dart';
import 'package:kremote/domain/entities/app_shortcut.dart';
import 'package:kremote/domain/entities/connection_state.dart';
import 'package:kremote/domain/entities/remote_device.dart';
import 'package:kremote/domain/entities/remote_key.dart';
import 'package:kremote/domain/ports/remote_controller.dart';
import 'package:kremote/infrastructure/controller_factory.dart';
import 'package:kremote/infrastructure/protocols/bluetooth_hid/bluetooth_hid_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fakes.dart';

/// Controlador sempre conectado, sem rede.
class _DemoController extends RemoteController {
  _DemoController(this.device);

  @override
  final RemoteDevice device;

  @override
  Stream<DeviceConnectionState> get connectionState => Stream.value(DeviceConnectionState.connected);
  @override
  DeviceConnectionState get currentState => DeviceConnectionState.connected;
  @override
  Set<RemoteKey> get supportedKeys => RemoteKey.values.toSet();
  @override
  Set<RemoteCapability> get capabilities => {
    RemoteCapability.textInput,
    RemoteCapability.appLaunch,
    RemoteCapability.volumeLevel,
    RemoteCapability.voiceInput,
  };
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> sendKey(RemoteKey key, {KeyPress press = KeyPress.short}) async {}
  @override
  Future<void> sendText(String text) async {}
  @override
  Future<void> launchApp(AppShortcut app) async {}
  @override
  bool supportsApp(AppShortcut app) => true;
}

class _DemoFactory extends ControllerFactory {
  _DemoFactory({required super.credentials, required super.pins}) : super(voice: () => null);

  @override
  Future<RemoteController> create(RemoteDevice d) async => _DemoController(d);
  @override
  bool hasPairedCredentials(Map<String, String>? creds, RemoteProtocol p) => true;
}

const _demo = [
  ('sala', 'TV da Sala', '192.168.0.20', 6466, RemoteProtocol.androidTv),
  ('quarto', 'TV do Quarto', '192.168.0.21', 8002, RemoteProtocol.samsungTizen),
  ('escritorio', 'Escritório', '192.168.0.22', 3001, RemoteProtocol.lgWebOs),
  ('roku', 'Roku da Varanda', '192.168.0.23', 8060, RemoteProtocol.roku),
];

Future<Widget> _app() async {
  SharedPreferences.setMockInitialValues({});
  final creds = MemoryCredentialStore();
  final pins = MemoryPinStore();
  final svc = DeviceService(
    repository: MemoryDeviceRepository()
      ..saved = [
        for (final (id, name, host, port, protocol) in _demo)
          RemoteDevice(id: id, name: name, host: host, port: port, protocol: protocol),
      ],
    credentials: creds,
    pins: pins,
    factory: _DemoFactory(credentials: creds, pins: pins),
    probe: (host, port) async => host != '192.168.0.23',
  );
  await svc.load();
  for (final d in svc.devices) {
    unawaited(svc.probePresence(d));
  }
  final settings = SettingsService();
  await settings.load();
  return AppScope(
    devices: svc,
    settings: settings,
    scanner: NetworkScanner(FakeDiscovery(const [])),
    bluetooth: const BluetoothHidChannel(),
    child: const KRemoteApp(),
  );
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('capturas da loja', (tester) async {
    await tester.pumpWidget(await _app());
    await tester.pumpAndSettle(const Duration(seconds: 1));
    if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();

    Future<void> shot(String name) async {
      // Espera a transição de página terminar por completo antes de capturar:
      // só o pumpAndSettle já devolveu no meio da animação.
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      await binding.takeScreenshot(name);
    }

    await shot('01-inicio');

    await tester.tap(find.text('TV da Sala'));
    await shot('02-controle');

    await tester.tap(find.text('Mídia'));
    await shot('03-midia');

    await tester.tap(find.text('Números'));
    await shot('04-numeros');

    await tester.tap(find.byTooltip('Mais'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sobre e créditos'));
    await shot('05-sobre');
  });
}
