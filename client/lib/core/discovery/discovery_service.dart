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
  final bool lanReachable;
  final String? lanEndpoint;
  final bool tailscaleReachable;
  final String? tailscaleEndpoint;
  final String? hostVersion;

  const HostProbeResult({
    required this.status,
    required this.path,
    this.activeEndpoint,
    this.lanReachable = false,
    this.lanEndpoint,
    this.tailscaleReachable = false,
    this.tailscaleEndpoint,
    this.hostVersion,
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

  /// Probes LAN endpoints (fast 500ms timeout) and Tailscale IP / MagicDNS (3.5s DERP/cellular timeout)
  /// concurrently so both LAN and Tailscale availability are visible at once.
  Future<HostProbeResult> probeHost(PairedHost host) async {
    final lanCandidates = <String>[
      if (_lanPeers.containsKey(host.hostId))
        '${_lanPeers[host.hostId]!.host}:${_lanPeers[host.hostId]!.port}',
      ...host.endpoints.lan,
    ];

    final tsTargets = <String>[
      if (host.endpoints.tailscaleIp != null &&
          host.endpoints.tailscaleIp!.trim().isNotEmpty)
        host.endpoints.tailscaleIp!.trim(),
      if (host.endpoints.magicDns != null &&
          host.endpoints.magicDns!.trim().isNotEmpty)
        host.endpoints.magicDns!.trim(),
    ];

    Future<({String endpoint, String? hostVersion})?> probeLan() async {
      for (final ep in lanCandidates) {
        final (ip, port) = _splitEndpoint(ep, host.signalingPort);
        final ping = await _healthPing(ip, port, const Duration(milliseconds: 500));
        if (ping.ok) {
          return (endpoint: '$ip:$port', hostVersion: ping.hostVersion);
        }
      }
      return null;
    }

    Future<({String endpoint, String? hostVersion})?> probeTailscale() async {
      for (final target in tsTargets) {
        final (ip, port) = _splitEndpoint(target, host.signalingPort);
        final ping = await _healthPing(ip, port, const Duration(milliseconds: 3500));
        if (ping.ok) {
          return (endpoint: '$ip:$port', hostVersion: ping.hostVersion);
        }
      }
      return null;
    }

    final results =
        await Future.wait<({String endpoint, String? hostVersion})?>([
      probeLan(),
      probeTailscale(),
    ]);
    final lanRes = results[0];
    final tsRes = results[1];

    if (lanRes != null) {
      return HostProbeResult(
        status: HostStatus.online,
        path: ConnectionPath.lan,
        activeEndpoint: lanRes.endpoint,
        lanReachable: true,
        lanEndpoint: lanRes.endpoint,
        tailscaleReachable: tsRes != null,
        tailscaleEndpoint: tsRes?.endpoint,
        hostVersion: lanRes.hostVersion ?? tsRes?.hostVersion,
      );
    }

    if (tsRes != null) {
      return HostProbeResult(
        status: HostStatus.online,
        path: ConnectionPath.tailscale,
        activeEndpoint: tsRes.endpoint,
        lanReachable: false,
        tailscaleReachable: true,
        tailscaleEndpoint: tsRes.endpoint,
        hostVersion: tsRes.hostVersion,
      );
    }

    return const HostProbeResult(
      status: HostStatus.offline,
      path: ConnectionPath.unknown,
    );
  }

  /// Queries a reachable pinned host for refreshed Tailscale/LAN/MAC metadata.
  Future<PairedHost?> refreshHostEndpoints(
      PairedHost host, String endpoint) async {
    SignalingClient? client;
    try {
      final (ip, port) = _splitEndpoint(endpoint, host.signalingPort);
      client = await SignalingClient.connect(
        ip,
        port,
        timeout: const Duration(milliseconds: 2500),
      );
      final info = await client
          .fetchPairInfo()
          .timeout(const Duration(milliseconds: 2500));
      if (info.hostId != host.hostId ||
          info.ed25519Pub != host.ed25519PubB64) {
        return null;
      }

      final nextTsIp = (info.endpoints.tailscaleIp != null &&
              info.endpoints.tailscaleIp!.trim().isNotEmpty)
          ? info.endpoints.tailscaleIp!.trim()
          : host.endpoints.tailscaleIp;
      final nextMagicDns = (info.endpoints.magicDns != null &&
              info.endpoints.magicDns!.trim().isNotEmpty)
          ? info.endpoints.magicDns!.trim()
          : host.endpoints.magicDns;
      final mergedLan = <String>{
        ...host.endpoints.lan,
        ...info.endpoints.lan,
      }.toList();
      final mergedMacs = <String>{
        ...host.macAddrs,
        ...info.macAddrs,
      }.toList();

      final changed = nextTsIp != host.endpoints.tailscaleIp ||
          nextMagicDns != host.endpoints.magicDns ||
          mergedLan.length != host.endpoints.lan.length ||
          mergedMacs.length != host.macAddrs.length;
      if (!changed) return null;

      return host.copyWith(
        endpoints: HostEndpoints(
          lan: mergedLan,
          tailscaleIp: nextTsIp,
          magicDns: nextMagicDns,
        ),
        macAddrs: mergedMacs,
      );
    } catch (_) {
      return null;
    } finally {
      await client?.close();
    }
  }

  Future<({bool ok, String? hostVersion})> _healthPing(
      String ip, int port, Duration timeout) async {
    try {
      final client = await SignalingClient.connect(ip, port, timeout: timeout);
      await client.send({
        'type': 'health_ping',
        'ts_unix_ms': DateTime.now().millisecondsSinceEpoch,
      });
      final pong = await client.messages.first.timeout(timeout);
      await client.close();
      if (pong['type'] == 'health_pong') {
        final version = pong['host_version'] as String?;
        return (ok: true, hostVersion: version);
      }
      return (ok: false, hostVersion: null);
    } catch (_) {
      return (ok: false, hostVersion: null);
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
