import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/config/app_settings.dart';
import '../../core/config/app_version.dart';
import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import 'logs_viewer_sheet.dart';

class AppSettingsSheet extends StatefulWidget {
  final AppSettings initialSettings;
  final ClientIdentity? clientIdentity;
  final ValueChanged<AppSettings> onChanged;
  final VoidCallback? onOpenGettingStarted;

  const AppSettingsSheet({
    super.key,
    required this.initialSettings,
    this.clientIdentity,
    required this.onChanged,
    this.onOpenGettingStarted,
  });

  @override
  State<AppSettingsSheet> createState() => _AppSettingsSheetState();
}

class _AppSettingsSheetState extends State<AppSettingsSheet> {
  late AppSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings;
  }

  void _update(AppSettings next) {
    setState(() => _settings = next);
    widget.onChanged(next);
  }

  void _showHostQuickstartDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Host Agent Quickstart'),
        content: const SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '1. Start pd-agent on your PC:',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              SizedBox(height: 4),
              SelectableText(
                'pd-agent --setup-check --serve --print-qr',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: PocketDeskTheme.accent,
                ),
              ),
              SizedBox(height: 10),
              Text(
                '2. Allow firewall port 47989/TCP (signaling) and UDP (WebRTC) on Private & Tailscale networks.',
                style: TextStyle(fontSize: 12.5, color: Colors.white70),
              ),
              SizedBox(height: 10),
              Text(
                '3. Remote Wake-on-LAN (Away from Home):',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              SizedBox(height: 4),
              Text(
                'Run an always-on device on your home LAN + Tailscale with:\npd-agent --headless-proxy --port 47989',
                style: TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.5,
      maxChildSize: 0.94,
      builder: (context, scrollCtrl) => Container(
        decoration: const BoxDecoration(
          color: PocketDeskTheme.bgElevated,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: ListView(
          controller: scrollCtrl,
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                const Icon(Icons.tune_rounded, color: PocketDeskTheme.accent),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'PocketDesk Preferences',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
                StatusPill(
                  label: kPocketDeskClientVersionLabel,
                  color: PocketDeskTheme.accent,
                ),
              ],
            ),
            const SizedBox(height: 18),
            const _SectionLabel('Security & Access'),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.fingerprint),
              title: const Text('Require Face ID / Biometrics on Open'),
              subtitle: const Text(
                'Locks PocketDesk with OS authentication before viewing or connecting to PCs.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
              value: _settings.requireBiometricsOnOpen,
              onChanged: (v) =>
                  _update(_settings.copyWith(requireBiometricsOnOpen: v)),
            ),
            if (widget.clientIdentity != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.key_outlined),
                title: const Text('Client Ed25519 Identity'),
                subtitle: Text(
                  'ID: ${widget.clientIdentity!.deviceId}\nPub: ${widget.clientIdentity!.publicKeyB64}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: Colors.white54),
                ),
                trailing: IconButton(
                  tooltip: 'Copy Public Key',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(text: widget.clientIdentity!.publicKeyB64),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Copied Ed25519 public key')),
                    );
                  },
                ),
              ),
            const Divider(height: 24),
            const _SectionLabel('Input & Ergonomics'),
            const SizedBox(height: 6),
            SegmentedButton<PointerInputMode>(
              segments: const [
                ButtonSegment(
                  value: PointerInputMode.trackpad,
                  icon: Icon(Icons.mouse_outlined, size: 17),
                  label: Text('Trackpad (Default)'),
                ),
                ButtonSegment(
                  value: PointerInputMode.touch,
                  icon: Icon(Icons.touch_app_outlined, size: 17),
                  label: Text('Direct Touch'),
                ),
              ],
              selected: {_settings.defaultInputMode},
              onSelectionChanged: (sel) =>
                  _update(_settings.copyWith(defaultInputMode: sel.first)),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Expanded(
                  child: Text('Trackpad Sensitivity',
                      style: TextStyle(fontSize: 13.5)),
                ),
                Text(
                  '${_settings.trackpadSensitivity.toStringAsFixed(2)}×',
                  style: const TextStyle(
                      fontSize: 12.5, color: PocketDeskTheme.accent),
                ),
              ],
            ),
            Slider(
              min: 0.5,
              max: 2.5,
              divisions: 8,
              value: _settings.trackpadSensitivity,
              onChanged: (v) =>
                  _update(_settings.copyWith(trackpadSensitivity: v)),
            ),
            Row(
              children: [
                const Expanded(
                  child: Text('Scroll Speed', style: TextStyle(fontSize: 13.5)),
                ),
                Text(
                  '${_settings.scrollSensitivity.toStringAsFixed(2)}×',
                  style: const TextStyle(
                      fontSize: 12.5, color: PocketDeskTheme.accent),
                ),
              ],
            ),
            Slider(
              min: 0.5,
              max: 2.5,
              divisions: 8,
              value: _settings.scrollSensitivity,
              onChanged: (v) =>
                  _update(_settings.copyWith(scrollSensitivity: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.vibration),
              title: const Text('Haptic Feedback'),
              subtitle: const Text(
                'Tactile clicks, scroll ticks, and mode changes.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
              value: _settings.hapticsEnabled,
              onChanged: (v) =>
                  _update(_settings.copyWith(hapticsEnabled: v)),
            ),
            const Divider(height: 24),
            const _SectionLabel('Streaming & Audio'),
            const SizedBox(height: 8),
            DropdownButtonFormField<StreamQualityPreset>(
              initialValue: _settings.qualityPreset,
              decoration: const InputDecoration(
                labelText: 'Default Video Quality',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final p in StreamQualityPreset.values)
                  DropdownMenuItem(value: p, child: Text(p.label)),
              ],
              onChanged: (v) {
                if (v != null) {
                  _update(_settings.copyWith(qualityPreset: v));
                }
              },
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.volume_off_outlined),
              title: const Text('Mute Host Audio by Default'),
              value: _settings.startAudioMuted,
              onChanged: (v) =>
                  _update(_settings.copyWith(startAudioMuted: v)),
            ),
            const Divider(height: 24),
            const _SectionLabel('Setup & Privacy'),
            if (widget.onOpenGettingStarted != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.rocket_launch_outlined),
                title: const Text('Getting Started Guide'),
                subtitle: const Text(
                    'Step-by-step setup for PC, Tailscale & gestures'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(context);
                  widget.onOpenGettingStarted!();
                },
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.article_outlined),
              title: const Text('Logs & Diagnostics'),
              subtitle: const Text(
                'Inspect or copy client connection, WebRTC, and wake logs',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => const LogsViewerSheet(),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.terminal_outlined),
              title: const Text('Host Agent Setup Guide (pd-agent)'),
              subtitle: const Text('Pairing, firewall ports, and Tailscale WoL proxy'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _showHostQuickstartDialog,
            ),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.verified_user_outlined,
                  color: PocketDeskTheme.online),
              title: Text('Zero Backend · Device-to-Device'),
              subtitle: Text(
                'All signaling, video, and input stay between your paired devices over LAN or Tailscale.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.0,
          color: PocketDeskTheme.accent,
        ),
      ),
    );
  }
}
