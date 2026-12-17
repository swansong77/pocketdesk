import 'package:flutter/services.dart';

/// Translates physical Bluetooth / desktop keyboard events and mobile soft-IME edits
/// into PocketDesk DOM wire key codes and input actions.
class KeyboardBridge {
  static String? eventToDomCode(KeyEvent event) {
    return physicalKeyToDomCode(event.physicalKey) ??
        logicalKeyToDomCode(event.logicalKey);
  }

  static String? physicalKeyToDomCode(PhysicalKeyboardKey key) {
    return _physicalToDom[key];
  }

  static String? logicalKeyToDomCode(LogicalKeyboardKey key) {
    final direct = _logicalToDom[key];
    if (direct != null) return direct;

    final raw = key.keyLabel;
    if (raw.length == 1) {
      final upper = raw.toUpperCase();
      final code = upper.codeUnitAt(0);
      if (code >= 65 && code <= 90) return 'Key$upper';
      if (code >= 48 && code <= 57) return 'Digit$upper';
      final ascii = asciiCharToDomKey(raw);
      if (ascii != null) return ascii.code;
    }
    return null;
  }

  /// Maps a printable/control ASCII character to `(domCode, needsShift)` for modifier combos
  /// (e.g. mobile virtual keyboard typing `c` while `Ctrl` or `Cmd` is armed).
  static ({String code, bool shift})? asciiCharToDomKey(String ch) {
    if (ch.length != 1) return null;
    final u = ch.codeUnitAt(0);
    if (u >= 97 && u <= 122) {
      return (code: 'Key${ch.toUpperCase()}', shift: false);
    }
    if (u >= 65 && u <= 90) {
      return (code: 'Key$ch', shift: true);
    }
    if (u >= 48 && u <= 57) {
      return (code: 'Digit$ch', shift: false);
    }
    return _asciiSpecial[ch];
  }

