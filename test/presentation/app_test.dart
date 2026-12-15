import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kremote/app/app.dart';
import 'package:kremote/app/app_scope.dart';
import 'package:kremote/app/theme.dart';
import 'package:kremote/application/device_service.dart';
import 'package:kremote/application/network_scanner.dart';
import 'package:kremote/application/settings_service.dart';
import 'package:kremote/domain/entities/remote_device.dart';
import 'package:kremote/domain/entities/remote_key.dart';
import 'package:kremote/infrastructure/controller_factory.dart';
import 'package:kremote/infrastructure/protocols/android_tv/android_tv_certificate.dart';
import 'package:kremote/infrastructure/protocols/bluetooth_hid/bluetooth_hid_channel.dart';
import 'package:kremote/presentation/screens/home_screen.dart';
import 'package:kremote/presentation/screens/about_screen.dart';
import 'package:kremote/presentation/widgets/dpad.dart';
import 'package:kremote/presentation/widgets/remote_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

/// Identidade pré-gerada: evita geração RSA (isolate real) dentro dos testes de widget.
final ClientIdentity _identity = ClientIdentity.generate();

Future<Widget> buildApp({List<RemoteDevice> devices = const []}) async {
  SharedPreferences.setMockInitialValues({});
  final creds = MemoryCredentialStore()..data[ControllerFactory.appIdentityKey] = _identity.toCredentials();
  final pins = MemoryPinStore();
  final svc = DeviceService(
    repository: MemoryDeviceRepository()..saved = devices,
    credentials: creds,
    pins: pins,
    factory: ControllerFactory(credentials: creds, pins: pins),
  );
  await svc.load();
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
  testWidgets('estado vazio convida a adicionar dispositivo', (tester) async {
    await tester.pumpWidget(await buildApp());
    await tester.pumpAndSettle();
    expect(find.text('Nenhum dispositivo'), findsOneWidget);
    expect(find.text('Adicionar dispositivo'), findsOneWidget);
  });

  testWidgets('tela inicial lista os aparelhos como botões e abre o controle ao tocar', (tester) async {
    await tester.pumpWidget(
      await buildApp(
        devices: [
          device(id: 'a', name: 'Sala'),
          device(id: 'b', name: 'Quarto'),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Qual aparelho você quer controlar?'), findsOneWidget);
    expect(find.text('Sala'), findsOneWidget);
    expect(find.text('Quarto'), findsOneWidget);
    expect(find.byType(DPad), findsNothing, reason: 'o controle só abre depois da escolha');
    await tester.tap(find.text('Sala'));
    await tester.pumpAndSettle();
    expect(find.text('Sala'), findsOneWidget);
    expect(find.byType(DPad), findsOneWidget);
    // Sem credenciais o app primeiro verifica se a TV já o reconhece (E/S
    // real); sem resposta, o fluxo de emparelhamento abre sozinho.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pumpAndSettle();
    expect(find.text('Emparelhar com Sala'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Emparelhar'), findsOneWidget, reason: 'chip de estado indica pendência');
    // Alterna de dispositivo pelo seletor.
    await tester.tap(find.text('Sala'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Quarto').last);
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pumpAndSettle();
    expect(
      find.text('Emparelhar com Quarto'),
      findsOneWidget,
      reason: 'troca para aparelho não emparelhado abre o fluxo',
    );
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Quarto'), findsOneWidget);
    // Painéis
    await tester.tap(find.text('Números'));
    await tester.pumpAndSettle();
    expect(find.text('5'), findsOneWidget);
  });

  test('tela inicial ordena por disponibilidade: ligado, repouso, verificando, fora da rede', () async {
    SharedPreferences.setMockInitialValues({});
    final creds = MemoryCredentialStore();
    final pins = MemoryPinStore();
    final presence = <String, bool>{'on': true, 'off': false};
    final svc = DeviceService(
      repository: MemoryDeviceRepository()
        ..saved = [
          device(id: 'off', name: 'Alfa', host: '10.0.0.1'),
          device(id: 'on', name: 'Zeta', host: '10.0.0.2'),
          device(id: 'unk', name: 'Beta', host: '10.0.0.3'),
        ],
      credentials: creds,
      pins: pins,
      factory: ControllerFactory(credentials: creds, pins: pins),
      probe: (host, port) async => presence[host == '10.0.0.1' ? 'off' : 'on'] ?? false,
    );
    await svc.load();
    await svc.probePresence(svc.devices.firstWhere((d) => d.id == 'off'));
    await svc.probePresence(svc.devices.firstWhere((d) => d.id == 'on'));
    expect(HomeScreenState.ordered(svc).map((d) => d.id), ['on', 'unk', 'off']);
  });

  testWidgets('temas constroem sem erro e o alto contraste tem borda', (tester) async {
    for (final m in AppThemeMode.values) {
      final theme = KRemoteTheme.of(m);
      expect(theme.colorScheme, isNotNull);
      final style = theme.extension<RemoteButtonStyle>()!;
      if (m == AppThemeMode.highContrast) expect(style.border.width, greaterThan(0));
    }
  });

  testWidgets('DPad mapeia toques por setor', (tester) async {
    final hits = <RemoteKey>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: KRemoteTheme.of(AppThemeMode.dark),
        home: Center(child: DPad(size: 200, onKey: hits.add)),
      ),
    );
    final center = tester.getCenter(find.byType(DPad));
    await tester.tapAt(center);
    await tester.tapAt(center + const Offset(0, -80));
    await tester.tapAt(center + const Offset(80, 0));
    await tester.tapAt(center + const Offset(0, 80));
    await tester.tapAt(center + const Offset(-80, 0));
    expect(hits, [RemoteKey.ok, RemoteKey.up, RemoteKey.right, RemoteKey.down, RemoteKey.left]);
  });

  testWidgets('RemoteButton desabilitado não dispara', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: KRemoteTheme.of(AppThemeMode.light),
        home: Center(
          child: RemoteButton(icon: Icons.home, enabled: false, onTap: () => taps++),
        ),
      ),
    );
    await tester.tap(find.byType(RemoteButton));
    expect(taps, 0);
  });

  testWidgets('Sobre e créditos declara gratuidade, código aberto e o repositório', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
    await tester.pumpAndSettle();
    expect(find.textContaining('é e sempre será gratuito e de código aberto'), findsOneWidget);
    expect(find.text('github.com/khoriati/kRemote'), findsOneWidget);
    expect(find.text('Marcos Khoriati (KHORI)'), findsOneWidget);
    expect(find.text('linkedin.com/in/khoriati'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('projeto independente'), 200);
    expect(find.textContaining('projeto independente'), findsOneWidget);
  });
}
