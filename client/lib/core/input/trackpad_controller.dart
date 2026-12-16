import 'dart:ui';

import '../protocol/models.dart';

typedef InputEmitter = void Function(Map<String, dynamic> event);

/// Stateful multi-touch trackpad gesture interpreter:
/// - 1-finger move -> relative pointer move
/// - 1-finger tap -> left click
/// - double-tap + drag -> left button down while dragging
/// - 2-finger tap -> right click
/// - 2-finger drag -> smooth vertical/horizontal scroll
class TrackpadController {
  final InputEmitter emit;
  final double sensitivity;
  final double scrollScale;

  final Map<int, Offset> _activePointers = {};
  final Map<int, Offset> _startPositions = {};
  DateTime? _firstDownAt;
  DateTime? _lastTapAt;
  bool _movedBeyondTapSlop = false;
  bool _dragPending = false;
  bool _dragActive = false;
  int _maxPointerCount = 0;

  static const double _tapSlopPx = 8.0;
  static const Duration _tapMaxDuration = Duration(milliseconds: 240);
  static const Duration _doubleTapDragWindow = Duration(milliseconds: 280);

  TrackpadController({
    required this.emit,
    this.sensitivity = 1.35,
    this.scrollScale = 0.06,
  });

  void onPointerDown(int pointerId, Offset position) {
    final now = DateTime.now();
    _activePointers[pointerId] = position;
    _startPositions[pointerId] = position;
    if (_activePointers.length == 1) {
      _firstDownAt = now;
      _movedBeyondTapSlop = false;
      _maxPointerCount = 1;
      _dragPending = _lastTapAt != null &&
          now.difference(_lastTapAt!) <= _doubleTapDragWindow;
    } else {
      if (_activePointers.length > _maxPointerCount) {
        _maxPointerCount = _activePointers.length;
      }
      // A multi-finger touch cancels pending single-finger drag.
      _dragPending = false;
    }
  }

  void onPointerMove(int pointerId, Offset position) {
    final prev = _activePointers[pointerId];
    if (prev == null) return;
    final delta = position - prev;
    _activePointers[pointerId] = position;

    final start = _startPositions[pointerId] ?? position;
    if ((position - start).distance > _tapSlopPx) {
      _movedBeyondTapSlop = true;
    }

    if (_activePointers.length == 1 && _maxPointerCount == 1) {
      if (_dragPending && _movedBeyondTapSlop) {
        _dragPending = false;
        _dragActive = true;
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.left.name,
          'down': true,
        });
      }
      if (delta.dx.abs() > 0.01 || delta.dy.abs() > 0.01) {
        emit({
          'type': 'pointer_move',
          'dx': delta.dx * sensitivity,
          'dy': delta.dy * sensitivity,
        });
      }
    } else if (_activePointers.length == 2) {
      emit({
        'type': 'scroll',
        'dx': (delta.dx * 0.5) * scrollScale,
        'dy': (-delta.dy * 0.5) * scrollScale,
      });
    }
  }

  void onPointerUp(int pointerId) {
    _activePointers.remove(pointerId);
    _startPositions.remove(pointerId);

    if (_activePointers.isNotEmpty) return;

    final now = DateTime.now();
    _dragPending = false;
    if (_dragActive) {
      _dragActive = false;
      _lastTapAt = null;
      emit({
        'type': 'mouse_button',
        'button': MouseButtonKind.left.name,
        'down': false,
      });
      return;
    }

    final held = _firstDownAt != null
        ? now.difference(_firstDownAt!)
        : const Duration(seconds: 1);

    if (!_movedBeyondTapSlop && held <= _tapMaxDuration) {
      if (_maxPointerCount == 1) {
        _lastTapAt = now;
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.left.name,
          'down': true,
        });
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.left.name,
          'down': false,
        });
      } else if (_maxPointerCount == 2) {
        _lastTapAt = null;
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.right.name,
          'down': true,
        });
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.right.name,
          'down': false,
        });
      }
    }
  }

  void onPointerCancel(int pointerId) {
    _activePointers.remove(pointerId);
    _startPositions.remove(pointerId);
    _dragPending = false;
    if (_activePointers.isEmpty && _dragActive) {
      _dragActive = false;
      emit({
        'type': 'mouse_button',
        'button': MouseButtonKind.left.name,
        'down': false,
      });
    }
  }
}
