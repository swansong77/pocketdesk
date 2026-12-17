import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';

import '../protocol/models.dart';
import 'touch_mapper.dart';
import 'trackpad_controller.dart';

/// Maps desktop mouse events (`hover`, `down`, `move` drag, `up`, `scroll`) and
/// mobile touch/trackpad pointer streams into PocketDesk protocol input events.
class RemotePointerDispatcher {
  final Map<int, MouseButtonKind> _pressedMouseButtons = {};

  bool get hasPressedMouseButton => _pressedMouseButtons.isNotEmpty;

  static MouseButtonKind buttonFromMask(int buttons) {
    if ((buttons & kSecondaryMouseButton) != 0) return MouseButtonKind.right;
    if ((buttons & kMiddleMouseButton) != 0) return MouseButtonKind.middle;
    if ((buttons & kBackMouseButton) != 0) return MouseButtonKind.back;
    if ((buttons & kForwardMouseButton) != 0) return MouseButtonKind.forward;
    return MouseButtonKind.left;
  }

  static bool _isDesktopPointer(PointerDeviceKind kind) {
    return kind == PointerDeviceKind.mouse || kind == PointerDeviceKind.stylus;
  }

  bool _emitAbs(
    Offset localPosition, {
    required Size viewportSize,
    required double videoAspectRatio,
    required Alignment alignment,
    required String? monitorId,
    required InputEmitter emit,
  }) {
    final norm = TouchCoordinateMapper.toNormalizedRemote(
      localPointInVideoViewport: localPosition,
      viewportSize: viewportSize,
      videoAspectRatio: videoAspectRatio,
      alignment: alignment,
    );
    if (norm == null) return false;
    emit({
      'type': 'pointer_abs',
      'x': norm.dx,
      'y': norm.dy,
      'monitor_id': monitorId,
    });
    return true;
  }

  void handleSignal(PointerSignalEvent signal, {required InputEmitter emit}) {
    if (signal is PointerScrollEvent) {
      emit({
        'type': 'scroll',
        'dx': -signal.scrollDelta.dx * 0.04,
        'dy': -signal.scrollDelta.dy * 0.04,
      });
    }
  }

  void handleHover(
    PointerHoverEvent event, {
    required Size viewportSize,
    required double videoAspectRatio,
    required Alignment alignment,
    required String? monitorId,
    required InputEmitter emit,
  }) {
    if (!_isDesktopPointer(event.kind)) return;
    _emitAbs(
      event.localPosition,
      viewportSize: viewportSize,
      videoAspectRatio: videoAspectRatio,
      alignment: alignment,
      monitorId: monitorId,
      emit: emit,
    );
  }

  void handleDown(
    PointerDownEvent event, {
    required PointerInputMode inputMode,
    required TrackpadController trackpad,
    required Size viewportSize,
    required double videoAspectRatio,
    required Alignment alignment,
    required String? monitorId,
    required InputEmitter emit,
  }) {
    if (_isDesktopPointer(event.kind)) {
      _emitAbs(
        event.localPosition,
        viewportSize: viewportSize,
        videoAspectRatio: videoAspectRatio,
        alignment: alignment,
        monitorId: monitorId,
        emit: emit,
      );
      final btn = buttonFromMask(event.buttons);
      _pressedMouseButtons[event.pointer] = btn;
      emit({
        'type': 'mouse_button',
        'button': btn.name,
        'down': true,
      });
      return;
    }

    if (inputMode == PointerInputMode.trackpad) {
      trackpad.onPointerDown(event.pointer, event.localPosition);
    } else {
      final hit = _emitAbs(
        event.localPosition,
        viewportSize: viewportSize,
        videoAspectRatio: videoAspectRatio,
        alignment: alignment,
        monitorId: monitorId,
        emit: emit,
      );
      if (hit) {
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.left.name,
          'down': true,
        });
      }
    }
  }

  void handleMove(
    PointerMoveEvent event, {
    required PointerInputMode inputMode,
    required TrackpadController trackpad,
    required Size viewportSize,
    required double videoAspectRatio,
    required Alignment alignment,
    required String? monitorId,
    required InputEmitter emit,
  }) {
    if (_isDesktopPointer(event.kind)) {
      final inside = _emitAbs(
        event.localPosition,
        viewportSize: viewportSize,
        videoAspectRatio: videoAspectRatio,
        alignment: alignment,
        monitorId: monitorId,
        emit: emit,
      );
      if (!inside && (event.delta.dx != 0 || event.delta.dy != 0)) {
        emit({
          'type': 'pointer_move',
          'dx': event.delta.dx,
          'dy': event.delta.dy,
        });
      }
      return;
    }

    if (inputMode == PointerInputMode.trackpad) {
      trackpad.onPointerMove(event.pointer, event.localPosition);
    } else {
      _emitAbs(
        event.localPosition,
        viewportSize: viewportSize,
        videoAspectRatio: videoAspectRatio,
        alignment: alignment,
        monitorId: monitorId,
        emit: emit,
      );
    }
  }

  void handleUp(
    PointerUpEvent event, {
    required PointerInputMode inputMode,
    required TrackpadController trackpad,
    required InputEmitter emit,
  }) {
    if (_isDesktopPointer(event.kind)) {
      final btn =
          _pressedMouseButtons.remove(event.pointer) ?? MouseButtonKind.left;
      emit({
        'type': 'mouse_button',
        'button': btn.name,
        'down': false,
      });
      return;
    }

    if (inputMode == PointerInputMode.trackpad) {
      trackpad.onPointerUp(event.pointer);
    } else {
      emit({
        'type': 'mouse_button',
        'button': MouseButtonKind.left.name,
        'down': false,
      });
    }
  }

  void handleCancel(
    PointerCancelEvent event, {
    required PointerInputMode inputMode,
    required TrackpadController trackpad,
    required InputEmitter emit,
  }) {
    final btn = _pressedMouseButtons.remove(event.pointer);
    if (btn != null) {
      emit({
        'type': 'mouse_button',
        'button': btn.name,
        'down': false,
      });
    }
    if (!_isDesktopPointer(event.kind)) {
      if (inputMode == PointerInputMode.trackpad) {
        trackpad.onPointerCancel(event.pointer);
      } else {
        emit({
          'type': 'mouse_button',
          'button': MouseButtonKind.left.name,
          'down': false,
        });
      }
    }
  }
}
