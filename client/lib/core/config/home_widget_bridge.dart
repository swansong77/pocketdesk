import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../protocol/models.dart';

/// Persists summarized PC status for Android AppWidget / iOS WidgetKit extension reads.
class HomeWidgetBridge {
  static const _widgetPrefsKey = 'pd_widget_summary_v1';

  static Future<void> publishHostSummary({
    required PairedHost host,
    required HostStatus status,
    required ConnectionPath path,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = jsonEncode({
      'host_id': host.hostId,
      'name': host.name,
      'status': status.name,
      'path': path == ConnectionPath.tailscale ? 'Tailscale' : 'LAN',
      'deep_link': 'pocketdesk://connect?host_id=${host.hostId}',
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
    await prefs.setString(_widgetPrefsKey, payload);
  }

  static Future<Map<String, dynamic>?> readLatestSummary() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_widgetPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }
}
