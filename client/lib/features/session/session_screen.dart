import 'dart:async';
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:local_auth/local_auth.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/config/app_settings.dart';
import '../../core/config/app_version.dart';
import '../../core/config/dock_config.dart';
import '../../core/config/letterbox_solver.dart';
import '../../core/input/haptics.dart';
import '../../core/input/modifier_state.dart';
import '../../core/input/remote_pointer_helper.dart';
import '../../core/input/trackpad_controller.dart';
import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import '../../core/transport/webrtc_session.dart';
import '../settings/dock_editor_sheet.dart';
import '../settings/logs_viewer_sheet.dart';
import 'letterbox_panels.dart';
import 'movable_dock.dart';
import 'multi_session_screen.dart';
import 'soft_keyboard_bar.dart';
import 'split_screen_coordinator.dart';

class SessionScreen extends StatefulWidget {
  final PairedHost host;
  final ClientIdentity identity;
  final String endpointHost;
  final int endpointPort;
  final ConnectionPath path;
  final AppSettings initialSettings;

  const SessionScreen({
    super.key,
    required this.host,
    required this.identity,
    required this.endpointHost,
    required this.endpointPort,
    required this.path,
    this.initialSettings = const AppSettings(),
  });

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen>
    with WidgetsBindingObserver {
  bool _pausedOrHidden = false;
  late final PocketDeskSession _session;
  late final TrackpadController _trackpad;
  final RemotePointerDispatcher _pointerDispatcher = RemotePointerDispatcher();
  final StickyModifierController _modifiers = StickyModifierController();
  late final RemoteKeyboardController _keyboardCtrl =
      RemoteKeyboardController(modifiers: _modifiers);
  final TransformationController _zoomController = TransformationController();
  final DockRepository _dockRepo = DockRepository();
  final FocusNode _keyboardFocus = FocusNode();

  DockLayoutBundle _dockBundle = DockLayoutBundle.defaults();
  String? _focusedExecutable;
  String? _pinnedProfileId;

  PointerInputMode _inputMode = PointerInputMode.trackpad;
  StreamQualityPreset _qualityPreset = StreamQualityPreset.auto;
  bool _showKeyboardBar = false;
  bool _showFloatingOverlay = false;
  bool _showStatsOverlay = false;
  bool _audioMuted = false;
  bool _keepHostAwake = false;
  bool _appliedInitialPrefs = false;
  bool _dictating = false;
  List<MonitorInfo> _monitors = const [];
  List<Map<String, dynamic>> _appCommands = const [];
  Map<String, dynamic>? _latestStats;
  String? _hostVersion;
  String? _activeMonitorId;
  String _statusText = 'Connecting...';
  String _lastDictated = '';
  bool _dropHovering = false;
  String? _transferBanner;
  final SpeechToText _speech = SpeechToText();
  final LocalAuthentication _localAuth = LocalAuthentication();
  final IdentityStore _identityStore = IdentityStore();

  final Set<int> _twoFingerHoldPointers = {};
  bool _multiTouchActive = false;
  Timer? _twoFingerLongPressTimer;
  Timer? _waitingForFrameTimer;
  bool _showWaitingForDisplay = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _keyboardFocus.addListener(_onKeyboardFocusChanged);
    _inputMode = widget.initialSettings.defaultInputMode;
    _audioMuted = widget.initialSettings.startAudioMuted;
    _qualityPreset = widget.initialSettings.qualityPreset;
    PocketDeskHaptics.enabled = widget.initialSettings.hapticsEnabled;

    _session = PocketDeskSession(
      host: widget.host,
      connectionPath: widget.path,
    );
    _trackpad = TrackpadController(
      sensitivity: widget.initialSettings.trackpadSensitivity,
      scrollScale: 0.06 * widget.initialSettings.scrollSensitivity,
      emit: (evt) {
        if (evt['type'] == 'mouse_button' && evt['down'] == true) {
          PocketDeskHaptics.click();
        } else if (evt['type'] == 'scroll') {
          PocketDeskHaptics.scrollTick();
        }
        _session.sendInput(evt);
      },
    );

    _dockRepo.load().then((loaded) {
      if (mounted) setState(() => _dockBundle = loaded);
    });

    _zoomController.addListener(() {
      if (mounted) setState(() {});
    });

    _session.renderer.onResize = () {
      if (!mounted) return;
      if (_session.renderer.videoWidth > 0 && _showWaitingForDisplay) {
        _waitingForFrameTimer?.cancel();
        _showWaitingForDisplay = false;
      }
      setState(() {});
    };

    _session.statusStream.listen((s) {
      if (!mounted) return;
      if (s == 'Connected') {
        _waitingForFrameTimer?.cancel();
        _waitingForFrameTimer = Timer(const Duration(seconds: 2), () {
          if (mounted &&
              _statusText == 'Connected' &&
              _session.renderer.videoWidth == 0) {
            setState(() => _showWaitingForDisplay = true);
          }
        });
      } else {
        _waitingForFrameTimer?.cancel();
        _showWaitingForDisplay = false;
      }
      setState(() => _statusText = s);
    });
    _session.monitorsStream.listen((list) {
      if (!mounted) return;
      setState(() => _monitors = list);
      if (!_appliedInitialPrefs) {
        _appliedInitialPrefs = true;
        if (_audioMuted) {
          _session.setAudioMute(true);
        }
        if (_qualityPreset != StreamQualityPreset.auto) {
          _applyQualityPreset(_qualityPreset);
        }
      }
    });
    _session.activeMonitorStream.listen((id) {
      if (mounted) setState(() => _activeMonitorId = id);
    });
    _session.focusedAppStream.listen((evt) {
      final exe = evt['executable'] as String?;
      if (mounted && exe != null) {
        setState(() => _focusedExecutable = exe);
      }
    });
    _session.appCommandsStream.listen((cmds) {
      if (mounted) setState(() => _appCommands = cmds);
    });
    _session.statsStream.listen((stats) {
      if (!mounted) return;
      final ver = stats['host_version'] as String?;
      setState(() {
        _latestStats = stats;
        if (ver != null && ver.isNotEmpty) _hostVersion = ver;
      });
    });
    _session.hostVersionStream.listen((ver) {
      if (mounted && ver != null && ver.isNotEmpty) {
        setState(() => _hostVersion = ver);
      }
    });
    _session.clipboardStream.listen((text) {
      Pasteboard.writeText(text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Clipboard pulled from PC')),
        );
      }
    });
    _session.powerAckStream.listen((ack) {
      if (!mounted) return;
      final msg = ack['message'] as String? ?? 'Power command updated';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    });
    _session.hostSpecialAckStream.listen((ack) {
      if (!mounted) return;
      final msg = ack['message'] as String? ?? 'Command sent';
      final cmd = ack['command'] as String?;
      final ok = ack['ok'] == true;
      if (cmd == 'set_keep_awake' && !ok) {
        setState(() => _keepHostAwake = false);
      } else if (cmd == 'sleep_display' && ok) {
        setState(() => _keepHostAwake = false);
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    });

    _session.connect(
      endpointHost: widget.endpointHost,
      port: widget.endpointPort,
      identity: widget.identity,
    );
  }

