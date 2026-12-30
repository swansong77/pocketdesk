import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/theme.dart';
import '../../core/input/modifier_state.dart';
import '../../core/input/remote_pointer_helper.dart';
import '../../core/input/trackpad_controller.dart';
import '../../core/protocol/identity_store.dart';
import '../../core/protocol/models.dart';
import '../../core/transport/webrtc_session.dart';
import 'soft_keyboard_bar.dart';
import 'split_screen_coordinator.dart';

class MultiSessionScreen extends StatefulWidget {
  final ClientIdentity identity;
  final List<SplitPaneTarget> initialPanes;
  final List<PairedHost> allPairedHosts;

  const MultiSessionScreen({
    super.key,
    required this.identity,
    required this.initialPanes,
    required this.allPairedHosts,
  });

  @override
  State<MultiSessionScreen> createState() => _MultiSessionScreenState();
}

class _MultiSessionScreenState extends State<MultiSessionScreen>
    with WidgetsBindingObserver {
  bool _pausedOrHidden = false;
  late final SplitScreenCoordinator _coord;
  final Map<String, PocketDeskSession> _sessions = {};
  final Map<String, TrackpadController> _trackpads = {};
  final Map<String, RemotePointerDispatcher> _dispatchers = {};
  final Map<String, String> _statuses = {};
  final StickyModifierController _modifiers = StickyModifierController();
  late final RemoteKeyboardController _keyboardCtrl =
      RemoteKeyboardController(modifiers: _modifiers);
  final FocusNode _keyboardFocus = FocusNode();
  PointerInputMode _inputMode = PointerInputMode.trackpad;
  bool _showKeyboard = false;
  int _paneSeq = 100;

  SplitPaneTarget _targetFromHost(PairedHost host) {
    var endpointHost = '';
    var endpointPort = 47989;
    var path = ConnectionPath.lan;
    if (host.endpoints.lan.isNotEmpty) {
      final raw = host.endpoints.lan.first;
      final parts = raw.split(':');
      endpointHost = parts.first;
      if (parts.length > 1) {
        endpointPort = int.tryParse(parts[1]) ?? 47989;
      }
    } else if (host.endpoints.tailscaleIp != null &&
        host.endpoints.tailscaleIp!.isNotEmpty) {
      endpointHost = host.endpoints.tailscaleIp!;
      path = ConnectionPath.tailscale;
    } else if (host.endpoints.magicDns != null &&
        host.endpoints.magicDns!.isNotEmpty) {
      endpointHost = host.endpoints.magicDns!;
      path = ConnectionPath.tailscale;
    }
    return SplitPaneTarget(
      paneId: 'pane_${++_paneSeq}',
      host: host,
      endpointHost: endpointHost,
      endpointPort: endpointPort,
      path: path,
    );
  }

  Future<PairedHost?> _pickHost({required String title}) async {
    if (widget.allPairedHosts.isEmpty) return null;
    return showModalBottomSheet<PairedHost>(
      context: context,
      backgroundColor: PocketDeskTheme.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final h in widget.allPairedHosts)
                      ListTile(
                        leading: const Icon(Icons.desktop_windows_rounded),
                        title: Text(h.name),
                        subtitle: Text(
                          h.endpoints.lan.isNotEmpty
                              ? 'LAN · ${h.endpoints.lan.first}'
                              : (h.endpoints.tailscaleIp ??
                                  h.endpoints.magicDns ??
                                  'Paired Host'),
                          style: const TextStyle(fontSize: 12),
                        ),
                        onTap: () => Navigator.pop(ctx, h),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _addPane() async {
    if (_coord.panes.length >= 4) return;
    final host = await _pickHost(title: 'Add PC to Split Screen');
    if (host == null || !mounted) return;
    final target = _targetFromHost(host);
    _connectPane(target);
    setState(() => _coord.addPane(target, onQualityUpdate: _sendQualityToPane));
  }

  Future<void> _replacePane(int index) async {
    final host = await _pickHost(title: 'Replace Pane ${index + 1} Host');
    if (host == null || !mounted) return;
    final oldPane = _coord.panes[index];
    await _sessions.remove(oldPane.paneId)?.dispose();
    _statuses.remove(oldPane.paneId);
    final nextTarget = _targetFromHost(host);
    _connectPane(nextTarget);
    setState(() {
      _coord.panes[index] = nextTarget;
    });
    _coord.applyBandwidthPolicy(_sendQualityToPane);
  }

  Future<void> _reconnectPane(int index) async {
    final pane = _coord.panes[index];
    await _sessions.remove(pane.paneId)?.dispose();
    _connectPane(pane);
    _coord.applyBandwidthPolicy(_sendQualityToPane);
    if (mounted) setState(() {});
  }

  Future<void> _closePane(int index) async {
    if (_coord.panes.length <= 1) return;
    final pane = _coord.panes[index];
    await _sessions.remove(pane.paneId)?.dispose();
    _statuses.remove(pane.paneId);
    if (mounted) {
      setState(() => _coord.removePane(index, onQualityUpdate: _sendQualityToPane));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _keyboardFocus.addListener(_onKeyboardFocusChanged);
    _coord = SplitScreenCoordinator(initialPanes: widget.initialPanes);
    for (final pane in _coord.panes) {
      _connectPane(pane);
    }
    _coord.applyBandwidthPolicy(_sendQualityToPane);
  }

  void _connectPane(SplitPaneTarget pane) {
    final session = PocketDeskSession(
      host: pane.host,
      connectionPath: pane.path,
    );
    _sessions[pane.paneId] = session;
    _statuses[pane.paneId] = 'Connecting...';
    session.renderer.onResize = () {
      if (mounted) setState(() {});
    };
    session.statusStream.listen((s) {
      if (mounted) setState(() => _statuses[pane.paneId] = s);
    });
    session.connect(
      endpointHost: pane.endpointHost,
      port: pane.endpointPort,
      identity: widget.identity,
    );
  }

  void _sendQualityToPane(
    String paneId,
    int fps,
    int bitrateKbps,
    int? maxWidth,
  ) {
    _sessions[paneId]?.sendControl({
      'type': 'set_stream_quality',
      'target_fps': fps,
      'max_bitrate_kbps': bitrateKbps,
      'max_width': maxWidth,
    });
  }

  PocketDeskSession? get _focusedSession {
    final fp = _coord.focusedPane;
    return fp != null ? _sessions[fp.paneId] : null;
  }

  void _resetAllModifiersSilently() {
    for (final evt in _modifiers.resetAll()) {
      for (final s in _sessions.values) {
        s.sendInput(evt);
      }
    }
  }

  void _onKeyboardFocusChanged() {
    if (!_keyboardFocus.hasFocus && !_keyboardCtrl.softFieldFocus.hasFocus) {
      _resetAllModifiersSilently();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      _pausedOrHidden = true;
      _resetAllModifiersSilently();
      return;
    }
    if (state == AppLifecycleState.resumed && _pausedOrHidden) {
      _pausedOrHidden = false;
      _resetAllModifiersSilently();
      for (final s in _sessions.values) {
        unawaited(s.refreshOnResume());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keyboardFocus.removeListener(_onKeyboardFocusChanged);
    _keyboardFocus.dispose();
    _keyboardCtrl.dispose();
    for (final s in _sessions.values) {
      s.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visibleIndices = _coord.maximizedIndex != null
        ? [_coord.maximizedIndex!]
        : List<int>.generate(_coord.panes.length, (i) => i);

    return Scaffold(
      backgroundColor: const Color(0xFF07080B),
      body: KeyboardListener(
        focusNode: _keyboardFocus,
        autofocus: true,
        onKeyEvent: (event) {
          final focused = _focusedSession;
          if (focused == null) return;
          _keyboardCtrl.handlePhysicalKeyEvent(
            event,
            emit: focused.sendInput,
          );
        },
        child: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                bottom: 66,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: _buildLayout(visibleIndices),
                ),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 10,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_showKeyboard && _focusedSession != null) ...[
                      SoftKeyboardBar(
                        controller: _keyboardCtrl,
                        emit: _focusedSession!.sendInput,
                        onStateChanged: () => setState(() {}),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Center(
                      child: Card(
                        color: const Color(0xD9151821),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                          side: const BorderSide(color: Color(0x22FFFFFF)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Back to Home',
                                  icon: const Icon(Icons.arrow_back, size: 18),
                                  onPressed: () => Navigator.of(context).pop(),
                                ),
                                SegmentedButton<SplitLayoutMode>(
                                  segments: const [
                                    ButtonSegment(
                                        value: SplitLayoutMode.sideBySide,
                                        label: Text('2-Side')),
                                    ButtonSegment(
                                        value: SplitLayoutMode.stacked,
                                        label: Text('2-Stack')),
                                    ButtonSegment(
                                        value: SplitLayoutMode.grid2x2,
                                        label: Text('2×2')),
                                  ],
                                  selected: {_coord.layoutMode},
                                  onSelectionChanged: (sel) {
                                    setState(() {
                                      _coord.maximizedIndex = null;
                                      _coord.layoutMode = sel.first;
                                    });
                                  },
                                ),
                                const SizedBox(width: 8),
                                IconButton(
                                  tooltip: 'Toggle Trackpad/Touch',
                                  icon: Icon(
                                    _inputMode == PointerInputMode.trackpad
                                        ? Icons.mouse
                                        : Icons.touch_app,
                                    size: 18,
                                  ),
                                  onPressed: () => setState(() {
                                    _inputMode =
                                        _inputMode == PointerInputMode.trackpad
                                            ? PointerInputMode.touch
                                            : PointerInputMode.trackpad;
                                  }),
                                ),
                                IconButton(
                                  tooltip: 'Modifiers',
                                  icon: const Icon(Icons.keyboard, size: 18),
                                  onPressed: () => setState(
                                      () => _showKeyboard = !_showKeyboard),
                                ),
                                if (_coord.panes.length < 4 &&
                                    widget.allPairedHosts.isNotEmpty)
                                  IconButton(
                                    tooltip: 'Add PC Pane',
                                    icon: const Icon(Icons.add_box_outlined,
                                        size: 18),
                                    onPressed: _addPane,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLayout(List<int> indices) {
    if (indices.length == 1) {
      return _buildPaneWidget(indices.first);
    }
    if (_coord.layoutMode == SplitLayoutMode.sideBySide &&
        indices.length == 2) {
      return Row(
        children: [
          Expanded(child: _buildPaneWidget(indices[0])),
          const SizedBox(width: 6),
          Expanded(child: _buildPaneWidget(indices[1])),
        ],
      );
    }
    if (_coord.layoutMode == SplitLayoutMode.stacked && indices.length == 2) {
      return Column(
        children: [
          Expanded(child: _buildPaneWidget(indices[0])),
          const SizedBox(height: 6),
          Expanded(child: _buildPaneWidget(indices[1])),
        ],
      );
    }

    // 2x2 grid (supports 2, 3, or 4 panes)
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: _buildPaneWidget(indices[0])),
              if (indices.length > 1) ...[
                const SizedBox(width: 6),
                Expanded(child: _buildPaneWidget(indices[1])),
              ],
            ],
          ),
        ),
        if (indices.length > 2) ...[
          const SizedBox(height: 6),
          Expanded(
            child: Row(
              children: [
                Expanded(child: _buildPaneWidget(indices[2])),
                if (indices.length > 3) ...[
                  const SizedBox(width: 6),
                  Expanded(child: _buildPaneWidget(indices[3])),
                ] else
                  const Expanded(child: SizedBox()),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPaneWidget(int index) {
    final pane = _coord.panes[index];
    final session = _sessions[pane.paneId]!;
    final isFocused = _coord.focusedIndex == index;
    final trackpad = _trackpads.putIfAbsent(
      pane.paneId,
      () => TrackpadController(emit: session.sendInput),
    );
    final dispatcher = _dispatchers.putIfAbsent(
      pane.paneId,
      () => RemotePointerDispatcher(),
    );

    return GestureDetector(
      onTapDown: (_) {
        setState(() {
          _coord.focusPane(index, onQualityUpdate: _sendQualityToPane);
        });
      },
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isFocused ? PocketDeskTheme.accent : const Color(0x26FFFFFF),
            width: isFocused ? 2.0 : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final paneSize = constraints.biggest;
                  final vw = session.renderer.videoWidth;
                  final vh = session.renderer.videoHeight;
                  final paneAspect = (vw > 0 && vh > 0) ? (vw / vh) : (16 / 9);
                  return MouseRegion(
                    cursor: SystemMouseCursors.precise,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerSignal: (s) =>
                          dispatcher.handleSignal(s, emit: session.sendInput),
                      onPointerHover: (e) {
                        if (!isFocused) return;
                        dispatcher.handleHover(
                          e,
                          viewportSize: paneSize,
                          videoAspectRatio: paneAspect,
                          alignment: Alignment.center,
                          monitorId: null,
                          emit: session.sendInput,
                        );
                      },
                      onPointerDown: (e) {
                        if (!_keyboardCtrl.softFieldFocus.hasFocus &&
                            !_keyboardFocus.hasFocus) {
                          _keyboardFocus.requestFocus();
                        }
                        if (!isFocused) {
                          setState(() {
                            _coord.focusPane(index,
                                onQualityUpdate: _sendQualityToPane);
                          });
                        }
                        dispatcher.handleDown(
                          e,
                          inputMode: _inputMode,
                          trackpad: trackpad,
                          viewportSize: paneSize,
                          videoAspectRatio: paneAspect,
                          alignment: Alignment.center,
                          monitorId: null,
                          emit: session.sendInput,
                        );
                      },
                      onPointerMove: (e) => dispatcher.handleMove(
                        e,
                        inputMode: _inputMode,
                        trackpad: trackpad,
                        viewportSize: paneSize,
                        videoAspectRatio: paneAspect,
                        alignment: Alignment.center,
                        monitorId: null,
                        emit: session.sendInput,
                      ),
                      onPointerUp: (e) => dispatcher.handleUp(
                        e,
                        inputMode: _inputMode,
                        trackpad: trackpad,
                        emit: session.sendInput,
                      ),
                      onPointerCancel: (e) => dispatcher.handleCancel(
                        e,
                        inputMode: _inputMode,
                        trackpad: trackpad,
                        emit: session.sendInput,
                      ),
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: paneAspect,
                          child: RTCVideoView(
                            session.renderer,
                            objectFit:
                                RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Positioned(
              top: 6,
              left: 6,
              right: 6,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xBF141821),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.circle,
                      size: 8,
                      color: isFocused
                          ? PocketDeskTheme.accent
                          : Colors.white38,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${pane.host.name} · ${isFocused ? "60fps" : "12fps"} · ${_statuses[pane.paneId] ?? ""}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                    if (_coord.panes.length > 1)
                      InkWell(
                        onTap: () {
                          final nextIdx = (index + 1) % _coord.panes.length;
                          setState(() => _coord.swapPanes(index, nextIdx));
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.swap_horiz, size: 15),
                        ),
                      ),
                    InkWell(
                      onTap: () => setState(() {
                        _coord.toggleMaximize(index,
                            onQualityUpdate: _sendQualityToPane);
                      }),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _coord.maximizedIndex == index
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                          size: 15,
                        ),
                      ),
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'Pane Menu',
                      color: PocketDeskTheme.bgElevated,
                      onSelected: (action) {
                        if (action == 'replace') {
                          _replacePane(index);
                        } else if (action == 'reconnect') {
                          _reconnectPane(index);
                        } else if (action == 'close') {
                          _closePane(index);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'replace',
                          child: Text('Replace PC in Pane'),
                        ),
                        const PopupMenuItem(
                          value: 'reconnect',
                          child: Text('Reconnect Pane'),
                        ),
                        if (_coord.panes.length > 1)
                          const PopupMenuItem(
                            value: 'close',
                            child: Text(
                              'Close Pane',
                              style: TextStyle(color: PocketDeskTheme.danger),
                            ),
                          ),
                      ],
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(Icons.more_vert, size: 15),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