  static final Map<PhysicalKeyboardKey, String> _physicalToDom = {
    PhysicalKeyboardKey.keyA: 'KeyA',
    PhysicalKeyboardKey.keyB: 'KeyB',
    PhysicalKeyboardKey.keyC: 'KeyC',
    PhysicalKeyboardKey.keyD: 'KeyD',
    PhysicalKeyboardKey.keyE: 'KeyE',
    PhysicalKeyboardKey.keyF: 'KeyF',
    PhysicalKeyboardKey.keyG: 'KeyG',
    PhysicalKeyboardKey.keyH: 'KeyH',
    PhysicalKeyboardKey.keyI: 'KeyI',
    PhysicalKeyboardKey.keyJ: 'KeyJ',
    PhysicalKeyboardKey.keyK: 'KeyK',
    PhysicalKeyboardKey.keyL: 'KeyL',
    PhysicalKeyboardKey.keyM: 'KeyM',
    PhysicalKeyboardKey.keyN: 'KeyN',
    PhysicalKeyboardKey.keyO: 'KeyO',
    PhysicalKeyboardKey.keyP: 'KeyP',
    PhysicalKeyboardKey.keyQ: 'KeyQ',
    PhysicalKeyboardKey.keyR: 'KeyR',
    PhysicalKeyboardKey.keyS: 'KeyS',
    PhysicalKeyboardKey.keyT: 'KeyT',
    PhysicalKeyboardKey.keyU: 'KeyU',
    PhysicalKeyboardKey.keyV: 'KeyV',
    PhysicalKeyboardKey.keyW: 'KeyW',
    PhysicalKeyboardKey.keyX: 'KeyX',
    PhysicalKeyboardKey.keyY: 'KeyY',
    PhysicalKeyboardKey.keyZ: 'KeyZ',
    PhysicalKeyboardKey.digit0: 'Digit0',
    PhysicalKeyboardKey.digit1: 'Digit1',
    PhysicalKeyboardKey.digit2: 'Digit2',
    PhysicalKeyboardKey.digit3: 'Digit3',
    PhysicalKeyboardKey.digit4: 'Digit4',
    PhysicalKeyboardKey.digit5: 'Digit5',
    PhysicalKeyboardKey.digit6: 'Digit6',
    PhysicalKeyboardKey.digit7: 'Digit7',
    PhysicalKeyboardKey.digit8: 'Digit8',
    PhysicalKeyboardKey.digit9: 'Digit9',
    PhysicalKeyboardKey.enter: 'Enter',
    PhysicalKeyboardKey.escape: 'Escape',
    PhysicalKeyboardKey.backspace: 'Backspace',
    PhysicalKeyboardKey.tab: 'Tab',
    PhysicalKeyboardKey.space: 'Space',
    PhysicalKeyboardKey.minus: 'Minus',
    PhysicalKeyboardKey.equal: 'Equal',
    PhysicalKeyboardKey.bracketLeft: 'BracketLeft',
    PhysicalKeyboardKey.bracketRight: 'BracketRight',
    PhysicalKeyboardKey.backslash: 'Backslash',
    PhysicalKeyboardKey.semicolon: 'Semicolon',
    PhysicalKeyboardKey.quote: 'Quote',
    PhysicalKeyboardKey.backquote: 'Backquote',
    PhysicalKeyboardKey.comma: 'Comma',
    PhysicalKeyboardKey.period: 'Period',
    PhysicalKeyboardKey.slash: 'Slash',
    PhysicalKeyboardKey.capsLock: 'CapsLock',
    PhysicalKeyboardKey.f1: 'F1',
    PhysicalKeyboardKey.f2: 'F2',
    PhysicalKeyboardKey.f3: 'F3',
    PhysicalKeyboardKey.f4: 'F4',
    PhysicalKeyboardKey.f5: 'F5',
    PhysicalKeyboardKey.f6: 'F6',
    PhysicalKeyboardKey.f7: 'F7',
    PhysicalKeyboardKey.f8: 'F8',
    PhysicalKeyboardKey.f9: 'F9',
    PhysicalKeyboardKey.f10: 'F10',
    PhysicalKeyboardKey.f11: 'F11',
    PhysicalKeyboardKey.f12: 'F12',
    PhysicalKeyboardKey.printScreen: 'PrintScreen',
    PhysicalKeyboardKey.scrollLock: 'ScrollLock',
    PhysicalKeyboardKey.pause: 'Pause',
    PhysicalKeyboardKey.insert: 'Insert',
    PhysicalKeyboardKey.home: 'Home',
    PhysicalKeyboardKey.pageUp: 'PageUp',
    PhysicalKeyboardKey.delete: 'Delete',
    PhysicalKeyboardKey.end: 'End',
    PhysicalKeyboardKey.pageDown: 'PageDown',
    PhysicalKeyboardKey.arrowRight: 'ArrowRight',
    PhysicalKeyboardKey.arrowLeft: 'ArrowLeft',
    PhysicalKeyboardKey.arrowDown: 'ArrowDown',
    PhysicalKeyboardKey.arrowUp: 'ArrowUp',
    PhysicalKeyboardKey.numLock: 'NumLock',
    PhysicalKeyboardKey.numpadDivide: 'NumpadDivide',
    PhysicalKeyboardKey.numpadMultiply: 'NumpadMultiply',
    PhysicalKeyboardKey.numpadSubtract: 'NumpadSubtract',
    PhysicalKeyboardKey.numpadAdd: 'NumpadAdd',
    PhysicalKeyboardKey.numpadEnter: 'NumpadEnter',
    PhysicalKeyboardKey.numpad1: 'Numpad1',
    PhysicalKeyboardKey.numpad2: 'Numpad2',
    PhysicalKeyboardKey.numpad3: 'Numpad3',
    PhysicalKeyboardKey.numpad4: 'Numpad4',
    PhysicalKeyboardKey.numpad5: 'Numpad5',
    PhysicalKeyboardKey.numpad6: 'Numpad6',
    PhysicalKeyboardKey.numpad7: 'Numpad7',
    PhysicalKeyboardKey.numpad8: 'Numpad8',
    PhysicalKeyboardKey.numpad9: 'Numpad9',
    PhysicalKeyboardKey.numpad0: 'Numpad0',
    PhysicalKeyboardKey.numpadDecimal: 'NumpadDecimal',
    PhysicalKeyboardKey.numpadEqual: 'NumpadEqual',
    PhysicalKeyboardKey.controlLeft: 'ControlLeft',
    PhysicalKeyboardKey.controlRight: 'ControlRight',
    PhysicalKeyboardKey.shiftLeft: 'ShiftLeft',
    PhysicalKeyboardKey.shiftRight: 'ShiftRight',
    PhysicalKeyboardKey.altLeft: 'AltLeft',
    PhysicalKeyboardKey.altRight: 'AltRight',
    PhysicalKeyboardKey.metaLeft: 'MetaLeft',
    PhysicalKeyboardKey.metaRight: 'MetaRight',
    PhysicalKeyboardKey.contextMenu: 'ContextMenu',
    PhysicalKeyboardKey.audioVolumeMute: 'AudioVolumeMute',
    PhysicalKeyboardKey.audioVolumeUp: 'AudioVolumeUp',
    PhysicalKeyboardKey.audioVolumeDown: 'AudioVolumeDown',
    PhysicalKeyboardKey.mediaTrackNext: 'MediaTrackNext',
    PhysicalKeyboardKey.mediaTrackPrevious: 'MediaTrackPrevious',
    PhysicalKeyboardKey.mediaPlayPause: 'MediaPlayPause',
  };

