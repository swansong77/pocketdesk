import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';

enum _HostOs { windows, macos, linux }

class GettingStartedScreen extends StatefulWidget {
  final VoidCallback? onStartPairing;
  final VoidCallback? onOpenPreferences;
  final bool isFirstRun;

  const GettingStartedScreen({
    super.key,
    this.onStartPairing,
    this.onOpenPreferences,
    this.isFirstRun = false,
  });

  @override
  State<GettingStartedScreen> createState() => _GettingStartedScreenState();
}

class _GettingStartedScreenState extends State<GettingStartedScreen> {
  _HostOs _selectedOs = _HostOs.windows;

  void _copy(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Copied $label')),
    );
  }

  String get _installCommand {
    switch (_selectedOs) {
      case _HostOs.windows:
        return r'irm https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup-windows.ps1 | iex';
      case _HostOs.macos:
      case _HostOs.linux:
        return 'curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash';
    }
  }

  String get _osNotes {
    switch (_selectedOs) {
      case _HostOs.windows:
        return 'One-stop installer checks/installs Tailscale, pd-agent.exe, Desktop Client, and Windows Firewall (TCP 47989 + UDP). Use --tray or --install-service for background mode.';
      case _HostOs.macos:
        return 'One-stop installer checks/links Tailscale CLI, pd-agent, and PocketDesk.app. Enable Screen Recording, Accessibility, and Local Network in System Settings > Privacy & Security.';
      case _HostOs.linux:
        return 'One-stop installer checks/installs Tailscale, pd-agent, /dev/uinput access, ufw/firewalld rules, and Desktop Client.';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PocketDeskTheme.bg,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.isFirstRun,
        title: const Row(
          children: [
            Icon(Icons.rocket_launch_outlined,
                color: PocketDeskTheme.accent, size: 20),
            SizedBox(width: 8),
            Text('Getting Started'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(widget.isFirstRun ? 'Skip' : 'Done'),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    GlassSurface(
                      radius: 20,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(11),
                                  gradient: const LinearGradient(
                                    colors: [
                                      Color(0xFF38BDF8),
                                      Color(0xFF0284C7),
                                    ],
                                  ),
                                ),
                                child: const Icon(Icons.desktop_windows,
                                    color: Colors.black, size: 20),
                              ),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Your PCs, directly in your pocket',
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      'No cloud account, relay server, or subscription.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: Colors.white60,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          const Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              StatusPill(
                                icon: Icons.bolt,
                                label: 'LAN < 60 ms Target',
                                color: PocketDeskTheme.online,
                              ),
                              StatusPill(
                                icon: Icons.hub_outlined,
                                label: 'Tailscale Remote P2P',
                                color: PocketDeskTheme.accent,
                              ),
                              StatusPill(
                                icon: Icons.verified_user_outlined,
                                label: 'Ed25519 Key Pinning',
                                color: PocketDeskTheme.online,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    _StepCard(
                      stepNumber: 'STEP 1',
                      title: 'Install & Start Host Agent on Your PC',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Select your PC operating system and run these commands on the computer you want to control:',
                            style: TextStyle(
                                fontSize: 13, color: Colors.white70),
                          ),
                          const SizedBox(height: 12),
                          SegmentedButton<_HostOs>(
                            segments: const [
                              ButtonSegment(
                                value: _HostOs.windows,
                                label: Text('Windows'),
                              ),
                              ButtonSegment(
                                value: _HostOs.macos,
                                label: Text('macOS'),
                              ),
                              ButtonSegment(
                                value: _HostOs.linux,
                                label: Text('Linux'),
                              ),
                            ],
                            selected: {_selectedOs},
                            onSelectionChanged: (sel) =>
                                setState(() => _selectedOs = sel.first),
                          ),
                          const SizedBox(height: 12),
                          _CommandBox(
                            label: _selectedOs == _HostOs.windows
                                ? 'PowerShell Installer'
                                : 'Terminal Installer',
                            command: _installCommand,
                            onCopy: () =>
                                _copy(_installCommand, 'install command'),
                          ),
                          const SizedBox(height: 8),
                          _CommandBox(
                            label: 'Start Host & Print Pairing QR',
                            command: 'pd-agent --setup-check --serve --print-qr',
                            onCopy: () => _copy(
                              'pd-agent --setup-check --serve --print-qr',
                              'launch command',
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _osNotes,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white60,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _StepCard(
                      stepNumber: 'STEP 2',
                      title: 'Pair Once via QR Code',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Tap Pair PC and point your camera at the QR code printed in your PC terminal—or tap Paste JSON if running without a camera. Unpaired devices are rejected automatically.',
                            style: TextStyle(
                                fontSize: 13, color: Colors.white70),
                          ),
                          if (widget.onStartPairing != null) ...[
                            const SizedBox(height: 12),
                            FilledButton.tonalIcon(
                              onPressed: () {
                                Navigator.of(context).pop();
                                widget.onStartPairing?.call();
                              },
                              icon: const Icon(Icons.qr_code_scanner),
                              label: const Text('Scan Host QR Code Now'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _StepCard(
                      stepNumber: 'STEP 3',
                      title: 'Remote Tailscale & Wake-on-LAN',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Sign into the same Tailscale tailnet on both devices to connect outside home Wi-Fi. To wake a sleeping desktop remotely, run an always-on home device as a WoL Proxy:',
                            style: TextStyle(
                                fontSize: 13, color: Colors.white70),
                          ),
                          const SizedBox(height: 10),
                          _CommandBox(
                            label: 'Optional Always-On WoL Proxy',
                            command: 'pd-agent --headless-proxy --port 47989',
                            onCopy: () => _copy(
                              'pd-agent --headless-proxy --port 47989',
                              'WoL proxy command',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    const _StepCard(
                      stepNumber: 'STEP 4',
                      title: 'Everyday Controls & Shortcuts',
                      child: Column(
                        children: [
                          _GestureRow(
                            icon: Icons.mouse_outlined,
                            title: 'Trackpad Mode (Default)',
                            detail:
                                '1-finger moves cursor · tap clicks · 2-finger tap right-clicks · 2-finger drag scrolls.',
                          ),
                          SizedBox(height: 10),
                          _GestureRow(
                            icon: Icons.touch_app_outlined,
                            title: 'Direct Touch Mode',
                            detail:
                                'Switch in the floating dock or Session Menu to tap directly on screen targets.',
                          ),
                          SizedBox(height: 10),
                          _GestureRow(
                            icon: Icons.view_carousel_outlined,
                            title: 'Movable Dock & Letterbox Tools',
                            detail:
                                'Drag the dock between top/bottom edges. Unused black bars on phones hold trackpads, scroll strips, and shortcut grids.',
                          ),
                          SizedBox(height: 10),
                          _GestureRow(
                            icon: Icons.tune_rounded,
                            title: 'Session HUD Menu',
                            detail:
                                'Switch monitors, pick streaming quality (Ultra/Balanced/Data Saver), mute PC audio, unlock with biometrics, or launch Split-Screen.',
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            decoration: const BoxDecoration(
              color: PocketDeskTheme.bgElevated,
              border: Border(
                top: BorderSide(color: PocketDeskTheme.border),
              ),
            ),
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Row(
                    children: [
                      if (widget.onOpenPreferences != null)
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onOpenPreferences?.call();
                            },
                            icon: const Icon(Icons.tune_rounded, size: 18),
                            label: const Text('Preferences'),
                          ),
                        )
                      else
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Close Guide'),
                          ),
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: () {
                            Navigator.of(context).pop();
                            widget.onStartPairing?.call();
                          },
                          icon: const Icon(Icons.qr_code_scanner),
                          label: Text(
                            widget.onStartPairing != null
                                ? 'Pair Your First PC'
                                : 'Done',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StepCard extends StatelessWidget {
  final String stepNumber;
  final String title;
  final Widget child;

  const _StepCard({
    required this.stepNumber,
    required this.title,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: 18,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: PocketDeskTheme.accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              stepNumber,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.9,
                color: PocketDeskTheme.accent,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            title,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class _CommandBox extends StatelessWidget {
  final String label;
  final String command;
  final VoidCallback onCopy;

  const _CommandBox({
    required this.label,
    required this.command,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF050609),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: PocketDeskTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.white54,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Copy',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.copy_rounded,
                    size: 16, color: PocketDeskTheme.accent),
                onPressed: onCopy,
              ),
            ],
          ),
          SelectableText(
            command,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _GestureRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String detail;

  const _GestureRow({
    required this.icon,
    required this.title,
    required this.detail,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, color: PocketDeskTheme.accent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
                style: const TextStyle(fontSize: 12.5, color: Colors.white60),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
