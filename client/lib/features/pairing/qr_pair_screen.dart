import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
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
  final MobileScannerController _controller = MobileScannerController(
    facing: CameraFacing.back,
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _retryCamera() async {
    try {
      await _controller.stop();
    } catch (_) {}
    try {
      await _controller.start();
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Camera start failed: $e');
      }
    }
  }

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
          autofocus: true,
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

  Widget _buildScannerError(
    BuildContext context,
    MobileScannerException error,
    Widget? child,
  ) {
    final details = error.errorDetails?.message;
    final hint = switch (error.errorCode) {
      MobileScannerErrorCode.permissionDenied =>
        'Camera permission was denied. Grant Camera access in device Settings, or use Paste JSON below.',
      MobileScannerErrorCode.unsupported =>
        'No compatible camera is available on this device. Use Paste JSON below to pair manually.',
      _ =>
        '${error.errorCode.message}${details != null && details.isNotEmpty ? "\n($details)" : ""}',
    };

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: GlassSurface(
          radius: 20,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam_off_outlined,
                  size: 42, color: PocketDeskTheme.warning),
              const SizedBox(height: 12),
              Text(
                'Camera Scanner Unavailable (${error.errorCode.name})',
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                hint,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: Colors.white70),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: _retryCamera,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Retry Camera'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _openManualJsonDialog,
                    icon: const Icon(Icons.paste_rounded, size: 18),
                    label: const Text('Paste JSON'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan Host QR Code'),
        actions: [
          IconButton(
            tooltip: 'Toggle Flashlight',
            icon: const Icon(Icons.flash_on_outlined, size: 20),
            onPressed: () => _controller.toggleTorch(),
          ),
          IconButton(
            tooltip: 'Switch Camera',
            icon: const Icon(Icons.cameraswitch_outlined, size: 20),
            onPressed: () => _controller.switchCamera(),
          ),
          TextButton(
            onPressed: _openManualJsonDialog,
            child: const Text('Paste JSON'),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            errorBuilder: _buildScannerError,
            overlayBuilder: (context, constraints) => Center(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: PocketDeskTheme.accent.withValues(alpha: 0.75),
                    width: 2,
                  ),
                ),
              ),
            ),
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
                margin: const EdgeInsets.fromLTRB(16, 16, 16, 76),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.red.shade900.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(_error!),
              ),
            ),
          if (!_busy)
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed: _openManualJsonDialog,
                  icon: const Icon(Icons.paste_rounded, size: 18),
                  label: const Text('Paste Host Pairing JSON'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
