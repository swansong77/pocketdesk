import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../protocol/models.dart';

enum DockEdge { top, bottom }

enum DockItemKind { shortcut, hostApp, customCommand, action }

enum PanelType { trackpad, scrollStrip, shortcutGrid, mediaVolume, zoomSlider }

enum VideoAlignment { topOrLeft, center, bottomOrRight }

class DockItem {
  final String id;
  final String label;
  final String icon;
  final DockItemKind kind;
  final List<String> keys;
  final String? appId;
  final String? executable;
  final String? command;
  final String? action;
  final String? iconPngB64;

  const DockItem({
    required this.id,
    required this.label,
    required this.icon,
    required this.kind,
    this.keys = const [],
    this.appId,
    this.executable,
    this.command,
    this.action,
    this.iconPngB64,
  });

  factory DockItem.fromJson(Map<String, dynamic> json) {
    final itemMap = json['item'] as Map<String, dynamic>? ?? json;
    final kindStr = itemMap['kind'] as String? ?? 'action';
    final kind = switch (kindStr) {
      'shortcut' => DockItemKind.shortcut,
      'host_app' => DockItemKind.hostApp,
      'custom_command' => DockItemKind.customCommand,
      _ => DockItemKind.action,
    };
    return DockItem(
      id: json['id'] as String,
      label: json['label'] as String,
      icon: json['icon'] as String? ?? 'bolt',
      kind: kind,
      keys: List<String>.from(itemMap['keys'] as List? ?? const []),
      appId: itemMap['app_id'] as String?,
      executable: itemMap['executable'] as String?,
      command: itemMap['command'] as String?,
      action: itemMap['action'] as String?,
      iconPngB64: itemMap['icon_png_b64'] as String? ?? json['icon_png_b64'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    final itemPayload = switch (kind) {
      DockItemKind.shortcut => {'kind': 'shortcut', 'keys': keys},
      DockItemKind.hostApp => {
          'kind': 'host_app',
          'app_id': appId ?? '',
          'executable': executable ?? '',
          if (iconPngB64 != null && iconPngB64!.isNotEmpty)
            'icon_png_b64': iconPngB64,
        },
      DockItemKind.customCommand => {
          'kind': 'custom_command',
          'command': command ?? '',
        },
      DockItemKind.action => {'kind': 'action', 'action': action ?? ''},
    };
    return {
      'id': id,
      'label': label,
      'icon': icon,
      'item': itemPayload,
    };
  }
}

class DockPlacementPref {
  final DockEdge edge;
  final double xFraction;

  const DockPlacementPref({
    this.edge = DockEdge.bottom,
    this.xFraction = 0.5,
  });

  factory DockPlacementPref.fromJson(Map<String, dynamic> json) {
    return DockPlacementPref(
      edge: json['edge'] == 'top' ? DockEdge.top : DockEdge.bottom,
      xFraction: (json['x_fraction'] as num?)?.toDouble() ?? 0.5,
    );
  }

  Map<String, dynamic> toJson() => {
        'edge': edge == DockEdge.top ? 'top' : 'bottom',
        'x_fraction': xFraction,
      };
}

class DockProfile {
  final String id;
  final String? hostId;
  final String name;
  final DockEdge edge;
  final double xFraction;
  final bool autoHide;
  final List<DockItem> items;

  const DockProfile({
    required this.id,
    this.hostId,
    required this.name,
    this.edge = DockEdge.bottom,
    this.xFraction = 0.5,
    this.autoHide = false,
    required this.items,
  });

  DockProfile copyWith({
    String? name,
    DockEdge? edge,
    double? xFraction,
    bool? autoHide,
    List<DockItem>? items,
  }) {
    return DockProfile(
      id: id,
      hostId: hostId,
      name: name ?? this.name,
      edge: edge ?? this.edge,
      xFraction: xFraction ?? this.xFraction,
      autoHide: autoHide ?? this.autoHide,
      items: items ?? this.items,
    );
  }

  factory DockProfile.fromJson(Map<String, dynamic> json) {
    return DockProfile(
      id: json['id'] as String,
      hostId: json['host_id'] as String?,
      name: json['name'] as String,
      edge: json['edge'] == 'top' ? DockEdge.top : DockEdge.bottom,
      xFraction: (json['x_fraction'] as num?)?.toDouble() ?? 0.5,
      autoHide: json['auto_hide'] as bool? ?? false,
      items: (json['items'] as List? ?? const [])
          .map((e) => DockItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'host_id': hostId,
        'name': name,
        'edge': edge == DockEdge.top ? 'top' : 'bottom',
        'x_fraction': xFraction,
        'auto_hide': autoHide,
        'items': items.map((e) => e.toJson()).toList(),
      };
}

class AppProfileRule {
  final String hostId;
  final String matchExecutable;
  final String profileId;

  const AppProfileRule({
    required this.hostId,
    required this.matchExecutable,
    required this.profileId,
  });

  factory AppProfileRule.fromJson(Map<String, dynamic> json) {
    return AppProfileRule(
      hostId: json['host_id'] as String,
      matchExecutable: json['match_executable'] as String,
      profileId: json['profile_id'] as String,
    );
  }

  Map<String, dynamic> toJson() => {
        'host_id': hostId,
        'match_executable': matchExecutable,
        'profile_id': profileId,
      };
}

class LetterboxConfig {
  final bool enabled;
  final VideoAlignment alignment;
  final List<PanelType> priorityOrder;
  final List<DockItem> shortcutGridItems;

  const LetterboxConfig({
    this.enabled = true,
    this.alignment = VideoAlignment.topOrLeft,
    this.priorityOrder = const [
      PanelType.trackpad,
      PanelType.scrollStrip,
      PanelType.shortcutGrid,
      PanelType.mediaVolume,
      PanelType.zoomSlider,
    ],
    required this.shortcutGridItems,
  });

  LetterboxConfig copyWith({
    bool? enabled,
    VideoAlignment? alignment,
    List<PanelType>? priorityOrder,
    List<DockItem>? shortcutGridItems,
  }) {
    return LetterboxConfig(
      enabled: enabled ?? this.enabled,
      alignment: alignment ?? this.alignment,
      priorityOrder: priorityOrder ?? this.priorityOrder,
      shortcutGridItems: shortcutGridItems ?? this.shortcutGridItems,
    );
  }

  factory LetterboxConfig.fromJson(Map<String, dynamic> json) {
    final rawPriority = List<String>.from(
      json['priority_order'] as List? ?? const [],
    );
    final priority = rawPriority.map(_panelFromWire).toList();
    return LetterboxConfig(
      enabled: json['enabled'] as bool? ?? true,
      alignment: switch (json['alignment']) {
        'center' => VideoAlignment.center,
        'bottom_or_right' => VideoAlignment.bottomOrRight,
        _ => VideoAlignment.topOrLeft,
      },
      priorityOrder: priority.isEmpty
          ? const [
              PanelType.trackpad,
              PanelType.scrollStrip,
              PanelType.shortcutGrid,
              PanelType.mediaVolume,
              PanelType.zoomSlider,
            ]
          : priority,
      shortcutGridItems: (json['shortcut_grid_items'] as List? ?? const [])
          .map((e) => DockItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'alignment': switch (alignment) {
          VideoAlignment.topOrLeft => 'top_or_left',
          VideoAlignment.center => 'center',
          VideoAlignment.bottomOrRight => 'bottom_or_right',
        },
        'priority_order': priorityOrder.map(_panelToWire).toList(),
        'shortcut_grid_items':
            shortcutGridItems.map((e) => e.toJson()).toList(),
      };

  static PanelType _panelFromWire(String s) => switch (s) {
        'trackpad' => PanelType.trackpad,
        'scroll_strip' => PanelType.scrollStrip,
        'shortcut_grid' => PanelType.shortcutGrid,
        'media_volume' => PanelType.mediaVolume,
        'zoom_slider' => PanelType.zoomSlider,
        _ => PanelType.trackpad,
      };

  static String _panelToWire(PanelType p) => switch (p) {
        PanelType.trackpad => 'trackpad',
        PanelType.scrollStrip => 'scroll_strip',
        PanelType.shortcutGrid => 'shortcut_grid',
        PanelType.mediaVolume => 'media_volume',
        PanelType.zoomSlider => 'zoom_slider',
      };
}

class DockLayoutBundle {
  final int schemaVersion;
  final List<DockProfile> profiles;
  final List<AppProfileRule> appRules;
  final LetterboxConfig letterbox;
  final Map<String, DockPlacementPref> orientationPositions;

  const DockLayoutBundle({
    this.schemaVersion = protocolVersion,
    required this.profiles,
    this.appRules = const [],
    required this.letterbox,
    this.orientationPositions = const {},
  });

  factory DockLayoutBundle.defaults() {
    return DockLayoutBundle(
      profiles: [
        DockProfile(
          id: 'default',
          name: 'Default',
          items: [
            const DockItem(
              id: 'act_pointer',
              label: 'Pointer',
              icon: 'mouse',
              kind: DockItemKind.action,
              action: 'toggle_pointer_mode',
            ),
            const DockItem(
              id: 'act_keyboard',
              label: 'Keys',
              icon: 'keyboard',
              kind: DockItemKind.action,
              action: 'toggle_keyboard',
            ),
            const DockItem(
              id: 'act_fit',
              label: 'Fit',
              icon: 'fit_screen',
              kind: DockItemKind.action,
              action: 'fit_screen',
            ),
            const DockItem(
              id: 'act_tools',
              label: 'Tools',
              icon: 'widgets',
              kind: DockItemKind.action,
              action: 'toggle_tool_overlay',
            ),
            presetShortcuts[0], // Copy
            presetShortcuts[1], // Paste
            presetShortcuts[4], // Alt+Tab
          ],
        ),
      ],
      letterbox: LetterboxConfig(
        shortcutGridItems: [
          presetShortcuts[0], // Copy
          presetShortcuts[1], // Paste
          presetShortcuts[2], // Undo
          presetShortcuts[3], // Redo
          presetShortcuts[4], // Alt+Tab
          presetShortcuts[6], // Task Manager
          presetShortcuts[7], // Show Desktop
          presetShortcuts[8], // Screenshot
        ],
      ),
    );
  }

  DockProfile resolveActiveProfile({
    required String hostId,
    String? focusedExecutable,
    String? pinnedProfileId,
  }) {
    if (pinnedProfileId != null) {
      final pinned = profiles.where((p) => p.id == pinnedProfileId).firstOrNull;
      if (pinned != null) return pinned;
    }

    if (focusedExecutable != null && focusedExecutable.isNotEmpty) {
      final exeLower = focusedExecutable.toLowerCase();
      final matchedRule = appRules
          .where((r) =>
              r.hostId == hostId &&
              exeLower.contains(r.matchExecutable.toLowerCase()))
          .firstOrNull;
      if (matchedRule != null) {
        final appProfile =
            profiles.where((p) => p.id == matchedRule.profileId).firstOrNull;
        if (appProfile != null) return appProfile;
      }
    }

    final ruleProfileIds = appRules.map((r) => r.profileId).toSet();
    return profiles
            .where((p) => p.hostId == hostId && !ruleProfileIds.contains(p.id))
            .firstOrNull ??
        profiles.where((p) => p.hostId == null).firstOrNull ??
        profiles.first;
  }

  String toJsonPretty() => const JsonEncoder.withIndent('  ').convert({
        'schema_version': schemaVersion,
        'profiles': profiles.map((p) => p.toJson()).toList(),
        'app_rules': appRules.map((r) => r.toJson()).toList(),
        'letterbox': letterbox.toJson(),
        'orientation_positions':
            orientationPositions.map((k, v) => MapEntry(k, v.toJson())),
      });

  factory DockLayoutBundle.fromJsonString(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final ver = map['schema_version'] as int? ?? 0;
    if (ver != protocolVersion) {
      throw FormatException('Unsupported dock schema_version: $ver');
    }
    final profiles = (map['profiles'] as List? ?? const [])
        .map((e) => DockProfile.fromJson(e as Map<String, dynamic>))
        .toList();
    if (profiles.isEmpty) {
      throw const FormatException('Dock layout must contain at least 1 profile');
    }
    final rules = (map['app_rules'] as List? ?? const [])
        .map((e) => AppProfileRule.fromJson(e as Map<String, dynamic>))
        .toList();
    final letterbox = LetterboxConfig.fromJson(
      map['letterbox'] as Map<String, dynamic>? ?? const {},
    );
    final rawPos =
        map['orientation_positions'] as Map<String, dynamic>? ?? const {};
    final pos = rawPos.map(
      (k, v) => MapEntry(
        k,
        DockPlacementPref.fromJson(v as Map<String, dynamic>),
      ),
    );
    return DockLayoutBundle(
      schemaVersion: ver,
      profiles: profiles,
      appRules: rules,
      letterbox: letterbox,
      orientationPositions: pos,
    );
  }
}

class DockRepository {
  static const _storageKey = 'pd_dock_layout_bundle_v1';

  Future<DockLayoutBundle> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      return DockLayoutBundle.defaults();
    }
    try {
      return DockLayoutBundle.fromJsonString(raw);
    } catch (_) {
      return DockLayoutBundle.defaults();
    }
  }

  Future<void> save(DockLayoutBundle bundle) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, bundle.toJsonPretty());
  }
}

const List<DockItem> presetShortcuts = [
  DockItem(
    id: 'preset_copy',
    label: 'Copy',
    icon: 'content_copy',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'KeyC'],
  ),
  DockItem(
    id: 'preset_paste',
    label: 'Paste',
    icon: 'content_paste',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'KeyV'],
  ),
  DockItem(
    id: 'preset_undo',
    label: 'Undo',
    icon: 'undo',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'KeyZ'],
  ),
  DockItem(
    id: 'preset_redo',
    label: 'Redo',
    icon: 'redo',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'KeyY'],
  ),
  DockItem(
    id: 'preset_alt_tab',
    label: 'Alt+Tab',
    icon: 'swap_horiz',
    kind: DockItemKind.shortcut,
    keys: ['AltLeft', 'Tab'],
  ),
  DockItem(
    id: 'preset_win_tab',
    label: 'Win+Tab',
    icon: 'view_carousel',
    kind: DockItemKind.shortcut,
    keys: ['MetaLeft', 'Tab'],
  ),
  DockItem(
    id: 'preset_task_mgr',
    label: 'Task Mgr',
    icon: 'monitor_heart',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'ShiftLeft', 'Escape'],
  ),
  DockItem(
    id: 'preset_show_desktop',
    label: 'Desktop',
    icon: 'desktop_windows',
    kind: DockItemKind.shortcut,
    keys: ['MetaLeft', 'KeyD'],
  ),
  DockItem(
    id: 'preset_screenshot',
    label: 'Snip',
    icon: 'screenshot',
    kind: DockItemKind.shortcut,
    keys: ['MetaLeft', 'ShiftLeft', 'KeyS'],
  ),
  DockItem(
    id: 'preset_cad',
    label: 'Ctrl+Alt+Del',
    icon: 'security',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'AltLeft', 'Delete'],
  ),
  DockItem(
    id: 'preset_lock',
    label: 'Lock',
    icon: 'lock',
    kind: DockItemKind.shortcut,
    keys: ['MetaLeft', 'KeyL'],
  ),
  DockItem(
    id: 'preset_close',
    label: 'Close',
    icon: 'close',
    kind: DockItemKind.shortcut,
    keys: ['AltLeft', 'F4'],
  ),
  DockItem(
    id: 'preset_snap_left',
    label: 'Snap L',
    icon: 'align_horizontal_left',
    kind: DockItemKind.shortcut,
    keys: ['MetaLeft', 'ArrowLeft'],
  ),
  DockItem(
    id: 'preset_snap_right',
    label: 'Snap R',
    icon: 'align_horizontal_right',
    kind: DockItemKind.shortcut,
    keys: ['MetaLeft', 'ArrowRight'],
  ),
  DockItem(
    id: 'preset_vdesktop_left',
    label: 'Desk ◀',
    icon: 'chevron_left',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'MetaLeft', 'ArrowLeft'],
  ),
  DockItem(
    id: 'preset_vdesktop_right',
    label: 'Desk ▶',
    icon: 'chevron_right',
    kind: DockItemKind.shortcut,
    keys: ['ControlLeft', 'MetaLeft', 'ArrowRight'],
  ),
];

