import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'models.dart';

/// Stores the client's Ed25519 identity in Android Keystore / iOS Keychain / OS Credential Store.
class IdentityStore {
  static const _keyIdentity = 'pd_client_identity_v1';
  static const _keyPairedHosts = 'pd_paired_hosts_v1';

  final FlutterSecureStorage _storage;
  final Ed25519 _ed25519 = Ed25519();

  IdentityStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.unlocked_this_device,
              ),
            );

  Future<ClientIdentity> loadOrCreateIdentity(String deviceName) async {
    final existing = await _storage.read(key: _keyIdentity);
    if (existing != null) {
      final map = jsonDecode(existing) as Map<String, dynamic>;
      final seed = base64Decode(map['seed_b64'] as String);
      final keyPair = await _ed25519.newKeyPairFromSeed(seed);
      final pub = await keyPair.extractPublicKey();
      return ClientIdentity(
        deviceId: map['device_id'] as String,
        name: map['name'] as String,
        keyPair: keyPair,
        publicKeyB64: base64Encode(pub.bytes),
      );
    }

    final keyPair = await _ed25519.newKeyPair();
    final seed = await keyPair.extractPrivateKeyBytes();
    final pub = await keyPair.extractPublicKey();
    final id = const Uuid().v4();

    await _storage.write(
      key: _keyIdentity,
      value: jsonEncode({
        'device_id': id,
        'name': deviceName,
        'seed_b64': base64Encode(seed),
      }),
    );

    return ClientIdentity(
      deviceId: id,
      name: deviceName,
      keyPair: keyPair,
      publicKeyB64: base64Encode(pub.bytes),
    );
  }

  Future<List<PairedHost>> loadPairedHosts() async {
    final raw = await _storage.read(key: _keyPairedHosts);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => PairedHost.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> savePairedHost(PairedHost host) async {
    final hosts = await loadPairedHosts();
    final idx = hosts.indexWhere((h) => h.hostId == host.hostId);
    if (idx >= 0) {
      hosts[idx] = host;
    } else {
      hosts.add(host);
    }
    await _storage.write(
      key: _keyPairedHosts,
      value: jsonEncode(hosts.map((h) => h.toJson()).toList()),
    );
  }

  Future<void> removePairedHost(String hostId) async {
    final hosts = await loadPairedHosts();
    hosts.removeWhere((h) => h.hostId == hostId);
    await _storage.write(
      key: _keyPairedHosts,
      value: jsonEncode(hosts.map((h) => h.toJson()).toList()),
    );
    await clearHostUnlockPassword(hostId);
  }

  Future<void> saveHostUnlockPassword(String hostId, String password) {
    return _storage.write(key: 'pd_unlock_pw_$hostId', value: password);
  }

  Future<String?> loadHostUnlockPassword(String hostId) {
    return _storage.read(key: 'pd_unlock_pw_$hostId');
  }

  Future<void> clearHostUnlockPassword(String hostId) {
    return _storage.delete(key: 'pd_unlock_pw_$hostId');
  }
}

class ClientIdentity {
  final String deviceId;
  final String name;
  final SimpleKeyPair keyPair;
  final String publicKeyB64;
  final Ed25519 _ed25519 = Ed25519();

  ClientIdentity({
    required this.deviceId,
    required this.name,
    required this.keyPair,
    required this.publicKeyB64,
  });

  Future<String> signBytes(List<int> payload) async {
    final sig = await _ed25519.sign(payload, keyPair: keyPair);
    return base64Encode(sig.bytes);
  }

  Future<String> signPairRequest(
    String pairTokenB64,
    String tlsFpHex,
    String hostId,
  ) {
    final transcript = utf8.encode(
      'PD-PAIR-V1|$pairTokenB64|$tlsFpHex|$hostId|$deviceId',
    );
    return signBytes(transcript);
  }

  Future<String> signAuthClient(
    String clientNonceB64,
    String hostNonceB64,
    String tlsFpHex,
  ) {
    final transcript = utf8.encode(
      'PD-AUTH-CLIENT-V1|$clientNonceB64|$hostNonceB64|$tlsFpHex',
    );
    return signBytes(transcript);
  }

  Future<String> signSdpEnvelope(
    String clientNonceB64,
    String hostNonceB64,
    String dtlsFp,
    String sdp,
  ) async {
    final sdpHash = await Sha256().hash(utf8.encode(sdp));
    final sdpHashHex =
        sdpHash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final transcript = utf8.encode(
      'PD-SDP-V1|$clientNonceB64|$hostNonceB64|$dtlsFp|$sdpHashHex',
    );
    return signBytes(transcript);
  }

  Future<String> signWolRequest({
    required String targetHostId,
    required String targetMac,
    required String broadcastIp,
    required int timestampSecs,
    required String nonceB64,
  }) {
    final tsBytes = ByteData(8)..setInt64(0, timestampSecs, Endian.little);
    final upperMac = targetMac.toUpperCase();
    final builder = BytesBuilder()
      ..add(utf8.encode('PD-WOL-V1|$deviceId|$targetHostId|$upperMac|$broadcastIp|'))
      ..add(tsBytes.buffer.asUint8List())
      ..add(utf8.encode('|$nonceB64'));
    return signBytes(builder.toBytes());
  }

  static Future<bool> verifyEd25519(
    String pubB64,
    List<int> payload,
    String sigB64,
  ) async {
    final ed = Ed25519();
    final pubKey = SimplePublicKey(
      base64Decode(pubB64),
      type: KeyPairType.ed25519,
    );
    final sig = Signature(base64Decode(sigB64), publicKey: pubKey);
    return ed.verify(payload, signature: sig);
  }

  static Future<String> sha256Hex(List<int> data) async {
    final digest = await Sha256().hash(data);
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String randomNonceB64([int length = 32]) {
    final rng = Random.secure();
    final bytes = List<int>.generate(length, (_) => rng.nextInt(256));
    return base64Encode(bytes);
  }
}
