import 'dart:ui';

import 'package:flutter/material.dart';

import '../core/protocol/models.dart';
import 'theme.dart';

/// Translucent frosted surface matching PocketDesk's dark glass design language.
class GlassSurface extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final double borderWidth;
  final List<Color>? gradientColors;

  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 20,
    this.padding = EdgeInsets.zero,
    this.borderColor,
    this.borderWidth = 1.0,
    this.gradientColors,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: borderColor ?? PocketDeskTheme.border,
              width: borderWidth,
            ),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: gradientColors ??
                  const [
                    Color(0xE6181D2B),
                    Color(0xE010131C),
                  ],
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Compact pill chip used for connection path, telemetry, and status badges.
class StatusPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color color;
  final Color? backgroundColor;

  const StatusPill({
    super.key,
    this.icon,
    required this.label,
    this.color = Colors.white70,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor ?? color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// Reusable modern PC card for both live HomeScreen and golden preview tests.
class HostDeviceCard extends StatelessWidget {
  final String name;
  final String subtitle;
  final HostStatus status;
  final ConnectionPath path;
  final bool hasWolProxy;
  final bool tailscaleReady;
  final VoidCallback onConnect;
  final VoidCallback? onWake;
  final PopupMenuButton<String>? overflowMenu;
  final VoidCallback? onOverflowTap;

  const HostDeviceCard({
    super.key,
    required this.name,
    required this.subtitle,
    required this.status,
    required this.path,
    this.hasWolProxy = false,
    this.tailscaleReady = false,
    required this.onConnect,
    this.onWake,
    this.overflowMenu,
    this.onOverflowTap,
  });

  @override
  Widget build(BuildContext context) {
    final statusColor = switch (status) {
      HostStatus.online => PocketDeskTheme.online,
      HostStatus.waking => PocketDeskTheme.warning,
      HostStatus.asleep => PocketDeskTheme.warning,
      HostStatus.offline => PocketDeskTheme.offline,
    };
    final statusLabel = switch (status) {
      HostStatus.online => 'Online',
      HostStatus.waking => 'Waking…',
      HostStatus.asleep => 'Asleep',
      HostStatus.offline => 'Offline',
    };
    final (pathLabel, pathIcon, pathColor) = switch (path) {
      ConnectionPath.lan => ('LAN Direct', Icons.lan_outlined, PocketDeskTheme.accent),
      ConnectionPath.tailscale => ('Tailscale', Icons.hub_outlined, const Color(0xFF93C5FD)),
      ConnectionPath.unknown => ('Unreachable', Icons.cloud_off_outlined, PocketDeskTheme.offline),
    };
    final isOnline = status == HostStatus.online;
    final isWaking = status == HostStatus.waking;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isOnline
              ? PocketDeskTheme.accent.withValues(alpha: 0.28)
              : PocketDeskTheme.border,
        ),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF171C28), Color(0xFF10131C)],
        ),
        boxShadow: isOnline
            ? [
                BoxShadow(
                  color: PocketDeskTheme.accent.withValues(alpha: 0.06),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Miniature desktop live/last-frame thumbnail preview
              Container(
                width: 56,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white12),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: isOnline
                        ? const [Color(0xFF19324A), Color(0xFF0E1624)]
                        : const [Color(0xFF181C26), Color(0xFF0E1016)],
                  ),
                ),
                child: Stack(
                  children: [
                    // Subtle miniature app window chrome
                    Positioned(
                      left: 7,
                      top: 7,
                      right: 12,
                      bottom: 8,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          color: Colors.white.withValues(alpha: isOnline ? 0.09 : 0.04),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.08),
                            width: 0.7,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: statusColor.withValues(alpha: 0.6),
                              blurRadius: 6,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: statusColor,
                          ),
                        ),
                        const Text(' · ', style: TextStyle(color: Colors.white30)),
                        Expanded(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white54,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      StatusPill(icon: pathIcon, label: pathLabel, color: pathColor),
                      const SizedBox(width: 2),
                      if (overflowMenu != null)
                        overflowMenu!
                      else
                        IconButton(
                          tooltip: 'Host options',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 28, minHeight: 28),
                          icon: const Icon(Icons.more_horiz,
                              size: 18, color: Colors.white60),
                          onPressed: onOverflowTap ?? () {},
                        ),
                    ],
                  ),
                  if (tailscaleReady && path != ConnectionPath.tailscale)
                    const Padding(
                      padding: EdgeInsets.only(top: 5, right: 2),
                      child: StatusPill(
                        icon: Icons.hub_outlined,
                        label: 'Tailscale Ready',
                        color: Color(0xFF93C5FD),
                      ),
                    ),
                  if (hasWolProxy)
                    const Padding(
                      padding: EdgeInsets.only(top: 4, right: 4),
                      child: Text(
                        'WoL Proxy Ready',
                        style: TextStyle(fontSize: 10, color: Colors.white38),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 13),
          Row(
            children: [
              Expanded(
                child: isOnline
                    ? FilledButton.icon(
                        onPressed: onConnect,
                        icon: const Icon(Icons.play_arrow_rounded, size: 19),
                        label: const Text('Connect'),
                      )
                    : OutlinedButton.icon(
                        onPressed: onConnect,
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: const Text('Connect'),
                      ),
              ),
              const SizedBox(width: 10),
              if (!isOnline)
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: isWaking ? null : onWake,
                    style: FilledButton.styleFrom(
                      backgroundColor: isWaking
                          ? PocketDeskTheme.warning.withValues(alpha: 0.14)
                          : PocketDeskTheme.accent.withValues(alpha: 0.16),
                      foregroundColor: isWaking
                          ? PocketDeskTheme.warning
                          : PocketDeskTheme.accent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                        side: BorderSide(
                          color: (isWaking
                                  ? PocketDeskTheme.warning
                                  : PocketDeskTheme.accent)
                              .withValues(alpha: 0.35),
                        ),
                      ),
                    ),
                    icon: isWaking
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: PocketDeskTheme.warning,
                            ),
                          )
                        : const Icon(Icons.power_settings_new, size: 17),
                    label: Text(isWaking ? 'Waking…' : 'Wake PC'),
                  ),
                )
              else
                OutlinedButton(
                  onPressed: onWake,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(46, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: const Icon(Icons.power_settings_new, size: 18),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Top session status HUD pill shared between SessionScreen and preview tests.
class SessionHudPill extends StatelessWidget {
  final String hostName;
  final String pathLabel;
  final String? activeApp;
  final String? statsSummary;
  final bool isOnline;
  final VoidCallback? onBack;

  const SessionHudPill({
    super.key,
    required this.hostName,
    required this.pathLabel,
    this.activeApp,
    this.statsSummary,
    this.isOnline = true,
    this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      radius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onBack != null) ...[
            GestureDetector(
              onTap: onBack,
              child: const Icon(Icons.arrow_back_ios_new_rounded,
                  size: 13, color: Colors.white70),
            ),
            const SizedBox(width: 7),
          ],
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isOnline ? PocketDeskTheme.online : PocketDeskTheme.warning,
              boxShadow: [
                BoxShadow(
                  color: (isOnline
                          ? PocketDeskTheme.online
                          : PocketDeskTheme.warning)
                      .withValues(alpha: 0.7),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          const SizedBox(width: 7),
          Text(
            hostName,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.1,
            ),
          ),
          const Text(' · ', style: TextStyle(color: Colors.white30, fontSize: 11)),
          Text(
            pathLabel,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: PocketDeskTheme.accent,
            ),
          ),
          if (activeApp != null && activeApp!.isNotEmpty) ...[
            const Text(' · ', style: TextStyle(color: Colors.white30, fontSize: 11)),
            Text(
              activeApp!,
              style: const TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
          ],
          if (statsSummary != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                statsSummary!,
                style: const TextStyle(
                  fontSize: 10,
                  fontFeatures: [FontFeature.tabularFigures()],
                  color: Colors.white70,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