  double get _currentZoom {
    return _zoomController.value.getMaxScaleOnAxis().clamp(1.0, 6.0);
  }

  Offset get _currentPan {
    final t = _zoomController.value.getTranslation();
    return Offset(t.x, t.y);
  }

  void _setZoomScale(double nextScale) {
    final clamped = nextScale.clamp(1.0, 6.0);
    _zoomController.value = Matrix4.identity()
      ..scaleByDouble(clamped, clamped, clamped, 1.0);
  }

  void _resetZoomFit() {
    _zoomController.value = Matrix4.identity();
  }

  double get _activeAspectRatio {
    final vw = _session.renderer.videoWidth;
    final vh = _session.renderer.videoHeight;
    if (vw > 0 && vh > 0) {
      return vw / vh;
    }
    final active =
        _monitors.where((m) => m.id == _activeMonitorId).firstOrNull ??
            _monitors.firstOrNull;
    if (active != null && active.height > 0) {
      return active.width / active.height;
    }
    return 16 / 9;
  }

  bool get _isMacHost =>
      _monitors.any((m) => m.id.startsWith('cg-')) ||
      (_activeMonitorId?.startsWith('cg-') ?? false);

  bool get _isOnVirtualDisplay {
    final active = _monitors.where((m) => m.id == _activeMonitorId).firstOrNull;
    return active != null && active.name.contains('Virtual Display');
  }

  void _sendTapKey(String domCode) {
    _keyboardCtrl.tapKey(domCode, emit: _session.sendInput);
    setState(() {});
  }

  void _sendShortcut(List<String> keys) {
    _keyboardCtrl.sendShortcut(keys, emit: _session.sendInput);
  }

  void _executeDockItem(DockItem item) {
    switch (item.kind) {
      case DockItemKind.shortcut:
        _sendShortcut(resolvePresetKeysForHost(item, isMacHost: _isMacHost));
        break;
      case DockItemKind.hostApp:
        final target = item.appId ?? item.executable ?? '';
        if (target.isNotEmpty) _session.launchApp(target);
        break;
      case DockItemKind.customCommand:
        if (item.command != null && item.command!.isNotEmpty) {
          _session.launchApp(item.command!);
        }
        break;
      case DockItemKind.action:
        _executeDockAction(item.action ?? '');
        break;
    }
  }

  void _executeDockAction(String action) {
    switch (action) {
      case 'toggle_pointer_mode':
        PocketDeskHaptics.modeChange();
        setState(() {
          _inputMode = _inputMode == PointerInputMode.trackpad
              ? PointerInputMode.touch
              : PointerInputMode.trackpad;
        });
        break;
      case 'toggle_keyboard':
        setState(() => _showKeyboardBar = !_showKeyboardBar);
        break;
      case 'fit_screen':
        _resetZoomFit();
        break;
      case 'toggle_tool_overlay':
        setState(() => _showFloatingOverlay = !_showFloatingOverlay);
        break;
      case 'clipboard_push':
        _pushLocalClipboard();
        break;
      case 'clipboard_pull':
        _session.pullClipboard();
        break;
      case 'sleep_host':
        _confirmPowerAction(PowerAction.sleep);
        break;
      case 'wake_display':
        _session.wakeDisplay();
        break;
      case 'sleep_display':
        _session.sleepDisplay();
        break;
      case 'split_screen':
        _openSplitScreen();
        break;
      case 'select_monitor':
        if (_monitors.length > 1) {
          final idx = _monitors.indexWhere((m) => m.id == _activeMonitorId);
          final next = _monitors[(idx + 1) % _monitors.length];
          _session.sendControl({
            'type': 'select_monitor',
            'monitor_id': next.id,
          });
          setState(() => _activeMonitorId = next.id);
        }
        break;
    }
  }

