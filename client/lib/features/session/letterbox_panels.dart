import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/config/dock_config.dart';
import '../../core/config/letterbox_solver.dart';
import '../../core/input/trackpad_controller.dart';
import 'movable_dock.dart';

class LetterboxPanelView extends StatefulWidget {
  final PanelPlacement placement;
  final TrackpadController trackpad;
  final List<DockItem> shortcutItems;
  final double currentZoom;
  final ValueChanged<double> onZoomChanged;
  final VoidCallback onFitReset;
  final ValueChanged<DockItem> onTriggerItem;
  final void Function(double dx, double dy) onScrollDelta;
  final ValueChanged<String> onTapMediaKey;

  const LetterboxPanelView({
    super.key,
    required this.placement,
    required this.trackpad,
    required this.shortcutItems,
    required this.currentZoom,
    required this.onZoomChanged,
    required this.onFitReset,
    required this.onTriggerItem,
    required this.onScrollDelta,
    required this.onTapMediaKey,
  });

  @override
  State<LetterboxPanelView> createState() => _LetterboxPanelViewState();
}

class _LetterboxPanelViewState extends State<LetterboxPanelView> {
  Offset? _touchGlow;

  @override
  Widget build(BuildContext context) {
    final p = widget.placement;
    return Positioned(
      left: p.rect.left,
      top: p.rect.top,
      width: p.rect.width,
      height: p.rect.height,
      child: _PanelGlass(
        child: switch (p.type) {
          PanelType.trackpad => Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                setState(() => _touchGlow = e.localPosition);
                widget.trackpad.onPointerDown(e.pointer, e.localPosition);
              },
              onPointerMove: (e) {
                setState(() => _touchGlow = e.localPosition);
                widget.trackpad.onPointerMove(e.pointer, e.localPosition);
              },
              onPointerUp: (e) {
                setState(() => _touchGlow = null);
                widget.trackpad.onPointerUp(e.pointer);
              },
              onPointerCancel: (e) {
                setState(() => _touchGlow = null);
                widget.trackpad.onPointerCancel(e.pointer);
              },
              child: Stack(
                children: [
                  const Center(
                    child: Text(
                      'Trackpad',
                      style: TextStyle(color: Colors.white24, fontSize: 12.5),
                    ),
                  ),
                  if (_touchGlow != null)
                    Positioned(
                      left: _touchGlow!.dx - 20,
                      top: _touchGlow!.dy - 20,
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: PocketDeskTheme.accent.withValues(alpha: 0.28),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          PanelType.scrollStrip => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: p.orientation == StripOrientation.vertical
                  ? (d) => widget.onScrollDelta(0, -d.delta.dy * 0.08)
                  : null,
              onHorizontalDragUpdate:
                  p.orientation == StripOrientation.horizontal
                      ? (d) => widget.onScrollDelta(-d.delta.dx * 0.08, 0)
                      : null,
              child: p.orientation == StripOrientation.vertical
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: List.generate(
                        8,
                        (_) => Container(
                          width: 16,
                          height: 2,
                          color: Colors.white24,
                        ),
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: List.generate(
                        10,
                        (_) => Container(
                          width: 2,
                          height: 14,
                          color: Colors.white24,
                        ),
                      ),
                    ),
            ),
          PanelType.shortcutGrid => SingleChildScrollView(
              padding: const EdgeInsets.all(6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final item in widget.shortcutItems)
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(dockIconData(item.icon), size: 14),
                      label: Text(item.label,
                          style: const TextStyle(fontSize: 11)),
                      onPressed: () => widget.onTriggerItem(item),
                    ),
                ],
              ),
            ),
          PanelType.mediaVolume => Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  icon: const Icon(Icons.skip_previous, size: 20),
                  onPressed: () => widget.onTapMediaKey('MediaTrackPrevious'),
                ),
                IconButton(
                  icon: const Icon(Icons.play_arrow, size: 22),
                  onPressed: () => widget.onTapMediaKey('MediaPlayPause'),
                ),
                IconButton(
                  icon: const Icon(Icons.skip_next, size: 20),
                  onPressed: () => widget.onTapMediaKey('MediaTrackNext'),
                ),
                IconButton(
                  icon: const Icon(Icons.volume_off, size: 18),
                  onPressed: () => widget.onTapMediaKey('AudioVolumeMute'),
                ),
                IconButton(
                  icon: const Icon(Icons.volume_down, size: 20),
                  onPressed: () => widget.onTapMediaKey('AudioVolumeDown'),
                ),
                IconButton(
                  icon: const Icon(Icons.volume_up, size: 20),
                  onPressed: () => widget.onTapMediaKey('AudioVolumeUp'),
                ),
              ],
            ),
          PanelType.zoomSlider => Row(
              children: [
                const SizedBox(width: 10),
                const Icon(Icons.zoom_in, size: 18, color: Colors.white70),
                Expanded(
                  child: Slider(
                    min: 1.0,
                    max: 6.0,
                    value: widget.currentZoom.clamp(1.0, 6.0),
                    onChanged: widget.onZoomChanged,
                  ),
                ),
                TextButton(
                  onPressed: widget.onFitReset,
                  child: const Text('Fit'),
                ),
              ],
            ),
        },
      ),
    );
  }
}

