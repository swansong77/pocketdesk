import 'package:flutter/painting.dart';

/// Maps viewport touch coordinates into normalized [0.0, 1.0] coordinates
/// on the remote video frame, preserving exact aspect ratio (never stretching/cropping).
class TouchCoordinateMapper {
  /// Computes the fitted video rect inside [viewportSize] for [videoAspectRatio].
  static Rect computeVideoRect({
    required Size viewportSize,
    required double videoAspectRatio,
    Alignment alignment = Alignment.center,
  }) {
    if (viewportSize.width <= 0 ||
        viewportSize.height <= 0 ||
        videoAspectRatio <= 0) {
      return Rect.zero;
    }
    final viewAspect = viewportSize.width / viewportSize.height;
    late double w;
    late double h;
    if (viewAspect > videoAspectRatio) {
      h = viewportSize.height;
      w = h * videoAspectRatio;
    } else {
      w = viewportSize.width;
      h = w / videoAspectRatio;
    }
    final extraX = viewportSize.width - w;
    final extraY = viewportSize.height - h;
    final left = extraX * (alignment.x + 1.0) * 0.5;
    final top = extraY * (alignment.y + 1.0) * 0.5;
    return Rect.fromLTWH(left, top, w, h);
  }

  /// Returns normalized `(x, y)` in `[0.0, 1.0]`, or `null` if the touch landed
  /// inside letterbox black-bar space outside the video rect.
  static Offset? toNormalizedRemote({
    required Offset localPointInVideoViewport,
    required Size viewportSize,
    required double videoAspectRatio,
    Alignment alignment = Alignment.center,
  }) {
    final rect = computeVideoRect(
      viewportSize: viewportSize,
      videoAspectRatio: videoAspectRatio,
      alignment: alignment,
    );
    if (rect.isEmpty || !rect.contains(localPointInVideoViewport)) {
      return null;
    }
    final nx = (localPointInVideoViewport.dx - rect.left) / rect.width;
    final ny = (localPointInVideoViewport.dy - rect.top) / rect.height;
    return Offset(nx.clamp(0.0, 1.0), ny.clamp(0.0, 1.0));
  }
}
