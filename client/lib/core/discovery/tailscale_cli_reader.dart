import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../config/app_logger.dart';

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
  final bool vpnActive;
  final String? localInterface;

  const TailscaleSnapshot({
    required this.available,
    this.selfIp,
    this.selfDnsName,
    this.peers = const [],
    this.vpnActive = false,
    this.localInterface,
  });
}

/// Reads Tailscale status via CLI on desktop and via VPN / interface inspection
/// (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`, and Android `TRANSPORT_VPN`) across all platforms.
class TailscaleCliReader {
  static const MethodChannel _androidNetChannel =
      MethodChannel('dev.pocketdesk/network');

  static bool get isDesktopSupported =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  static bool isTailscaleIpv4(String ip) {
    final clean = ip.split('%').first.trim();
    final parts = clean.split('.');
    if (parts.length != 4) return false;
    final first = int.tryParse(parts[0]);
    final second = int.tryParse(parts[1]);
    return first == 100 && second != null && second >= 64 && second <= 127;
  }

  static bool isTailscaleIpv6(String ip) {
    return ip.toLowerCase().startsWith('fd7a:115c:a1e0:');
  }

  static List<String> _desktopCliCandidates() {
    if (Platform.isMacOS) {
      return const [
        'tailscale',
        '/usr/local/bin/tailscale',
        '/opt/homebrew/bin/tailscale',
        '/Applications/Tailscale.app/Contents/MacOS/Tailscale',
      ];
    }
    if (Platform.isWindows) {
      return const [
        'tailscale',
        r'C:\Program Files\Tailscale\tailscale.exe',
        r'C:\Program Files (x86)\Tailscale\tailscale.exe',
      ];
    }
    return const ['tailscale', '/usr/bin/tailscale', '/usr/local/bin/tailscale'];
  }

  static String? _cachedCliBin;
  static DateTime? _lastCliErrLog;
  static DateTime? _lastIfaceErrLog;
  static const Duration _cliTimeout = Duration(seconds: 3);

  static void _logThrottled(DateTime? last, void Function(DateTime) setLast, String msg) {
    final now = DateTime.now();
    if (last == null || now.difference(last) > const Duration(seconds: 30)) {
      setLast(now);
      AppLogger.warn('tailscale', msg);
    }
  }

  static Future<TailscaleSnapshot> readStatus() async {
    if (isDesktopSupported) {
      final candidates = <String>[
        if (_cachedCliBin != null) _cachedCliBin!,
        ..._desktopCliCandidates().where((b) => b != _cachedCliBin),
      ];
      for (final bin in candidates) {
        try {
          final result = await Process.run(bin, ['status', '--json'])
              .timeout(_cliTimeout);
          if (result.exitCode == 0) {
            _cachedCliBin = bin;
            final snap = parseStatusJson(result.stdout as String);
            if (snap.available || snap.peers.isNotEmpty) {
              return snap;
            }
          }
        } catch (e) {
          if (bin == _cachedCliBin) {
            _cachedCliBin = null;
            _logThrottled(
              _lastCliErrLog,
              (t) => _lastCliErrLog = t,
              'Tailscale CLI probe failed for $bin: $e',
            );
          }
        }
      }
    }

    return _detectLocalInterfaceSnapshot();
  }

  static Future<TailscaleSnapshot> _detectLocalInterfaceSnapshot() async {
    bool vpnActive = false;
    String? tsIp;
    String? tsIpv6;
    String? ifaceName;

    if (Platform.isAndroid) {
      try {
        final raw = await _androidNetChannel
            .invokeMapMethod<String, dynamic>('getTailscaleStatus');
        if (raw != null) {
          vpnActive = raw['vpnActive'] == true;
          tsIp = raw['tailscaleIp'] as String?;
          tsIpv6 = raw['tailscaleIpv6'] as String?;
          ifaceName = raw['interfaceName'] as String?;
        }
      } catch (e) {
        _logThrottled(
          _lastIfaceErrLog,
          (t) => _lastIfaceErrLog = t,
          'Android Tailscale status channel failed: $e',
        );
      }
    }

    if (tsIp == null) {
      try {
        final ifaces = await NetworkInterface.list(
          includeLoopback: false,
          includeLinkLocal: false,
        );
        for (final ni in ifaces) {
          final lower = ni.name.toLowerCase();
          final looksLikeTunnel = lower.startsWith('tun') ||
              lower.startsWith('utun') ||
              lower.contains('tailscale');
          for (final addr in ni.addresses) {
            final ip = addr.address.split('%').first;
            if (addr.type == InternetAddressType.IPv4 && isTailscaleIpv4(ip)) {
              tsIp ??= ip;
              ifaceName ??= ni.name;
            } else if (addr.type == InternetAddressType.IPv6 &&
                isTailscaleIpv6(ip)) {
              tsIpv6 ??= ip;
              ifaceName ??= ni.name;
            }
          }
          if (looksLikeTunnel && ifaceName == null) {
            ifaceName = ni.name;
          }
        }
      } catch (e) {
        _logThrottled(
          _lastIfaceErrLog,
          (t) => _lastIfaceErrLog = t,
          'Network interface scan failed: $e',
        );
      }
    }

    final resolvedIp = tsIp ?? tsIpv6;
    final available = tsIp != null || tsIpv6 != null || vpnActive;
    return TailscaleSnapshot(
      available: available,
      selfIp: resolvedIp,
      vpnActive: vpnActive || tsIp != null,
      localInterface: ifaceName,
    );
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