/// Draggable, resizable floating pop-up overlay used when zero black-bar space exists.
class FloatingToolsOverlay extends StatefulWidget {
  final TrackpadController trackpad;
  final List<DockItem> shortcutItems;
  final double currentZoom;
  final ValueChanged<double> onZoomChanged;
  final VoidCallback onFitReset;
  final ValueChanged<DockItem> onTriggerItem;
  final ValueChanged<String> onTapMediaKey;
  final VoidCallback onClose;

  const FloatingToolsOverlay({
    super.key,
    required this.trackpad,
    required this.shortcutItems,
    required this.currentZoom,
    required this.onZoomChanged,
    required this.onFitReset,
    required this.onTriggerItem,
    required this.onTapMediaKey,
    required this.onClose,
  });

  @override
  State<FloatingToolsOverlay> createState() => _FloatingToolsOverlayState();
}

class _FloatingToolsOverlayState extends State<FloatingToolsOverlay> {
  Offset _pos = const Offset(20, 80);
  Size _size = const Size(300, 220);
  int _tabIdx = 0;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: _pos.dx,
      top: _pos.dy,
      width: _size.width,
      height: _size.height,
      child: _PanelGlass(
        child: Column(
          children: [
            GestureDetector(
              onPanUpdate: (d) => setState(() => _pos += d.delta),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                color: Colors.white10,
                child: Row(
                  children: [
                    const Icon(Icons.drag_handle, size: 16),
                    const SizedBox(width: 6),
                    for (final pair in const [
                      (0, 'Pad'),
                      (1, 'Keys'),
                      (2, 'Media'),
                      (3, 'Zoom'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(pair.$2,
                              style: const TextStyle(fontSize: 11)),
                          selected: _tabIdx == pair.$1,
                          onSelected: (_) => setState(() => _tabIdx = pair.$1),
                        ),
                      ),
                    const Spacer(),
                    InkWell(
                      onTap: widget.onClose,
                      child: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: switch (_tabIdx) {
                0 => Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) =>
                        widget.trackpad.onPointerDown(e.pointer, e.localPosition),
                    onPointerMove: (e) =>
                        widget.trackpad.onPointerMove(e.pointer, e.localPosition),
                    onPointerUp: (e) => widget.trackpad.onPointerUp(e.pointer),
                    onPointerCancel: (e) =>
                        widget.trackpad.onPointerCancel(e.pointer),
                    child: const Center(
                      child: Text('Trackpad',
                          style: TextStyle(color: Colors.white30)),
                    ),
                  ),
                1 => SingleChildScrollView(
                    padding: const EdgeInsets.all(8),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final item in widget.shortcutItems)
                          ActionChip(
                            label: Text(item.label),
                            onPressed: () => widget.onTriggerItem(item),
                          ),
                      ],
                    ),
                  ),
                2 => Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.skip_previous),
                        onPressed: () =>
                            widget.onTapMediaKey('MediaTrackPrevious'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.play_arrow),
                        onPressed: () =>
                            widget.onTapMediaKey('MediaPlayPause'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.skip_next),
                        onPressed: () =>
                            widget.onTapMediaKey('MediaTrackNext'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.volume_up),
                        onPressed: () =>
                            widget.onTapMediaKey('AudioVolumeUp'),
                      ),
                    ],
                  ),
                _ => Center(
                    child: Row(
                      children: [
                        Expanded(
                          child: Slider(
                            min: 1.0,
                            max: 6.0,
                            value: widget.currentZoom.clamp(1.0, 6.0),
                            onChanged: widget.onZoomChanged,
                          ),
                        ),
                        TextButton(
                          onPressed: widget.onFitReset,
                          child: const Text('Fit'),
                        ),
                      ],
                    ),
                  ),
              },
            ),
            Align(
              alignment: Alignment.bottomRight,
              child: GestureDetector(
                onPanUpdate: (d) {
                  setState(() {
                    _size = Size(
                      (_size.width + d.delta.dx).clamp(220, 540),
                      (_size.height + d.delta.dy).clamp(150, 420),
                    );
                  });
                },
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.open_in_full,
                      size: 14, color: Colors.white38),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PanelGlass extends StatelessWidget {
  final Widget child;
  const _PanelGlass({required this.child});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xD9151821),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x22FFFFFF)),
          ),
          child: child,
        ),
      ),
    );
  }
}
