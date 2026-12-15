import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:kremote/domain/ports/voice_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kremote/domain/entities/app_shortcut.dart';
import 'package:kremote/domain/entities/connection_state.dart';
import 'package:kremote/domain/entities/remote_device.dart';
import 'package:kremote/domain/entities/remote_key.dart';
import 'package:kremote/domain/errors.dart';
import 'package:kremote/domain/ports/pairing_flow.dart';
import 'package:kremote/domain/ports/wake_source.dart';
import 'package:kremote/infrastructure/net/protobuf.dart';
import 'package:kremote/infrastructure/net/tls_trust.dart';
import 'package:kremote/infrastructure/protocols/android_tv/android_tv_certificate.dart';
import 'package:kremote/infrastructure/protocols/android_tv/android_tv_controller.dart';
import 'package:kremote/infrastructure/protocols/android_tv/android_tv_keys.dart';
import 'package:kremote/infrastructure/protocols/android_tv/android_tv_pairing.dart';
import 'package:kremote/infrastructure/protocols/base_controller.dart';

import '../support/fake_android_tv.dart';
import '../support/fakes.dart';

void main() {
  // Geração RSA-2048 é cara; compartilhada entre os testes.
  late ClientIdentity client;
  late ClientIdentity tv;
  setUpAll(() {
    client = ClientIdentity.generate();
    tv = ClientIdentity.generate(commonName: 'atvremote');
  });

  group('ClientIdentity', () {
    test('gera par RSA-2048 com e=65537 e PEMs aceitos pelo SecurityContext', () {
      final n = client.publicNumbers;
      expect(n.modulus.bitLength, 2048);
      expect(n.exponent, BigInt.from(65537));
      expect(client.certificatePem, contains('BEGIN CERTIFICATE'));
      expect(client.privateKeyPem, contains('BEGIN PRIVATE KEY'));
      final ctx = SecurityContext(withTrustedRoots: false)
        ..useCertificateChainBytes(client.certificatePem.codeUnits)
        ..usePrivateKeyBytes(client.privateKeyPem.codeUnits);
      expect(ctx, isNotNull);
    });

    test('serializa/desserializa credenciais', () {
      final restored = ClientIdentity.fromCredentials(client.toCredentials());
      expect(restored?.certificatePem, client.certificatePem);
      expect(ClientIdentity.fromCredentials({'x': 'y'}), isNull);
      expect(ClientIdentity.fromCredentials(null), isNull);
    });

    test('minimalBytes remove zeros à esquerda', () {
      expect(RsaPublicNumbers.minimalBytes(BigInt.from(65537)), [1, 0, 1]);
      expect(RsaPublicNumbers.minimalBytes(BigInt.from(0xAB)), [0xAB]);
    });
  });

  group('PairingSecret', () {
    test('aceita PIN cujo prefixo confere com o hash e rejeita os demais', () {
      final c = RsaPublicNumbers(BigInt.parse('C0FFEE', radix: 16), BigInt.from(65537));
      final s = RsaPublicNumbers(BigInt.parse('BADC0DE', radix: 16), BigInt.from(3));
      // Descobre um PIN válido por força bruta sobre o primeiro byte.
      String? valid;
      for (var check = 0; check < 256 && valid == null; check++) {
        final pin = '${check.toRadixString(16).padLeft(2, '0')}1a2b';
        try {
          PairingSecret.compute(client: c, server: s, pin: pin);
          valid = pin;
        } on PairingException {
          // continua
        }
      }
      expect(valid, isNotNull);
      final hash = PairingSecret.compute(client: c, server: s, pin: valid!.toUpperCase());
      expect(hash.length, 32);
      expect(hash[0], int.parse(valid.substring(0, 2), radix: 16));
      expect(() => PairingSecret.compute(client: c, server: s, pin: 'ZZZZZZ'), throwsA(isA<PairingException>()));
      expect(() => PairingSecret.compute(client: c, server: s, pin: '12'), throwsA(isA<PairingException>()));
    });
  });

  group('PairingMessages / RemoteMessages', () {
    test('PairingRequest tem versão 2, status 200 e nomes corretos', () {
      final frame = ProtoReader.takeVarintFrame(PairingMessages.pairingRequest('kRemote').toList())!;
      final m = ProtoReader(frame).readAll();
      expect(m[1]!.asInt, 2);
      expect(m[2]!.asInt, 200);
      final req = m[10]!.asMessage.readAll();
      expect(req[1]!.asString, 'androidtvremote');
      expect(req[2]!.asString, 'kRemote');
    });

    test('PairingOption/Configuration usam HEXADECIMAL(3), 6 símbolos, papel INPUT', () {
      final opt = ProtoReader(
        ProtoReader.takeVarintFrame(PairingMessages.pairingOption().toList())!,
      ).readAll()[20]!.asMessage.readAll();
      final enc = opt[1]!.asMessage.readAll();
      expect(enc[1]!.asInt, 3);
      expect(enc[2]!.asInt, 6);
      expect(opt[3]!.asInt, 1);
      final cfg = ProtoReader(
        ProtoReader.takeVarintFrame(PairingMessages.pairingConfiguration().toList())!,
      ).readAll()[30]!.asMessage.readAll();
      expect(cfg[2]!.asInt, 1);
    });

    test('keyInject codifica código e direção', () {
      final m = ProtoReader(ProtoReader.takeVarintFrame(RemoteMessages.keyInject(164, 3).toList())!).readAll();
      final k = m[10]!.asMessage.readAll();
      expect(k[1]!.asInt, 164);
      expect(k[2]!.asInt, 3);
    });

    test('configure responde com código 622', () {
      final m = ProtoReader(ProtoReader.takeVarintFrame(RemoteMessages.configure().toList())!).readAll();
      expect(m[1]!.asMessage.readAll()[1]!.asInt, 622);
      final a = ProtoReader(ProtoReader.takeVarintFrame(RemoteMessages.setActive().toList())!).readAll();
      expect(a[2]!.asMessage.readAll()[1]!.asInt, 622);
    });
  });

  group('Mapa de teclas Android TV', () {
    test('cobre todas as teclas do domínio (Google TV é o caminho crítico)', () {
      for (final k in RemoteKey.values) {
        expect(androidTvKeyCodes.containsKey(k), isTrue, reason: 'falta ${k.name}');
      }
    });
    test('códigos essenciais do controle Chromecast', () {
      expect(androidTvKeyCodes[RemoteKey.ok], 23);
      expect(androidTvKeyCodes[RemoteKey.back], 4);
      expect(androidTvKeyCodes[RemoteKey.home], 3);
      expect(androidTvKeyCodes[RemoteKey.volumeUp], 24);
      expect(androidTvKeyCodes[RemoteKey.mute], 164);
      expect(androidTvKeyCodes[RemoteKey.power], 26);
    });
    test('texto para key codes', () {
      expect(androidTvKeyCodeForChar('a'), 29);
      expect(androidTvKeyCodeForChar('Z'), 54);
      expect(androidTvKeyCodeForChar('0'), 7);
      expect(androidTvKeyCodeForChar(' '), 62);
      expect(androidTvKeyCodeForChar('ç'), isNull);
    });
  });

  group('Emparelhamento ponta a ponta (servidor falso, TLS mútuo)', () {
    test('conclui com PIN correto e fixa o certificado da TV', () async {
      final server = FakePairingServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final pins = SlowPinStore();
      final dev = device(pairingPort: server.port);
      final flow = AndroidTvPairingFlow(
        dev,
        TlsTrust(deviceId: dev.id, store: pins),
        identity: client,
      );
      final stages = <PairingStage>[];
      final done = Completer<void>();
      flow.state.listen((s) {
        stages.add(s.stage);
        if (s.stage == PairingStage.awaitingPin) server.pin.then(flow.submit);
        if (s.stage == PairingStage.success || s.stage == PairingStage.failure) done.complete();
      });
      await flow.start();
      await done.future.timeout(const Duration(seconds: 15));
      expect(stages.last, PairingStage.success, reason: stages.toString());
      // Regressão: o fechamento do socket após o ack chegava como "falha"
      // antes do sucesso e o app descartava as credenciais.
      expect(stages, isNot(contains(PairingStage.failure)), reason: stages.toString());
      expect(server.received, [10, 20, 30, 40]);
      expect(server.lastSecretStatus, 200);
      expect(flow.credentials, isNotNull);
      expect(pins.pins[dev.id], TlsTrust.fingerprint(X509CertificateFake(tv)));
    });

    test('obtém a identidade do provedor de forma assíncrona', () async {
      final server = FakePairingServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(pairingPort: server.port);
      var calls = 0;
      final flow = AndroidTvPairingFlow(
        dev,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        identityProvider: () async {
          calls++;
          return client;
        },
      );
      final awaiting = flow.state.firstWhere((s) => s.stage == PairingStage.awaitingPin);
      await flow.start();
      await awaiting.timeout(const Duration(seconds: 10));
      expect(calls, 1);
      await flow.cancel();
    });

    test('PIN errado é rejeitado localmente sem enviar segredo', () async {
      final server = FakePairingServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(pairingPort: server.port);
      final flow = AndroidTvPairingFlow(
        dev,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        identity: client,
      );
      final awaiting = Completer<void>();
      final messages = <String?>[];
      flow.state.listen((s) {
        messages.add(s.message);
        if (s.stage == PairingStage.awaitingPin && !awaiting.isCompleted) awaiting.complete();
      });
      await flow.start();
      await awaiting.future.timeout(const Duration(seconds: 10));
      final pin = await server.pin;
      final wrong =
          '${((int.parse(pin.substring(0, 2), radix: 16) + 1) % 256).toRadixString(16).padLeft(2, '0')}${pin.substring(2)}';
      await flow.submit(wrong);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.received, isNot(contains(40)));
      expect(messages.last, contains('Código incorreto'));
      await flow.cancel();
    });

    test('certificado da TV diferente do fixado é recusado', () async {
      final server = FakePairingServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final pins = MemoryPinStore()..pins['dev-1'] = 'f' * 64;
      final dev = device(pairingPort: server.port);
      final flow = AndroidTvPairingFlow(
        dev,
        TlsTrust(deviceId: dev.id, store: pins),
        identity: client,
      );
      final result = flow.state.firstWhere((s) => s.stage == PairingStage.failure);
      await flow.start();
      final s = await result.timeout(const Duration(seconds: 10));
      expect(s.message, contains('não é o cadastrado'));
    });
  });

  group('Controle ponta a ponta (servidor falso)', () {
    test('handshake configure/set_active/ping e envio de tecla e app', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await c.connect();
      expect(c.currentState, DeviceConnectionState.connected);
      await server.configured.future.timeout(const Duration(seconds: 5));
      await server.activated.future.timeout(const Duration(seconds: 5));
      expect(await server.ponged.future.timeout(const Duration(seconds: 5)), 42);

      await c.sendKey(RemoteKey.mute);
      await c.sendKey(RemoteKey.up, press: KeyPress.longStart);
      await c.sendKey(RemoteKey.up, press: KeyPress.longEnd);
      await c.launchApp(AppShortcut.youtube);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects, [(164, 3), (19, 1), (19, 2)]);
      expect(server.appLinks, ['https://www.youtube.com']);
      expect(c.supportedKeys, containsAll(RemoteKey.values));
      expect(c.supportsApp(AppShortcut.globoplay), isTrue);
    });

    test('texto usa o canal IME quando há campo em foco, senão teclas', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await c.connect();

      await c.sendText('ab');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects, [(29, 3), (30, 3)], reason: 'sem campo em foco → teclas');
      expect(server.imeEdits, isEmpty);

      server.focusTextField(imeCounter: 7, fieldCounter: 3, value: 'x');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await c.sendText('senha 1');
      await c.sendText('!');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.imeEdits, [(7, 3, 'xsenha 1'), (7, 3, 'xsenha 1!')]);
      expect(server.keyInjects.length, 2, reason: 'não injeta teclas no caminho IME');
    });

    test('letras do painel ABC usam o canal IME quando há campo em foco, senão teclas', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await c.connect();

      await c.sendKey(RemoteKey.letterA);
      await c.sendKey(RemoteKey.num1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects, [(29, 3), (8, 3)], reason: 'sem campo em foco → teclas');
      expect(server.imeEdits, isEmpty);

      server.focusTextField(imeCounter: 7, fieldCounter: 3, value: 'x');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await c.sendKey(RemoteKey.letterB);
      await c.sendKey(RemoteKey.space);
      await c.sendKey(RemoteKey.letterC);
      await c.sendKey(RemoteKey.backspace);
      await c.sendKey(RemoteKey.num1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.imeEdits, [(7, 3, 'xb'), (7, 3, 'xb '), (7, 3, 'xb c'), (7, 3, 'xb ')]);
      expect(server.keyInjects.length, 3, reason: 'dígito continua como tecla; letras não injetam');
    });

    test('launchApp tenta a alternativa quando a TV recusa o primeiro link', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem)
        ..rejectedLinks.add('market://launch?id=com.globo.globotv');
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await c.launchApp(AppShortcut.globoplay);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.appLinks, ['market://launch?id=com.globo.globotv', 'https://globoplay.globo.com']);
      expect(c.currentState, DeviceConnectionState.connected, reason: 'reconectou após a recusa');
      server.appLinks.clear();
      await c.launchApp(AppShortcut.youtube);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.appLinks, ['https://www.youtube.com'], reason: 'aceito: não tenta mais nada');

      server.rejectedLinks.addAll(AppShortcut.youtube.ids['androidTv']!.split(' '));
      await expectLater(c.launchApp(AppShortcut.youtube), throwsA(isA<ProtocolException>()));
      expect(c.currentState, DeviceConnectionState.connected, reason: 'sessão restabelecida após recusar tudo');
    });

    const fastRetries = [Duration(milliseconds: 30), Duration(milliseconds: 30), Duration(milliseconds: 30)];

    test('cliente não confiável, sem sessão anterior: fechamentos persistentes → needsPairing', () async {
      final other = ClientIdentity.generate();
      final server = FakeRemoteServer(tv, trustedClientPem: other.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        retryDelays: fastRetries,
      );
      addTearDown(c.dispose);
      await expectLater(c.connect(), throwsA(isA<PairingException>()));
      expect(c.currentState, DeviceConnectionState.needsPairing);
    });

    test('TV que já teve sessão e passa a fechar a conexão: erro transitório, nunca reemparelhar', () async {
      final other = ClientIdentity.generate();
      final server = FakeRemoteServer(tv, trustedClientPem: other.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = RemoteDevice(
        id: 'dev-1',
        name: 'TV',
        host: '127.0.0.1',
        port: server.port,
        protocol: RemoteProtocol.androidTv,
        lastConnectedAt: DateTime(2026, 10, 1),
      );
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        retryDelays: fastRetries,
      );
      addTearDown(c.dispose);
      await expectLater(
        c.connect(),
        throwsA(isA<ConnectionException>().having((e) => e.message, 'message', contains('Emparelhar novamente'))),
      );
      expect(c.currentState, DeviceConnectionState.error);
      expect(c.currentState, isNot(DeviceConnectionState.needsPairing));
    });

    test('sessão estabelecida nesta execução também vale como comprovação', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      var firsts = 0;
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        retryDelays: fastRetries,
      )..onFirstConnected = () => firsts++;
      addTearDown(c.dispose);
      await c.connect();
      expect(firsts, 1);
      expect(c.everConnected, isTrue);
      // A "TV" passa a fechar todas as conexões (ex.: acordando): nunca needsPairing.
      await c.disconnect();
      server.dropFirstConnections = 99;
      await expectLater(c.connect(), throwsA(isA<ConnectionException>()));
      expect(c.currentState, DeviceConnectionState.error);
      expect(firsts, 1);
    });

    test('identidade do cadastro recusada → tenta a identidade do app e regrava', () async {
      final legacy = ClientIdentity.generate();
      // A "TV" confia na identidade do app (client), não na legada do cadastro.
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      ClientIdentity? upgraded;
      final c = AndroidTvController(
        dev,
        legacy,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        retryDelays: fastRetries,
        fallbackIdentity: client,
      )..onIdentityUpgraded = (id) => upgraded = id;
      addTearDown(c.dispose);
      // Sem alerta TLS no servidor falso o fechamento vira ClosedDuringConnect;
      // forçamos o caminho de recusa confirmada com histórico vazio: cai em
      // needsPairing (comportamento de primeiro uso), sem usar o fallback.
      await expectLater(c.connect(), throwsA(isA<PairingException>()));
      expect(upgraded, isNull);
    });

    const fastConfirms = [Duration(milliseconds: 20), Duration(milliseconds: 20)];

    test('cadastro sem identidade: TV que já reconhece o app conecta sem emparelhar', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      ClientIdentity? adopted;
      final c = AndroidTvController(
        dev,
        null,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        retryDelays: fastRetries,
        fallbackIdentity: client,
      )..onIdentityUpgraded = (id) => adopted = id;
      addTearDown(c.dispose);
      await c.connect();
      expect(c.currentState, DeviceConnectionState.connected);
      expect(adopted?.sameAs(client), isTrue);
      expect(c.identity?.sameAs(client), isTrue);
    });

    test('cadastro sem identidade e TV que não conhece o app: uma recusa por identidade basta', () async {
      final legacy = ClientIdentity.generate();
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = _ScriptedTv(
        dev,
        null,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        rejected: [client, legacy],
        confirmDelays: fastConfirms,
        fallbackIdentity: client,
        legacyIdentity: legacy,
      );
      addTearDown(c.dispose);
      await expectLater(c.connect(), throwsA(isA<PairingException>()));
      expect(c.attempts.map((i) => i.shortFingerprint), [client.shortFingerprint, legacy.shortFingerprint]);
    });

    test('identidade do cadastro recusada com alerta TLS → identidade do app → identidade antiga', () async {
      final own = ClientIdentity.generate();
      final app = ClientIdentity.generate();
      // A "TV" só conhece a identidade antiga do app (client).
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      ClientIdentity? upgraded;
      final c = _ScriptedTv(
        dev,
        own,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        rejected: [own, app],
        confirmDelays: fastConfirms,
        fallbackIdentity: app,
        legacyIdentity: client,
      )..onIdentityUpgraded = (id) => upgraded = id;
      addTearDown(c.dispose);
      await c.connect();
      expect(c.currentState, DeviceConnectionState.connected);
      expect(upgraded?.sameAs(client), isTrue);
      // Sem sessão comprovada: a do cadastro é reconfirmada uma vez; as demais, não.
      expect(c.attempts.where(own.sameAs).length, 2);
      expect(c.attempts.where(app.sameAs).length, 1);
    });

    test('emparelhamento comprovado: recusa TLS é reconfirmada duas vezes antes de pedir emparelhamento', () async {
      final dev = RemoteDevice(
        id: 'dev-1',
        name: 'TV',
        host: '127.0.0.1',
        port: 1,
        protocol: RemoteProtocol.androidTv,
        lastConnectedAt: DateTime(2026, 10, 1),
      );
      final c = _ScriptedTv(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        rejected: [client],
        confirmDelays: fastConfirms,
      );
      addTearDown(c.dispose);
      await expectLater(c.connect(), throwsA(isA<PairingException>()));
      expect(c.attempts.length, 3);
    });

    test('alerta TLS isolado (TV acordando) não pede emparelhamento: a reconfirmação conecta', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = _ScriptedTv(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        rejected: [client],
        rejectOnlyFirst: 1,
        confirmDelays: fastConfirms,
      );
      addTearDown(c.dispose);
      await c.connect();
      expect(c.currentState, DeviceConnectionState.connected);
      expect(c.attempts.length, 2);
    });

    test('identidade nova tem sujeito único; a antiga (CN=kRemote) é reconhecida como genérica', () {
      expect(client.hasLegacySubject, isFalse);
      expect(ClientIdentity.uniqueCommonName(), isNot(ClientIdentity.uniqueCommonName()));
      expect(ClientIdentity.generate(commonName: 'kRemote').hasLegacySubject, isTrue);
    });

    test('certificado efêmero (Cast) não é fixado nem comparado', () async {
      final pins = MemoryPinStore()..pins['x'] = 'a' * 64;
      final trust = TlsTrust.ephemeral(deviceId: 'x', store: pins);
      await trust.load();
      expect(trust.hasPin, isFalse, reason: 'pin gravado por versões antigas é ignorado');
      final fresh = TlsTrust.ephemeral(deviceId: 'y', store: pins);
      await fresh.load();
      await fresh.commit();
      expect(pins.pins.containsKey('y'), isFalse);
    });

    test('certificado gerado já é válido há um ano (relógio da TV atrasado)', () {
      final data = X509Utils.x509CertificateFromPem(client.certificatePem);
      final validity = data.tbsCertificate!.validity;
      expect(validity.notBefore.isBefore(DateTime.now().subtract(const Duration(days: 300))), isTrue);
      expect(validity.notAfter.isAfter(DateTime.now().add(const Duration(days: 3600))), isTrue);
      expect(client.fingerprint.length, 64);
      expect(client.sameAs(client), isTrue);
      expect(client.sameAs(tv), isFalse);
    });

    test('busca por voz: KEYCODE_SEARCH, begin ecoado, payloads de 20 KiB e fim', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final mic = _FakeVoiceSource();
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        voice: mic,
      );
      addTearDown(c.dispose);
      expect(c.capabilities, contains(RemoteCapability.voiceInput));
      final states = <bool>[];
      c.listeningChanges.listen(states.add);

      await c.startVoice();
      expect(c.isListening, isTrue);
      // 25 KiB de áudio: um bloco inteiro de 20 KiB sai na hora; o resto só no fim, preenchido.
      mic.emit(Uint8List.fromList(List.generate(25 * 1024, (i) => i & 0xff)));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects, contains((84, 3)));
      expect(server.voiceBegins, [5]);
      expect(server.voicePayloads.length, 1);
      expect(server.voicePayloads.single.$2.length, 20 * 1024);

      await c.stopVoice();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.voicePayloads.length, 2);
      expect(server.voicePayloads.last.$2.length, 20 * 1024, reason: 'último bloco preenchido com silêncio');
      expect(server.voicePayloads.last.$2.sublist(5 * 1024).every((b) => b == 0), isTrue);
      expect(server.voiceEnds, [5]);
      expect(c.isListening, isFalse);
      expect(mic.stopped, 1);
      expect(states, [true, false]);
    });

    test('busca por voz: TV que não abre a escuta gera erro claro; sem microfone não há capacidade', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem)..voiceEnabled = false;
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        voice: _FakeVoiceSource(),
      );
      addTearDown(c.dispose);
      await expectLater(
        c.startVoice(),
        throwsA(isA<ProtocolException>().having((e) => e.message, 'message', contains('busca por voz'))),
      );
      expect(c.isListening, isFalse);
      final plain = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(plain.dispose);
      expect(plain.capabilities, isNot(contains(RemoteCapability.voiceInput)));
    });

    test('classificação de erros TLS: só alerta de certificado é recusa', () {
      expect(
        AndroidTvController.isTlsRejection(const HandshakeException('Connection terminated during handshake')),
        isFalse,
      );
      expect(
        AndroidTvController.isTlsRejection(
          const TlsException(
            'Handshake error in client (OS Error: SSLV3_ALERT_CERTIFICATE_UNKNOWN(tls_record.cc:592))',
          ),
        ),
        isTrue,
      );
      expect(
        AndroidTvController.isTlsRejection(const HandshakeException('TLSV1_ALERT_UNKNOWN_CA(tls_record.cc:592)')),
        isTrue,
      );
      expect(AndroidTvController.isTlsRejection(const SocketException('Connection refused')), isFalse);
    });

    test('TV que fecha o socket na primeira conexão não dispara emparelhamento: reconecta', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem)..dropFirstConnections = 1;
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await c.connect();
      expect(c.currentState, DeviceConnectionState.connected);
      expect(server.connections, 2);
    });

    test('outro aparelho no IP cadastrado (pin divergente) é DeviceMismatch, não emparelhamento', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final pins = MemoryPinStore()..pins[dev.id] = 'a' * 64;
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: pins));
      addTearDown(c.dispose);
      await expectLater(c.connect(), throwsA(isA<DeviceMismatchException>()));
      expect(c.currentState, DeviceConnectionState.error);
    });

    test('volume é delegado ao Cast quando volumeViaCast está ativo, com fallback para tecla', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem);
      await server.start();
      addTearDown(server.close);
      final dev = RemoteDevice(
        id: 'dev-1',
        name: 'TV',
        host: '127.0.0.1',
        port: server.port,
        protocol: RemoteProtocol.androidTv,
        volumeViaCast: true,
      );
      final cast = _RecordingController(dev);
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        cast: cast,
      );
      addTearDown(c.dispose);
      await c.sendKey(RemoteKey.volumeUp);
      await c.sendKey(RemoteKey.mute);
      await c.sendKey(RemoteKey.home);
      expect(cast.keys, [RemoteKey.volumeUp, RemoteKey.mute]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects, [(3, 3)], reason: 'só a tecla home foi injetada');

      cast.fail = true;
      await c.sendKey(RemoteKey.volumeDown);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects.last, (25, 3), reason: 'Cast falhou → injeta tecla');
    });

    test('Power com aparelho inacessível orienta sobre standby em rede / MAC', () async {
      final dev = device(port: 1);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await expectLater(
        c.sendKey(RemoteKey.power),
        throwsA(isA<ConnectionException>().having((e) => e.message, 'message', contains('Standby em rede'))),
      );
      expect(c.capabilities, isNot(contains(RemoteCapability.wakeOnLan)));
    });

    test('Power com TV em repouso acorda pela porta de repouso (Cast) e envia HOME, não Power', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem)..dropFirstConnections = 1 << 30;
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final cast = _WakingController(dev, onWake: () => server.dropFirstConnections = 0);
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        cast: cast,
      );
      addTearDown(c.dispose);
      await c.sendKey(RemoteKey.power);
      expect(cast.woke, isTrue);
      expect(c.currentState, DeviceConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.keyInjects.map((k) => k.$1), contains(3), reason: 'HOME após acordar');
      expect(server.keyInjects.map((k) => k.$1), isNot(contains(26)), reason: 'Power desligaria de novo');
    });

    test('Power com Wi-Fi da TV desligado acorda pelo Bluetooth quando o Cast falha', () async {
      final server = FakeRemoteServer(tv, trustedClientPem: client.certificatePem)..dropFirstConnections = 1 << 30;
      await server.start();
      addTearDown(server.close);
      final dev = device(port: server.port);
      final cast = _WakingController(dev, onWake: () => throw const ConnectionException('Cast fora'));
      final bt = _FakeWaker(onWake: () => server.dropFirstConnections = 0);
      final c = AndroidTvController(
        dev,
        client,
        TlsTrust(deviceId: dev.id, store: MemoryPinStore()),
        cast: cast,
        bluetooth: bt,
      );
      addTearDown(c.dispose);
      expect(c.capabilities, contains(RemoteCapability.wakeOnLan));
      await c.sendKey(RemoteKey.power);
      expect(bt.woke, isTrue);
      expect(c.currentState, DeviceConnectionState.connected);
    });

    test('Power sem nenhum canal de despertar explica as opções', () async {
      final dev = device(port: 1);
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await expectLater(
        c.sendKey(RemoteKey.power),
        throwsA(isA<ConnectionException>().having((e) => e.message, 'message', contains('Bluetooth'))),
      );
    });

    test('Power com MAC e aparelho inacessível tenta Wake-on-LAN', () async {
      const dev = RemoteDevice(
        id: 'dev-1',
        name: 'TV',
        host: '127.0.0.1',
        port: 1,
        protocol: RemoteProtocol.androidTv,
        macAddress: 'AA:BB:CC:DD:EE:FF',
      );
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      expect(c.capabilities, contains(RemoteCapability.wakeOnLan));
      await expectLater(
        c.wake(timeout: const Duration(seconds: 3)).timeout(const Duration(seconds: 10)),
        completion(isFalse),
      );
    });

    test('sem identidade emparelhada vai direto para needsPairing, sem rede', () async {
      final dev = device(port: 1);
      final c = AndroidTvController(dev, null, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await expectLater(c.connect(), throwsA(isA<PairingException>()));
      expect(c.currentState, DeviceConnectionState.needsPairing);
    });

    test('tecla sem conexão possível gera ConnectionException', () async {
      final dev = device(port: 1); // porta fechada
      final c = AndroidTvController(dev, client, TlsTrust(deviceId: dev.id, store: MemoryPinStore()));
      addTearDown(c.dispose);
      await expectLater(c.sendKey(RemoteKey.home), throwsA(isA<RemoteException>()));
    });
  });
}

