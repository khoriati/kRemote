import '../domain/entities/remote_device.dart';
import '../domain/ports/certificate_pin_store.dart';
import '../domain/ports/credential_store.dart';
import '../domain/ports/pairing_flow.dart';
import '../domain/ports/remote_controller.dart';
import '../domain/ports/voice_source.dart';
import 'net/log.dart';
import 'net/tls_trust.dart';
import 'protocols/android_tv/android_tv_certificate.dart';
import 'protocols/android_tv/android_tv_controller.dart';
import 'protocols/android_tv/android_tv_pairing.dart';
import 'protocols/bluetooth_hid/bluetooth_hid_channel.dart';
import 'protocols/bluetooth_hid/bluetooth_hid_controller.dart';
import 'protocols/bluetooth_hid/bluetooth_hid_waker.dart';
import 'protocols/cast/cast_controller.dart';
import 'protocols/lg/lg_controller.dart';
import 'protocols/philips/philips_controller.dart';
import 'protocols/roku/roku_controller.dart';
import 'protocols/samsung/samsung_controller.dart';
import 'protocols/sony/sony_controller.dart';
import 'protocols/vizio/vizio_controller.dart';
import 'voice/microphone_voice_source.dart';

/// Monta o adapter concreto para cada protocolo, injetando credenciais e a
/// política de confiança TLS do dispositivo.
class ControllerFactory {
  ControllerFactory({
    required this.credentials,
    required this.pins,
    BluetoothHidChannel? bluetooth,
    VoiceSource? Function()? voice,
  }) : _bluetooth = bluetooth, // ignore: prefer_initializing_formals
       _voiceFactory = voice;

  /// Fonte de voz por controlador (microfone); `null` desliga a busca por voz
  /// (ex.: testes). Por padrão, o microfone do celular.
  final VoiceSource? Function()? _voiceFactory;
  VoiceSource? get voiceSource => _voiceFactory == null ? MicrophoneVoiceSource() : _voiceFactory();

  final CredentialStore credentials;
  final CertificatePinStore pins;

  /// Canal HID Bluetooth (Android); `null` em plataformas sem suporte.
  final BluetoothHidChannel? _bluetooth;

  /// Chave (no CredentialStore) da identidade única do app para Android TV.
  static const appIdentityKey = 'app:android-tv-identity';

  /// Chave da identidade com sujeito único, criada quando a gravada em
  /// [appIdentityKey] ainda tem o sujeito genérico das versões antigas.
  static const uniqueIdentityKey = 'app:android-tv-identity:v2';
  Future<ClientIdentity>? _identityFuture;

  /// Identidade do cliente Android TV compartilhada por todos os aparelhos
  /// (como faz o app Google Home), usada em todo emparelhamento novo. Gerada
  /// uma única vez, em isolate, com sujeito único por instalação, e guardada
  /// em armazenamento seguro. Chamar cedo aquece o cache.
  Future<ClientIdentity> appIdentity() => _identityFuture ??= _loadOrCreateIdentity();

  /// Identidade antiga do app (sujeito genérico `CN=kRemote`), se existir.
  /// Não é usada em emparelhamentos novos, mas a TV pode ainda reconhecê-la:
  /// o controlador a tenta antes de pedir emparelhamento.
  Future<ClientIdentity?> legacyIdentity() async {
    final old = ClientIdentity.fromCredentials(await credentials.read(appIdentityKey));
    return old != null && old.hasLegacySubject ? old : null;
  }

  Future<ClientIdentity> _loadOrCreateIdentity() async {
    final unique = ClientIdentity.fromCredentials(await credentials.read(uniqueIdentityKey));
    if (unique != null) return unique;
    final old = ClientIdentity.fromCredentials(await credentials.read(appIdentityKey));
    if (old != null && !old.hasLegacySubject) return old;
    final sw = Stopwatch()..start();
    final fresh = await ClientIdentity.generateAsync();
    KLog.d('identity', 'identidade Android TV ${fresh.shortFingerprint} gerada em ${sw.elapsedMilliseconds} ms');
    // A antiga fica onde está: cadastros já emparelhados seguem com ela.
    await credentials.write(old == null ? appIdentityKey : uniqueIdentityKey, fresh.toCredentials());
    return fresh;
  }

  TlsTrust _trust(RemoteDevice d) => TlsTrust(deviceId: d.id, store: pins);

  /// O certificado do receptor Cast é efêmero (trocado a cada ~2 dias):
  /// fixá-lo quebraria volume, despertar e consulta de apps no dia seguinte.
  TlsTrust _castTrust(RemoteDevice d) => TlsTrust.ephemeral(deviceId: d.id, store: pins);

  /// Mesma Google TV vista como receptor Cast (porta 8009), para volume.
  static RemoteDevice _castTwin(RemoteDevice d) => RemoteDevice(
    id: '${d.id}-cast',
    name: d.name,
    host: d.host,
    port: RemoteProtocol.cast.defaultPort,
    protocol: RemoteProtocol.cast,
  );

  Future<RemoteController> create(RemoteDevice d) async {
    final creds = await credentials.read(d.id);
    return switch (d.protocol) {
      RemoteProtocol.androidTv => AndroidTvController(
        d,
        ClientIdentity.fromCredentials(creds),
        _trust(d),
        fallbackIdentity: await appIdentity(),
        legacyIdentity: await legacyIdentity(),
        voice: voiceSource,
        cast: CastController(_castTwin(d), _castTrust(_castTwin(d))),
        bluetooth: d.bluetoothAddress != null && (_bluetooth?.isPlatformSupported ?? false)
            ? BluetoothHidWaker(d.bluetoothAddress!, channel: _bluetooth!)
            : null,
      ),
      RemoteProtocol.cast => CastController(d, _castTrust(d)),
      RemoteProtocol.samsungTizen => SamsungController(d, creds?['token'], _trust(d)),
      RemoteProtocol.lgWebOs => LgController(d, creds?['clientKey'], _trust(d)),
      RemoteProtocol.roku => RokuController(d),
      RemoteProtocol.sonyBravia => SonyController(d, creds?['psk']),
      RemoteProtocol.philipsJointSpace => PhilipsController(d),
      RemoteProtocol.vizioSmartCast => VizioController(d, creds?['authToken'], _trust(d)),
      RemoteProtocol.bluetoothHid => BluetoothHidController(d),
    };
  }

  /// Fluxo de emparelhamento; `null` para protocolos que não o exigem.
  PairingFlow? pairing(RemoteDevice d) => switch (d.protocol) {
    RemoteProtocol.androidTv => AndroidTvPairingFlow(d, _trust(d), identityProvider: appIdentity),
    RemoteProtocol.samsungTizen => SamsungPairingFlow(d, _trust(d)),
    RemoteProtocol.lgWebOs => LgPairingFlow(d, _trust(d)),
    RemoteProtocol.sonyBravia => SonyPairingFlow(d),
    RemoteProtocol.vizioSmartCast => VizioPairingFlow(d, _trust(d)),
    _ => null,
  };

  bool hasPairedCredentials(Map<String, String>? creds, RemoteProtocol p) => switch (p) {
    RemoteProtocol.androidTv => ClientIdentity.fromCredentials(creds) != null,
    RemoteProtocol.samsungTizen => creds?['token'] != null,
    RemoteProtocol.lgWebOs => creds?['clientKey'] != null,
    RemoteProtocol.sonyBravia => creds?['psk'] != null,
    RemoteProtocol.vizioSmartCast => creds?['authToken'] != null,
    _ => true,
  };
}
