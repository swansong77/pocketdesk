import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/app/theme.dart';
import 'package:pocketdesk_client/core/config/app_settings.dart';
import 'package:pocketdesk_client/core/config/home_widget_bridge.dart';
import 'package:pocketdesk_client/core/input/haptics.dart';
import 'package:pocketdesk_client/core/input/trackpad_controller.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/features/onboarding/getting_started_screen.dart';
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

  group('AppSettings & AppSettingsStore', () {
    test('clamps sensitivities and round-trips through SharedPreferences',
        () async {
      SharedPreferences.setMockInitialValues({'require_biometrics': true});
      final store = AppSettingsStore();

      final initial = await store.load();
      expect(initial.requireBiometricsOnOpen, isTrue);
      expect(initial.hasSeenGettingStarted, isFalse);
      expect(initial.defaultInputMode, PointerInputMode.trackpad);
      expect(initial.qualityPreset, StreamQualityPreset.auto);

      final clamped = AppSettings.fromJson({
        'default_input_mode': 'touch',
        'quality_preset': 'balanced',
        'haptics_enabled': false,
        'start_audio_muted': true,
        'trackpad_sensitivity': 9.0,
        'scroll_sensitivity': 0.1,
        'require_biometrics': false,
        'has_seen_getting_started': true,
      });
      expect(clamped.defaultInputMode, PointerInputMode.touch);
      expect(clamped.qualityPreset, StreamQualityPreset.balanced);
      expect(clamped.hapticsEnabled, isFalse);
      expect(clamped.startAudioMuted, isTrue);
      expect(clamped.trackpadSensitivity, 2.5);
      expect(clamped.scrollSensitivity, 0.5);
      expect(clamped.hasSeenGettingStarted, isTrue);

      await store.save(clamped);
      final reloaded = await store.load();
      expect(reloaded.defaultInputMode, PointerInputMode.touch);
      expect(reloaded.qualityPreset, StreamQualityPreset.balanced);
      expect(reloaded.trackpadSensitivity, 2.5);
      expect(reloaded.scrollSensitivity, 0.5);
      expect(reloaded.requireBiometricsOnOpen, isFalse);
      expect(reloaded.hasSeenGettingStarted, isTrue);
    });
  });

  group('TrackpadController live sensitivity', () {
    test('applies updated sensitivity and scrollScale dynamically', () {
      final events = <Map<String, dynamic>>[];
      final ctrl = TrackpadController(
        emit: events.add,
        sensitivity: 1.0,
        scrollScale: 0.1,
      );

      ctrl.onPointerDown(1, const Offset(10, 10));
      ctrl.onPointerMove(1, const Offset(20, 10));
      expect(events.last['type'], 'pointer_move');
      expect(events.last['dx'], closeTo(10.0, 1e-6));

      ctrl.sensitivity = 2.0;
      ctrl.onPointerMove(1, const Offset(30, 10));
      expect(events.last['dx'], closeTo(20.0, 1e-6));
      ctrl.onPointerUp(1);
    });
  });

  group('GettingStartedScreen', () {
    testWidgets('switches OS install instructions and triggers pairing',
        (tester) async {
      var paired = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: PocketDeskTheme.dark(),
          home: GettingStartedScreen(
            isFirstRun: true,
            onStartPairing: () => paired = true,
          ),
        ),
      );

      expect(find.text('Getting Started'), findsOneWidget);
      expect(find.textContaining('bootstrap-windows.ps1'), findsOneWidget);

      await tester.tap(find.text('macOS'));
      await tester.pumpAndSettle();
      expect(find.textContaining('bootstrap-github.sh'), findsOneWidget);

      await tester.tap(find.text('Pair Your First PC'));
      await tester.pumpAndSettle();
      expect(paired, isTrue);
    });
  });
}
