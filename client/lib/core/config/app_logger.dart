import 'dart:async';
import 'dart:collection';

import 'app_version.dart';

enum AppLogLevel { info, warn, error }

class AppLogEntry {
  final DateTime timestamp;
  final AppLogLevel level;
  final String tag;
  final String message;

  const AppLogEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
  });

  String get levelLabel {
    switch (level) {
      case AppLogLevel.info:
        return 'INFO';
      case AppLogLevel.warn:
        return 'WARN';
      case AppLogLevel.error:
        return 'ERROR';
    }
  }

  String format() {
    final ts = timestamp.toIso8601String().split('.').first.replaceFirst('T', ' ');
    return '[$ts] [$levelLabel] [$tag] $message';
  }
}

/// Lightweight in-memory diagnostic ring buffer (pure Dart, no native plugins)
/// so users can inspect and copy client logs on any platform including macOS 12.
class AppLogger {
  AppLogger._();

  static const int maxEntries = 400;
  static final ListQueue<AppLogEntry> _entries = ListQueue<AppLogEntry>();
  static final StreamController<List<AppLogEntry>> _ctrl =
      StreamController<List<AppLogEntry>>.broadcast();

  static List<AppLogEntry> get entries => List.unmodifiable(_entries);
  static Stream<List<AppLogEntry>> get stream => _ctrl.stream;

  static void log(AppLogLevel level, String tag, String message) {
    final entry = AppLogEntry(
      timestamp: DateTime.now(),
      level: level,
      tag: tag,
      message: message,
    );
    _entries.addLast(entry);
    while (_entries.length > maxEntries) {
      _entries.removeFirst();
    }
    if (!_ctrl.isClosed) {
      _ctrl.add(entries);
    }
  }

  static void info(String tag, String message) =>
      log(AppLogLevel.info, tag, message);

  static void warn(String tag, String message) =>
      log(AppLogLevel.warn, tag, message);

  static void error(String tag, String message) =>
      log(AppLogLevel.error, tag, message);

  static void clear() {
    _entries.clear();
    if (!_ctrl.isClosed) {
      _ctrl.add(const []);
    }
  }

  static final RegExp _macPattern = RegExp(
    r'\b([0-9A-Fa-f]{2}[:\-]){3}([0-9A-Fa-f]{2}[:\-]){2}[0-9A-Fa-f]{2}\b',
  );
  static final RegExp _ipv4Pattern = RegExp(
    r'\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b',
  );
  static final RegExp _tsDnsPattern = RegExp(
    r'\b[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+\.ts\.net\b',
    caseSensitive: false,
  );

  /// Masks MAC addresses, LAN/Tailscale IPv4 addresses, and `.ts.net` hostnames
  /// so users can share diagnostic logs in bug reports without exposing PII.
  static String redact(String input) {
    var out = input.replaceAllMapped(_macPattern, (m) {
      final raw = m.group(0)!;
      final sep = raw.contains('-') ? '-' : ':';
      final parts = raw.split(sep);
      return '${parts[0]}$sep${parts[1]}$sep${parts[2]}$sep**$sep**$sep**';
    });
    out = out.replaceAllMapped(_tsDnsPattern, (_) => '<host>.ts.net');
    out = out.replaceAllMapped(_ipv4Pattern, (m) {
      final a = m.group(1)!;
      final b = m.group(2)!;
      final full = m.group(0)!;
      if (full == '127.0.0.1' ||
          full == '0.0.0.0' ||
          full == '255.255.255.255') {
        return full;
      }
      return '$a.$b.*.*';
    });
    return out;
  }

  static String formatAll({AppLogLevel? minLevel, bool redact = false}) {
    final buf = StringBuffer()
      ..writeln('PocketDesk Client $kPocketDeskClientVersionLabel Diagnostics')
      ..writeln('---');
    final filtered = minLevel == null
        ? _entries
        : _entries.where((e) => e.level.index >= minLevel.index);
    if (filtered.isEmpty) {
      buf.writeln('(no matching log entries)');
    } else {
      for (final e in filtered) {
        final line = e.format();
        buf.writeln(redact ? AppLogger.redact(line) : line);
      }
    }
    return buf.toString();
  }
}
