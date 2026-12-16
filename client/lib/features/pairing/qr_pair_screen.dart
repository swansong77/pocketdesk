import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import '../../core/protocol/signaling_client.dart';

class QrPairScreen extends StatefulWidget {
  final ClientIdentity identity;
  final IdentityStore store;

  const QrPairScreen({
    super.key,
    required this.identity,
    required this.store,
  });

  @override
  State<QrPairScreen> createState() => _QrPairScreenState();
}

class _QrPairScreenState extends State<QrPairScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _handleQrRaw(String raw) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final qr = QrPairingPayload.fromQrJson(raw);
      final targets = <String>[
        ...qr.endpoints.lan,
        if (qr.endpoints.tailscaleIp != null) '${qr.endpoints.tailscaleIp}:47989',
        if (qr.endpoints.magicDns != null) '${qr.endpoints.magicDns}:47989',
      ];

      PairedHost? paired;
      Object? lastErr;
      for (final ep in targets) {
        final idx = ep.lastIndexOf(':');
        final host = idx > 0 ? ep.substring(0, idx) : ep;
        final port = idx > 0 ? (int.tryParse(ep.substring(idx + 1)) ?? 47989) : 47989;
        try {
          final sig = await SignalingClient.connect(host, port);
          paired = await sig.pairWithHost(qr, widget.identity);
          await sig.close();
          break;
        } catch (e) {
          lastErr = e;
        }
      }

      if (paired == null) {
        throw lastErr ?? StateError('Could not reach host endpoints');
      }

      await widget.store.savePairedHost(paired);
      if (!mounted) return;
      Navigator.of(context).pop(paired);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _openManualJsonDialog() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Paste Pairing JSON'),
        content: TextField(
          controller: ctrl,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: '{"v":1,"host_id":...}',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Pair'),
          ),
        ],
      ),
    );
    if (raw != null && raw.isNotEmpty) {
      await _handleQrRaw(raw);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan Host QR Code'),
        actions: [
          TextButton(
            onPressed: _openManualJsonDialog,
            child: const Text('Paste JSON'),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            onDetect: (capture) {
              for (final barcode in capture.barcodes) {
                final raw = barcode.rawValue;
                if (raw != null && raw.isNotEmpty) {
                  _handleQrRaw(raw);
                  break;
                }
              }
            },
          ),
          if (_busy)
            const Center(
              child: Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text('Exchanging Ed25519 keys...'),
                    ],
                  ),
                ),
              ),
            ),
          if (_error != null)
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                margin: const EdgeInsets.all(16),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.red.shade900.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(_error!),
              ),
            ),
        ],
      ),
    );
  }
}
