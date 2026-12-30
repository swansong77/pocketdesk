import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/config/app_version.dart';
import '../../core/discovery/discovery_service.dart';
import '../../core/protocol/models.dart';

/// Displays cryptographic identity, endpoints, MACs, and version details
/// for a paired host PC.
Future<void> showHostDetailsDialog({
  required BuildContext context,
  required PairedHost host,
  required HostProbeResult? probe,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(host.name),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailRow('Host ID', host.hostId),
            _detailRow(
              'Host Version',
              probe?.hostVersion != null
                  ? 'v${probe!.hostVersion}'
                  : 'Unknown (offline or pre-0.1.23)',
            ),
            _detailRow('Client Version', kPocketDeskClientVersionLabel),
            _detailRow('Ed25519 Key', host.ed25519PubB64),
            _detailRow(
              'LAN Endpoints',
              host.endpoints.lan.isEmpty
                  ? 'None'
                  : host.endpoints.lan.join(', '),
            ),
            _detailRow(
              'Tailscale IP',
              host.endpoints.tailscaleIp ?? 'Not configured',
            ),
            _detailRow(
              'MagicDNS',
              host.endpoints.magicDns ?? 'Not configured',
            ),
            _detailRow(
              'MAC Addresses',
              host.macAddrs.isEmpty ? 'None' : host.macAddrs.join(', '),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: host.ed25519PubB64));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Copied host Ed25519 key')),
            );
          },
          child: const Text('Copy Key'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

Widget _detailRow(String label, String value) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: PocketDeskTheme.accent,
          ),
        ),
        const SizedBox(height: 2),
        SelectableText(
          value,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ],
    ),
  );
}
