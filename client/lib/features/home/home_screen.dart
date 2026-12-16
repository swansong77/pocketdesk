import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/theme.dart';
import '../../core/config/home_widget_bridge.dart';
import '../../core/discovery/discovery_service.dart';
import '../../core/discovery/tailscale_cli_reader.dart';
import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import '../pairing/qr_pair_screen.dart';
import '../session/multi_session_screen.dart';
import '../session/session_screen.dart';
import '../session/split_screen_coordinator.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final IdentityStore _store = IdentityStore();
  final DiscoveryService _discovery = DiscoveryService();
  final LocalAuthentication _localAuth = LocalAuthentication();

  ClientIdentity? _identity;
  List<PairedHost> _hosts = [];
  final Map<String, HostProbeResult> _probes = {};
  final Set<String> _wakingIds = {};
  bool _requireBiometrics = false;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _requireBiometrics = prefs.getBool('require_biometrics') ?? false;

    final identity = await _store.loadOrCreateIdentity(
      Platform.localHostname.isNotEmpty
          ? Platform.localHostname
          : 'PocketDesk-Client',
    );
    final hosts = await _store.loadPairedHosts();
    if (!mounted) return;
    setState(() {
      _identity = identity;
      _hosts = hosts;
    });

    await _discovery.startMdnsBrowse();
    await _refreshAllHosts();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => _refreshAllHosts(),
    );
  }

  Future<void> _refreshAllHosts() async {
    for (final host in _hosts) {
      if (_wakingIds.contains(host.hostId)) continue;
      final res = await _discovery.probeHost(host);
      await HomeWidgetBridge.publishHostSummary(
        host: host,
        status: res.status,
        path: res.path,
      );
      if (!mounted) return;
      setState(() => _probes[host.hostId] = res);
    }
  }

  Future<void> _openPairing() async {
    final identity = _identity;
    if (identity == null) return;
    final paired = await Navigator.of(context).push<PairedHost>(
      MaterialPageRoute(
        builder: (_) => QrPairScreen(identity: identity, store: _store),
      ),
    );
    if (paired != null) {
      final hosts = await _store.loadPairedHosts();
      if (!mounted) return;
      setState(() => _hosts = hosts);
      await _refreshAllHosts();
    }
  }

  Future<void> _connect(PairedHost host, {HostProbeResult? knownProbe}) async {
    final identity = _identity;
    if (identity == null) return;

    if (_requireBiometrics) {
      final canCheck = await _localAuth.canCheckBiometrics;
      if (canCheck) {
        final ok = await _localAuth.authenticate(
          localizedReason: 'Unlock PocketDesk session for ${host.name}',
        );
        if (!ok) return;
      }
    }

    final probe =
        knownProbe ?? _probes[host.hostId] ?? await _discovery.probeHost(host);
    final ep = probe.activeEndpoint ??
        (host.endpoints.lan.isNotEmpty
            ? host.endpoints.lan.first
            : '${host.endpoints.tailscaleIp ?? host.endpoints.magicDns}:${host.signalingPort}');

    final idx = ep.lastIndexOf(':');
    final epHost = idx > 0 ? ep.substring(0, idx) : ep;
    final epPort = idx > 0
        ? (int.tryParse(ep.substring(idx + 1)) ?? host.signalingPort)
        : host.signalingPort;

    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SessionScreen(
          host: host,
          identity: identity,
          endpointHost: epHost,
          endpointPort: epPort,
          path: probe.path == ConnectionPath.unknown
              ? ConnectionPath.lan
              : probe.path,
        ),
      ),
    );
  }

  Future<void> _openSplitScreenPicker() async {
    final identity = _identity;
    if (identity == null || _hosts.length < 2) return;
    final selected = <String>{_hosts[0].hostId, _hosts[1].hostId};

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Split-Screen Multi-PC (2–4)'),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final h in _hosts)
                  CheckboxListTile(
                    dense: true,
                    title: Text(h.name),
                    value: selected.contains(h.hostId),
                    onChanged: (v) {
                      setDialogState(() {
                        if (v == true && selected.length < 4) {
                          selected.add(h.hostId);
                        } else if (v == false && selected.length > 2) {
                          selected.remove(h.hostId);
                        }
                      });
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Launch Split Screen'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    final panes = <SplitPaneTarget>[];
    for (final id in selected) {
      final host = _hosts.where((h) => h.hostId == id).firstOrNull;
      if (host == null) continue;
      final probe = _probes[host.hostId] ?? await _discovery.probeHost(host);
      final ep = probe.activeEndpoint ??
          (host.endpoints.lan.isNotEmpty
              ? host.endpoints.lan.first
              : '${host.endpoints.tailscaleIp ?? host.endpoints.magicDns}:${host.signalingPort}');
      final idx = ep.lastIndexOf(':');
      final epHost = idx > 0 ? ep.substring(0, idx) : ep;
      final epPort = idx > 0
          ? (int.tryParse(ep.substring(idx + 1)) ?? host.signalingPort)
          : host.signalingPort;
      panes.add(SplitPaneTarget(
        paneId: 'pane_${host.hostId}',
        host: host,
        endpointHost: epHost,
        endpointPort: epPort,
        path: probe.path == ConnectionPath.unknown
            ? ConnectionPath.lan
            : probe.path,
      ));
    }

    if (!mounted || panes.isEmpty) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MultiSessionScreen(
          identity: identity,
          initialPanes: panes,
          allPairedHosts: _hosts,
        ),
      ),
    );
  }

  Future<void> _wake(PairedHost host) async {
    final identity = _identity;
    if (identity == null) return;
    if (host.macAddrs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No MAC address stored for this PC.')),
      );
      return;
    }

    final proxyHost = host.wolProxyHostId != null
        ? _hosts.where((h) => h.hostId == host.wolProxyHostId).firstOrNull
        : null;

    setState(() {
      _wakingIds.add(host.hostId);
      _probes[host.hostId] = HostProbeResult(
        status: HostStatus.waking,
        path: proxyHost != null ? ConnectionPath.tailscale : ConnectionPath.lan,
      );
    });

    try {
      final awakeProbe = await _discovery.wakeAndPollUntilOnline(
        targetHost: host,
        identity: identity,
        proxyHost: proxyHost,
      );
      if (!mounted) return;
      _wakingIds.remove(host.hostId);
      if (awakeProbe != null) {
        setState(() => _probes[host.hostId] = awakeProbe);
        await _connect(host, knownProbe: awakeProbe);
      } else {
        setState(() {
          _probes[host.hostId] = const HostProbeResult(
            status: HostStatus.offline,
            path: ConnectionPath.unknown,
          );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${host.name} did not respond within 60s.')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _wakingIds.remove(host.hostId));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Wake failed: $e')),
      );
      await _refreshAllHosts();
    }
  }

  Future<void> _openHostSettings(PairedHost host) async {
    String? selectedProxyId = host.wolProxyHostId;
    final bcastCtrl = TextEditingController(text: host.broadcastIp);
    final existingUnlockPw = await _store.loadHostUnlockPassword(host.hostId);
    final unlockPwCtrl = TextEditingController(text: existingUnlockPw ?? '');
    bool enableBiometricUnlock = existingUnlockPw != null;
    final proxyCandidates =
        _hosts.where((h) => h.hostId != host.hostId).toList();

    if (!mounted) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('${host.name} Settings'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MACs: ${host.macAddrs.isEmpty ? "None recorded" : host.macAddrs.join(", ")}',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
                const SizedBox(height: 6),
                Text(
                  'Tailscale: ${host.endpoints.tailscaleIp ?? host.endpoints.magicDns ?? "Not configured"}',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String?>(
                  value: proxyCandidates.any((c) => c.hostId == selectedProxyId)
                      ? selectedProxyId
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Wake-on-LAN Proxy (for Tailscale)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('None (Direct LAN Broadcast)'),
                    ),
                    for (final candidate in proxyCandidates)
                      DropdownMenuItem<String?>(
                        value: candidate.hostId,
                        child: Text(candidate.name),
                      ),
                  ],
                  onChanged: (v) => setDialogState(() => selectedProxyId = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: bcastCtrl,
                  decoration: const InputDecoration(
                    labelText: 'LAN Broadcast IP',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Opt-in Biometric Lock-Screen Unlock'),
                  subtitle: const Text(
                    'WARNING: Stores your PC password in Android Keystore / iOS Keychain and sends it over the encrypted channel only after Face ID / fingerprint.',
                    style: TextStyle(fontSize: 11, color: Colors.amberAccent),
                  ),
                  value: enableBiometricUnlock,
                  onChanged: (v) =>
                      setDialogState(() => enableBiometricUnlock = v),
                ),
                if (enableBiometricUnlock)
                  TextField(
                    controller: unlockPwCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'PC Lock-Screen Password',
                      border: OutlineInputBorder(),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      if (enableBiometricUnlock && unlockPwCtrl.text.isNotEmpty) {
        await _store.saveHostUnlockPassword(host.hostId, unlockPwCtrl.text);
      } else {
        await _store.clearHostUnlockPassword(host.hostId);
      }
      final updatedHost = host.copyWith(
        wolProxyHostId: selectedProxyId,
        clearWolProxy: selectedProxyId == null,
        broadcastIp: bcastCtrl.text.trim().isEmpty
            ? '255.255.255.255'
            : bcastCtrl.text.trim(),
      );
      await _store.savePairedHost(updatedHost);
      final hosts = await _store.loadPairedHosts();
      if (mounted) setState(() => _hosts = hosts);
    }
    bcastCtrl.dispose();
    unlockPwCtrl.dispose();
  }

  Future<void> _showTailscalePeersSheet() async {
    final snap = await TailscaleCliReader.readStatus();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              snap.available
                  ? 'Tailscale Tailnet (${snap.selfIp ?? ""})'
                  : 'Tailscale CLI Not Active',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            if (!snap.available)
              const Text(
                'Install and sign in to Tailscale on this device to view peers.',
                style: TextStyle(color: Colors.white70),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: snap.peers.length,
                  itemBuilder: (_, idx) {
                    final peer = snap.peers[idx];
                    return ListTile(
                      dense: true,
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
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _discovery.stopMdnsBrowse();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: PocketDeskTheme.bg,
        title: const Text('PocketDesk'),
        actions: [
          if (_hosts.length >= 2)
            IconButton(
              tooltip: 'Split-Screen Multi-PC',
              icon: const Icon(Icons.view_quilt_outlined),
              onPressed: _openSplitScreenPicker,
            ),
          if (TailscaleCliReader.isDesktopSupported)
            IconButton(
              tooltip: 'Tailscale Peers',
              icon: const Icon(Icons.hub_outlined),
              onPressed: _showTailscalePeersSheet,
            ),
          IconButton(
            tooltip: 'Require Biometrics',
            icon: Icon(
              _requireBiometrics ? Icons.fingerprint : Icons.lock_open,
              color: _requireBiometrics ? PocketDeskTheme.accent : null,
            ),
            onPressed: () async {
              final next = !_requireBiometrics;
              final prefs = await SharedPreferences.getInstance();
              await prefs.setBool('require_biometrics', next);
              setState(() => _requireBiometrics = next);
            },
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _refreshAllHosts,
          ),
        ],
      ),
      body: _hosts.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.desktop_windows_outlined,
                      size: 56, color: Colors.white38),
                  const SizedBox(height: 16),
                  const Text(
                    'No paired PCs yet',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Scan the QR code shown by pd-agent on your PC.',
                    style: TextStyle(color: Colors.white60),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _openPairing,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Pair a PC'),
                  ),
                ],
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _hosts.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final host = _hosts[index];
                final probe = _probes[host.hostId];
                final status = probe?.status ?? HostStatus.offline;
                final path = probe?.path ?? ConnectionPath.unknown;
                final statusColor = switch (status) {
                  HostStatus.online => PocketDeskTheme.online,
                  HostStatus.waking => PocketDeskTheme.warning,
                  HostStatus.asleep => PocketDeskTheme.warning,
                  HostStatus.offline => PocketDeskTheme.offline,
                };
                final statusLabel = switch (status) {
                  HostStatus.online => 'Online',
                  HostStatus.waking => 'Waking…',
                  HostStatus.asleep => 'Asleep',
                  HostStatus.offline => 'Offline',
                };
                final pathLabel = switch (path) {
                  ConnectionPath.lan => 'LAN Direct',
                  ConnectionPath.tailscale => 'Tailscale',
                  ConnectionPath.unknown => 'Unreachable',
                };

                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    host.name,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    statusLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: statusColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.white10,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                pathLabel,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            PopupMenuButton<String>(
                              onSelected: (val) async {
                                if (val == 'settings') {
                                  await _openHostSettings(host);
                                } else if (val == 'unpair') {
                                  await _store.removePairedHost(host.hostId);
                                  final updated =
                                      await _store.loadPairedHosts();
                                  setState(() => _hosts = updated);
                                }
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                  value: 'settings',
                                  child: Text('Host & WoL Proxy'),
                                ),
                                PopupMenuItem(
                                  value: 'unpair',
                                  child: Text('Unpair PC'),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: () => _connect(host),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: const Text('Connect'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            OutlinedButton.icon(
                              onPressed: status == HostStatus.waking
                                  ? null
                                  : () => _wake(host),
                              icon: status == HostStatus.waking
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : const Icon(Icons.power_settings_new),
                              label: Text(
                                  status == HostStatus.waking ? 'Waking…' : 'Wake'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openPairing,
        icon: const Icon(Icons.qr_code_scanner),
        label: const Text('Pair PC'),
      ),
    );
  }
}
