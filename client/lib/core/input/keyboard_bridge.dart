import 'package:flutter/services.dart';

/// Translates physical Bluetooth / desktop keyboard events into wire DOM codes.
class KeyboardBridge {
  static String? logicalKeyToDomCode(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.enter) return 'Enter';
    if (key == LogicalKeyboardKey.escape) return 'Escape';
    if (key == LogicalKeyboardKey.backspace) return 'Backspace';
    if (key == LogicalKeyboardKey.tab) return 'Tab';
    if (key == LogicalKeyboardKey.space) return 'Space';
    if (key == LogicalKeyboardKey.arrowUp) return 'ArrowUp';
    if (key == LogicalKeyboardKey.arrowDown) return 'ArrowDown';
    if (key == LogicalKeyboardKey.arrowLeft) return 'ArrowLeft';
    if (key == LogicalKeyboardKey.arrowRight) return 'ArrowRight';
    if (key == LogicalKeyboardKey.delete) return 'Delete';
    if (key == LogicalKeyboardKey.home) return 'Home';
    if (key == LogicalKeyboardKey.end) return 'End';
    if (key == LogicalKeyboardKey.pageUp) return 'PageUp';
    if (key == LogicalKeyboardKey.pageDown) return 'PageDown';
    if (key == LogicalKeyboardKey.controlLeft) return 'ControlLeft';
    if (key == LogicalKeyboardKey.controlRight) return 'ControlRight';
    if (key == LogicalKeyboardKey.shiftLeft) return 'ShiftLeft';
    if (key == LogicalKeyboardKey.shiftRight) return 'ShiftRight';
    if (key == LogicalKeyboardKey.altLeft) return 'AltLeft';
    if (key == LogicalKeyboardKey.altRight) return 'AltRight';
    if (key == LogicalKeyboardKey.metaLeft) return 'MetaLeft';
    if (key == LogicalKeyboardKey.metaRight) return 'MetaRight';

    final fKeys = <LogicalKeyboardKey, String>{
      LogicalKeyboardKey.f1: 'F1',
      LogicalKeyboardKey.f2: 'F2',
      LogicalKeyboardKey.f3: 'F3',
      LogicalKeyboardKey.f4: 'F4',
      LogicalKeyboardKey.f5: 'F5',
      LogicalKeyboardKey.f6: 'F6',
      LogicalKeyboardKey.f7: 'F7',
      LogicalKeyboardKey.f8: 'F8',
      LogicalKeyboardKey.f9: 'F9',
      LogicalKeyboardKey.f10: 'F10',
      LogicalKeyboardKey.f11: 'F11',
      LogicalKeyboardKey.f12: 'F12',
    };
    if (fKeys.containsKey(key)) return fKeys[key];

    final label = key.keyLabel.toUpperCase();
    if (label.length == 1) {
      final code = label.codeUnitAt(0);
      if (code >= 65 && code <= 90) return 'Key$label';
      if (code >= 48 && code <= 57) return 'Digit$label';
    }
    return null;
  }
}
