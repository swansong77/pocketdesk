import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/config/app_logger.dart';
import '../../core/config/dock_config.dart';
import '../../core/input/keyboard_bridge.dart';
import '../../core/transport/webrtc_session.dart';
import '../session/movable_dock.dart';

class DockEditorSheet extends StatefulWidget {
  final String hostId;
  final DockLayoutBundle bundle;
  final DockProfile activeProfile;
  final PocketDeskSession session;
  final ValueChanged<DockLayoutBundle> onBundleUpdated;

  const DockEditorSheet({
    super.key,
    required this.hostId,
    required this.bundle,
    required this.activeProfile,
    required this.session,
    required this.onBundleUpdated,
  });

  @override
  State<DockEditorSheet> createState() => _DockEditorSheetState();
}

class _DockEditorSheetState extends State<DockEditorSheet>
    with SingleTickerProviderStateMixin {
  late TabController _tabs;
  late DockLayoutBundle _bundle;
  late String _editingProfileId;
  List<Map<String, dynamic>> _hostApps = const [];
  StreamSubscription<List<Map<String, dynamic>>>? _appsSub;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _bundle = widget.bundle;
    _editingProfileId = widget.activeProfile.id;
    _appsSub = widget.session.appsListStream.listen((apps) {
      if (mounted) setState(() => _hostApps = apps);
    });
    widget.session.requestAppsList();
  }

  DockProfile get _editingProfile =>
      _bundle.profiles.where((p) => p.id == _editingProfileId).firstOrNull ??
      _bundle.profiles.first;

  void _commit(DockLayoutBundle next) {
    setState(() => _bundle = next);
    widget.onBundleUpdated(next);
  }

  void _updateEditingProfile(DockProfile updated) {
    final profiles = _bundle.profiles
        .map((p) => p.id == updated.id ? updated : p)
        .toList();
    _commit(DockLayoutBundle(
      schemaVersion: _bundle.schemaVersion,
      profiles: profiles,
      appRules: _bundle.appRules,
      letterbox: _bundle.letterbox,
      orientationPositions: _bundle.orientationPositions,
    ));
  }

  Future<void> _openShortcutRecorder({bool toLetterboxGrid = false}) async {
    final labelCtrl = TextEditingController(text: 'Custom');
    const selectedIcon = 'bolt';
    final recordedKeys = <String>[];
    final focusNode = FocusNode();

    final created = await showDialog<DockItem>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Shortcut Recorder'),
          content: KeyboardListener(
            focusNode: focusNode,
            autofocus: true,
            onKeyEvent: (evt) {
              if (evt is KeyDownEvent) {
                final dom = KeyboardBridge.eventToDomCode(evt);
                if (dom != null && !recordedKeys.contains(dom)) {
                  setDialogState(() => recordedKeys.add(dom));
                }
              }
            },
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: labelCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Label',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Tap keys below or press keys on a physical keyboard:',
                    style: TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final k in recordedKeys)
                        Chip(
                          label: Text(k),
                          onDeleted: () =>
                              setDialogState(() => recordedKeys.remove(k)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final pair in const [
                        ('Ctrl', 'ControlLeft'),
                        ('Alt', 'AltLeft'),
                        ('Shift', 'ShiftLeft'),
                        ('Win', 'MetaLeft'),
                        ('Tab', 'Tab'),
                        ('Esc', 'Escape'),
                        ('Space', 'Space'),
                        ('Enter', 'Enter'),
                        ('C', 'KeyC'),
                        ('V', 'KeyV'),
                        ('Z', 'KeyZ'),
                        ('S', 'KeyS'),
                        ('F4', 'F4'),
                      ])
                        ActionChip(
                          label: Text(pair.$1),
                          onPressed: () {
                            if (!recordedKeys.contains(pair.$2)) {
                              setDialogState(() => recordedKeys.add(pair.$2));
                            }
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: recordedKeys.isEmpty
                  ? null
                  : () {
                      Navigator.pop(
                        ctx,
                        DockItem(
                          id: 'sc_${DateTime.now().millisecondsSinceEpoch}',
                          label: labelCtrl.text.trim().isEmpty
                              ? 'Shortcut'
                              : labelCtrl.text.trim(),
                          icon: selectedIcon,
                          kind: DockItemKind.shortcut,
                          keys: List<String>.from(recordedKeys),
                        ),
                      );
                    },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    labelCtrl.dispose();
    focusNode.dispose();

    if (created != null) {
      if (toLetterboxGrid) {
        final nextGrid = [..._bundle.letterbox.shortcutGridItems, created];
        _commit(DockLayoutBundle(
          schemaVersion: _bundle.schemaVersion,
          profiles: _bundle.profiles,
          appRules: _bundle.appRules,
          letterbox: _bundle.letterbox.copyWith(shortcutGridItems: nextGrid),
          orientationPositions: _bundle.orientationPositions,
        ));
      } else {
        _updateEditingProfile(
          _editingProfile.copyWith(
            items: [..._editingProfile.items, created],
          ),
        );
      }
    }
  }

  Future<void> _openImportExportDialog() async {
    final ctrl = TextEditingController(text: _bundle.toJsonPretty());
    final imported = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dock Layout JSON (Import / Export)'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            maxLines: 14,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Apply JSON'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (imported != null) {
      try {
        final parsed = DockLayoutBundle.fromJsonString(imported);
        _commit(parsed);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Invalid layout JSON: $e')),
          );
        }
      }
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _appsSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prof = _editingProfile;
    final lb = _bundle.letterbox;

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.78,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Dock & Smart Panels',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton.icon(
                  onPressed: _openImportExportDialog,
                  icon: const Icon(Icons.code, size: 18),
                  label: const Text('JSON'),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabs,
            isScrollable: true,
            tabs: const [
              Tab(text: 'Dock Items'),
              Tab(text: 'PC Apps'),
              Tab(text: 'Letterbox Panels'),
              Tab(text: 'Per-App Rules'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                // Tab 1: Dock items reorder + presets + recorder + auto-hide
                Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      title: const Text('Auto-hide dock (edge swipe to return)'),
                      value: prof.autoHide,
                      onChanged: (v) =>
                          _updateEditingProfile(prof.copyWith(autoHide: v)),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _openShortcutRecorder(),
                            icon: const Icon(Icons.keyboard, size: 16),
                            label: const Text('Record Shortcut'),
                          ),
                          const SizedBox(width: 8),
                          PopupMenuButton<DockItem>(
                            onSelected: (item) => _updateEditingProfile(
                              prof.copyWith(items: [...prof.items, item]),
                            ),
                            itemBuilder: (_) => [
                              for (final p in presetShortcuts)
                                PopupMenuItem(value: p, child: Text(p.label)),
                            ],
                            child: const Chip(label: Text('+ Preset')),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ReorderableListView.builder(
                        itemCount: prof.items.length,
                        onReorderItem: (oldIdx, newIdx) {
                          final items = List<DockItem>.from(prof.items);
                          final moved = items.removeAt(oldIdx);
                          items.insert(newIdx, moved);
                          _updateEditingProfile(prof.copyWith(items: items));
                        },
                        itemBuilder: (_, i) {
                          final item = prof.items[i];
                          return ListTile(
                            key: ValueKey(item.id),
                            leading: buildDockItemGlyph(item, size: 22),
                            title: Text(item.label),
                            subtitle: Text(item.kind.name),
                            trailing: IconButton(
                              tooltip: 'Remove item',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () {
                                final items = List<DockItem>.from(prof.items)
                                  ..removeAt(i);
                                _updateEditingProfile(
                                    prof.copyWith(items: items));
                              },
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),

                // Tab 2: Installed PC Apps + Custom Command
                Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.terminal),
                      title: const Text('Pin Custom Command / Path'),
                      onTap: () async {
                        final labelCtrl = TextEditingController();
                        final cmdCtrl = TextEditingController();
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Custom Command'),
                            content: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextField(
                                  controller: labelCtrl,
                                  decoration: const InputDecoration(
                                      labelText: 'Button Label'),
                                ),
                                TextField(
                                  controller: cmdCtrl,
                                  decoration: const InputDecoration(
                                      labelText: 'Executable or Command'),
                                ),
                              ],
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Pin'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true && cmdCtrl.text.trim().isNotEmpty) {
                          _updateEditingProfile(
                            prof.copyWith(items: [
                              ...prof.items,
                              DockItem(
                                id: 'cmd_${DateTime.now().millisecondsSinceEpoch}',
                                label: labelCtrl.text.trim().isEmpty
                                    ? 'Run'
                                    : labelCtrl.text.trim(),
                                icon: 'terminal',
                                kind: DockItemKind.customCommand,
                                command: cmdCtrl.text.trim(),
                              ),
                            ]),
                          );
                        }
                        labelCtrl.dispose();
                        cmdCtrl.dispose();
                      },
                    ),
                    Expanded(
                      child: _hostApps.isEmpty
                          ? const Center(
                              child: Text('Waiting for PC app list...'),
                            )
                          : ListView.builder(
                              itemCount: _hostApps.length,
                              itemBuilder: (_, idx) {
                                final app = _hostApps[idx];
                                return ListTile(
                                  leading: _buildAppIcon(app['icon_png_b64'] as String?),
                                  title: Text(app['name'] as String? ?? ''),
                                  subtitle: Text(
                                      app['executable'] as String? ?? ''),
                                  trailing: const Icon(Icons.add),
                                  onTap: () {
                                    _updateEditingProfile(
                                      prof.copyWith(items: [
                                        ...prof.items,
                                        DockItem(
                                          id: 'app_${app['executable']}_${DateTime.now().millisecondsSinceEpoch}',
                                          label:
                                              app['name'] as String? ?? 'App',
                                          icon: 'apps',
                                          kind: DockItemKind.hostApp,
                                          appId: app['id'] as String?,
                                          executable:
                                              app['executable'] as String?,
                                          iconPngB64:
                                              app['icon_png_b64'] as String?,
                                        ),
                                      ]),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                          content: Text(
                                              'Pinned ${app['name']} to dock')),
                                    );
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),

                // Tab 3: Letterbox Tool Panels priority & shortcut grid
                Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      title: const Text('Fill black-bar space with smart panels'),
                      value: lb.enabled,
                      onChanged: (v) => _commit(DockLayoutBundle(
                        schemaVersion: _bundle.schemaVersion,
                        profiles: _bundle.profiles,
                        appRules: _bundle.appRules,
                        letterbox: lb.copyWith(enabled: v),
                        orientationPositions: _bundle.orientationPositions,
                      )),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          const Text('Screen Align: '),
                          SegmentedButton<VideoAlignment>(
                            segments: const [
                              ButtonSegment(
                                  value: VideoAlignment.topOrLeft,
                                  label: Text('Top/L')),
                              ButtonSegment(
                                  value: VideoAlignment.center,
                                  label: Text('Center')),
                              ButtonSegment(
                                  value: VideoAlignment.bottomOrRight,
                                  label: Text('Bot/R')),
                            ],
                            selected: {lb.alignment},
                            onSelectionChanged: (sel) {
                              _commit(DockLayoutBundle(
                                schemaVersion: _bundle.schemaVersion,
                                profiles: _bundle.profiles,
                                appRules: _bundle.appRules,
                                letterbox: lb.copyWith(alignment: sel.first),
                                orientationPositions:
                                    _bundle.orientationPositions,
                              ));
                            },
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: FilledButton.tonalIcon(
                        onPressed: () =>
                            _openShortcutRecorder(toLetterboxGrid: true),
                        icon: const Icon(Icons.grid_view, size: 16),
                        label: const Text('Add to Shortcut Grid Panel'),
                      ),
                    ),
                    Expanded(
                      child: ReorderableListView.builder(
                        itemCount: lb.priorityOrder.length,
                        onReorderItem: (oldIdx, newIdx) {
                          final order =
                              List<PanelType>.from(lb.priorityOrder);
                          final item = order.removeAt(oldIdx);
                          order.insert(newIdx, item);
                          _commit(DockLayoutBundle(
                            schemaVersion: _bundle.schemaVersion,
                            profiles: _bundle.profiles,
                            appRules: _bundle.appRules,
                            letterbox: lb.copyWith(priorityOrder: order),
                            orientationPositions:
                                _bundle.orientationPositions,
                          ));
                        },
                        itemBuilder: (_, idx) {
                          final panel = lb.priorityOrder[idx];
                          return ListTile(
                            key: ValueKey(panel),
                            leading: Text('#${idx + 1}'),
                            title: Text(panel.name),
                            trailing: const Icon(Icons.drag_handle),
                          );
                        },
                      ),
                    ),
                  ],
                ),

                // Tab 4: Per-App Automatic Profile Rules
                Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.auto_awesome),
                      title: const Text('Add Per-App Dock Rule'),
                      subtitle: const Text(
                          'Auto-switch dock when foreground PC app matches'),
                      onTap: () async {
                        final exeCtrl = TextEditingController();
                        final nameCtrl = TextEditingController();
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('New Per-App Rule'),
                            content: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextField(
                                  controller: nameCtrl,
                                  decoration: const InputDecoration(
                                      labelText: 'Profile Name (e.g. VS Code)'),
                                ),
                                TextField(
                                  controller: exeCtrl,
                                  decoration: const InputDecoration(
                                      labelText:
                                          'Executable Match (e.g. Code.exe)'),
                                ),
                              ],
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Create'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true && exeCtrl.text.trim().isNotEmpty) {
                          final newId =
                              'app_prof_${DateTime.now().millisecondsSinceEpoch}';
                          final newProf = DockProfile(
                            id: newId,
                            hostId: widget.hostId,
                            name: nameCtrl.text.trim().isEmpty
                                ? exeCtrl.text.trim()
                                : nameCtrl.text.trim(),
                            items: List<DockItem>.from(prof.items),
                          );
                          final rule = AppProfileRule(
                            hostId: widget.hostId,
                            matchExecutable: exeCtrl.text.trim(),
                            profileId: newId,
                          );
                          _commit(DockLayoutBundle(
                            schemaVersion: _bundle.schemaVersion,
                            profiles: [..._bundle.profiles, newProf],
                            appRules: [..._bundle.appRules, rule],
                            letterbox: _bundle.letterbox,
                            orientationPositions: _bundle.orientationPositions,
                          ));
                          setState(() => _editingProfileId = newId);
                        }
                        exeCtrl.dispose();
                        nameCtrl.dispose();
                      },
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: _bundle.appRules.length,
                        itemBuilder: (_, idx) {
                          final r = _bundle.appRules[idx];
                          return ListTile(
                            title: Text('Match: ${r.matchExecutable}'),
                            subtitle: Text('Profile: ${r.profileId}'),
                            trailing: IconButton(
                              tooltip: 'Delete rule',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () {
                                final rules =
                                    List<AppProfileRule>.from(_bundle.appRules)
                                      ..removeAt(idx);
                                _commit(DockLayoutBundle(
                                  schemaVersion: _bundle.schemaVersion,
                                  profiles: _bundle.profiles,
                                  appRules: rules,
                                  letterbox: _bundle.letterbox,
                                  orientationPositions:
                                      _bundle.orientationPositions,
                                ));
                              },
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAppIcon(String? b64) {
    if (b64 != null && b64.isNotEmpty) {
      try {
        final bytes = base64Decode(b64);
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.memory(
            bytes,
            width: 28,
            height: 28,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Icon(Icons.apps),
          ),
        );
      } catch (e) {
        AppLogger.warn('dock', 'Invalid app icon base64 payload: $e');
      }
    }
    return const Icon(Icons.apps);
  }
}
