import 'dart:convert';
import 'dart:io';

class TailscalePeer {
  final String hostName;
  final String dnsName;
  final List<String> tailscaleIps;
  final bool online;

  const TailscalePeer({
    required this.hostName,
    required this.dnsName,
    required this.tailscaleIps,
    required this.online,
  });

  String? get ipv4 => tailscaleIps.where((ip) => ip.contains('.')).firstOrNull;
}

class TailscaleSnapshot {
  final bool available;
  final String? selfIp;
  final String? selfDnsName;
  final List<TailscalePeer> peers;

  const TailscaleSnapshot({
    required this.available,
    this.selfIp,
    this.selfDnsName,
    this.peers = const [],
  });
}

/// Reads peer status from the locally installed Tailscale CLI on desktop OSes.
/// On mobile (Android/iOS), app sandboxing restricts daemon socket access, so
/// pinned Tailscale IPs & MagicDNS from QR pairing are used directly.
class TailscaleCliReader {
  static bool get isDesktopSupported =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  static Future<TailscaleSnapshot> readStatus() async {
    if (!isDesktopSupported) {
      return const TailscaleSnapshot(available: false);
    }
    try {
      final result = await Process.run('tailscale', ['status', '--json']);
      if (result.exitCode != 0) {
        return const TailscaleSnapshot(available: false);
      }
      return parseStatusJson(result.stdout as String);
    } catch (_) {
      return const TailscaleSnapshot(available: false);
    }
  }

  static TailscaleSnapshot parseStatusJson(String raw) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final selfMap = map['Self'] as Map<String, dynamic>?;
      final selfIps = List<String>.from(
        selfMap?['TailscaleIPs'] as List? ?? const [],
      );
      final selfIp = selfIps.where((e) => e.contains('.')).firstOrNull ??
          selfIps.firstOrNull;
      final selfDns =
          (selfMap?['DNSName'] as String?)?.replaceAll(RegExp(r'\.$'), '');

      final peersMap = map['Peer'] as Map<String, dynamic>? ?? const {};
      final peers = peersMap.values.map((entry) {
        final p = entry as Map<String, dynamic>;
        return TailscalePeer(
          hostName: p['HostName'] as String? ?? '',
          dnsName: (p['DNSName'] as String? ?? '')
              .replaceAll(RegExp(r'\.$'), ''),
          tailscaleIps:
              List<String>.from(p['TailscaleIPs'] as List? ?? const []),
          online: p['Online'] as bool? ?? false,
        );
      }).toList()
        ..sort((a, b) => a.hostName.compareTo(b.hostName));

      return TailscaleSnapshot(
        available: selfIp != null,
        selfIp: selfIp,
        selfDnsName: selfDns,
        peers: peers,
      );
    } catch (_) {
      return const TailscaleSnapshot(available: false);
    }
  }
}
