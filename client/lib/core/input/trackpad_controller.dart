import 'dart:ui';

import '../protocol/models.dart';

typedef InputEmitter = void Function(Map<String, dynamic> event);

/// Stateful multi-touch trackpad gesture interpreter:
/// - 1-finger move -> velocity-accelerated relative pointer move with sub-pixel accumulation
/// - 1-finger tap -> left click
/// - double-tap + drag -> left button down while dragging
/// - 2-finger tap -> right click
/// - 2-finger drag -> smooth vertical/horizontal scroll
class TrackpadController {
  final InputEmitter emit;
  double sensitivity;
  double scrollScale;
  bool accelerated;

  final Map<int, Offset> _activePointers = {};
  final Map<int, Offset> _startPositions = {};
  DateTime? _firstDownAt;
  DateTime? _lastTapAt;
  bool _movedBeyondTapSlop = false;
  bool _dragPending = false;
  bool _dragActive = false;
  int _maxPointerCount = 0;
  double _remX = 0.0;
  double _remY = 0.0;

  static const double _tapSlopPx = 10.0;
  static const Duration _tapMaxDuration = Duration(milliseconds: 240);
  static const Duration _doubleTapDragWindow = Duration(milliseconds: 280);

  TrackpadController({
    required this.emit,
    this.sensitivity = 1.6,
    this.scrollScale = 0.08,
    this.accelerated = true,
  });

  double _gainForDelta(Offset delta) {
    if (!accelerated) return sensitivity;
    final speed = delta.distance;
    // Keep tiny finger adjustments precise (~0.95x), accelerate medium/fast swipes up to 3.8x
    // so crossing wide desktop monitors from a phone screen takes 1-2 comfortable swipes.
    final accel = (0.95 + speed * 0.20).clamp(0.95, 3.8);
    return sensitivity * accel;
  }

  void onPointerDown(int pointerId, Offset position) {
    final now = DateTime.now();
    _activePointers[pointerId] = position;
    _startPositions[pointerId] = position;
    if (_activePointers.length == 1) {
      _firstDownAt = now;
      _movedBeyondTapSlop = false;
      _maxPointerCount = 1;
      _remX = 0.0;
      _remY = 0.0;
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
      if (delta.dx.abs() > 0.005 || delta.dy.abs() > 0.005) {
        final gain = _gainForDelta(delta);
        _remX += delta.dx * gain;
        _remY += delta.dy * gain;
        // Preserve sub-pixel fractions so integer SendInput/xdotool hosts move smoothly on micro-swipes.
        if (accelerated) {
          final emitX = _remX.truncateToDouble();
          final emitY = _remY.truncateToDouble();
          _remX -= emitX;
          _remY -= emitY;
          if (emitX != 0.0 || emitY != 0.0) {
            emit({
              'type': 'pointer_move',
              'dx': emitX,
              'dy': emitY,
            });
          }
        } else {
          final emitX = _remX;
          final emitY = _remY;
          _remX = 0.0;
          _remY = 0.0;
          emit({
            'type': 'pointer_move',
            'dx': emitX,
            'dy': emitY,
          });
        }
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
