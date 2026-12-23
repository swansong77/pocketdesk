import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' hide ModifierKey;

import '../../core/input/keyboard_bridge.dart';
import '../../core/input/modifier_state.dart';
import '../../core/input/trackpad_controller.dart';

/// Coordinates soft IME input, sticky modifiers, and hardware key dispatch.
class RemoteKeyboardController {
  final StickyModifierController modifiers;
  final TextEditingController textController = TextEditingController(
    text: SoftKeyboardTextDiff.sentinel,
  );
  final FocusNode softFieldFocus = FocusNode();
  String _prevNormalized = '';

  RemoteKeyboardController({required this.modifiers}) {
    textController.selection = const TextSelection.collapsed(
      offset: SoftKeyboardTextDiff.sentinel.length,
    );
  }

  void dispose() {
    textController.dispose();
    softFieldFocus.dispose();
  }

  void _resetFieldText(String body) {
    final text = '${SoftKeyboardTextDiff.sentinel}$body';
    _prevNormalized = body;
    textController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void tapKey(String domCode, {required InputEmitter emit}) {
    final mask = modifiers.activeBitMask;
    emit({
      'type': 'key_event',
      'code': domCode,
      'down': true,
      'modifiers': mask,
    });
    emit({
      'type': 'key_event',
      'code': domCode,
      'down': false,
      'modifiers': mask,
    });
    for (final evt in modifiers.consumeArmedAfterKey()) {
      emit(evt);
    }
  }

  static int _modifierBitForDomCode(String code) {
    switch (code) {
      case 'ControlLeft':
      case 'ControlRight':
        return ModifierKey.ctrl.bitMask;
      case 'AltLeft':
      case 'AltRight':
        return ModifierKey.alt.bitMask;
      case 'ShiftLeft':
      case 'ShiftRight':
        return ModifierKey.shift.bitMask;
      case 'MetaLeft':
      case 'MetaRight':
        return ModifierKey.meta.bitMask;
      default:
        return 0;
    }
  }

  static int hardwareModifierBitMask({String? releasingDomCode}) {
    final hw = HardwareKeyboard.instance;
    var mask = 0;
    if (hw.isControlPressed) mask |= ModifierKey.ctrl.bitMask;
    if (hw.isAltPressed) mask |= ModifierKey.alt.bitMask;
    if (hw.isShiftPressed) mask |= ModifierKey.shift.bitMask;
    if (hw.isMetaPressed) mask |= ModifierKey.meta.bitMask;
    if (hw.lockModesEnabled.contains(KeyboardLockMode.capsLock)) {
      mask |= 1 << 4;
    }

    if (releasingDomCode != null) {
      final pressed = hw.physicalKeysPressed;
      if (releasingDomCode == 'ControlLeft' &&
          !pressed.contains(PhysicalKeyboardKey.controlRight)) {
        mask &= ~ModifierKey.ctrl.bitMask;
      } else if (releasingDomCode == 'ControlRight' &&
          !pressed.contains(PhysicalKeyboardKey.controlLeft)) {
        mask &= ~ModifierKey.ctrl.bitMask;
      } else if (releasingDomCode == 'AltLeft' &&
          !pressed.contains(PhysicalKeyboardKey.altRight)) {
        mask &= ~ModifierKey.alt.bitMask;
      } else if (releasingDomCode == 'AltRight' &&
          !pressed.contains(PhysicalKeyboardKey.altLeft)) {
        mask &= ~ModifierKey.alt.bitMask;
      } else if (releasingDomCode == 'ShiftLeft' &&
          !pressed.contains(PhysicalKeyboardKey.shiftRight)) {
        mask &= ~ModifierKey.shift.bitMask;
      } else if (releasingDomCode == 'ShiftRight' &&
          !pressed.contains(PhysicalKeyboardKey.shiftLeft)) {
        mask &= ~ModifierKey.shift.bitMask;
      } else if (releasingDomCode == 'MetaLeft' &&
          !pressed.contains(PhysicalKeyboardKey.metaRight)) {
        mask &= ~ModifierKey.meta.bitMask;
      } else if (releasingDomCode == 'MetaRight' &&
          !pressed.contains(PhysicalKeyboardKey.metaLeft)) {
        mask &= ~ModifierKey.meta.bitMask;
      }
    }
    return mask;
  }

  void sendShortcut(List<String> keys, {required InputEmitter emit}) {
    var runningMask = 0;
    for (final k in keys) {
      runningMask |= _modifierBitForDomCode(k);
      emit({
        'type': 'key_event',
        'code': k,
        'down': true,
        'modifiers': runningMask,
      });
    }
    for (final k in keys.reversed) {
      runningMask &= ~_modifierBitForDomCode(k);
      emit({
        'type': 'key_event',
        'code': k,
        'down': false,
        'modifiers': runningMask,
      });
    }
  }

  static const Set<String> _passthroughWhenSoftFocused = {
    'Escape',
    'Tab',
    'ArrowUp',
    'ArrowDown',
    'ArrowLeft',
    'ArrowRight',
    'Home',
    'End',
    'PageUp',
    'PageDown',
    'Delete',
    'Insert',
    'ControlLeft',
    'ControlRight',
    'ShiftLeft',
    'ShiftRight',
    'AltLeft',
    'AltRight',
    'MetaLeft',
    'MetaRight',
    'F1',
    'F2',
    'F3',
    'F4',
    'F5',
    'F6',
    'F7',
    'F8',
    'F9',
    'F10',
    'F11',
    'F12',
  };

  void handlePhysicalKeyEvent(KeyEvent event, {required InputEmitter emit}) {
    final domCode = KeyboardBridge.eventToDomCode(event);
    if (domCode == null) return;
    if (softFieldFocus.hasFocus && !_passthroughWhenSoftFocused.contains(domCode)) {
      return;
    }
    final isDown = event is KeyDownEvent || event is KeyRepeatEvent;
    if (isDown || event is KeyUpEvent) {
      final hwMask = hardwareModifierBitMask(
        releasingDomCode: event is KeyUpEvent ? domCode : null,
      );
      emit({
        'type': 'key_event',
        'code': domCode,
        'down': isDown,
        'modifiers': modifiers.activeBitMask | hwMask,
      });
    }
  }

  void handleSoftTextChange(String rawValue, {required InputEmitter emit}) {
    final diff = SoftKeyboardTextDiff.diff(_prevNormalized, rawValue);
    _prevNormalized = diff.normalizedCurrent;

    if (!rawValue.startsWith(SoftKeyboardTextDiff.sentinel) ||
        diff.normalizedCurrent.length > 64) {
      _resetFieldText(
        diff.normalizedCurrent.length > 64 ? '' : diff.normalizedCurrent,
      );
    }

    for (int i = 0; i < diff.backspaceCount; i++) {
      tapKey('Backspace', emit: emit);
    }

    if (diff.insertedText.isEmpty) return;

    final hasNonShiftModifier =
        (modifiers.activeBitMask & ~ModifierKey.shift.bitMask) != 0;

    if (hasNonShiftModifier) {
      for (final rune in diff.insertedText.runes) {
        final ch = String.fromCharCode(rune);
        final mapped = KeyboardBridge.asciiCharToDomKey(ch);
        if (mapped != null) {
          if (mapped.shift &&
              modifiers.stateOf(ModifierKey.shift) == StickyState.off) {
            emit({
              'type': 'key_event',
              'code': ModifierKey.shift.domCode,
              'down': true,
              'modifiers': modifiers.activeBitMask | ModifierKey.shift.bitMask,
            });
          }
          tapKey(mapped.code, emit: emit);
          if (mapped.shift &&
              modifiers.stateOf(ModifierKey.shift) == StickyState.off) {
            emit({
              'type': 'key_event',
              'code': ModifierKey.shift.domCode,
              'down': false,
              'modifiers': modifiers.activeBitMask,
            });
          }
        } else {
          emit({'type': 'text_input', 'text': ch});
          for (final evt in modifiers.consumeArmedAfterKey()) {
            emit(evt);
          }
        }
      }
      return;
    }

    // Normal text typing: translate embedded newlines cleanly into Enter key taps.
    final buf = StringBuffer();
    for (final rune in diff.insertedText.runes) {
      final ch = String.fromCharCode(rune);
      if (ch == '\n' || ch == '\r') {
        if (buf.isNotEmpty) {
          emit({'type': 'text_input', 'text': buf.toString()});
          buf.clear();
        }
        tapKey('Enter', emit: emit);
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) {
      emit({'type': 'text_input', 'text': buf.toString()});
      for (final evt in modifiers.consumeArmedAfterKey()) {
        emit(evt);
      }
    }
  }

  void handleSoftEnter({required InputEmitter emit}) {
    tapKey('Enter', emit: emit);
    _resetFieldText('');
    softFieldFocus.requestFocus();
  }
}

class SoftKeyboardBar extends StatefulWidget {
  final RemoteKeyboardController controller;
  final InputEmitter emit;
  final bool isMacHost;
  final VoidCallback onStateChanged;

  const SoftKeyboardBar({
    super.key,
    required this.controller,
    required this.emit,
    this.isMacHost = false,
    required this.onStateChanged,
  });

  @override
  State<SoftKeyboardBar> createState() => _SoftKeyboardBarState();
}

class _SoftKeyboardBarState extends State<SoftKeyboardBar> {
  static const _quickKeys = [
    ('⌫', 'Backspace'),
    ('↵ Enter', 'Enter'),
    ('Esc', 'Escape'),
    ('Tab', 'Tab'),
    ('←', 'ArrowLeft'),
    ('↑', 'ArrowUp'),
    ('↓', 'ArrowDown'),
    ('→', 'ArrowRight'),
    ('Del', 'Delete'),
    ('Home', 'Home'),
    ('End', 'End'),
    ('PgUp', 'PageUp'),
    ('PgDn', 'PageDown'),
    ('F1', 'F1'),
    ('F2', 'F2'),
    ('F3', 'F3'),
    ('F4', 'F4'),
    ('F5', 'F5'),
    ('F6', 'F6'),
    ('F7', 'F7'),
    ('F8', 'F8'),
    ('F9', 'F9'),
    ('F10', 'F10'),
    ('F11', 'F11'),
    ('F12', 'F12'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.controller.softFieldFocus.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final mods = widget.controller.modifiers;
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xD9151821),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x22FFFFFF)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final mod in ModifierKey.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(
                            mods.stateOf(mod) == StickyState.locked
                                ? '${mod.labelForHost(isMacHost: widget.isMacHost)} 🔒'
                                : mod.labelForHost(isMacHost: widget.isMacHost),
                          ),
                          selected: mods.stateOf(mod) != StickyState.off,
                          onSelected: (_) {
                            for (final evt in mods.toggle(mod)) {
                              widget.emit(evt);
                            }
                            widget.onStateChanged();
                          },
                        ),
                      ),
                    for (final pair in _quickKeys)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          label: Text(pair.$1),
                          onPressed: () {
                            widget.controller.tapKey(pair.$2, emit: widget.emit);
                            widget.onStateChanged();
                          },
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 38,
                      child: TextField(
                        controller: widget.controller.textController,
                        focusNode: widget.controller.softFieldFocus,
                        autocorrect: false,
                        enableSuggestions: false,
                        textCapitalization: TextCapitalization.none,
                        textInputAction: TextInputAction.send,
                        onChanged: (val) {
                          widget.controller.handleSoftTextChange(
                            val,
                            emit: widget.emit,
                          );
                          widget.onStateChanged();
                        },
                        onSubmitted: (_) {
                          widget.controller.handleSoftEnter(emit: widget.emit);
                          widget.onStateChanged();
                        },
                        decoration: const InputDecoration(
                          hintText: 'Type here (Enter sends Return)...',
                          isDense: true,
                          border: OutlineInputBorder(),
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.tonal(
                    onPressed: () {
                      widget.controller.handleSoftEnter(emit: widget.emit);
                      widget.onStateChanged();
                    },
                    child: const Text('Enter'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
