import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/config/dock_config.dart';

Widget buildDockItemGlyph(
  DockItem item, {
  double size = 17,
  Color color = Colors.white70,
}) {
  final raw = item.iconPngB64;
  if (raw != null && raw.isNotEmpty) {
    try {
      final bytes = base64Decode(raw);
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: Image.memory(
          bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) =>
              Icon(dockIconData(item.icon), size: size, color: color),
        ),
      );
    } catch (_) {
      // Fall back cleanly to crisp Material icon on malformed base64.
    }
  }
  return Icon(dockIconData(item.icon), size: size, color: color);
}

IconData dockIconData(String name) {
  return switch (name) {
    'mouse' => Icons.mouse_outlined,
    'keyboard' => Icons.keyboard_outlined,
    'fit_screen' => Icons.fit_screen_outlined,
    'widgets' => Icons.widgets_outlined,
    'content_copy' => Icons.content_copy,
    'content_paste' => Icons.content_paste,
    'undo' => Icons.undo,
    'redo' => Icons.redo,
    'swap_horiz' => Icons.swap_horiz,
    'view_carousel' => Icons.view_carousel_outlined,
    'monitor_heart' => Icons.monitor_heart_outlined,
    'desktop_windows' => Icons.desktop_windows_outlined,
    'screenshot' => Icons.screenshot_monitor,
    'security' => Icons.security,
    'lock' => Icons.lock_outline,
    'wake_display' => Icons.wb_sunny_rounded,
    'sleep_display' => Icons.dark_mode_outlined,
    'close' => Icons.close,
    'align_horizontal_left' => Icons.align_horizontal_left,
    'align_horizontal_right' => Icons.align_horizontal_right,
    'chevron_left' => Icons.chevron_left,
    'chevron_right' => Icons.chevron_right,
    'apps' => Icons.apps,
    'terminal' => Icons.terminal,
    'monitor' => Icons.monitor_outlined,
    'power_settings_new' => Icons.power_settings_new,
    'bedtime' => Icons.bedtime_outlined,
    'view_quilt' => Icons.view_quilt_outlined,
    _ => Icons.bolt_outlined,
  };
}

class MovableDock extends StatefulWidget {
  final DockProfile profile;
  final DockPlacementPref placement;
  final ValueChanged<DockPlacementPref> onPlacementChanged;
  final ValueChanged<DockItem> onItemTap;
  final VoidCallback onOpenEditor;
  final Widget? topAttachWidget;

  const MovableDock({
    super.key,
    required this.profile,
    required this.placement,
    required this.onPlacementChanged,
    required this.onItemTap,
    required this.onOpenEditor,
    this.topAttachWidget,
  });

  @override
  State<MovableDock> createState() => _MovableDockState();
}

class _MovableDockState extends State<MovableDock> {
  bool _hidden = false;
  Timer? _hideTimer;
  double _dragDyAccum = 0;

  @override
  void initState() {
    super.initState();
    _armAutoHide();
  }

  @override
  void didUpdateWidget(covariant MovableDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.profile.autoHide != oldWidget.profile.autoHide) {
      _armAutoHide();
    }
  }

  void _armAutoHide() {
    _hideTimer?.cancel();
    if (widget.profile.autoHide && !_hidden) {
      _hideTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _hidden = true);
      });
    }
  }

  void _reveal() {
    if (_hidden) setState(() => _hidden = false);
    _armAutoHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTop = widget.placement.edge == DockEdge.top;
    final alignX = (widget.placement.xFraction.clamp(0.0, 1.0) * 2.0) - 1.0;

    return Align(
      alignment: Alignment(alignX, isTop ? -1.0 : 1.0),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: _hidden
              ? GestureDetector(
                  key: const ValueKey('dock_handle'),
                  onTap: _reveal,
                  onVerticalDragUpdate: (d) {
                    if ((isTop && d.delta.dy > 4) ||
                        (!isTop && d.delta.dy < -4)) {
                      _reveal();
                    }
                  },
                  child: _DockGlass(
                    radius: 14,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                    child: Container(
                      width: 34,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white38,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                )
              : Column(
                  key: const ValueKey('dock_pill'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isTop && widget.topAttachWidget != null) ...[
                      widget.topAttachWidget!,
                      const SizedBox(height: 8),
                    ],
                    GestureDetector(
                      onPanStart: (_) {
                        _dragDyAccum = 0;
                        _hideTimer?.cancel();
                      },
                      onPanUpdate: (details) {
                        _dragDyAccum += details.delta.dy;
                        final screenW =
                            MediaQuery.of(context).size.width.clamp(1.0, 9999.0);
                        final nextX = (widget.placement.xFraction +
                                (details.delta.dx / screenW))
                            .clamp(0.0, 1.0);
                        var nextEdge = widget.placement.edge;
                        if (_dragDyAccum < -70) nextEdge = DockEdge.top;
                        if (_dragDyAccum > 70) nextEdge = DockEdge.bottom;
                        widget.onPlacementChanged(
                          DockPlacementPref(edge: nextEdge, xFraction: nextX),
                        );
                      },
                      onPanEnd: (_) => _armAutoHide(),
                      child: _DockGlass(
                        radius: 26,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 4),
                                child: Icon(
                                  Icons.drag_indicator,
                                  size: 16,
                                  color: Colors.white30,
                                ),
                              ),
                              for (final item in widget.profile.items)
                                InkWell(
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: () {
                                    _armAutoHide();
                                    widget.onItemTap(item);
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 9, vertical: 6),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        buildDockItemGlyph(item),
                                        const SizedBox(width: 5),
                                        Text(
                                          item.label,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              IconButton(
                                tooltip: 'Customize Dock & Panels',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.tune,
                                    size: 18, color: PocketDeskTheme.accent),
                                onPressed: widget.onOpenEditor,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (isTop && widget.topAttachWidget != null) ...[
                      const SizedBox(height: 8),
                      widget.topAttachWidget!,
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}

class _DockGlass extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  const _DockGlass({
    required this.child,
    required this.radius,
    required this.padding,
  });

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: radius,
      padding: padding,
      borderColor: const Color(0x2EFFFFFF),
      gradientColors: const [Color(0xEB181D2B), Color(0xEA0F131D)],
      child: ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0.0, 0.03, 0.96, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        child: child,
      ),
    );
  }
}
