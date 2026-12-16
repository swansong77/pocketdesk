import '../../core/protocol/models.dart';

enum SplitLayoutMode { single, sideBySide, stacked, grid2x2 }

class SplitPaneTarget {
  final String paneId;
  final PairedHost host;
  final String endpointHost;
  final int endpointPort;
  final ConnectionPath path;

  const SplitPaneTarget({
    required this.paneId,
    required this.host,
    required this.endpointHost,
    required this.endpointPort,
    required this.path,
  });
}

typedef QualitySender = void Function(
  String paneId,
  int targetFps,
  int maxBitrateKbps,
  int? maxWidth,
);

/// Pure state & adaptive-FPS coordinator for multi-PC split screen.
class SplitScreenCoordinator {
  final List<SplitPaneTarget> panes;
  SplitLayoutMode layoutMode;
  int focusedIndex;
  int? maximizedIndex;

  SplitScreenCoordinator({
    required List<SplitPaneTarget> initialPanes,
    SplitLayoutMode? initialLayout,
    this.focusedIndex = 0,
    this.maximizedIndex,
  })  : panes = List<SplitPaneTarget>.from(initialPanes),
        layoutMode = initialLayout ??
            (initialPanes.length <= 1
                ? SplitLayoutMode.single
                : initialPanes.length == 2
                    ? SplitLayoutMode.sideBySide
                    : SplitLayoutMode.grid2x2);

  SplitPaneTarget? get focusedPane =>
      (focusedIndex >= 0 && focusedIndex < panes.length)
          ? panes[focusedIndex]
          : null;

  void focusPane(int index, {QualitySender? onQualityUpdate}) {
    if (index < 0 || index >= panes.length) return;
    focusedIndex = index;
    applyBandwidthPolicy(onQualityUpdate);
  }

  void toggleMaximize(int index, {QualitySender? onQualityUpdate}) {
    if (index < 0 || index >= panes.length) return;
    if (maximizedIndex == index) {
      maximizedIndex = null;
    } else {
      maximizedIndex = index;
      focusedIndex = index;
    }
    applyBandwidthPolicy(onQualityUpdate);
  }

  void swapPanes(int indexA, int indexB) {
    if (indexA < 0 ||
        indexB < 0 ||
        indexA >= panes.length ||
        indexB >= panes.length ||
        indexA == indexB) {
      return;
    }
    final tmp = panes[indexA];
    panes[indexA] = panes[indexB];
    panes[indexB] = tmp;

    if (focusedIndex == indexA) {
      focusedIndex = indexB;
    } else if (focusedIndex == indexB) {
      focusedIndex = indexA;
    }
    if (maximizedIndex == indexA) {
      maximizedIndex = indexB;
    } else if (maximizedIndex == indexB) {
      maximizedIndex = indexA;
    }
  }

  void addPane(SplitPaneTarget target, {QualitySender? onQualityUpdate}) {
    if (panes.length >= 4) return;
    panes.add(target);
    if (panes.length == 2 && layoutMode == SplitLayoutMode.single) {
      layoutMode = SplitLayoutMode.sideBySide;
    } else if (panes.length >= 3) {
      layoutMode = SplitLayoutMode.grid2x2;
    }
    focusedIndex = panes.length - 1;
    maximizedIndex = null;
    applyBandwidthPolicy(onQualityUpdate);
  }

  void removePane(int index, {QualitySender? onQualityUpdate}) {
    if (index < 0 || index >= panes.length || panes.length <= 1) return;
    panes.removeAt(index);
    if (focusedIndex >= panes.length) focusedIndex = panes.length - 1;
    maximizedIndex = null;
    if (panes.length == 1) layoutMode = SplitLayoutMode.single;
    applyBandwidthPolicy(onQualityUpdate);
  }

  /// Gives full bitrate/FPS (60 fps) to the focused pane and drops unfocused panes
  /// to 12 fps / 1500 kbps / max 960px to preserve mobile decoder & bandwidth headroom.
  void applyBandwidthPolicy(QualitySender? onQualityUpdate) {
    if (onQualityUpdate == null) return;
    for (var i = 0; i < panes.length; i++) {
      final pane = panes[i];
      if (i == focusedIndex) {
        onQualityUpdate(pane.paneId, 60, 15000, null);
      } else {
        onQualityUpdate(pane.paneId, 12, 1500, 960);
      }
    }
  }
}
