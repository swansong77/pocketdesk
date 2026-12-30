import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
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
                  const Positioned.fill(
                    child: CustomPaint(painter: _TrackpadMatrixPainter()),
                  ),
                  Positioned(
                    left: 12,
                    top: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.08)),
                      ),
                      child: const Text(
                        'TRACKPAD',
                        style: TextStyle(
                          color: Colors.white38,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                  ),
                  const Positioned(
                    right: 12,
                    top: 11,
                    child: Text(
                      '1-tap click · 2-tap right',
                      style: TextStyle(color: Colors.white24, fontSize: 10),
                    ),
                  ),
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 8,
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 2,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 10,
                          margin: const EdgeInsets.symmetric(horizontal: 6),
                          color: Colors.white12,
                        ),
                        Expanded(
                          child: Container(
                            height: 2,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_touchGlow != null)
                    Positioned(
                      left: _touchGlow!.dx - 24,
                      top: _touchGlow!.dy - 24,
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              PocketDeskTheme.accent.withValues(alpha: 0.42),
                              PocketDeskTheme.accent.withValues(alpha: 0.0),
                            ],
                          ),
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
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Icon(Icons.keyboard_arrow_up_rounded,
                              size: 16, color: Colors.white38),
                          for (int i = 0; i < 9; i++)
                            Container(
                              width: i == 4 ? 20 : 12,
                              height: i == 4 ? 3 : 1.5,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(2),
                                color: i == 4
                                    ? PocketDeskTheme.accent
                                    : Colors.white24,
                              ),
                            ),
                          const Icon(Icons.keyboard_arrow_down_rounded,
                              size: 16, color: Colors.white38),
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Icon(Icons.keyboard_arrow_left_rounded,
                              size: 16, color: Colors.white38),
                          for (int i = 0; i < 11; i++)
                            Container(
                              width: i == 5 ? 3 : 1.5,
                              height: i == 5 ? 18 : 11,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(2),
                                color: i == 5
                                    ? PocketDeskTheme.accent
                                    : Colors.white24,
                              ),
                            ),
                          const Icon(Icons.keyboard_arrow_right_rounded,
                              size: 16, color: Colors.white38),
                        ],
                      ),
                    ),
            ),
          PanelType.shortcutGrid => SingleChildScrollView(
              padding: const EdgeInsets.all(8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final item in widget.shortcutItems)
                    _TactileKeycap(
                      item: item,
                      onTap: () => widget.onTriggerItem(item),
                    ),
                ],
              ),
            ),
          PanelType.mediaVolume => Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  tooltip: 'Previous track',
                  icon: const Icon(Icons.skip_previous_rounded, size: 20),
                  color: Colors.white70,
                  onPressed: () => widget.onTapMediaKey('MediaTrackPrevious'),
                ),
                Semantics(
                  button: true,
                  label: 'Play or Pause',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => widget.onTapMediaKey('MediaPlayPause'),
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: PocketDeskTheme.accent.withValues(alpha: 0.16),
                        border: Border.all(
                          color: PocketDeskTheme.accent.withValues(alpha: 0.35),
                        ),
                      ),
                      child: const Icon(Icons.play_arrow_rounded,
                          size: 20, color: PocketDeskTheme.accent),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Next track',
                  icon: const Icon(Icons.skip_next_rounded, size: 20),
                  color: Colors.white70,
                  onPressed: () => widget.onTapMediaKey('MediaTrackNext'),
                ),
                Container(width: 1, height: 18, color: Colors.white12),
                IconButton(
                  tooltip: 'Mute audio',
                  icon: const Icon(Icons.volume_off_rounded, size: 18),
                  color: Colors.white60,
                  onPressed: () => widget.onTapMediaKey('AudioVolumeMute'),
                ),
                IconButton(
                  tooltip: 'Volume down',
                  icon: const Icon(Icons.volume_down_rounded, size: 20),
                  color: Colors.white70,
                  onPressed: () => widget.onTapMediaKey('AudioVolumeDown'),
                ),
                IconButton(
                  tooltip: 'Volume up',
                  icon: const Icon(Icons.volume_up_rounded, size: 20),
                  color: Colors.white70,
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
                        tooltip: 'Previous track',
                        icon: const Icon(Icons.skip_previous),
                        onPressed: () =>
                            widget.onTapMediaKey('MediaTrackPrevious'),
                      ),
                      IconButton(
                        tooltip: 'Play or Pause',
                        icon: const Icon(Icons.play_arrow),
                        onPressed: () =>
                            widget.onTapMediaKey('MediaPlayPause'),
                      ),
                      IconButton(
                        tooltip: 'Next track',
                        icon: const Icon(Icons.skip_next),
                        onPressed: () =>
                            widget.onTapMediaKey('MediaTrackNext'),
                      ),
                      IconButton(
                        tooltip: 'Volume up',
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

class _TactileKeycap extends StatelessWidget {
  final DockItem item;
  final VoidCallback onTap;

  const _TactileKeycap({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x24FFFFFF)),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF1E2434), Color(0xFF141824)],
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(dockIconData(item.icon),
                  size: 13.5, color: PocketDeskTheme.accent),
              const SizedBox(width: 6),
              Text(
                item.label,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFE6ECF7),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackpadMatrixPainter extends CustomPainter {
  const _TrackpadMatrixPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x16FFFFFF);
    const step = 22.0;
    for (double x = 20; x < size.width - 14; x += step) {
      for (double y = 32; y < size.height - 20; y += step) {
        canvas.drawCircle(Offset(x, y), 0.9, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _PanelGlass extends StatelessWidget {
  final Widget child;
  const _PanelGlass({required this.child});

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: 18,
      gradientColors: const [Color(0xE6121622), Color(0xE60C0F17)],
      child: child,
    );
  }
}
