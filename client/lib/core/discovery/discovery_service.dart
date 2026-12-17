import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

import '../protocol/identity_store.dart';
import '../protocol/models.dart';
import '../protocol/signaling_client.dart';

class DiscoveredLanPeer {
  final String hostId;
  final String name;
  final String host;
  final int port;
  final String? pubKeyB64;

  const DiscoveredLanPeer({
    required this.hostId,
    required this.name,
    required this.host,
    required this.port,
    this.pubKeyB64,
  });
}

class HostProbeResult {
  final HostStatus status;
  final ConnectionPath path;
  final String? activeEndpoint;

  const HostProbeResult({
    required this.status,
    required this.path,
    this.activeEndpoint,
  });
}

/// Discovers LAN PocketDesk hosts via mDNS and resolves best connection path (LAN -> Tailscale).
class DiscoveryService {
  static const String serviceType = '_pocketdesk._tcp';

  BonsoirDiscovery? _discovery;
  final Map<String, DiscoveredLanPeer> _lanPeers = {};
  final StreamController<List<DiscoveredLanPeer>> _peersController =
      StreamController<List<DiscoveredLanPeer>>.broadcast();

  Stream<List<DiscoveredLanPeer>> get lanPeersStream => _peersController.stream;
  List<DiscoveredLanPeer> get currentLanPeers => _lanPeers.values.toList();

  Future<void> startMdnsBrowse() async {
    await stopMdnsBrowse();
    final discovery = BonsoirDiscovery(type: serviceType);
    await discovery.ready;
    discovery.eventStream?.listen((event) {
      if (event.type == BonsoirDiscoveryEventType.discoveryServiceResolved &&
          event.service is ResolvedBonsoirService) {
        final svc = event.service as ResolvedBonsoirService;
        final attrs = svc.attributes;
        final hostId = attrs['host_id'];
        final ip = svc.host;
        if (hostId != null && ip != null && svc.port > 0) {
          _lanPeers[hostId] = DiscoveredLanPeer(
            hostId: hostId,
            name: attrs['name'] ?? svc.name,
            host: ip,
            port: svc.port,
            pubKeyB64: attrs['pub'],
          );
          _peersController.add(_lanPeers.values.toList());
        }
      }
    });
    await discovery.start();
    _discovery = discovery;
  }

  Future<void> stopMdnsBrowse() async {
    await _discovery?.stop();
    _discovery = null;
  }

  /// Probes LAN endpoints first (fast 500ms timeout), then Tailscale IP / MagicDNS.
  Future<HostProbeResult> probeHost(PairedHost host) async {
    final lanCandidates = <String>[
      if (_lanPeers.containsKey(host.hostId))
        '${_lanPeers[host.hostId]!.host}:${_lanPeers[host.hostId]!.port}',
      ...host.endpoints.lan,
    ];

    for (final ep in lanCandidates) {
      final (ip, port) = _splitEndpoint(ep, host.signalingPort);
      if (await _healthPing(ip, port, const Duration(milliseconds: 500))) {
        return HostProbeResult(
          status: HostStatus.online,
          path: ConnectionPath.lan,
          activeEndpoint: '$ip:$port',
        );
      }
    }

    final tsTargets = <String>[
      if (host.endpoints.tailscaleIp != null) host.endpoints.tailscaleIp!,
      if (host.endpoints.magicDns != null) host.endpoints.magicDns!,
    ];

    for (final target in tsTargets) {
      if (await _healthPing(
          target, host.signalingPort, const Duration(milliseconds: 1200))) {
        return HostProbeResult(
          status: HostStatus.online,
          path: ConnectionPath.tailscale,
          activeEndpoint: '$target:${host.signalingPort}',
        );
      }
    }

    return const HostProbeResult(
      status: HostStatus.offline,
      path: ConnectionPath.unknown,
    );
  }

  Future<bool> _healthPing(String ip, int port, Duration timeout) async {
    try {
      final client = await SignalingClient.connect(ip, port, timeout: timeout);
      await client.send({
        'type': 'health_ping',
        'ts_unix_ms': DateTime.now().millisecondsSinceEpoch,
      });
      final pong = await client.messages.first.timeout(timeout);
      await client.close();
      return pong['type'] == 'health_pong';
    } catch (_) {
      return false;
    }
  }

