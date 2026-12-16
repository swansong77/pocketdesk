import 'package:flutter/painting.dart';

import 'dock_config.dart';

enum StripOrientation { horizontal, vertical }

class PanelPlacement {
  final PanelType type;
  final Rect rect;
  final StripOrientation orientation;

  const PanelPlacement({
    required this.type,
    required this.rect,
    required this.orientation,
  });
}

class LetterboxSolution {
  final Rect videoRect;
  final List<PanelPlacement> placements;

  const LetterboxSolution({
    required this.videoRect,
    required this.placements,
  });

  bool get hasFreeSpacePanels => placements.isNotEmpty;
}

/// Computes exact aspect-ratio-preserving video bounds and fills any leftover
/// black-bar space with smart tool panels in the user's priority order.
class LetterboxLayoutSolver {
  static const double _gap = 8.0;
  static const double _minStripThickness = 44.0;
  static const double _minBlockHeight = 112.0;

  static LetterboxSolution solve({
    required Size viewportSize,
    required double videoAspectRatio,
    required LetterboxConfig config,
    double zoomScale = 1.0,
    Offset panOffset = Offset.zero,
    double topInset = 0.0,
    double bottomInset = 64.0,
  }) {
    if (viewportSize.width <= 0 ||
        viewportSize.height <= 0 ||
        videoAspectRatio <= 0) {
      return const LetterboxSolution(videoRect: Rect.zero, placements: []);
    }

    final availTop = topInset;
    final availBottom = (viewportSize.height - bottomInset).clamp(availTop, viewportSize.height);
    final workRect = Rect.fromLTRB(0, availTop, viewportSize.width, availBottom);
    if (workRect.width <= 0 || workRect.height <= 0) {
      return const LetterboxSolution(videoRect: Rect.zero, placements: []);
    }

    final align = switch (config.alignment) {
      VideoAlignment.topOrLeft =>
        (workRect.width / workRect.height < videoAspectRatio)
            ? Alignment.topCenter
            : Alignment.centerLeft,
      VideoAlignment.center => Alignment.center,
      VideoAlignment.bottomOrRight =>
        (workRect.width / workRect.height < videoAspectRatio)
            ? Alignment.bottomCenter
            : Alignment.centerRight,
    };

    // Base fitted video rect (never stretched or cropped).
    final workAspect = workRect.width / workRect.height;
    late double baseW;
    late double baseH;
    if (workAspect > videoAspectRatio) {
      baseH = workRect.height;
      baseW = baseH * videoAspectRatio;
    } else {
      baseW = workRect.width;
      baseH = baseW / videoAspectRatio;
    }

    final baseLeft = workRect.left + (workRect.width - baseW) * (align.x + 1) * 0.5;
    final baseTop = workRect.top + (workRect.height - baseH) * (align.y + 1) * 0.5;

    // Apply current zoom & pan anchored around alignment, then clamp to viewport when zoomed larger.
    final anchorX = (align.x + 1.0) * 0.5;
    final anchorY = (align.y + 1.0) * 0.5;
    final zoomedW = baseW * zoomScale;
    final zoomedH = baseH * zoomScale;
    var zoomedLeft = baseLeft - (zoomedW - baseW) * anchorX + panOffset.dx;
    var zoomedTop = baseTop - (zoomedH - baseH) * anchorY + panOffset.dy;
    if (zoomedW >= workRect.width && panOffset.dx == 0) {
      zoomedLeft = workRect.left - (zoomedW - workRect.width) * 0.5;
    }
    if (zoomedH >= workRect.height && panOffset.dy == 0) {
      zoomedTop = workRect.top - (zoomedH - workRect.height) * 0.5;
    }
    final videoRect = Rect.fromLTWH(zoomedLeft, zoomedTop, zoomedW, zoomedH);
    final clippedVideo = videoRect.intersect(workRect);

    if (!config.enabled) {
      return LetterboxSolution(videoRect: videoRect, placements: const []);
    }

    final freeRects = <Rect>[];
    if (clippedVideo.isEmpty) {
      freeRects.add(workRect);
    } else {
      // Top & bottom letterbox bars
      if (clippedVideo.top - workRect.top >= _minStripThickness) {
        freeRects.add(Rect.fromLTRB(
          workRect.left + _gap,
          workRect.top + _gap,
          workRect.right - _gap,
          clippedVideo.top - _gap,
        ));
      }
      if (workRect.bottom - clippedVideo.bottom >= _minStripThickness) {
        freeRects.add(Rect.fromLTRB(
          workRect.left + _gap,
          clippedVideo.bottom + _gap,
          workRect.right - _gap,
          workRect.bottom - _gap,
        ));
      }
      // Left & right pillarbox bars (within clipped video vertical span)
      if (clippedVideo.left - workRect.left >= _minStripThickness) {
        freeRects.add(Rect.fromLTRB(
          workRect.left + _gap,
          clippedVideo.top + _gap,
          clippedVideo.left - _gap,
          clippedVideo.bottom - _gap,
        ));
      }
      if (workRect.right - clippedVideo.right >= _minStripThickness) {
        freeRects.add(Rect.fromLTRB(
          clippedVideo.right + _gap,
          clippedVideo.top + _gap,
          workRect.right - _gap,
          clippedVideo.bottom - _gap,
        ));
      }
    }

    // Sort free rects largest-area first so primary tools get the best surface.
    freeRects.removeWhere((r) => r.width < _minStripThickness || r.height < _minStripThickness);
    freeRects.sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));

    final placements = <PanelPlacement>[];
    final available = List<Rect>.from(freeRects);

    for (final panel in config.priorityOrder) {
      if (available.isEmpty) break;
      final placed = _placePanel(panel, available);
      if (placed != null) {
        placements.add(placed);
      }
    }

    return LetterboxSolution(videoRect: videoRect, placements: placements);
  }

  static PanelPlacement? _placePanel(PanelType panel, List<Rect> available) {
    for (var i = 0; i < available.length; i++) {
      final r = available[i];
      switch (panel) {
        case PanelType.trackpad:
          if (r.width >= 130 && r.height >= _minBlockHeight) {
            available.removeAt(i);
            // Reserve remaining vertical height below trackpad if generous space exists
            // so shortcut grids / media / zoom panels can stack cleanly below or above.
            var padHeight = r.height;
            if (r.height >= 260) {
              padHeight = (r.height * 0.62).clamp(160.0, 290.0);
              final belowRect = Rect.fromLTRB(
                r.left,
                r.top + padHeight + _gap,
                r.right,
                r.bottom,
              );
              if (belowRect.height >= _minStripThickness) {
                available.insert(i, belowRect);
              }
            }
            // If wide enough for an adjacent scroll strip, carve 52dp on the right!
            if (r.width >= 240) {
              final padRect =
                  Rect.fromLTWH(r.left, r.top, r.width - 52, padHeight);
              final scrollRect =
                  Rect.fromLTWH(r.right - 44, r.top, 44, padHeight);
              available.insert(i, scrollRect);
              return PanelPlacement(
                type: PanelType.trackpad,
                rect: padRect,
                orientation: StripOrientation.horizontal,
              );
            }
            return PanelPlacement(
              type: PanelType.trackpad,
              rect: Rect.fromLTWH(r.left, r.top, r.width, padHeight),
              orientation: StripOrientation.horizontal,
            );
          }
          break;

        case PanelType.scrollStrip:
          if (r.height >= r.width && r.width >= 40 && r.height >= 90) {
            available.removeAt(i);
            return PanelPlacement(
              type: PanelType.scrollStrip,
              rect: Rect.fromLTWH(r.left, r.top, r.width.clamp(40, 56), r.height),
              orientation: StripOrientation.vertical,
            );
          }
          if (r.width > r.height && r.height >= 42 && r.width >= 120) {
            available.removeAt(i);
            final stripH = r.height.clamp(42.0, 52.0);
            if (r.height - stripH >= 56) {
              available.insert(
                i,
                Rect.fromLTRB(r.left, r.top + stripH + _gap, r.right, r.bottom),
              );
            }
            return PanelPlacement(
              type: PanelType.scrollStrip,
              rect: Rect.fromLTWH(r.left, r.top, r.width, stripH),
              orientation: StripOrientation.horizontal,
            );
          }
          break;

        case PanelType.shortcutGrid:
          if (r.width >= 140 && r.height >= 54) {
            available.removeAt(i);
            final gridH = r.height >= 130 ? 96.0 : r.height;
            if (r.height - gridH >= 54) {
              available.insert(
                i,
                Rect.fromLTRB(r.left, r.top + gridH + _gap, r.right, r.bottom),
              );
            }
            return PanelPlacement(
              type: PanelType.shortcutGrid,
              rect: Rect.fromLTWH(r.left, r.top, r.width, gridH),
              orientation: StripOrientation.horizontal,
            );
          }
          break;

        case PanelType.mediaVolume:
          if (r.width >= 180 && r.height >= 44) {
            available.removeAt(i);
            final h = r.height.clamp(44.0, 54.0);
            if (r.height - h >= 50) {
              available.insert(
                i,
                Rect.fromLTRB(r.left, r.top + h + _gap, r.right, r.bottom),
              );
            }
            return PanelPlacement(
              type: PanelType.mediaVolume,
              rect: Rect.fromLTWH(r.left, r.top, r.width, h),
              orientation: StripOrientation.horizontal,
            );
          }
          break;

        case PanelType.zoomSlider:
          if (r.width >= 150 && r.height >= 44) {
            available.removeAt(i);
            final h = r.height.clamp(44.0, 52.0);
            if (r.height - h >= 50) {
              available.insert(
                i,
                Rect.fromLTRB(r.left, r.top + h + _gap, r.right, r.bottom),
              );
            }
            return PanelPlacement(
              type: PanelType.zoomSlider,
              rect: Rect.fromLTWH(r.left, r.top, r.width, h),
              orientation: StripOrientation.horizontal,
            );
          }
          break;
      }
    }
    return null;
  }
}