/// Translates built-in Windows/PC preset shortcuts to macOS equivalents when connected to a macOS host.
List<String> resolvePresetKeysForHost(DockItem item, {required bool isMacHost}) {
  if (!isMacHost) return item.keys;
  return switch (item.id) {
    'preset_copy' => const ['MetaLeft', 'KeyC'],
    'preset_paste' => const ['MetaLeft', 'KeyV'],
    'preset_undo' => const ['MetaLeft', 'KeyZ'],
    'preset_redo' => const ['MetaLeft', 'ShiftLeft', 'KeyZ'],
    'preset_alt_tab' => const ['MetaLeft', 'Tab'],
    'preset_win_tab' => const ['ControlLeft', 'ArrowUp'],
    'preset_task_mgr' => const ['AltLeft', 'MetaLeft', 'Escape'],
    'preset_show_desktop' => const ['F11'],
    'preset_screenshot' => const ['MetaLeft', 'ShiftLeft', 'Digit4'],
    'preset_lock' => const ['ControlLeft', 'MetaLeft', 'KeyQ'],
    'preset_close' => const ['MetaLeft', 'KeyW'],
    'preset_vdesktop_left' => const ['ControlLeft', 'ArrowLeft'],
    'preset_vdesktop_right' => const ['ControlLeft', 'ArrowRight'],
    _ => item.keys,
  };
}