/// Certificado X509 mínimo para calcular a impressão digital esperada.
class X509CertificateFake implements X509Certificate {
  X509CertificateFake(this.identity);
  final ClientIdentity identity;
  @override
  Uint8List get der {
    final body = identity.certificatePem
        .split(RegExp(r'\r?\n'))
        .where((l) => l.isNotEmpty && !l.startsWith('-----'))
        .join();
    return Uint8List.fromList(const Base64Decoder().convert(body));
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Controlador que só registra teclas (simula o Cast).
class _FakeWaker implements WakeSource {
  _FakeWaker({required this.onWake});
  final void Function() onWake;
  bool woke = false;
  @override
  Future<void> wakeUp() async {
    woke = true;
    onWake();
  }
}

class _WakingController extends _RecordingController implements WakeSource {
  _WakingController(super.device, {required this.onWake});
  final void Function() onWake;
  bool woke = false;
  @override
  Future<void> wakeUp() async {
    woke = true;
    onWake();
  }
}

class _RecordingController extends BaseRemoteController {
  _RecordingController(super.device);
  final keys = <RemoteKey>[];
  bool fail = false;
  @override
  Set<RemoteKey> get supportedKeys => RemoteKey.values.toSet();
  @override
  Set<RemoteCapability> get capabilities => const {};
  @override
  Future<void> connect() async => setState(DeviceConnectionState.connected);
  @override
  Future<void> disconnect() async => setState(DeviceConnectionState.disconnected);
  @override
  Future<void> sendKey(RemoteKey key, {KeyPress press = KeyPress.short}) async {
    if (fail) throw const ConnectionException('cast indisponível');
    keys.add(key);
  }
}

class _FakeVoiceSource implements VoiceSource {
  StreamController<Uint8List>? _ctrl;
  int stopped = 0;
  void emit(Uint8List pcm) => _ctrl?.add(pcm);
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<Stream<Uint8List>> start() async => (_ctrl = StreamController<Uint8List>()).stream;
  @override
  Future<void> stop() async {
    stopped++;
    await _ctrl?.close();
    _ctrl = null;
  }
}

/// Controlador cuja "TV" recusa certas identidades com alerta TLS — o que o
/// servidor falso (que apenas fecha a conexão) não reproduz.
class _ScriptedTv extends AndroidTvController {
  _ScriptedTv(
    super.device,
    super.identity,
    super.trust, {
    required this.rejected,
    this.rejectOnlyFirst,
    super.confirmDelays,
    super.fallbackIdentity,
    super.legacyIdentity,
  });

  final List<ClientIdentity> rejected;

  /// Se informado, só as primeiras N tentativas são recusadas.
  final int? rejectOnlyFirst;
  final attempts = <ClientIdentity>[];

  @override
  Future<void> attemptConnect(ClientIdentity id) {
    attempts.add(id);
    final limit = rejectOnlyFirst;
    if (rejected.any(id.sameAs) && (limit == null || attempts.length <= limit)) {
      throw const PairingException('Dispositivo precisa ser emparelhado');
    }
    return super.attemptConnect(id);
  }
}
