import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/config/app_logger.dart';
import '../../core/discovery/discovery_service.dart';
import '../../core/discovery/tailscale_cli_reader.dart';
import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import '../../core/protocol/signaling_client.dart';

enum _PairMode { quickCode, qr }

class QrPairScreen extends StatefulWidget {
  final ClientIdentity identity;
  final IdentityStore store;
  final DiscoveryService? discovery;

  const QrPairScreen({
    super.key,
    required this.identity,
    required this.store,
    this.discovery,
  });

  @override
  State<QrPairScreen> createState() => _QrPairScreenState();
}

class _QrPairScreenState extends State<QrPairScreen> {
  static bool get _isDesktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  late _PairMode _mode;
  MobileScannerController? _controller;
  final TextEditingController _hostCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();

  DiscoveryService? _ownedDiscovery;
  StreamSubscription<List<DiscoveredLanPeer>>? _lanSub;
  List<DiscoveredLanPeer> _lanPeers = const [];
  List<TailscalePeer> _tsPeers = const [];
  TailscaleSnapshot? _localTs;

  bool _busy = false;
  bool _scanningPeers = false;
  String? _error;

  DiscoveryService get _activeDiscovery =>
      widget.discovery ?? (_ownedDiscovery ??= DiscoveryService());

  @override
  void initState() {
    super.initState();
    _mode = _isDesktop ? _PairMode.quickCode : _PairMode.qr;
    if (_mode == _PairMode.qr) {
      _ensureScannerController();
    }
    _initNearbyDiscovery();
  }

  MobileScannerController _ensureScannerController() {
    return _controller ??= MobileScannerController(
      facing: CameraFacing.back,
      detectionSpeed: DetectionSpeed.noDuplicates,
      formats: const [BarcodeFormat.qrCode],
    );
  }

  Future<void> _initNearbyDiscovery() async {
    setState(() => _scanningPeers = true);
    try {
      final disc = _activeDiscovery;
      if (disc.currentLanPeers.isNotEmpty) {
        _lanPeers = disc.currentLanPeers;
        if (_hostCtrl.text.isEmpty) {
          final first = _lanPeers.first;
          _hostCtrl.text = '${first.host}:${first.port}';
        }
      }
      _lanSub = disc.lanPeersStream.listen((peers) {
        if (!mounted) return;
        setState(() {
          _lanPeers = peers;
          if (_hostCtrl.text.isEmpty && peers.isNotEmpty) {
            _hostCtrl.text = '${peers.first.host}:${peers.first.port}';
          }
        });
      });
      if (widget.discovery == null) {
        await disc.startMdnsBrowse().catchError((_) {});
      }

      final ts = await TailscaleCliReader.readStatus();
      if (mounted) {
        setState(() {
          _localTs = ts;
          if (ts.available) {
            _tsPeers = ts.peers.where((p) => p.online).toList();
          }
        });
      }
    } finally {
      if (mounted) setState(() => _scanningPeers = false);
    }
  }

  @override
  void dispose() {
    _lanSub?.cancel();
    _ownedDiscovery?.stopMdnsBrowse();
    _controller?.dispose();
    _hostCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _retryCamera() async {
    final ctrl = _ensureScannerController();
    try {
      await ctrl.stop();
    } catch (e) {
      AppLogger.warn('pair', 'Camera stop before retry failed: $e');
    }
    try {
      await ctrl.start();
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Camera start failed: $e');
      }
    }
  }

