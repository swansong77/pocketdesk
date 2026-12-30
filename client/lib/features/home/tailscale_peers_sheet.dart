import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/discovery/discovery_service.dart';
import '../../core/discovery/tailscale_cli_reader.dart';
import '../../core/protocol/models.dart';

/// Shows local Tailscale VPN status, reachability of paired PCs over Tailscale,
/// and any peers reported by the Tailscale CLI.
Future<void> showTailscalePeersSheet({
  required BuildContext context,
  required TailscaleSnapshot snapshot,
  required List<PairedHost> hosts,
  required Map<String, HostProbeResult> probes,
  required Future<void> Function() onRefresh,
  required void Function(PairedHost host) onConnectTailscale,
  required void Function(PairedHost host) onOpenHostSettings,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.hub_outlined,
                    size: 20,
                    color: snapshot.available
                        ? const Color(0xFF93C5FD)
                        : PocketDeskTheme.offline,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      snapshot.available
                          ? 'Tailscale Active${snapshot.selfIp != null ? " (${snapshot.selfIp})" : ""}'
                          : 'Tailscale VPN Not Detected',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh Tailscale Status',
                    icon: const Icon(Icons.refresh, size: 18),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await onRefresh();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                snapshot.available
                    ? 'Interface: ${snapshot.localInterface ?? "tailscale"} · Device-to-device encrypted tailnet ready.'
                    : 'Turn on the Tailscale app on this device (signed into the same tailnet as your host PC) to connect remotely.',
                style: const TextStyle(fontSize: 12.5, color: Colors.white70),
              ),
              if (hosts.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text(
                  'Paired PCs over Tailscale',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF93C5FD),
                  ),
                ),
                const SizedBox(height: 6),
                for (final host in hosts)
                  Builder(builder: (_) {
                    final probe = probes[host.hostId];
                    final tsAddr =
                        host.endpoints.tailscaleIp ?? host.endpoints.magicDns;
                    final tsOnline = probe?.tailscaleReachable == true;
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.circle,
                        size: 10,
                        color: tsOnline
                            ? PocketDeskTheme.online
                            : (tsAddr != null
                                ? PocketDeskTheme.warning
                                : PocketDeskTheme.offline),
                      ),
                      title: Text(host.name),
                      subtitle: Text(
                        tsAddr != null
                            ? '$tsAddr · ${tsOnline ? "Reachable" : "Checking / Unreachable on port 47989"}'
                            : 'No Tailscale IP saved yet (open Host Settings to set)',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: tsAddr != null
                          ? FilledButton.tonal(
                              onPressed: () {
                                Navigator.pop(ctx);
                                onConnectTailscale(host);
                              },
                              child: const Text('Connect'),
                            )
                          : OutlinedButton(
                              onPressed: () {
                                Navigator.pop(ctx);
                                onOpenHostSettings(host);
                              },
                              child: const Text('Set IP'),
                            ),
                    );
                  }),
              ],
              if (snapshot.peers.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text(
                  'Tailnet CLI Peers',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(height: 4),
                for (final peer in snapshot.peers)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.circle,
                      size: 10,
                      color: peer.online
                          ? PocketDeskTheme.online
                          : PocketDeskTheme.offline,
                    ),
                    title: Text(peer.hostName),
                    subtitle: Text(
                      '${peer.ipv4 ?? ""} · ${peer.dnsName}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
