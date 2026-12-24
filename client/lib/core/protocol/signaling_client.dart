import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'identity_store.dart';
import 'models.dart';

/// Length-prefixed TLS 1.3 signaling client with Ed25519 mutual authentication.
class SignalingClient {
  final SecureSocket _socket;
  final String tlsFingerprintHex;
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  final BytesBuilder _buffer = BytesBuilder();
  String? _lastHostVersion;

  String? get lastHostVersion => _lastHostVersion;

  SignalingClient._(this._socket, this.tlsFingerprintHex) {
    _socket.listen(
      _onData,
      onError: _incoming.addError,
      onDone: _incoming.close,
    );
  }

  Stream<Map<String, dynamic>> get messages => _incoming.stream;

  static Future<SignalingClient> connect(String host, int port,
      {Duration timeout = const Duration(seconds: 4)}) async {
    // Ephemeral host TLS certs are pinned dynamically via Ed25519 channel binding.
    final socket = await SecureSocket.connect(
      host,
      port,
      onBadCertificate: (_) => true,
      timeout: timeout,
    );
    final cert = socket.peerCertificate;
    if (cert == null) {
      await socket.close();
      throw StateError('Missing peer TLS certificate');
    }
    final digest = await Sha256().hash(cert.der);
    final fpHex =
        digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return SignalingClient._(socket, fpHex);
  }

  void _onData(Uint8List chunk) {
    _buffer.add(chunk);
    while (true) {
      final bytes = _buffer.toBytes();
      if (bytes.length < 4) break;
      final frameLen = ByteData.sublistView(bytes, 0, 4).getUint32(0);
      if (bytes.length < 4 + frameLen) break;
      final payload = utf8.decode(bytes.sublist(4, 4 + frameLen));
      _buffer.clear();
      if (bytes.length > 4 + frameLen) {
        _buffer.add(bytes.sublist(4 + frameLen));
      }
      _incoming.add(jsonDecode(payload) as Map<String, dynamic>);
    }
  }

  Future<void> send(Map<String, dynamic> message) async {
    final encoded = utf8.encode(jsonEncode(message));
    final header = ByteData(4)..setUint32(0, encoded.length);
    _socket.add(header.buffer.asUint8List());
    _socket.add(encoded);
    await _socket.flush();
  }

  Future<PairInfo> fetchPairInfo() async {
    await send({'type': 'pair_info_request'});
    final resp = await messages.first;
    if (resp['type'] != 'pair_info_response') {
      throw StateError('Unexpected pair_info response: $resp');
    }
    return PairInfo.fromJson(resp);
  }

  Future<PairedHost> pairWithHost(
    QrPairingPayload qr,
    ClientIdentity identity,
  ) {
    return _sendAndVerifyPairRequest(
      hostId: qr.hostId,
      hostName: qr.name,
      hostPubB64: qr.ed25519Pub,
      endpoints: qr.endpoints,
      macAddrs: qr.macAddrs,
      secretTokenOrCode: qr.pairToken,
      identity: identity,
    );
  }

  Future<PairedHost> pairWithCode(
    PairInfo info,
    String rawCode,
    ClientIdentity identity,
  ) {
    final digits = rawCode.replaceAll(RegExp(r'\D'), '');
    if (digits.length != 6) {
      throw const FormatException(
        'Enter the 6-digit Pair Code shown on the host.',
      );
    }
    return _sendAndVerifyPairRequest(
      hostId: info.hostId,
      hostName: info.hostName,
      hostPubB64: info.ed25519Pub,
      endpoints: info.endpoints,
      macAddrs: info.macAddrs,
      secretTokenOrCode: digits,
      identity: identity,
    );
  }

  Future<PairedHost> _sendAndVerifyPairRequest({
    required String hostId,
    required String hostName,
    required String hostPubB64,
    required HostEndpoints endpoints,
    required List<String> macAddrs,
    required String secretTokenOrCode,
    required ClientIdentity identity,
  }) async {
    final sig = await identity.signPairRequest(
      secretTokenOrCode,
      tlsFingerprintHex,
      hostId,
    );
    await send({
      'type': 'pair_request',
      'v': protocolVersion,
      'client_id': identity.deviceId,
      'client_name': identity.name,
      'client_pub_b64': identity.publicKeyB64,
      'pair_token': secretTokenOrCode,
      'signature': sig,
    });

    final resp = await messages.first;
    if (resp['type'] == 'pair_rejected') {
      throw StateError('Pairing rejected: ${resp['reason']}');
    }
    if (resp['type'] != 'pair_ack' || resp['accepted'] != true) {
      throw StateError('Unexpected pairing response: $resp');
    }

    final hostTranscript = utf8.encode(
      'PD-PAIR-V1|$secretTokenOrCode|$tlsFingerprintHex|$hostId|$hostId',
    );
    final valid = await ClientIdentity.verifyEd25519(
      hostPubB64,
      hostTranscript,
      resp['signature'] as String,
    );
    if (!valid) {
      throw StateError('Host Ed25519 pairing signature invalid');
    }

    return PairedHost(
      hostId: hostId,
      name: hostName,
      ed25519PubB64: hostPubB64,
      endpoints: endpoints,
      macAddrs: macAddrs,
    );
  }

  Future<(String clientNonce, String hostNonce)> authenticate(
    PairedHost host,
    ClientIdentity identity,
  ) async {
    final clientNonce = ClientIdentity.randomNonceB64(32);
    await send({
      'type': 'auth_hello',
      'v': protocolVersion,
      'client_id': identity.deviceId,
      'client_nonce': clientNonce,
    });

    final challenge = await messages.first;
    if (challenge['type'] == 'auth_rejected') {
      throw StateError('Authentication rejected: ${challenge['reason']}');
    }
    if (challenge['type'] != 'auth_challenge') {
      throw StateError('Expected auth_challenge, got $challenge');
    }

    final hostNonce = challenge['host_nonce'] as String;
    final hostTranscript = utf8.encode(
      'PD-AUTH-HOST-V1|$clientNonce|$hostNonce|$tlsFingerprintHex',
    );
    final hostOk = await ClientIdentity.verifyEd25519(
      host.ed25519PubB64,
      hostTranscript,
      challenge['signature'] as String,
    );
    if (!hostOk) {
      throw StateError('Host authentication signature invalid');
    }

    final clientSig = await identity.signAuthClient(
      clientNonce,
      hostNonce,
      tlsFingerprintHex,
    );
    await send({
      'type': 'auth_verify',
      'signature': clientSig,
    });

    final okMsg = await messages.first;
    if (okMsg['type'] != 'auth_ok') {
      throw StateError('Authentication failed: $okMsg');
    }
    _lastHostVersion = okMsg['host_version'] as String?;
    return (clientNonce, hostNonce);
  }

  Future<void> close() async {
    await _socket.close();
  }
}
