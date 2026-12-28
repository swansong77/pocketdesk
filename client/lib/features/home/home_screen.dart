import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/config/app_settings.dart';
import '../../core/config/app_version.dart';
import '../../core/config/home_widget_bridge.dart';
import '../../core/discovery/discovery_service.dart';
import '../../core/discovery/tailscale_cli_reader.dart';
import '../../core/input/haptics.dart';
import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import '../onboarding/getting_started_screen.dart';
import '../pairing/qr_pair_screen.dart';
import '../session/multi_session_screen.dart';
import '../session/session_screen.dart';
import '../session/split_screen_coordinator.dart';
import '../settings/app_settings_sheet.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final IdentityStore _store = IdentityStore();
  final DiscoveryService _discovery = DiscoveryService();
  final LocalAuthentication _localAuth = LocalAuthentication();
  final AppSettingsStore _settingsStore = AppSettingsStore();

  ClientIdentity? _identity;
  List<PairedHost> _hosts = [];
  final Map<String, HostProbeResult> _probes = {};
  final Set<String> _wakingIds = {};
  AppSettings _settings = const AppSettings();
  TailscaleSnapshot? _localTailscale;
  Timer? _pollTimer;

  String? _initError;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<ClientIdentity> _ensureIdentity() async {
    final existing = _identity;
    if (existing != null) return existing;
    final identity = await _store.loadOrCreateIdentity(
      Platform.localHostname.isNotEmpty
          ? Platform.localHostname
          : 'PocketDesk-Client',
    );
    if (mounted) {
      setState(() {
        _identity = identity;
        _initError = null;
      });
    }
    return identity;
  }

  Future<void> _init() async {
    try {
      _settings = await _settingsStore.load();
      PocketDeskHaptics.enabled = _settings.hapticsEnabled;

      final identity = await _ensureIdentity();
      final hosts = await _store.loadPairedHosts();
      if (!mounted) return;
      setState(() {
        _identity = identity;
        _hosts = hosts;
        _initError = null;
      });

      if (!_settings.hasSeenGettingStarted && hosts.isEmpty) {
        final updatedSettings = _settings.copyWith(hasSeenGettingStarted: true);
        _settings = updatedSettings;
        unawaited(_settingsStore.save(updatedSettings));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _openGettingStarted(isFirstRun: true);
          }
        });
      }

      try {
        await _discovery.startMdnsBrowse();
      } catch (_) {}
      await _refreshAllHosts();
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(seconds: 4),
        (_) => _refreshAllHosts(),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _initError = '$e');
    }
  }

  Future<void> _refreshAllHosts() async {
    final tsSnap = await TailscaleCliReader.readStatus();
    if (mounted) {
      setState(() => _localTailscale = tsSnap);
    }

    for (var host in _hosts) {
      if (_wakingIds.contains(host.hostId)) continue;
      var res = await _discovery.probeHost(host);

      final missingTsInfo = (host.endpoints.tailscaleIp == null ||
              host.endpoints.tailscaleIp!.trim().isEmpty) ||
          (host.endpoints.magicDns == null ||
              host.endpoints.magicDns!.trim().isEmpty);
      if (res.status == HostStatus.online &&
          res.activeEndpoint != null &&
          missingTsInfo) {
        final refreshed =
            await _discovery.refreshHostEndpoints(host, res.activeEndpoint!);
        if (refreshed != null) {
          await _store.savePairedHost(refreshed);
          host = refreshed;
          if (mounted) {
            final hosts = await _store.loadPairedHosts();
            if (mounted) setState(() => _hosts = hosts);
          }
          res = await _discovery.probeHost(host);
        }
      }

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
    late final ClientIdentity identity;
    try {
      identity = await _ensureIdentity();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not initialize client identity: $e')),
      );
      return;
    }
    if (!mounted) return;
    final paired = await Navigator.of(context).push<PairedHost>(
      MaterialPageRoute(
        builder: (_) => QrPairScreen(
          identity: identity,
          store: _store,
          discovery: _discovery,
        ),
      ),
    );
    if (paired != null) {
      final hosts = await _store.loadPairedHosts();
      if (!mounted) return;
      setState(() => _hosts = hosts);
      await _refreshAllHosts();
    } else if (_initError != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Initialization note: $_initError')),
      );
    }
  }

  Future<void> _connect(
    PairedHost host, {
    HostProbeResult? knownProbe,
    ConnectionPath? forcePath,
  }) async {
    final identity = _identity;
    if (identity == null) return;

    if (_settings.requireBiometricsOnOpen) {
      final canCheck = await _localAuth.canCheckBiometrics;
      if (canCheck) {
        final ok = await _localAuth.authenticate(
          localizedReason: 'Unlock PocketDesk session for ${host.name}',
        );
        if (!ok) return;
      }
    }

    late final ConnectionPath chosenPath;
    late final String ep;
    if (forcePath == ConnectionPath.lan && host.endpoints.lan.isNotEmpty) {
      chosenPath = ConnectionPath.lan;
      ep = host.endpoints.lan.first;
    } else if (forcePath == ConnectionPath.tailscale &&
        (host.endpoints.tailscaleIp != null ||
            host.endpoints.magicDns != null)) {
      chosenPath = ConnectionPath.tailscale;
      ep =
          '${host.endpoints.tailscaleIp ?? host.endpoints.magicDns}:${host.signalingPort}';
    } else {
      final probe =
          knownProbe ?? _probes[host.hostId] ?? await _discovery.probeHost(host);
      final tsConfigured = (host.endpoints.tailscaleIp != null &&
              host.endpoints.tailscaleIp!.isNotEmpty) ||
          (host.endpoints.magicDns != null &&
              host.endpoints.magicDns!.isNotEmpty);
      final preferTailscaleFallback =
          probe.path == ConnectionPath.unknown &&
              tsConfigured &&
              (_localTailscale?.available == true ||
                  host.endpoints.lan.isEmpty);
      chosenPath = probe.path == ConnectionPath.unknown
          ? (preferTailscaleFallback
              ? ConnectionPath.tailscale
              : ConnectionPath.lan)
          : probe.path;
      ep = probe.activeEndpoint ??
          (preferTailscaleFallback
              ? '${host.endpoints.tailscaleIp ?? host.endpoints.magicDns}:${host.signalingPort}'
              : (host.endpoints.lan.isNotEmpty
                  ? host.endpoints.lan.first
                  : '${host.endpoints.tailscaleIp ?? host.endpoints.magicDns}:${host.signalingPort}'));
    }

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
          path: chosenPath,
          initialSettings: _settings,
        ),
      ),
    );
  }

  Future<void> _openGettingStarted({bool isFirstRun = false}) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => GettingStartedScreen(
          isFirstRun: isFirstRun,
          onStartPairing: _openPairing,
          onOpenPreferences: _openAppSettings,
        ),
      ),
    );
  }

  Future<void> _openAppSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AppSettingsSheet(
        initialSettings: _settings,
        clientIdentity: _identity,
        onOpenGettingStarted: _openGettingStarted,
        onChanged: (next) async {
          setState(() => _settings = next);
          PocketDeskHaptics.enabled = next.hapticsEnabled;
          await _settingsStore.save(next);
        },
      ),
    );
  }

  Future<void> _renameHost(PairedHost host) async {
    final ctrl = TextEditingController(text: host.name);
    final updatedName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename PC'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Display Name',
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
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updatedName == null || updatedName.isEmpty) return;

    final renamed = PairedHost(
      hostId: host.hostId,
      name: updatedName,
      ed25519PubB64: host.ed25519PubB64,
      endpoints: host.endpoints,
      macAddrs: host.macAddrs,
      signalingPort: host.signalingPort,
      wolProxyHostId: host.wolProxyHostId,
      broadcastIp: host.broadcastIp,
    );
    await _store.savePairedHost(renamed);
    final hosts = await _store.loadPairedHosts();
    if (mounted) setState(() => _hosts = hosts);
  }

  Future<void> _showHostDetails(PairedHost host) async {
    final probe = _probes[host.hostId];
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
          Text(label,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: PocketDeskTheme.accent)),
          const SizedBox(height: 2),
          SelectableText(value,
              style: const TextStyle(fontSize: 12, color: Colors.white70)),
        ],
      ),
    );
  }

  Future<void> _confirmUnpair(PairedHost host) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Unpair ${host.name}?'),
        content: const Text(
          'This removes the pinned Ed25519 host key and any saved unlock credential from this device. You can re-pair anytime by scanning its QR code.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: PocketDeskTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Unpair'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _store.removePairedHost(host.hostId);
    final updated = await _store.loadPairedHosts();
    if (mounted) setState(() => _hosts = updated);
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
    final tsIpCtrl =
        TextEditingController(text: host.endpoints.tailscaleIp ?? '');
    final magicDnsCtrl =
        TextEditingController(text: host.endpoints.magicDns ?? '');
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
                const SizedBox(height: 12),
                TextField(
                  controller: tsIpCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Host Tailscale IP',
                    hintText: 'e.g. 100.73.249.98',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: magicDnsCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Host MagicDNS Name (optional)',
                    hintText: 'e.g. my-mac.tailnet.ts.net',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String?>(
                  initialValue:
                      proxyCandidates.any((c) => c.hostId == selectedProxyId)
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
      final nextTsIp = tsIpCtrl.text.trim();
      final nextMagicDns = magicDnsCtrl.text.trim();
      final updatedHost = host.copyWith(
        endpoints: HostEndpoints(
          lan: host.endpoints.lan,
          tailscaleIp: nextTsIp.isEmpty ? null : nextTsIp,
          magicDns: nextMagicDns.isEmpty ? null : nextMagicDns,
        ),
        wolProxyHostId: selectedProxyId,
        clearWolProxy: selectedProxyId == null,
        broadcastIp: bcastCtrl.text.trim().isEmpty
            ? '255.255.255.255'
            : bcastCtrl.text.trim(),
      );
      await _store.savePairedHost(updatedHost);
      final hosts = await _store.loadPairedHosts();
      if (mounted) setState(() => _hosts = hosts);
      unawaited(_refreshAllHosts());
    }
    tsIpCtrl.dispose();
    magicDnsCtrl.dispose();
    bcastCtrl.dispose();
    unlockPwCtrl.dispose();
  }

  Future<void> _showTailscalePeersSheet() async {
    final snap = await TailscaleCliReader.readStatus();
    if (mounted) {
      setState(() => _localTailscale = snap);
    }
    if (!mounted) return;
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
                      color: snap.available
                          ? const Color(0xFF93C5FD)
                          : PocketDeskTheme.offline,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        snap.available
                            ? 'Tailscale Active${snap.selfIp != null ? " (${snap.selfIp})" : ""}'
                            : 'Tailscale VPN Not Detected',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh Tailscale Status',
                      icon: const Icon(Icons.refresh, size: 18),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _refreshAllHosts();
                        if (mounted) _showTailscalePeersSheet();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  snap.available
                      ? 'Interface: ${snap.localInterface ?? "tailscale"} · Device-to-device encrypted tailnet ready.'
                      : 'Turn on the Tailscale app on this device (signed into the same tailnet as your host PC) to connect remotely.',
                  style: const TextStyle(fontSize: 12.5, color: Colors.white70),
                ),
                if (_hosts.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'Paired PCs over Tailscale',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF93C5FD)),
                  ),
                  const SizedBox(height: 6),
                  for (final host in _hosts)
                    Builder(builder: (_) {
                      final probe = _probes[host.hostId];
                      final tsAddr = host.endpoints.tailscaleIp ??
                          host.endpoints.magicDns;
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
                                  _connect(host,
                                      forcePath: ConnectionPath.tailscale);
                                },
                                child: const Text('Connect'),
                              )
                            : OutlinedButton(
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _openHostSettings(host);
                                },
                                child: const Text('Set IP'),
                              ),
                      );
                    }),
                ],
                if (snap.peers.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'Tailnet CLI Peers',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white70),
                  ),
                  const SizedBox(height: 4),
                  for (final peer in snap.peers)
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
        title: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                gradient: const LinearGradient(
                  colors: [Color(0xFF3DD6F5), Color(0xFF1E88E5)],
                ),
              ),
              child: const Icon(Icons.desktop_windows_rounded,
                  size: 16, color: Color(0xFF041016)),
            ),
            const SizedBox(width: 10),
            const Text('PocketDesk'),
          ],
        ),
        actions: [
          if (_hosts.length >= 2)
            IconButton(
              tooltip: 'Split-Screen Multi-PC',
              icon: const Icon(Icons.view_quilt_outlined),
              onPressed: _openSplitScreenPicker,
            ),
          IconButton(
            tooltip: 'Tailscale Status & Peers',
            icon: Icon(
              Icons.hub_outlined,
              color: _localTailscale?.available == true
                  ? const Color(0xFF93C5FD)
                  : null,
            ),
            onPressed: _showTailscalePeersSheet,
          ),
          IconButton(
            tooltip: 'Refresh Status',
            icon: const Icon(Icons.refresh),
            onPressed: _refreshAllHosts,
          ),
          IconButton(
            tooltip: 'Getting Started Guide',
            icon: const Icon(Icons.help_outline_rounded),
            onPressed: _openGettingStarted,
          ),
          IconButton(
            tooltip: 'Preferences & Setup',
            icon: const Icon(Icons.tune_rounded),
            onPressed: _openAppSettings,
          ),
        ],
      ),
      body: _hosts.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.desktop_windows_outlined,
                        size: 54, color: PocketDeskTheme.accent),
                    const SizedBox(height: 14),
                    const Text(
                      'No paired PCs yet',
                      style:
                          TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Connect directly over your home LAN or Tailscale with zero third-party servers.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white60, fontSize: 13),
                    ),
                    const SizedBox(height: 18),
                    const GlassSurface(
                      radius: 16,
                      padding: EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('1. Run pd-agent --serve --print-qr on your PC',
                              style: TextStyle(
                                  fontSize: 12.5, color: Colors.white70)),
                          SizedBox(height: 6),
                          Text('2. Tap Pair PC below to scan or paste JSON',
                              style: TextStyle(
                                  fontSize: 12.5, color: Colors.white70)),
                          SizedBox(height: 6),
                          Text('3. Optional: Sign into Tailscale for remote access',
                              style: TextStyle(
                                  fontSize: 12.5, color: Colors.white70)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: _openPairing,
                          icon: const Icon(Icons.qr_code_scanner),
                          label: const Text('Pair a PC'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _openGettingStarted,
                          icon: const Icon(Icons.rocket_launch_outlined),
                          label: const Text('Getting Started Guide'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 92),
              itemCount: _hosts.length + 1,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                if (index == 0) {
                  final onlineCount = _hosts
                      .where((h) => _probes[h.hostId]?.status == HostStatus.online)
                      .length;
                  final tsUp = _localTailscale?.available == true;
                  final tsIp = _localTailscale?.selfIp;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        StatusPill(
                          icon: Icons.circle,
                          label: '${_hosts.length} Paired · $onlineCount Online',
                          color: onlineCount > 0
                              ? PocketDeskTheme.online
                              : PocketDeskTheme.offline,
                        ),
                        InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: _showTailscalePeersSheet,
                          child: StatusPill(
                            icon: Icons.hub_outlined,
                            label: tsUp
                                ? (tsIp != null
                                    ? 'Tailscale · $tsIp'
                                    : 'Tailscale VPN On')
                                : 'Tailscale Off',
                            color: tsUp
                                ? const Color(0xFF93C5FD)
                                : PocketDeskTheme.offline,
                          ),
                        ),
                        const StatusPill(
                          icon: Icons.verified_user_outlined,
                          label: 'E2EE P2P',
                          color: PocketDeskTheme.accent,
                        ),
                        const StatusPill(
                          icon: Icons.tag_outlined,
                          label: 'Client $kPocketDeskClientVersionLabel',
                          color: Colors.white54,
                        ),
                      ],
                    ),
                  );
                }

                final host = _hosts[index - 1];
                final probe = _probes[host.hostId];
                final status = probe?.status ?? HostStatus.offline;
                final path = probe?.path ?? ConnectionPath.unknown;
                final baseSubtitle = path == ConnectionPath.tailscale
                    ? (host.endpoints.magicDns ??
                        host.endpoints.tailscaleIp ??
                        'Tailscale')
                    : (host.endpoints.lan.firstOrNull ??
                        host.endpoints.tailscaleIp ??
                        'LAN');
                final hostVer = probe?.hostVersion;
                final subtitle = (hostVer != null && hostVer.isNotEmpty)
                    ? '$baseSubtitle · v$hostVer'
                    : baseSubtitle;

                return HostDeviceCard(
                  name: host.name,
                  subtitle: subtitle,
                  status: status,
                  path: path,
                  hasWolProxy: host.wolProxyHostId != null,
                  tailscaleReady: probe?.tailscaleReachable == true,
                  onConnect: () => _connect(host),
                  onWake: () => _wake(host),
                  overflowMenu: PopupMenuButton<String>(
                    icon: const Icon(Icons.more_horiz,
                        size: 18, color: Colors.white60),
                    padding: EdgeInsets.zero,
                    onSelected: (val) async {
                      switch (val) {
                        case 'connect_lan':
                          await _connect(host, forcePath: ConnectionPath.lan);
                          break;
                        case 'connect_ts':
                          await _connect(host,
                              forcePath: ConnectionPath.tailscale);
                          break;
                        case 'wake':
                          await _wake(host);
                          break;
                        case 'rename':
                          await _renameHost(host);
                          break;
                        case 'details':
                          await _showHostDetails(host);
                          break;
                        case 'settings':
                          await _openHostSettings(host);
                          break;
                        case 'unpair':
                          await _confirmUnpair(host);
                          break;
                      }
                    },
                    itemBuilder: (_) => [
                      if (host.endpoints.lan.isNotEmpty)
                        const PopupMenuItem(
                          value: 'connect_lan',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.lan_outlined, size: 18),
                            title: Text('Connect via LAN'),
                          ),
                        ),
                      if (host.endpoints.tailscaleIp != null ||
                          host.endpoints.magicDns != null)
                        const PopupMenuItem(
                          value: 'connect_ts',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.hub_outlined, size: 18),
                            title: Text('Connect via Tailscale'),
                          ),
                        ),
                      const PopupMenuItem(
                        value: 'wake',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.power_settings_new, size: 18),
                          title: Text('Wake PC'),
                        ),
                      ),
                      const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'settings',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.tune_rounded, size: 18),
                          title: Text('WoL Proxy & Biometrics'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'rename',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.edit_outlined, size: 18),
                          title: Text('Rename PC'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'details',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.info_outline, size: 18),
                          title: Text('Device Identity & Keys'),
                        ),
                      ),
                      const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'unpair',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.link_off,
                              size: 18, color: PocketDeskTheme.danger),
                          title: Text('Unpair PC',
                              style: TextStyle(color: PocketDeskTheme.danger)),
                        ),
                      ),
                    ],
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
