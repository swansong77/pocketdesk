enum StickyState { off, armed, locked }

enum ModifierKey { ctrl, alt, shift, meta }

extension ModifierKeyWire on ModifierKey {
  String get label => labelForHost(isMacHost: false);

  String labelForHost({bool isMacHost = false}) {
    switch (this) {
      case ModifierKey.ctrl:
        return 'Ctrl';
      case ModifierKey.alt:
        return isMacHost ? 'Opt' : 'Alt';
      case ModifierKey.shift:
        return 'Shift';
      case ModifierKey.meta:
        return isMacHost ? 'Cmd' : 'Win';
    }
  }

  String get domCode {
    switch (this) {
      case ModifierKey.ctrl:
        return 'ControlLeft';
      case ModifierKey.alt:
        return 'AltLeft';
      case ModifierKey.shift:
        return 'ShiftLeft';
      case ModifierKey.meta:
        return 'MetaLeft';
    }
  }

  int get bitMask {
    switch (this) {
      case ModifierKey.ctrl:
        return 1 << 0;
      case ModifierKey.alt:
        return 1 << 1;
      case ModifierKey.shift:
        return 1 << 2;
      case ModifierKey.meta:
        return 1 << 3;
    }
  }
}

/// Manages sticky (tap once = next key, double-tap = locked) soft modifiers.
class StickyModifierController {
  final Map<ModifierKey, StickyState> _states = {
    for (final k in ModifierKey.values) k: StickyState.off,
  };

  StickyState stateOf(ModifierKey key) => _states[key] ?? StickyState.off;

  int get activeBitMask {
    var mask = 0;
    for (final entry in _states.entries) {
      if (entry.value != StickyState.off) {
        mask |= entry.key.bitMask;
      }
    }
    return mask;
  }

  /// Cycles Off -> Armed -> Locked -> Off and returns key-down/up wire events.
  List<Map<String, dynamic>> toggle(ModifierKey key) {
    final current = stateOf(key);
    final events = <Map<String, dynamic>>[];
    switch (current) {
      case StickyState.off:
        _states[key] = StickyState.armed;
        events.add({
          'type': 'key_event',
          'code': key.domCode,
          'down': true,
          'modifiers': activeBitMask,
        });
        break;
      case StickyState.armed:
        _states[key] = StickyState.locked;
        break;
      case StickyState.locked:
        _states[key] = StickyState.off;
        events.add({
          'type': 'key_event',
          'code': key.domCode,
          'down': false,
          'modifiers': activeBitMask,
        });
        break;
    }
    return events;
  }

  /// Releases any `armed` (single-shot) modifiers after a non-modifier key press.
  List<Map<String, dynamic>> consumeArmedAfterKey() {
    final events = <Map<String, dynamic>>[];
    for (final key in ModifierKey.values) {
      if (_states[key] == StickyState.armed) {
        _states[key] = StickyState.off;
        events.add({
          'type': 'key_event',
          'code': key.domCode,
          'down': false,
          'modifiers': activeBitMask,
        });
      }
    }
    return events;
  }

  List<Map<String, dynamic>> resetAll() {
    for (final key in ModifierKey.values) {
      _states[key] = StickyState.off;
    }
    return const [
      {'type': 'modifier_reset'},
    ];
  }
}