  static final Map<LogicalKeyboardKey, String> _logicalToDom = {
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.numpadEnter: 'NumpadEnter',
    LogicalKeyboardKey.escape: 'Escape',
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.space: 'Space',
    LogicalKeyboardKey.capsLock: 'CapsLock',
    LogicalKeyboardKey.arrowUp: 'ArrowUp',
    LogicalKeyboardKey.arrowDown: 'ArrowDown',
    LogicalKeyboardKey.arrowLeft: 'ArrowLeft',
    LogicalKeyboardKey.arrowRight: 'ArrowRight',
    LogicalKeyboardKey.insert: 'Insert',
    LogicalKeyboardKey.delete: 'Delete',
    LogicalKeyboardKey.home: 'Home',
    LogicalKeyboardKey.end: 'End',
    LogicalKeyboardKey.pageUp: 'PageUp',
    LogicalKeyboardKey.pageDown: 'PageDown',
    LogicalKeyboardKey.printScreen: 'PrintScreen',
    LogicalKeyboardKey.scrollLock: 'ScrollLock',
    LogicalKeyboardKey.pause: 'Pause',
    LogicalKeyboardKey.numLock: 'NumLock',
    LogicalKeyboardKey.contextMenu: 'ContextMenu',
    LogicalKeyboardKey.controlLeft: 'ControlLeft',
    LogicalKeyboardKey.controlRight: 'ControlRight',
    LogicalKeyboardKey.shiftLeft: 'ShiftLeft',
    LogicalKeyboardKey.shiftRight: 'ShiftRight',
    LogicalKeyboardKey.altLeft: 'AltLeft',
    LogicalKeyboardKey.altRight: 'AltRight',
    LogicalKeyboardKey.metaLeft: 'MetaLeft',
    LogicalKeyboardKey.metaRight: 'MetaRight',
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
    LogicalKeyboardKey.audioVolumeMute: 'AudioVolumeMute',
    LogicalKeyboardKey.audioVolumeUp: 'AudioVolumeUp',
    LogicalKeyboardKey.audioVolumeDown: 'AudioVolumeDown',
    LogicalKeyboardKey.mediaTrackNext: 'MediaTrackNext',
    LogicalKeyboardKey.mediaTrackPrevious: 'MediaTrackPrevious',
    LogicalKeyboardKey.mediaPlayPause: 'MediaPlayPause',
  };

  static const Map<String, ({String code, bool shift})> _asciiSpecial = {
    ' ': (code: 'Space', shift: false),
    '\n': (code: 'Enter', shift: false),
    '\r': (code: 'Enter', shift: false),
    '\t': (code: 'Tab', shift: false),
    '-': (code: 'Minus', shift: false),
    '_': (code: 'Minus', shift: true),
    '=': (code: 'Equal', shift: false),
    '+': (code: 'Equal', shift: true),
    '[': (code: 'BracketLeft', shift: false),
    '{': (code: 'BracketLeft', shift: true),
    ']': (code: 'BracketRight', shift: false),
    '}': (code: 'BracketRight', shift: true),
    '\\': (code: 'Backslash', shift: false),
    '|': (code: 'Backslash', shift: true),
    ';': (code: 'Semicolon', shift: false),
    ':': (code: 'Semicolon', shift: true),
    "'": (code: 'Quote', shift: false),
    '"': (code: 'Quote', shift: true),
    '`': (code: 'Backquote', shift: false),
    '~': (code: 'Backquote', shift: true),
    ',': (code: 'Comma', shift: false),
    '<': (code: 'Comma', shift: true),
    '.': (code: 'Period', shift: false),
    '>': (code: 'Period', shift: true),
    '/': (code: 'Slash', shift: false),
    '?': (code: 'Slash', shift: true),
    '!': (code: 'Digit1', shift: true),
    '@': (code: 'Digit2', shift: true),
    '#': (code: 'Digit3', shift: true),
    r'$': (code: 'Digit4', shift: true),
    '%': (code: 'Digit5', shift: true),
    '^': (code: 'Digit6', shift: true),
    '&': (code: 'Digit7', shift: true),
    '*': (code: 'Digit8', shift: true),
    '(': (code: 'Digit9', shift: true),
    ')': (code: 'Digit0', shift: true),
  };
}

class SoftKeyboardDiffResult {
  final int backspaceCount;
  final String insertedText;
  final String normalizedCurrent;

  const SoftKeyboardDiffResult({
    required this.backspaceCount,
    required this.insertedText,
    required this.normalizedCurrent,
  });
}

/// Computes exact Backspace count and inserted text across mobile IME edits
/// (including autocorrect, swipe composition, and empty-field backspace via sentinel).
class SoftKeyboardTextDiff {
  static const String sentinel = '\u200B';

  static SoftKeyboardDiffResult diff(String prevNormalized, String rawNext) {
    final next = rawNext.replaceAll(sentinel, '');
    final prev = prevNormalized.replaceAll(sentinel, '');

    if (!rawNext.startsWith(sentinel) && next.length <= prev.length) {
      // User pressed Backspace when field only contained the sentinel (or deleted to start).
      final deletedPrefix = prev.length - next.length;
      return SoftKeyboardDiffResult(
        backspaceCount: deletedPrefix > 0 ? deletedPrefix : 1,
        insertedText: '',
        normalizedCurrent: next,
      );
    }

    var common = 0;
    final limit = prev.length < next.length ? prev.length : next.length;
    while (common < limit && prev.codeUnitAt(common) == next.codeUnitAt(common)) {
      common++;
    }

    return SoftKeyboardDiffResult(
      backspaceCount: prev.length - common,
      insertedText: next.substring(common),
      normalizedCurrent: next,
    );
  }
}
