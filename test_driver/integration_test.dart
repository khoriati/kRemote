import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

/// Grava as capturas pedidas por `binding.takeScreenshot` no host.
///
/// Com `SIM_UDID` definido (simulador iOS), captura a tela inteira pelo
/// `simctl` — tamanho exato exigido pela App Store e barra de status
/// sobrescrita. Sem ele, grava a imagem que o próprio Flutter devolveu.
Future<void> main() => integrationDriver(
  onScreenshot: (name, bytes, [args]) async {
    final dir = Directory(Platform.environment['SCREENSHOT_DIR'] ?? 'build/store_screenshots');
    await dir.create(recursive: true);
    final path = '${dir.path}/$name.png';
    final udid = Platform.environment['SIM_UDID'];
    if (udid != null && udid.isNotEmpty) {
      final r = await Process.run('xcrun', ['simctl', 'io', udid, 'screenshot', path]);
      return r.exitCode == 0;
    }
    await File(path).writeAsBytes(bytes);
    return true;
  },
);
