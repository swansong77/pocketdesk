import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/features/session/split_screen_coordinator.dart';

SplitPaneTarget _pane(String id, String name) {
  return SplitPaneTarget(
    paneId: id,
    host: PairedHost(
      hostId: id,
      name: name,
      ed25519PubB64: 'pub',
      endpoints: const HostEndpoints(lan: ['192.168.1.10:47989']),
      macAddrs: const [],
    ),
    endpointHost: '192.168.1.10',
    endpointPort: 47989,
    path: ConnectionPath.lan,
  );
}

void main() {
  group('SplitScreenCoordinator', () {
    test('focusPane boosts focused stream to 60fps and throttles unfocused to 12fps',
        () {
      final coord = SplitScreenCoordinator(
        initialPanes: [_pane('p1', 'Win'), _pane('p2', 'Mac'), _pane('p3', 'Linux')],
      );
      expect(coord.layoutMode, SplitLayoutMode.grid2x2);

      final recorded = <String, int>{};
      coord.focusPane(1, onQualityUpdate: (id, fps, _, __) {
        recorded[id] = fps;
      });

      expect(coord.focusedIndex, 1);
      expect(recorded['p1'], 12);
      expect(recorded['p2'], 60);
      expect(recorded['p3'], 12);
    });

    test('swapPanes keeps focus tracking moved pane and toggleMaximize works', () {
      final coord = SplitScreenCoordinator(
        initialPanes: [_pane('p1', 'Win'), _pane('p2', 'Mac')],
      );
      expect(coord.focusedIndex, 0);
      coord.swapPanes(0, 1);
      expect(coord.panes[1].paneId, 'p1');
      expect(coord.focusedIndex, 1);

      coord.toggleMaximize(0);
      expect(coord.maximizedIndex, 0);
      expect(coord.focusedIndex, 0);

      coord.toggleMaximize(0);
      expect(coord.maximizedIndex, isNull);
    });
  });
}
