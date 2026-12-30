import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/config/app_logger.dart';
import '../../core/config/app_version.dart';

class LogsViewerSheet extends StatefulWidget {
  const LogsViewerSheet({super.key});

  @override
  State<LogsViewerSheet> createState() => _LogsViewerSheetState();
}

class _LogsViewerSheetState extends State<LogsViewerSheet> {
  AppLogLevel? _minLevel;
  late List<AppLogEntry> _entries;
  StreamSubscription<List<AppLogEntry>>? _sub;

  @override
  void initState() {
    super.initState();
    _entries = AppLogger.entries;
    _sub = AppLogger.stream.listen((next) {
      if (mounted) setState(() => _entries = next);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  List<AppLogEntry> get _filtered {
    final min = _minLevel;
    if (min == null) return _entries;
    return _entries.where((e) => e.level.index >= min.index).toList();
  }

  Color _colorFor(AppLogLevel level) {
    switch (level) {
      case AppLogLevel.info:
        return Colors.white70;
      case AppLogLevel.warn:
        return Colors.amberAccent;
      case AppLogLevel.error:
        return Colors.redAccent;
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.4,
      maxChildSize: 0.94,
      builder: (context, scrollCtrl) => Container(
        decoration: BoxDecoration(
          color: PocketDeskTheme.surface.withValues(alpha: 0.96),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: PocketDeskTheme.border),
        ),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const Row(
              children: [
                Icon(Icons.article_outlined, color: PocketDeskTheme.accent),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Client Logs & Diagnostics',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
                StatusPill(
                  label: kPocketDeskClientVersionLabel,
                  color: PocketDeskTheme.accent,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: _minLevel == null,
                  onSelected: (_) => setState(() => _minLevel = null),
                ),
                ChoiceChip(
                  label: const Text('Warnings+'),
                  selected: _minLevel == AppLogLevel.warn,
                  onSelected: (_) =>
                      setState(() => _minLevel = AppLogLevel.warn),
                ),
                ChoiceChip(
                  label: const Text('Errors'),
                  selected: _minLevel == AppLogLevel.error,
                  onSelected: (_) =>
                      setState(() => _minLevel = AppLogLevel.error),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(
                        text: AppLogger.formatAll(minLevel: _minLevel)));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Copied logs to clipboard'),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copy'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(
                      text: AppLogger.formatAll(
                        minLevel: _minLevel,
                        redact: true,
                      ),
                    ));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Copied redacted logs (safe to share)'),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.shield_outlined, size: 16),
                  label: const Text('Copy Safe'),
                ),
                TextButton.icon(
                  onPressed: AppLogger.clear,
                  icon: const Icon(Icons.delete_outline, size: 16),
                  label: const Text('Clear'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFF0A0C12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: PocketDeskTheme.border),
                ),
                padding: const EdgeInsets.all(10),
                child: items.isEmpty
                    ? const Center(
                        child: Text(
                          'No matching log entries yet.',
                          style: TextStyle(color: Colors.white54, fontSize: 12.5),
                        ),
                      )
                    : ListView.builder(
                        controller: scrollCtrl,
                        itemCount: items.length,
                        itemBuilder: (_, idx) {
                          final e = items[items.length - 1 - idx];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: SelectableText(
                              e.format(),
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                                color: _colorFor(e.level),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Host logs: run ./scripts/view-logs.sh (macOS/Linux/HA) or open the HA Add-on Log tab.',
              style: TextStyle(fontSize: 11.5, color: Colors.white54),
            ),
          ],
        ),
      ),
    );
  }
}