  Future<void> _openSplitScreen() async {
    final hosts = await IdentityStore().loadPairedHosts();
    if (!mounted) return;
    final allHosts = hosts.isEmpty ? [widget.host] : hosts;
    final currentPane = SplitPaneTarget(
      paneId: 'pane_1',
      host: widget.host,
      endpointHost: widget.endpointHost,
      endpointPort: widget.endpointPort,
      path: widget.path,
    );
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MultiSessionScreen(
          identity: widget.identity,
          initialPanes: [currentPane],
          allPairedHosts: allHosts,
        ),
      ),
    );
  }

  Future<void> _pushLocalClipboard() async {
    final text = await Pasteboard.text;
    if (text != null && text.isNotEmpty) {
      _session.pushClipboard(text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pushed clipboard to PC')),
        );
      }
    }
  }

  Future<void> _confirmPowerAction(PowerAction action) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(action.displayLabel),
        content: Text(
          'Are you sure you want to ${action.displayLabel.toLowerCase()} on ${widget.host.name}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action.displayLabel),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      if (action == PowerAction.lock) {
        _resetModifiersSilently();
      }
      _session.sendPowerCommand(action, confirmed: true);
    }
  }

  Future<void> _handleDroppedFiles(List<String> paths) async {
    for (final path in paths) {
      final fileName = path.split(RegExp(r'[/\\]')).last;
      setState(() => _transferBanner = 'Sending $fileName...');
      try {
        final ack = await _session.sendFile(
          path,
          onProgress: (p) {
            if (mounted) {
              setState(() => _transferBanner =
                  'Sending ${path.split('/').last}: ${(p * 100).round()}%');
            }
          },
        );
        if (mounted) {
          setState(() => _transferBanner = ack['message'] as String?);
        }
      } catch (e) {
        if (mounted) {
          setState(() => _transferBanner = 'File drop failed: $e');
        }
      }
    }
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) setState(() => _transferBanner = null);
    });
  }

  void _applyQualityPreset(StreamQualityPreset preset) {
    setState(() => _qualityPreset = preset);
    _session.sendControl({
      'type': 'set_stream_quality',
      'target_fps': preset.targetFps,
      'max_bitrate_kbps': preset.maxBitrateKbps,
      'max_width': null,
    });
  }

  void _selectMonitor(String monitorId) {
    _session.sendControl({
      'type': 'select_monitor',
      'monitor_id': monitorId,
    });
    setState(() => _activeMonitorId = monitorId);
  }

  void _releaseAllModifiers() {
    for (final evt in _modifiers.resetAll()) {
      _session.sendInput(evt);
    }
    setState(() {});
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('All modifier keys released')),
      );
    }
  }

  Future<void> _openSessionMenuSheet(DockProfile activeProfile) async {
    final pathBadge =
        widget.path == ConnectionPath.tailscale ? 'Tailscale' : 'LAN';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: PocketDeskTheme.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          void refreshBoth(VoidCallback fn) {
            setState(fn);
            setSheetState(() {});
          }

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            minChildSize: 0.45,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.host.name,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$pathBadge · ${widget.endpointHost}:${widget.endpointPort}'
                            '${_focusedExecutable != null ? " · $_focusedExecutable" : ""}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white60,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Client $kPocketDeskClientVersionLabel · Host ${_hostVersion != null ? "v$_hostVersion" : "unknown"}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white54,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                    ),
                    StatusPill(
                      label: _statusText,
                      color: _statusText == 'Connected'
                          ? PocketDeskTheme.online
                          : PocketDeskTheme.warning,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                GlassSurface(
                  radius: 14,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _StatMetric(
                        label: 'FPS',
                        value: '${_latestStats?['fps'] ?? "--"}',
                      ),
                      _StatMetric(
                        label: 'Bitrate',
                        value: _latestStats?['bitrate_kbps'] != null
                            ? '${_latestStats!['bitrate_kbps']} kbps'
                            : '--',
                      ),
                      _StatMetric(
                        label: 'Encode',
                        value: _latestStats?['encode_ms'] != null
                            ? '${_latestStats!['encode_ms']} ms'
                            : '--',
                      ),
                      _StatMetric(
                        label: 'Codec',
                        value: '${_latestStats?['codec'] ?? "H264"}',
                      ),
                    ],
                  ),
                ),
                if (_monitors.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const Text(
                    'DISPLAY',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                      color: Colors.white54,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final m in _monitors)
                        ChoiceChip(
                          avatar: Icon(
                            Icons.monitor_rounded,
                            size: 16,
                            color: m.id == _activeMonitorId
                                ? Colors.black
                                : PocketDeskTheme.accent,
                          ),
                          label: Text(
                            '${m.name} (${m.width}×${m.height})',
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: m.id == _activeMonitorId,
                          onSelected: (_) {
                            _selectMonitor(m.id);
                            setSheetState(() {});
                          },
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 18),
                const Text(
                  'STREAM QUALITY',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: Colors.white54,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in StreamQualityPreset.values)
                      ChoiceChip(
                        label: Text(
                          preset.label,
                          style: const TextStyle(fontSize: 12),
                        ),
                        selected: _qualityPreset == preset,
                        onSelected: (_) {
                          _applyQualityPreset(preset);
                          setSheetState(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                const Text(
                  'INPUT & OVERLAYS',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: Colors.white54,
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<PointerInputMode>(
                  segments: const [
                    ButtonSegment(
                      value: PointerInputMode.trackpad,
                      icon: Icon(Icons.mouse_outlined, size: 17),
                      label: Text('Trackpad'),
                    ),
                    ButtonSegment(
                      value: PointerInputMode.touch,
                      icon: Icon(Icons.touch_app_outlined, size: 17),
                      label: Text('Direct Touch'),
                    ),
                  ],
                  selected: {_inputMode},
                  onSelectionChanged: (sel) {
                    PocketDeskHaptics.modeChange();
                    refreshBoth(() => _inputMode = sel.first);
                  },
                ),
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(
                    _audioMuted ? Icons.volume_off : Icons.volume_up,
                    color: _audioMuted ? Colors.amberAccent : Colors.white70,
                  ),
                  title: const Text('Mute PC Audio'),
                  value: _audioMuted,
                  onChanged: (v) {
                    refreshBoth(() => _audioMuted = v);
                    _session.setAudioMute(v);
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.speed_rounded, color: Colors.white70),
                  title: const Text('Session Performance HUD'),
                  value: _showStatsOverlay,
                  onChanged: (v) => refreshBoth(() => _showStatsOverlay = v),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.widgets_outlined, color: Colors.white70),
                  title: const Text('Floating Tool Overlay'),
                  value: _showFloatingOverlay,
                  onChanged: (v) => refreshBoth(() => _showFloatingOverlay = v),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.keyboard_outlined, color: Colors.white70),
                  title: const Text('Soft Keyboard & Modifier Bar'),
                  value: _showKeyboardBar,
                  onChanged: (v) => refreshBoth(() => _showKeyboardBar = v),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.vibration_rounded, color: Colors.white70),
                  title: const Text('Haptic Feedback'),
                  value: PocketDeskHaptics.enabled,
                  onChanged: (v) {
                    refreshBoth(() => PocketDeskHaptics.enabled = v);
                  },
                ),
                const Divider(height: 20),
                const Text(
                  'HOST SPECIAL COMMANDS',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: Colors.white54,
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.wb_sunny_rounded,
                      color: PocketDeskTheme.accent),
                  title: const Text('Wake Physical Display'),
                  subtitle: const Text(
                    'Wakes sleeping/locked monitor and returns from Virtual Display',
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _session.wakeDisplay();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.dark_mode_outlined),
                  title: const Text('Sleep Physical Display (Dark Screen)'),
                  subtitle: const Text(
                    'Turns off only the monitor while keeping the host online',
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _session.sleepDisplay();
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.visibility_outlined,
                      color: Colors.white70),
                  title: const Text('Keep Display Awake'),
                  subtitle: const Text(
                    'Prevents idle display sleep while connected',
                  ),
                  value: _keepHostAwake,
                  onChanged: (v) {
                    refreshBoth(() => _keepHostAwake = v);
                    _session.setKeepAwake(v);
                  },
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ActionChip(
                      label: const Text('Send Space'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _sendTapKey('Space');
                      },
                    ),
                    ActionChip(
                      label: const Text('Send Esc'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _sendTapKey('Escape');
                      },
                    ),
                    ActionChip(
                      label: const Text('Send Enter'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _sendTapKey('Enter');
                      },
                    ),
                    ActionChip(
                      label: Text(_isMacHost ? 'Lock (⌘⌃Q)' : 'Ctrl+Alt+Del'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _sendShortcut(_isMacHost
                            ? const ['ControlLeft', 'MetaLeft', 'KeyQ']
                            : const ['ControlLeft', 'AltLeft', 'Delete']);
                      },
                    ),
                  ],
                ),
                const Divider(height: 20),
                const Text(
                  'QUICK ACTIONS',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: Colors.white54,
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.fit_screen_rounded),
                  title: const Text('Fit Screen (Reset Zoom & Pan)'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _resetZoomFit();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.article_outlined),
                  title: const Text('View Client Logs & Diagnostics'),
                  onTap: () {
                    Navigator.pop(ctx);
                    showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => const LogsViewerSheet(),
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.keyboard_hide_rounded),
                  title: const Text('Release All Stuck Modifier Keys'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _releaseAllModifiers();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.upload_rounded),
                  title: const Text('Push Phone Clipboard to PC'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _pushLocalClipboard();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.download_rounded),
                  title: const Text('Pull PC Clipboard to Phone'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _session.pullClipboard();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _dictating ? Icons.mic : Icons.mic_none,
                    color: _dictating ? Colors.redAccent : null,
                  ),
                  title: Text(_dictating
                      ? 'Stop Voice Dictation'
                      : 'Voice Dictation to PC'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _toggleDictation();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.fingerprint_rounded),
                  title: const Text('Biometric Unlock PC'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _triggerBiometricUnlock();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.refresh_rounded),
                  title: const Text('Refresh Screen / Reconnect'),
                  subtitle: const Text(
                    'Requests a keyframe and restarts stream if stalled',
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_session.refreshOnResume(forceReconnect: false));
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tune_rounded),
                  title: const Text('Customize Dock & App Profiles'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openDockEditor(activeProfile);
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.view_quilt_rounded),
                  title: const Text('Split-Screen Multi-PC Mode'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openSplitScreen();
                  },
                ),
                const Divider(height: 20),
                const Text(
                  'REMOTE POWER',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: Colors.white54,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final act in PowerAction.values)
                      ActionChip(
                        avatar: Icon(
                          act == PowerAction.lock
                              ? Icons.lock_outline
                              : act == PowerAction.sleep
                                  ? Icons.bedtime_outlined
                                  : act == PowerAction.restart
                                      ? Icons.restart_alt
                                      : Icons.power_settings_new,
                          size: 16,
                          color: act == PowerAction.shutdown
                              ? PocketDeskTheme.danger
                              : Colors.white70,
                        ),
                        label: Text(act.displayLabel),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _confirmPowerAction(act);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: PocketDeskTheme.danger,
                    side: BorderSide(
                      color: PocketDeskTheme.danger.withValues(alpha: 0.5),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  icon: const Icon(Icons.call_end_rounded),
                  label: const Text('Disconnect Session'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    if (mounted) Navigator.of(context).pop();
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openDockEditor(DockProfile activeProfile) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => DockEditorSheet(
        hostId: widget.host.hostId,
        bundle: _dockBundle,
        activeProfile: activeProfile,
        session: _session,
        onBundleUpdated: (next) async {
          setState(() => _dockBundle = next);
          await _dockRepo.save(next);
        },
      ),
    );
  }

  Future<void> _toggleDictation() async {
    if (_dictating) {
      await _speech.stop();
      if (mounted) setState(() => _dictating = false);
      return;
    }
    final ok = await _speech.initialize();
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Speech recognition unavailable')),
        );
      }
      return;
    }
    _lastDictated = '';
    setState(() => _dictating = true);
    await _speech.listen(
      onResult: (res) {
        final full = res.recognizedWords;
        if (full.length > _lastDictated.length &&
            full.startsWith(_lastDictated)) {
          final delta = full.substring(_lastDictated.length);
          if (delta.isNotEmpty) {
            _session.sendInput({'type': 'text_input', 'text': delta});
          }
          _lastDictated = full;
        }
        if (res.finalResult && mounted) {
          setState(() => _dictating = false);
        }
      },
    );
  }

  Future<void> _triggerBiometricUnlock() async {
    final pw = await _identityStore.loadHostUnlockPassword(widget.host.hostId);
    if (pw == null || pw.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Enable Biometric Unlock in Host Settings on the Home screen first.'),
          ),
        );
      }
      return;
    }
    final canBio = await _localAuth.canCheckBiometrics;
    if (canBio) {
      final verified = await _localAuth.authenticate(
        localizedReason: 'Send unlock password to ${widget.host.name}',
      );
      if (!verified) return;
    }
    _session.sendBiometricUnlock(pw);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Biometric unlock sent')),
      );
    }
  }

  void _resetModifiersSilently() {
    for (final evt in _modifiers.resetAll()) {
      _session.sendInput(evt);
    }
  }

  void _onKeyboardFocusChanged() {
    if (!_keyboardFocus.hasFocus && !_keyboardCtrl.softFieldFocus.hasFocus) {
      _resetModifiersSilently();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      _pausedOrHidden = true;
      _resetModifiersSilently();
      return;
    }
    if (state == AppLifecycleState.resumed && _pausedOrHidden) {
      _pausedOrHidden = false;
      _resetModifiersSilently();
      unawaited(_session.refreshOnResume());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keyboardFocus.removeListener(_onKeyboardFocusChanged);
    _speech.stop();
    _twoFingerLongPressTimer?.cancel();
    _waitingForFrameTimer?.cancel();
    _zoomController.dispose();
    _keyboardFocus.dispose();
    _keyboardCtrl.dispose();
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pathBadge =
        widget.path == ConnectionPath.tailscale ? 'Tailscale' : 'LAN';
    final orientation = MediaQuery.of(context).orientation;
    final orientationKey = '${widget.host.hostId}_${orientation.name}';

    final activeProfile = _dockBundle.resolveActiveProfile(
      hostId: widget.host.hostId,
      focusedExecutable: _focusedExecutable,
      pinnedProfileId: _pinnedProfileId,
    );
    final placement = _dockBundle.orientationPositions[orientationKey] ??
        DockPlacementPref(
          edge: activeProfile.edge,
          xFraction: activeProfile.xFraction,
        );

    return Scaffold(
      backgroundColor: const Color(0xFF07080B),
      body: KeyboardListener(
        focusNode: _keyboardFocus,
        autofocus: true,
        onKeyEvent: (event) => _keyboardCtrl.handlePhysicalKeyEvent(
          event,
          emit: _session.sendInput,
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final viewSize = constraints.biggest;
              final dockOnTop = placement.edge == DockEdge.top;
              final solution = LetterboxLayoutSolver.solve(
                viewportSize: viewSize,
                videoAspectRatio: _activeAspectRatio,
                config: _dockBundle.letterbox,
                zoomScale: _currentZoom,
                panOffset: _currentPan,
                topInset: dockOnTop ? 66.0 : 0.0,
                bottomInset: dockOnTop ? 0.0 : 66.0,
              );

              final videoAlign = switch (_dockBundle.letterbox.alignment) {
                VideoAlignment.topOrLeft =>
                  (viewSize.width / viewSize.height < _activeAspectRatio)
                      ? Alignment.topCenter
                      : Alignment.centerLeft,
                VideoAlignment.center => Alignment.center,
                VideoAlignment.bottomOrRight =>
                  (viewSize.width / viewSize.height < _activeAspectRatio)
                      ? Alignment.bottomCenter
                      : Alignment.centerRight,
              };

              return Stack(
                children: [
                  // Hero remote screen with strict aspect ratio + pinch/pan zoom + DropTarget
                  Positioned.fill(
                    child: DropTarget(
                      onDragEntered: (_) => setState(() => _dropHovering = true),
                      onDragExited: (_) => setState(() => _dropHovering = false),
                      onDragDone: (details) {
                        setState(() => _dropHovering = false);
                        _handleDroppedFiles(
                          details.files.map((f) => f.path).toList(),
                        );
                      },
                      child: InteractiveViewer(
                        transformationController: _zoomController,
                        panEnabled: _currentZoom > 1.02 &&
                            !_pointerDispatcher.hasPressedMouseButton,
                        // Only allow pinch-to-zoom when 2+ touch pointers are down so
                        // desktop/Bluetooth mouse wheel scrolls always forward to the host.
                        scaleEnabled: _multiTouchActive,
                        trackpadScrollCausesScale: false,
                        minScale: 1.0,
                        maxScale: 6.0,
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: dockOnTop ? 66.0 : 0.0,
                            bottom: dockOnTop ? 0.0 : 66.0,
                          ),
                          child: LayoutBuilder(
                            builder: (context, innerConstraints) {
                              final paddedSize = innerConstraints.biggest;
                              return MouseRegion(
                                cursor: SystemMouseCursors.precise,
                                child: Listener(
                                  behavior: HitTestBehavior.opaque,
                                  onPointerSignal: (signal) =>
                                      _pointerDispatcher.handleSignal(
                                    signal,
                                    emit: _session.sendInput,
                                  ),
                                  onPointerHover: (e) =>
                                      _pointerDispatcher.handleHover(
                                    e,
                                    viewportSize: paddedSize,
                                    videoAspectRatio: _activeAspectRatio,
                                    alignment: videoAlign,
                                    monitorId: _activeMonitorId,
                                    emit: _session.sendInput,
                                  ),
                                  onPointerDown: (e) {
                                    if (!_keyboardCtrl.softFieldFocus.hasFocus &&
                                        !_keyboardFocus.hasFocus) {
                                      _keyboardFocus.requestFocus();
                                    }
                                    _twoFingerHoldPointers.add(e.pointer);
                                    if (e.kind == PointerDeviceKind.touch &&
                                        _twoFingerHoldPointers.length >= 2 &&
                                        !_multiTouchActive) {
                                      setState(() => _multiTouchActive = true);
                                    }
                                    if (_twoFingerHoldPointers.length == 2) {
                                      _twoFingerLongPressTimer?.cancel();
                                      _twoFingerLongPressTimer = Timer(
                                        const Duration(milliseconds: 520),
                                        () {
                                          if (mounted &&
                                              _twoFingerHoldPointers.length ==
                                                  2) {
                                            setState(() =>
                                                _showFloatingOverlay =
                                                    !_showFloatingOverlay);
                                          }
                                        },
                                      );
                                    } else {
                                      _twoFingerLongPressTimer?.cancel();
                                    }
                                    _pointerDispatcher.handleDown(
                                      e,
                                      inputMode: _inputMode,
                                      trackpad: _trackpad,
                                      viewportSize: paddedSize,
                                      videoAspectRatio: _activeAspectRatio,
                                      alignment: videoAlign,
                                      monitorId: _activeMonitorId,
                                      emit: _session.sendInput,
                                    );
                                  },
                                  onPointerMove: (e) {
                                    if (e.delta.distance > 6) {
                                      _twoFingerLongPressTimer?.cancel();
                                    }
                                    _pointerDispatcher.handleMove(
                                      e,
                                      inputMode: _inputMode,
                                      trackpad: _trackpad,
                                      viewportSize: paddedSize,
                                      videoAspectRatio: _activeAspectRatio,
                                      alignment: videoAlign,
                                      monitorId: _activeMonitorId,
                                      emit: _session.sendInput,
                                    );
                                  },
                                  onPointerUp: (e) {
                                    _twoFingerHoldPointers.remove(e.pointer);
                                    if (_multiTouchActive &&
                                        _twoFingerHoldPointers.length < 2) {
                                      setState(() => _multiTouchActive = false);
                                    }
                                    _twoFingerLongPressTimer?.cancel();
                                    _pointerDispatcher.handleUp(
                                      e,
                                      inputMode: _inputMode,
                                      trackpad: _trackpad,
                                      emit: _session.sendInput,
                                    );
                                  },
                                  onPointerCancel: (e) {
                                    _twoFingerHoldPointers.remove(e.pointer);
                                    if (_multiTouchActive &&
                                        _twoFingerHoldPointers.length < 2) {
                                      setState(() => _multiTouchActive = false);
                                    }
                                    _twoFingerLongPressTimer?.cancel();
                                    _pointerDispatcher.handleCancel(
                                      e,
                                      inputMode: _inputMode,
                                      trackpad: _trackpad,
                                      emit: _session.sendInput,
                                    );
                                  },
                                  child: Align(
                                    alignment: videoAlign,
                                    child: AspectRatio(
                                      aspectRatio: _activeAspectRatio,
                                      child: RTCVideoView(
                                        _session.renderer,
                                        objectFit: RTCVideoViewObjectFit
                                            .RTCVideoViewObjectFitContain,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Subtle indicator while waiting for first frame (e.g. asleep Mac display)
                  if (_showWaitingForDisplay &&
                      _session.renderer.videoWidth == 0 &&
                      _statusText == 'Connected')
                    Positioned.fill(
                      child: IgnorePointer(
                        ignoring: false,
                        child: Center(
                          child: _TranslucentSurface(
                            radius: 18,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                    SizedBox(width: 10),
                                    Text(
                                      'Host display is asleep — waiting for dark-screen capture…',
                                      style: TextStyle(fontSize: 12.5),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                TextButton.icon(
                                  onPressed: () =>
                                      unawaited(_session.refreshOnResume()),
                                  icon: const Icon(Icons.refresh_rounded,
                                      size: 16),
                                  label: const Text('Refresh Stream'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                  // Smart Letterbox Tool Panels filling leftover black-bar areas
                  if (!_showKeyboardBar)
                    for (final panelPlacement in solution.placements)
                      LetterboxPanelView(
                        placement: panelPlacement,
                        trackpad: _trackpad,
                        shortcutItems:
                            _dockBundle.letterbox.shortcutGridItems,
                        currentZoom: _currentZoom,
                        onZoomChanged: _setZoomScale,
                        onFitReset: _resetZoomFit,
                        onTriggerItem: _executeDockItem,
                        onScrollDelta: (dx, dy) => _session.sendInput({
                          'type': 'scroll',
                          'dx': dx,
                          'dy': dy,
                        }),
                        onTapMediaKey: _sendTapKey,
                      ),

                  // Compact floating status chip & commercial session controls
                  Positioned(
                    top: dockOnTop ? 74 : 8,
                    left: 10,
                    child: _TranslucentSurface(
                      radius: 20,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message: 'Disconnect',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => Navigator.of(context).pop(),
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(Icons.chevron_left, size: 18),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: _statusText == 'Connected'
                                  ? PocketDeskTheme.online
                                  : PocketDeskTheme.warning,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${widget.host.name} · $pathBadge'
                            '${_statusText == 'Connected' ? '' : ' · $_statusText'}'
                            '${_focusedExecutable != null ? " · $_focusedExecutable" : ""}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: Colors.white70,
                            ),
                          ),
                          if (_monitors.length > 1) ...[
                            const SizedBox(width: 6),
                            PopupMenuButton<String>(
                              tooltip: 'Select Display',
                              color: PocketDeskTheme.bgElevated,
                              onSelected: _selectMonitor,
                              itemBuilder: (_) => [
                                for (final m in _monitors)
                                  PopupMenuItem(
                                    value: m.id,
                                    child: Row(
                                      children: [
                                        Icon(
                                          m.id == _activeMonitorId
                                              ? Icons.check_circle
                                              : Icons.monitor_outlined,
                                          size: 16,
                                          color: m.id == _activeMonitorId
                                              ? PocketDeskTheme.accent
                                              : Colors.white60,
                                        ),
                                        const SizedBox(width: 8),
                                        Text('${m.name} (${m.width}×${m.height})'),
                                      ],
                                    ),
                                  ),
                              ],
                              child: const Padding(
                                padding: EdgeInsets.all(3),
                                child: Icon(Icons.monitor_outlined,
                                    size: 16, color: Colors.white70),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          Tooltip(
                            message: 'Wake Physical Display',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                PocketDeskHaptics.click();
                                _session.wakeDisplay();
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(3),
                                child: Icon(
                                  Icons.wb_sunny_rounded,
                                  size: 16,
                                  color: _isOnVirtualDisplay
                                      ? PocketDeskTheme.warning
                                      : Colors.white70,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Tooltip(
                            message: 'Refresh Screen / Reconnect',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => unawaited(_session.refreshOnResume()),
                              child: const Padding(
                                padding: EdgeInsets.all(3),
                                child: Icon(
                                  Icons.refresh_rounded,
                                  size: 16,
                                  color: Colors.white70,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Tooltip(
                            message: 'Stats Overlay',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => setState(() =>
                                  _showStatsOverlay = !_showStatsOverlay),
                              child: Padding(
                                padding: const EdgeInsets.all(3),
                                child: Icon(
                                  Icons.speed_rounded,
                                  size: 16,
                                  color: _showStatsOverlay
                                      ? PocketDeskTheme.accent
                                      : Colors.white70,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Tooltip(
                            message: 'Session Controls & Power',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => _openSessionMenuSheet(activeProfile),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 3),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _dictating
                                          ? Icons.mic
                                          : Icons.tune_rounded,
                                      size: 16,
                                      color: _dictating
                                          ? Colors.redAccent
                                          : PocketDeskTheme.accent,
                                    ),
                                    const SizedBox(width: 4),
                                    const Text(
                                      'Menu',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  if (_isOnVirtualDisplay)
                    Positioned(
                      top: dockOnTop ? 114 : 48,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: _TranslucentSurface(
                          radius: 20,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.dark_mode_rounded,
                                  size: 15, color: PocketDeskTheme.warning),
                              const SizedBox(width: 8),
                              const Text(
                                'Virtual Display (physical screen asleep)',
                                style: TextStyle(fontSize: 12),
                              ),
                              const SizedBox(width: 10),
                              FilledButton.tonalIcon(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                ),
                                onPressed: () {
                                  PocketDeskHaptics.click();
                                  _session.wakeDisplay();
                                },
                                icon: const Icon(Icons.wb_sunny_rounded,
                                    size: 14),
                                label: const Text('Wake Screen',
                                    style: TextStyle(fontSize: 12)),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  if (_dropHovering)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Container(
                          color: PocketDeskTheme.accent.withValues(alpha: 0.14),
                          child: const Center(
                            child: _TranslucentSurface(
                              child: Text('Drop files to send to PC'),
                            ),
                          ),
                        ),
                      ),
                    ),

                  if (_transferBanner != null)
                    Positioned(
                      top: dockOnTop ? 114 : 48,
                      left: 12,
                      child: _TranslucentSurface(
                        child: Text(
                          _transferBanner!,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),

                  if (_showStatsOverlay)
                    Positioned(
                      top: dockOnTop ? 114 : 48,
                      right: 12,
                      child: _TranslucentSurface(
                        radius: 14,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        child: Text(
                          'Path: $pathBadge\n'
                          'FPS: ${_latestStats?['fps'] ?? "--"} · '
                          '${_latestStats?['bitrate_kbps'] ?? "--"} kbps\n'
                          'Encode: ${_latestStats?['encode_ms'] ?? "--"} ms · '
                          '${_latestStats?['codec'] ?? "H264"}\n'
                          'Client: $kPocketDeskClientVersionLabel · '
                          'Host: ${_hostVersion != null ? "v$_hostVersion" : "unknown"}',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ),

                  if (_appCommands.isNotEmpty && !_showKeyboardBar)
                    Positioned(
                      top: dockOnTop ? 114 : 44,
                      left: 10,
                      right: _showStatsOverlay ? 180 : 10,
                      child: SizedBox(
                        height: 34,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (final cmd in _appCommands)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ActionChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    cmd['label'] as String? ?? '',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  onPressed: () {
                                    PocketDeskHaptics.click();
                                    _sendShortcut(
                                      List<String>.from(
                                          cmd['keys'] as List? ?? const []),
                                    );
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),

                  // Draggable & resizable floating overlay fallback
                  if (_showFloatingOverlay)
                    FloatingToolsOverlay(
                      trackpad: _trackpad,
                      shortcutItems: _dockBundle.letterbox.shortcutGridItems,
                      currentZoom: _currentZoom,
                      onZoomChanged: _setZoomScale,
                      onFitReset: _resetZoomFit,
                      onTriggerItem: _executeDockItem,
                      onTapMediaKey: _sendTapKey,
                      onClose: () =>
                          setState(() => _showFloatingOverlay = false),
                    ),

                  // Movable, auto-hiding, customizable Dock
                  MovableDock(
                    profile: activeProfile,
                    placement: placement,
                    onPlacementChanged: (nextPref) async {
                      final nextMap = Map<String, DockPlacementPref>.from(
                          _dockBundle.orientationPositions)
                        ..[orientationKey] = nextPref;
                      final nextBundle = DockLayoutBundle(
                        schemaVersion: _dockBundle.schemaVersion,
                        profiles: _dockBundle.profiles,
                        appRules: _dockBundle.appRules,
                        letterbox: _dockBundle.letterbox,
                        orientationPositions: nextMap,
                      );
                      setState(() => _dockBundle = nextBundle);
                      await _dockRepo.save(nextBundle);
                    },
                    onItemTap: _executeDockItem,
                    onOpenEditor: () => _openDockEditor(activeProfile),
                    topAttachWidget: _showKeyboardBar
                        ? SoftKeyboardBar(
                            controller: _keyboardCtrl,
                            emit: _session.sendInput,
                            isMacHost: _isMacHost,
                            onStateChanged: () => setState(() {}),
                          )
                        : null,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _TranslucentSurface extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  const _TranslucentSurface({
    required this.child,
    this.radius = 20,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: const Color(0xD9151821),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: const Color(0x22FFFFFF)),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _StatMetric extends StatelessWidget {
  final String label;
  final String value;

  const _StatMetric({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 10, color: Colors.white54),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            fontFamily: 'monospace',
          ),
        ),
      ],
    );
  }
}
