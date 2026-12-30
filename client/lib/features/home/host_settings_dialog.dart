import 'package:flutter/material.dart';

import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';

/// Opens per-host settings (Tailscale IP/MagicDNS, Wake-on-LAN proxy,
/// broadcast IP, and opt-in biometric unlock password) with guaranteed
/// controller cleanup. Returns the updated [PairedHost] if saved, or `null`.
Future<PairedHost?> showHostSettingsDialog({
  required BuildContext context,
  required PairedHost host,
  required List<PairedHost> allHosts,
  required IdentityStore store,
}) async {
  final existingUnlockPw = await store.loadHostUnlockPassword(host.hostId);
  if (!context.mounted) return null;

  String? selectedProxyId = host.wolProxyHostId;
  bool enableBiometricUnlock = existingUnlockPw != null;
  final proxyCandidates =
      allHosts.where((h) => h.hostId != host.hostId).toList();

  final bcastCtrl = TextEditingController(text: host.broadcastIp);
  final tsIpCtrl =
      TextEditingController(text: host.endpoints.tailscaleIp ?? '');
  final magicDnsCtrl =
      TextEditingController(text: host.endpoints.magicDns ?? '');
  final unlockPwCtrl = TextEditingController(text: existingUnlockPw ?? '');

  try {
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
                    hintText: 'e.g. 100.64.0.10',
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

    if (saved != true) return null;

    if (enableBiometricUnlock && unlockPwCtrl.text.isNotEmpty) {
      await store.saveHostUnlockPassword(host.hostId, unlockPwCtrl.text);
    } else {
      await store.clearHostUnlockPassword(host.hostId);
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
    await store.savePairedHost(updatedHost);
    return updatedHost;
  } finally {
    tsIpCtrl.dispose();
    magicDnsCtrl.dispose();
    bcastCtrl.dispose();
    unlockPwCtrl.dispose();
  }
}
