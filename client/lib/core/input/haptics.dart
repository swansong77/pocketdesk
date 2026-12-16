import 'package:flutter/services.dart';

/// Subtle tactile feedback on clicks, scroll ticks, and input-mode changes.
class PocketDeskHaptics {
  static bool enabled = true;
  static DateTime _lastScrollTick = DateTime.fromMillisecondsSinceEpoch(0);

  static void click() {
    if (!enabled) return;
    HapticFeedback.lightImpact();
  }

  static void modeChange() {
    if (!enabled) return;
    HapticFeedback.mediumImpact();
  }

  static void scrollTick() {
    if (!enabled) return;
    final now = DateTime.now();
    if (now.difference(_lastScrollTick) >= const Duration(milliseconds: 55)) {
      _lastScrollTick = now;
      HapticFeedback.selectionClick();
    }
  }
}