  (String host, int port) _parseHostPort(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Enter or tap a Host PC address.');
    }
    final idx = trimmed.lastIndexOf(':');
    if (idx > 0 && !trimmed.contains(']')) {
      final host = trimmed.substring(0, idx).trim();
      final port = int.tryParse(trimmed.substring(idx + 1).trim()) ?? 47989;
      return (host, port);
    }
    return (trimmed, 47989);
  }

  Future<void> _pairByQuickCode() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    SignalingClient? sig;
    try {
      final (host, port) = _parseHostPort(_hostCtrl.text);
      final digits = _codeCtrl.text.replaceAll(RegExp(r'\D'), '');
      if (digits.length != 6) {
        throw const FormatException(
          'Enter the 6-digit Pair Code shown on the host PC.',
        );
      }

      sig = await SignalingClient.connect(host, port);
      final info = await sig.fetchPairInfo();
      await sig.close();
      sig = null;

      if (!info.pairingActive) {
        throw StateError(
          'Host pairing code is not active or expired. Click "Show Pairing QR Code…" or "Refresh QR Code" on the host.',
        );
      }

      sig = await SignalingClient.connect(host, port);
      final paired = await sig.pairWithCode(info, digits, widget.identity);
      await sig.close();
      sig = null;

      await widget.store.savePairedHost(paired);
      if (!mounted) return;
      Navigator.of(context).pop(paired);
    } catch (e) {
      await sig?.close();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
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
        final (host, port) = _parseHostPort(ep);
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
    ctrl.dispose();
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
        'Camera permission was denied. Switch to Quick Code above (no camera needed) or use Paste JSON.',
      MobileScannerErrorCode.unsupported =>
        'No compatible camera found. Switch to Quick Code above (no camera needed) or use Paste JSON.',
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
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        setState(() => _mode = _PairMode.quickCode),
                    icon: const Icon(Icons.pin_outlined, size: 18),
                    label: const Text('Use 6-Digit Code'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _retryCamera,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Retry Camera'),
                  ),
                  OutlinedButton.icon(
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

  Widget _buildQuickCodeView() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 32),
          children: [
            GlassSurface(
              radius: 20,
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.wifi_tethering,
                          size: 18, color: PocketDeskTheme.accent),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '1. Select Nearby or Tailscale Host',
                          style: TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (_scanningPeers)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        IconButton(
                          tooltip: 'Refresh Nearby Hosts',
                          icon: const Icon(Icons.refresh, size: 18),
                          onPressed: _initNearbyDiscovery,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_localTs != null) ...[
                    StatusPill(
                      icon: Icons.hub_outlined,
                      label: _localTs!.available
                          ? 'Tailscale Active${_localTs!.selfIp != null ? " (${_localTs!.selfIp})" : ""}'
                          : 'Tailscale VPN not active on this device',
                      color: _localTs!.available
                          ? const Color(0xFF93C5FD)
                          : PocketDeskTheme.offline,
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (_lanPeers.isEmpty && _tsPeers.isEmpty)
                    const Text(
                      'Scanning LAN via mDNS… or type the host LAN / Tailscale IP below.',
                      style: TextStyle(fontSize: 12.5, color: Colors.white60),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in _lanPeers)
                          ActionChip(
                            avatar: const Icon(Icons.lan_outlined,
                                size: 16, color: PocketDeskTheme.online),
                            label: Text('${p.name} · ${p.host}'),
                            onPressed: () {
                              setState(() {
                                _hostCtrl.text = '${p.host}:${p.port}';
                              });
                            },
                          ),
                        for (final tp in _tsPeers)
                          if (tp.ipv4 != null || tp.dnsName.isNotEmpty)
                            ActionChip(
                              avatar: const Icon(Icons.hub_outlined,
                                  size: 16, color: PocketDeskTheme.accent),
                              label: Text(
                                  '${tp.hostName} · ${tp.ipv4 ?? tp.dnsName}'),
                              onPressed: () {
                                setState(() {
                                  _hostCtrl.text =
                                      '${tp.ipv4 ?? tp.dnsName}:47989';
                                });
                              },
                            ),
                      ],
                    ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _hostCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Host Address (LAN IP, Tailscale IP, or MagicDNS)',
                      hintText: 'e.g. 192.168.1.42 or mac.tailnet.ts.net',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.computer_rounded),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            GlassSurface(
              radius: 20,
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.pin_outlined,
                          size: 18, color: PocketDeskTheme.accent),
                      SizedBox(width: 8),
                      Text(
                        '2. Enter 6-Digit Host Pair Code',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Shown in PocketDesk Host Menu Bar / System Tray or terminal (e.g. 482-917).',
                    style: TextStyle(fontSize: 12.5, color: Colors.white60),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 4,
                    ),
                    decoration: const InputDecoration(
                      hintText: '482-917',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _pairByQuickCode(),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _pairByQuickCode,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Connect & Pair'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton.icon(
                      onPressed: _busy ? null : _openManualJsonDialog,
                      icon: const Icon(Icons.paste_rounded, size: 17),
                      label: const Text('Or Paste Pairing JSON'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQrScannerView() {
    final controller = _ensureScannerController();
    return Stack(
      children: [
        MobileScanner(
          controller: controller,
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
        if (!_busy)
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        setState(() => _mode = _PairMode.quickCode),
                    icon: const Icon(Icons.pin_outlined, size: 18),
                    label: const Text('No Camera? Enter 6-Digit Code'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _openManualJsonDialog,
                    icon: const Icon(Icons.paste_rounded, size: 18),
                    label: const Text('Paste JSON'),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pair Host PC'),
        actions: [
          if (_mode == _PairMode.qr && _controller != null) ...[
            IconButton(
              tooltip: 'Toggle Flashlight',
              icon: const Icon(Icons.flash_on_outlined, size: 20),
              onPressed: () => _controller?.toggleTorch(),
            ),
            IconButton(
              tooltip: 'Switch Camera',
              icon: const Icon(Icons.cameraswitch_outlined, size: 20),
              onPressed: () => _controller?.switchCamera(),
            ),
          ],
          TextButton(
            onPressed: _openManualJsonDialog,
            child: const Text('Paste JSON'),
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: SegmentedButton<_PairMode>(
                  segments: const [
                    ButtonSegment(
                      value: _PairMode.quickCode,
                      icon: Icon(Icons.pin_outlined, size: 17),
                      label: Text('Quick Code (No Camera)'),
                    ),
                    ButtonSegment(
                      value: _PairMode.qr,
                      icon: Icon(Icons.qr_code_scanner, size: 17),
                      label: Text('Scan QR'),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (sel) {
                    setState(() {
                      _mode = sel.first;
                      _error = null;
                      if (_mode == _PairMode.qr) {
                        _ensureScannerController();
                      }
                    });
                  },
                ),
              ),
              Expanded(
                child: _mode == _PairMode.quickCode
                    ? _buildQuickCodeView()
                    : _buildQrScannerView(),
              ),
            ],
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
        ],
      ),
    );
  }
}
