import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/asn1.dart';

/// Par certificado/chave RSA usado como identidade do cliente no protocolo
/// Android TV Remote v2. A TV associa o certificado ao emparelhamento.
class ClientIdentity {
  const ClientIdentity({required this.certificatePem, required this.privateKeyPem});

  final String certificatePem;
  final String privateKeyPem;

  static const keyCert = 'atv_cert';
  static const keyPrivate = 'atv_key';

  Map<String, String> toCredentials() => {keyCert: certificatePem, keyPrivate: privateKeyPem};

  static ClientIdentity? fromCredentials(Map<String, String>? c) {
    if (c == null || c[keyCert] == null || c[keyPrivate] == null) return null;
    return ClientIdentity(certificatePem: c[keyCert]!, privateKeyPem: c[keyPrivate]!);
  }

  /// Nome comum único por instalação (`kRemote-<16 hex>`). A TV guarda os
  /// controles emparelhados pelo certificado; dois celulares apresentando
  /// certificados com o mesmo sujeito podem substituir o registro um do
  /// outro — e o que ficou de fora passa a ser recusado. O app oficial
  /// também inclui um identificador único no sujeito.
  static String uniqueCommonName() {
    final r = Random.secure();
    final hex = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return 'kRemote-$hex';
  }

  /// O certificado tem o sujeito genérico das versões antigas (`CN=kRemote`),
  /// igual em todas as instalações?
  bool get hasLegacySubject {
    try {
      final cn = X509Utils.x509CertificateFromPem(certificatePem).tbsCertificate?.subject['2.5.4.3'];
      return cn == null || cn == 'kRemote';
    } catch (_) {
      return false;
    }
  }

  /// Gera um novo certificado autoassinado RSA-2048 válido por 10 anos.
  ///
  /// `notBefore` fica um ano no passado: uma TV recém-ligada, antes de
  /// sincronizar o relógio, pode estar com data atrasada e recusar com
  /// `CERTIFICATE_UNKNOWN` um certificado "ainda não válido".
  static ClientIdentity generate({String? commonName}) {
    commonName ??= uniqueCommonName();
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
    final priv = pair.privateKey as RSAPrivateKey;
    final pub = pair.publicKey as RSAPublicKey;
    final csr = X509Utils.generateRsaCsrPem({'CN': commonName, 'O': 'kRemote', 'C': 'BR'}, priv, pub);
    final cert = X509Utils.generateSelfSignedCertificate(
      priv,
      csr,
      3650 + 365,
      notBefore: DateTime.now().toUtc().subtract(const Duration(days: 365)),
    );
    return ClientIdentity(certificatePem: cert, privateKeyPem: CryptoUtils.encodeRSAPrivateKeyToPem(priv));
  }

  /// Impressão digital SHA-256 do certificado (12 hex iniciais para log).
  String get fingerprint => crypto.sha256.convert(_pemToDer(certificatePem)).toString();
  String get shortFingerprint => fingerprint.substring(0, 12);

  bool sameAs(ClientIdentity? other) => other != null && other.certificatePem == certificatePem;

  /// Gera em isolate separado: a geração RSA em Dart puro pode levar vários
  /// segundos em celulares e não deve travar a UI.
  static Future<ClientIdentity> generateAsync({String? commonName}) =>
      Isolate.run(() => generate(commonName: commonName));

  /// Módulo e expoente RSA do certificado do cliente.
  RsaPublicNumbers get publicNumbers => RsaPublicNumbers.fromCertificateDer(_pemToDer(certificatePem));

  static Uint8List _pemToDer(String pem) {
    final body = pem
        .split(RegExp(r'\r?\n'))
        .where((l) => l.isNotEmpty && !l.startsWith('-----'))
        .map((l) => l.trim())
        .join();
    return base64.decode(body);
  }
}

/// Módulo e expoente públicos de uma chave RSA, extraídos de um certificado
/// X.509 em DER. Necessários para calcular o segredo do emparelhamento.
class RsaPublicNumbers {
  const RsaPublicNumbers(this.modulus, this.exponent);

  final BigInt modulus;
  final BigInt exponent;

  static RsaPublicNumbers fromCertificateDer(Uint8List der) {
    final cert = ASN1Parser(der).nextObject() as ASN1Sequence;
    final tbs = cert.elements![0] as ASN1Sequence;
    final els = tbs.elements!;
    // version é EXPLICIT [0] opcional: quando presente desloca os índices.
    final hasVersion = els[0].tag == 0xA0;
    final spki = els[hasVersion ? 6 : 5] as ASN1Sequence;
    final bits = spki.elements![1] as ASN1BitString;
    final keySeq = ASN1Parser(Uint8List.fromList(bits.stringValues!)).nextObject() as ASN1Sequence;
    final n = (keySeq.elements![0] as ASN1Integer).integer!;
    final e = (keySeq.elements![1] as ASN1Integer).integer!;
    return RsaPublicNumbers(n, e);
  }

  /// Bytes big-endian mínimos (sem zeros à esquerda), como exige o protocolo.
  static Uint8List minimalBytes(BigInt v) {
    var hex = v.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}