  /// Sends a direct UDP Wake-on-LAN magic packet on the local LAN.
  Future<void> sendLanMagicPacket(String mac,
      {String broadcastIp = '255.255.255.255', int port = 9}) async {
    final cleaned = mac.replaceAll(RegExp(r'[:\-.]'), '');
    if (cleaned.length != 12) {
      throw FormatException('Invalid MAC address: $mac');
    }
    final macBytes = List<int>.generate(
      6,
      (i) => int.parse(cleaned.substring(i * 2, i * 2 + 2), radix: 16),
    );
    final packet = <int>[
      ...List<int>.filled(6, 0xFF),
      for (int i = 0; i < 16; i++) ...macBytes,
    ];
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    socket.send(packet, InternetAddress(broadcastIp), port);
    socket.close();
  }

  /// Sends a signed `WakeRequest` over Tailscale/LAN to a paired WoL proxy host.
  Future<String> wakeViaProxy({
    required PairedHost targetHost,
    required PairedHost proxyHost,
    required ClientIdentity identity,
  }) async {
    if (targetHost.macAddrs.isEmpty) {
      throw StateError('Target PC has no recorded MAC address.');
    }
    final probe = await probeHost(proxyHost);
    final ep = probe.activeEndpoint ??
        (proxyHost.endpoints.tailscaleIp != null
            ? '${proxyHost.endpoints.tailscaleIp}:${proxyHost.signalingPort}'
            : proxyHost.endpoints.magicDns != null
                ? '${proxyHost.endpoints.magicDns}:${proxyHost.signalingPort}'
                : (proxyHost.endpoints.lan.isNotEmpty
                    ? proxyHost.endpoints.lan.first
                    : null));
    if (ep == null) {
      throw StateError('Selected WoL proxy "${proxyHost.name}" is unreachable.');
    }

    final (ip, port) = _splitEndpoint(ep, proxyHost.signalingPort);
    final sigClient = await SignalingClient.connect(ip, port);
    try {
      await sigClient.authenticate(proxyHost, identity);
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final nonce = ClientIdentity.randomNonceB64(16);
      final mac = targetHost.macAddrs.first;
      final signature = await identity.signWolRequest(
        targetHostId: targetHost.hostId,
        targetMac: mac,
        broadcastIp: targetHost.broadcastIp,
        timestampSecs: ts,
        nonceB64: nonce,
      );

      await sigClient.send({
        'type': 'wake_request',
        'v': protocolVersion,
        'requester_id': identity.deviceId,
        'target_host_id': targetHost.hostId,
        'target_mac': mac,
        'broadcast_ip': targetHost.broadcastIp,
        'timestamp': ts,
        'nonce': nonce,
        'signature': signature,
      });

      final ack =
          await sigClient.messages.first.timeout(const Duration(seconds: 5));
      if (ack['type'] != 'wake_ack' || ack['dispatched'] != true) {
        throw StateError('WoL proxy rejected wake: ${ack['message']}');
      }
      return ack['message'] as String? ?? 'Magic packet dispatched';
    } finally {
      await sigClient.close();
    }
  }

  /// Dispatches Wake-on-LAN (via proxy if configured, plus direct LAN broadcast)
  /// and polls until the target host responds online.
  Future<HostProbeResult?> wakeAndPollUntilOnline({
    required PairedHost targetHost,
    required ClientIdentity identity,
    PairedHost? proxyHost,
    Duration timeout = const Duration(seconds: 60),
    Duration pollInterval = const Duration(milliseconds: 1500),
  }) async {
    if (targetHost.macAddrs.isEmpty) {
      throw StateError('No MAC address stored for ${targetHost.name}.');
    }
    if (proxyHost != null) {
      await wakeViaProxy(
        targetHost: targetHost,
        proxyHost: proxyHost,
        identity: identity,
      );
    } else {
      await sendLanMagicPacket(
        targetHost.macAddrs.first,
        broadcastIp: targetHost.broadcastIp,
      );
    }

    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(pollInterval);
      final probe = await probeHost(targetHost);
      if (probe.status == HostStatus.online) {
        return probe;
      }
    }
    return null;
  }

  (String, int) _splitEndpoint(String ep, int defaultPort) {
    final idx = ep.lastIndexOf(':');
    if (idx > 0 && idx < ep.length - 1) {
      final port = int.tryParse(ep.substring(idx + 1));
      if (port != null) {
        return (ep.substring(0, idx), port);
      }
    }
    return (ep, defaultPort);
  }
}
