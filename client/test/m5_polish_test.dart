import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/config/home_widget_bridge.dart';
import 'package:pocketdesk_client/core/input/haptics.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('HomeWidgetBridge', () {
    test('publishes and reads latest PC status summary for widgets', () async {
      SharedPreferences.setMockInitialValues({});
      const host = PairedHost(
        hostId: 'h-win-1',
        name: 'Workstation',
        ed25519PubB64: 'pub',
        endpoints: HostEndpoints(
          lan: ['192.168.1.42:47989'],
          tailscaleIp: '100.80.1.5',
        ),
        macAddrs: ['AA:BB:CC:DD:EE:FF'],
      );

      await HomeWidgetBridge.publishHostSummary(
        host: host,
        status: HostStatus.online,
        path: ConnectionPath.tailscale,
      );

      final summary = await HomeWidgetBridge.readLatestSummary();
      expect(summary, isNotNull);
      expect(summary!['host_id'], 'h-win-1');
      expect(summary['name'], 'Workstation');
      expect(summary['status'], 'online');
      expect(summary['path'], 'Tailscale');
      expect(summary['deep_link'], 'pocketdesk://connect?host_id=h-win-1');
    });
  });

  group('PocketDeskHaptics', () {
    test('respects enabled flag without throwing in unit tests', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      PocketDeskHaptics.enabled = false;
      PocketDeskHaptics.click();
      PocketDeskHaptics.modeChange();
      PocketDeskHaptics.scrollTick();
      PocketDeskHaptics.enabled = true;
    });
  });
}
