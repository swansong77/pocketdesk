import 'dart:convert';

const int protocolVersion = 1;

enum ConnectionPath { lan, tailscale, unknown }

enum HostStatus { online, asleep, offline, waking }

enum PointerInputMode { trackpad, touch }

enum MouseButtonKind { left, right, middle, back, forward }

enum PowerAction { lock, sleep, restart, shutdown }

extension PowerActionWire on PowerAction {
  String get wireName {
    switch (this) {
      case PowerAction.lock:
        return 'lock';
      case PowerAction.sleep:
        return 'sleep';
      case PowerAction.restart:
        return 'restart';
      case PowerAction.shutdown:
        return 'shutdown';
    }
  }

  String get displayLabel {
    switch (this) {
      case PowerAction.lock:
        return 'Lock PC';
      case PowerAction.sleep:
        return 'Sleep PC';
      case PowerAction.restart:
        return 'Restart PC';
      case PowerAction.shutdown:
        return 'Shut down PC';
    }
  }
}

class HostEndpoints {
  final List<String> lan;
  final String? tailscaleIp;
  final String? magicDns;

  const HostEndpoints({
    required this.lan,
    this.tailscaleIp,
    this.magicDns,
  });

  factory HostEndpoints.fromJson(Map<String, dynamic> json) {
    return HostEndpoints(
      lan: List<String>.from(json['lan'] as List? ?? const []),
      tailscaleIp: json['tailscale_ip'] as String?,
      magicDns: json['magic_dns'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'lan': lan,
        'tailscale_ip': tailscaleIp,
        'magic_dns': magicDns,
      };
}

class PairInfo {
  final String hostId;
  final String hostName;
  final String ed25519Pub;
  final HostEndpoints endpoints;
  final List<String> macAddrs;
  final bool pairingActive;
  final String? hostVersion;

  const PairInfo({
    required this.hostId,
    required this.hostName,
    required this.ed25519Pub,
    required this.endpoints,
    required this.macAddrs,
    required this.pairingActive,
    this.hostVersion,
  });

  factory PairInfo.fromJson(Map<String, dynamic> json) {
    return PairInfo(
      hostId: json['host_id'] as String,
      hostName: json['host_name'] as String,
      ed25519Pub: json['ed25519_pub'] as String,
      endpoints: HostEndpoints(
        lan: List<String>.from(json['lan_addrs'] as List? ?? const []),
        tailscaleIp: json['tailscale_ip'] as String?,
        magicDns: json['magic_dns'] as String?,
      ),
      macAddrs: List<String>.from(json['mac_addrs'] as List? ?? const []),
      pairingActive: json['pairing_active'] as bool? ?? false,
      hostVersion: json['host_version'] as String?,
    );
  }
}

class QrPairingPayload {
  final int v;
  final String hostId;
  final String name;
  final String ed25519Pub;
  final HostEndpoints endpoints;
  final List<String> macAddrs;
  final String pairToken;
  final int exp;

  const QrPairingPayload({
    required this.v,
    required this.hostId,
    required this.name,
    required this.ed25519Pub,
    required this.endpoints,
    required this.macAddrs,
    required this.pairToken,
    required this.exp,
  });

  factory QrPairingPayload.fromQrJson(String raw, {int? nowUnixSecs}) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final v = map['v'] as int? ?? 0;
    if (v != protocolVersion) {
      throw FormatException('Unsupported protocol version: $v');
    }
    final exp = map['exp'] as int;
    final now = nowUnixSecs ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    if (exp < now) {
      throw const FormatException('Pairing QR code has expired');
    }
    return QrPairingPayload(
      v: v,
      hostId: map['host_id'] as String,
      name: map['name'] as String,
      ed25519Pub: map['ed25519_pub'] as String,
      endpoints: HostEndpoints.fromJson(
        map['endpoints'] as Map<String, dynamic>? ?? const {},
      ),
      macAddrs: List<String>.from(map['mac_addrs'] as List? ?? const []),
      pairToken: map['pair_token'] as String,
      exp: exp,
    );
  }
}

class PairedHost {
  final String hostId;
  final String name;
  final String ed25519PubB64;
  final HostEndpoints endpoints;
  final List<String> macAddrs;
  final String? wolProxyHostId;
  final String broadcastIp;
  final int signalingPort;

  const PairedHost({
    required this.hostId,
    required this.name,
    required this.ed25519PubB64,
    required this.endpoints,
    required this.macAddrs,
    this.wolProxyHostId,
    this.broadcastIp = '255.255.255.255',
    this.signalingPort = 47989,
  });

  PairedHost copyWith({
    String? name,
    HostEndpoints? endpoints,
    List<String>? macAddrs,
    String? wolProxyHostId,
    bool clearWolProxy = false,
    String? broadcastIp,
    int? signalingPort,
  }) {
    return PairedHost(
      hostId: hostId,
      name: name ?? this.name,
      ed25519PubB64: ed25519PubB64,
      endpoints: endpoints ?? this.endpoints,
      macAddrs: macAddrs ?? this.macAddrs,
      wolProxyHostId:
          clearWolProxy ? null : (wolProxyHostId ?? this.wolProxyHostId),
      broadcastIp: broadcastIp ?? this.broadcastIp,
      signalingPort: signalingPort ?? this.signalingPort,
    );
  }

  factory PairedHost.fromJson(Map<String, dynamic> json) {
    return PairedHost(
      hostId: json['host_id'] as String,
      name: json['name'] as String,
      ed25519PubB64: json['ed25519_pub'] as String,
      endpoints: HostEndpoints.fromJson(
        json['endpoints'] as Map<String, dynamic>? ?? const {},
      ),
      macAddrs: List<String>.from(json['mac_addrs'] as List? ?? const []),
      wolProxyHostId: json['wol_proxy_host_id'] as String?,
      broadcastIp: json['broadcast_ip'] as String? ?? '255.255.255.255',
      signalingPort: json['signaling_port'] as int? ?? 47989,
    );
  }

  Map<String, dynamic> toJson() => {
        'host_id': hostId,
        'name': name,
        'ed25519_pub': ed25519PubB64,
        'endpoints': endpoints.toJson(),
        'mac_addrs': macAddrs,
        'wol_proxy_host_id': wolProxyHostId,
        'broadcast_ip': broadcastIp,
        'signaling_port': signalingPort,
      };
}

class MonitorInfo {
  final String id;
  final String name;
  final int width;
  final int height;
  final int refreshHz;
  final bool isPrimary;

  const MonitorInfo({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.refreshHz,
    required this.isPrimary,
  });

  factory MonitorInfo.fromJson(Map<String, dynamic> json) => MonitorInfo(
        id: json['id'] as String,
        name: json['name'] as String,
        width: json['width'] as int,
        height: json['height'] as int,
        refreshHz: json['refresh_hz'] as int? ?? 60,
        isPrimary: json['is_primary'] as bool? ?? false,
      );
}
