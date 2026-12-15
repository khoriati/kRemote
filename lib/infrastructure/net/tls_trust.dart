import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import '../../domain/errors.dart';
import '../../domain/ports/certificate_pin_store.dart';

/// Política de confiança TLS para dispositivos com certificado autoassinado.
///
/// - Se existe impressão digital fixada para o dispositivo, só ela é aceita.
/// - Se não existe e [trustOnFirstUse] é verdadeiro, o primeiro certificado
///   visto é aceito e fixado ao chamar [commit].
/// - Caso contrário a conexão é recusada.
///
/// Com [pinned] falso nada é fixado nem comparado: é o caso do receptor Cast
/// (porta 8009), cujo certificado é efêmero — o aparelho gera outro a cada
/// ~2 dias. Fixá-lo faz o canal ser recusado "de um dia para o outro".
class TlsTrust {
  TlsTrust({required this.deviceId, required this.store, this.trustOnFirstUse = true, this.pinned = true});

  /// Política para certificados efêmeros: aceita sem fixar.
  TlsTrust.ephemeral({required this.deviceId, required this.store}) : trustOnFirstUse = true, pinned = false;

  /// Fixa (e exige) a impressão digital do certificado do aparelho.
  final bool pinned;

  final String deviceId;
  final CertificatePinStore store;
  final bool trustOnFirstUse;

  String? _pinned;
  String? _seen;
  bool _loaded = false;
  bool _mismatch = false;

  /// Deve ser chamado antes de abrir a conexão (callbacks TLS são síncronos).
  Future<void> load() async {
    _pinned = pinned ? await store.read(deviceId) : null;
    _loaded = true;
    _mismatch = false;
  }

  static String fingerprint(X509Certificate cert) => crypto.sha256.convert(cert.der).toString();

  /// Callback para `SecureSocket.connect(onBadCertificate:)` e
  /// `HttpClient.badCertificateCallback`.
  bool accept(X509Certificate cert) {
    assert(_loaded, 'TlsTrust.load() deve ser chamado antes da conexão');
    final fp = fingerprint(cert);
    _seen = fp;
    if (_pinned != null) {
      _mismatch = _pinned != fp;
      return !_mismatch;
    }
    return trustOnFirstUse;
  }

  /// A última conexão foi recusada porque o certificado apresentado difere do
  /// fixado — isto é, quem responde no endereço não é o aparelho cadastrado.
  bool get pinMismatch => _mismatch;

  /// Impressão digital vista na última conexão (fixada ou não).
  String? get seenFingerprint => _seen;

  bool accept3(X509Certificate cert, String host, int port) => accept(cert);

  /// Persiste a impressão digital aceita no primeiro uso.
  Future<void> commit() async {
    if (pinned && _pinned == null && _seen != null) {
      await store.write(deviceId, _seen!);
      _pinned = _seen;
    }
  }

  /// Mensagem de erro amigável para falhas de handshake.
  static RemoteException describeHandshakeFailure({required bool pinMismatch}) => pinMismatch
      ? const DeviceMismatchException(
          'O aparelho que responde neste endereço não é o cadastrado (certificado diferente). '
          'Procurando a TV na rede…',
        )
      : const PairingException('Dispositivo precisa ser emparelhado');

  bool get hasPin => _pinned != null;

  /// [HttpClient] que aplica esta política.
  HttpClient httpClient({Duration timeout = const Duration(seconds: 5)}) => HttpClient()
    ..connectionTimeout = timeout
    ..badCertificateCallback = accept3;
}
