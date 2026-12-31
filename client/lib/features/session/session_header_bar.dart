import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/protocol/models.dart';

/// Fixed height of the docked session header bar when expanded.
const double kSessionHeaderBarHeight = 40.0;

/// Slim, non-overlapping header strip placed strictly *above* the remote video
/// viewport so host top menus (macOS Apple / File / Edit / View / Window / Help
/// and desktop window controls) are never obstructed or accidentally blocked.
class SessionHeaderBar extends StatelessWidget {
  final String hostName;
  final String pathBadge;
  final String statusText;
  final String? focusedExecutable;
  final List<MonitorInfo> monitors;
  final String? activeMonitorId;
  final bool isOnVirtualDisplay;
  final bool showStatsOverlay;
  final bool dictating;
  final VoidCallback onDisconnect;
  final ValueChanged<String> onSelectMonitor;
  final VoidCallback onWakeDisplay;
  final VoidCallback onRefresh;
  final VoidCallback onToggleStats;
  final VoidCallback onCollapse;
  final VoidCallback onOpenMenu;

  const SessionHeaderBar({
    super.key,
    required this.hostName,
    required this.pathBadge,
    required this.statusText,
    required this.focusedExecutable,
    required this.monitors,
    required this.activeMonitorId,
    required this.isOnVirtualDisplay,
    required this.showStatsOverlay,
    required this.dictating,
    required this.onDisconnect,
    required this.onSelectMonitor,
    required this.onWakeDisplay,
    required this.onRefresh,
    required this.onToggleStats,
    required this.onCollapse,
    required this.onOpenMenu,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = '$hostName · $pathBadge'
        '${statusText == 'Connected' ? '' : ' · $statusText'}'
        '${focusedExecutable != null ? ' · $focusedExecutable' : ''}';

    return Container(
      height: kSessionHeaderBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
        color: Color(0xFF0C0F16),
        border: Border(
          bottom: BorderSide(color: Color(0x22FFFFFF), width: 1),
        ),
      ),
      child: Row(
        children: [
          Tooltip(
            message: 'Disconnect',
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onDisconnect,
              child: const Padding(
                padding: EdgeInsets.all(5),
                child: Icon(Icons.chevron_left, size: 18),
              ),
            ),
          ),
          const SizedBox(width: 4),
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: statusText == 'Connected'
                  ? PocketDeskTheme.online
                  : PocketDeskTheme.warning,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: Colors.white70,
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (monitors.length > 1) ...[
            PopupMenuButton<String>(
              tooltip: 'Select Display',
              color: PocketDeskTheme.bgElevated,
              onSelected: onSelectMonitor,
              itemBuilder: (_) => [
                for (final m in monitors)
                  PopupMenuItem(
                    value: m.id,
                    child: Row(
                      children: [
                        Icon(
                          m.id == activeMonitorId
                              ? Icons.check_circle
                              : Icons.monitor_outlined,
                          size: 16,
                          color: m.id == activeMonitorId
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
                padding: EdgeInsets.all(5),
                child: Icon(
                  Icons.monitor_outlined,
                  size: 16,
                  color: Colors.white70,
                ),
              ),
            ),
          ],
          _HeaderIconAction(
            tooltip: 'Wake Physical Display',
            icon: Icons.wb_sunny_rounded,
            color:
                isOnVirtualDisplay ? PocketDeskTheme.warning : Colors.white70,
            onTap: onWakeDisplay,
          ),
          _HeaderIconAction(
            tooltip: 'Refresh Screen / Reconnect',
            icon: Icons.refresh_rounded,
            color: Colors.white70,
            onTap: onRefresh,
          ),
          _HeaderIconAction(
            tooltip: 'Stats Overlay',
            icon: Icons.speed_rounded,
            color: showStatsOverlay ? PocketDeskTheme.accent : Colors.white70,
            onTap: onToggleStats,
          ),
          _HeaderIconAction(
            tooltip: 'Hide Top Bar (Fullscreen)',
            icon: Icons.keyboard_arrow_up_rounded,
            color: Colors.white70,
            onTap: onCollapse,
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'Session Controls & Power',
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onOpenMenu,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: PocketDeskTheme.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: PocketDeskTheme.accent.withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      dictating ? Icons.mic : Icons.tune_rounded,
                      size: 14,
                      color:
                          dictating ? Colors.redAccent : PocketDeskTheme.accent,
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
    );
  }
}

class _HeaderIconAction extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _HeaderIconAction({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }
}

/// Compact floating chip shown in the bottom-right corner when the top header
/// bar is collapsed for fullscreen viewing — keeping the host's top menu bar
/// completely unobstructed.
class CollapsedSessionHandle extends StatelessWidget {
  final bool connected;
  final bool dictating;
  final VoidCallback onExpand;
  final VoidCallback onOpenMenu;

  const CollapsedSessionHandle({
    super.key,
    required this.connected,
    required this.dictating,
    required this.onExpand,
    required this.onOpenMenu,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xCC151821),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x2EFFFFFF)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: 'Show Top Bar',
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: onExpand,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: connected
                                ? PocketDeskTheme.online
                                : PocketDeskTheme.warning,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        const Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: Colors.white70,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Container(width: 1, height: 14, color: Colors.white12),
              Tooltip(
                message: 'Session Controls & Power',
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: onOpenMenu,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          dictating ? Icons.mic : Icons.tune_rounded,
                          size: 14,
                          color: dictating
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
    );
  }
}
