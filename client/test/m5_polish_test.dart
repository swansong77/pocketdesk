import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/app/theme.dart';
import 'package:pocketdesk_client/core/config/app_logger.dart';
import 'package:pocketdesk_client/core/config/app_settings.dart';
import 'package:pocketdesk_client/core/config/app_version.dart';
import 'package:pocketdesk_client/core/config/dock_config.dart';
import 'package:pocketdesk_client/core/config/home_widget_bridge.dart';
import 'package:pocketdesk_client/core/discovery/discovery_service.dart';
import 'package:pocketdesk_client/core/discovery/tailscale_cli_reader.dart';
import 'package:pocketdesk_client/core/input/haptics.dart';
import 'package:pocketdesk_client/core/input/keyboard_bridge.dart';
import 'package:pocketdesk_client/core/input/modifier_state.dart';
import 'package:pocketdesk_client/core/input/remote_pointer_helper.dart';
import 'package:pocketdesk_client/core/input/trackpad_controller.dart';
import 'package:pocketdesk_client/core/protocol/identity_store.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/core/transport/webrtc_session.dart';
import 'package:pocketdesk_client/features/onboarding/getting_started_screen.dart';
import 'package:pocketdesk_client/features/session/soft_keyboard_bar.dart';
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

  group('Version identification', () {
    test('kPocketDeskClientVersion matches pubspec.yaml', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(r'^version:\s*([^+\s]+)', multiLine: true)
          .firstMatch(pubspec);
      expect(match, isNotNull);
      expect(kPocketDeskClientVersion, match!.group(1));
      expect(kPocketDeskClientVersionLabel, 'v${match.group(1)}');
    });

    test('PairInfo parses optional host_version for backwards compatibility', () {
      final withVersion = PairInfo.fromJson({
        'host_id': 'h-1',
        'host_name': 'Mac',
        'ed25519_pub': 'pub',
        'lan_addrs': ['192.168.1.11:47989'],
        'pairing_active': true,
        'host_version': '0.1.22',
      });
      expect(withVersion.hostVersion, '0.1.22');

      final legacy = PairInfo.fromJson({
        'host_id': 'h-1',
        'host_name': 'Mac',
        'ed25519_pub': 'pub',
        'lan_addrs': ['192.168.1.11:47989'],
        'pairing_active': true,
      });
      expect(legacy.hostVersion, isNull);
    });
  });

  group('AppLogger', () {
    test('buffers, filters, and formats diagnostic logs', () {
      AppLogger.clear();
      AppLogger.info('session', 'Connected');
      AppLogger.warn('webrtc', 'Packet loss');
      AppLogger.error('wake', 'Proxy timeout');
      expect(AppLogger.entries.length, 3);
      final warnPlus = AppLogger.formatAll(minLevel: AppLogLevel.warn);
      expect(warnPlus.contains('Packet loss'), isTrue);
      expect(warnPlus.contains('Proxy timeout'), isTrue);
      expect(warnPlus.contains('Connected'), isFalse);
      AppLogger.clear();
      expect(AppLogger.entries, isEmpty);
    });
  });

  group('Mouse wheel scroll vs zoom', () {
    testWidgets(
        'vertical mouse scroll forwards to host instead of zooming when scaleEnabled is false',
        (tester) async {
      final events = <Map<String, dynamic>>[];
      final zoomCtrl = TransformationController();
      final dispatcher = RemotePointerDispatcher();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveViewer(
              transformationController: zoomCtrl,
              panEnabled: false,
              scaleEnabled: false,
              trackpadScrollCausesScale: false,
              minScale: 1.0,
              maxScale: 6.0,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: (s) =>
                    dispatcher.handleSignal(s, emit: events.add),
                child: const SizedBox(width: 400, height: 300),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(SizedBox));
      final testPointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(testPointer.hover(center));
      await tester.sendEventToBinding(testPointer.scroll(const Offset(0, 120)));
      await tester.pump();

      expect(zoomCtrl.value.getMaxScaleOnAxis(), closeTo(1.0, 1e-6));
      expect(events.length, 1);
      expect(events.first['type'], 'scroll');
      expect((events.first['dy'] as double), closeTo(-4.8, 1e-6));
      zoomCtrl.dispose();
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
    test('applies updated sensitivity and acceleration smoothly', () {
      final events = <Map<String, dynamic>>[];
      final ctrl = TrackpadController(
        emit: events.add,
        sensitivity: 1.0,
        scrollScale: 0.1,
        accelerated: false,
      );

      ctrl.onPointerDown(1, const Offset(10, 10));
      ctrl.onPointerMove(1, const Offset(20, 10));
      expect(events.last['type'], 'pointer_move');
      expect(events.last['dx'], closeTo(10.0, 1e-6));

      ctrl.sensitivity = 2.0;
      ctrl.onPointerMove(1, const Offset(30, 10));
      expect(events.last['dx'], closeTo(20.0, 1e-6));
      ctrl.onPointerUp(1);

      // With acceleration enabled, fast swipes boost further and fractional
      // micro-deltas accumulate instead of truncating to zero.
      events.clear();
      final accel = TrackpadController(emit: events.add, sensitivity: 1.5);
      accel.onPointerDown(2, Offset.zero);
      accel.onPointerMove(2, const Offset(0.5, 0));
      accel.onPointerMove(2, const Offset(1.0, 0));
      expect(events.isNotEmpty, isTrue);
      accel.onPointerMove(2, const Offset(16.0, 0));
      expect((events.last['dx'] as num).toDouble(), greaterThan(30.0));
      accel.onPointerUp(2);
    });
  });

  group('RemotePointerDispatcher desktop mouse', () {
    test('maps desktop mouse hover, right click, and matching button release',
        () {
      final events = <Map<String, dynamic>>[];
      final dispatcher = RemotePointerDispatcher();
      final trackpad = TrackpadController(emit: events.add);

      dispatcher.handleHover(
        const PointerHoverEvent(
          kind: PointerDeviceKind.mouse,
          position: Offset(400, 300),
        ),
        viewportSize: const Size(800, 600),
        videoAspectRatio: 4 / 3,
        alignment: Alignment.center,
        monitorId: 'cg-1',
        emit: events.add,
      );
      expect(events.last['type'], 'pointer_abs');
      expect(events.last['x'], closeTo(0.5, 1e-6));
      expect(events.last['y'], closeTo(0.5, 1e-6));

      dispatcher.handleDown(
        const PointerDownEvent(
          pointer: 9,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
          position: Offset(400, 300),
        ),
        inputMode: PointerInputMode.trackpad,
        trackpad: trackpad,
        viewportSize: const Size(800, 600),
        videoAspectRatio: 4 / 3,
        alignment: Alignment.center,
        monitorId: 'cg-1',
        emit: events.add,
      );
      expect(events.last['type'], 'mouse_button');
      expect(events.last['button'], 'right');
      expect(events.last['down'], isTrue);

      dispatcher.handleUp(
        const PointerUpEvent(
          pointer: 9,
          kind: PointerDeviceKind.mouse,
          position: Offset(400, 300),
        ),
        inputMode: PointerInputMode.trackpad,
        trackpad: trackpad,
        emit: events.add,
      );
      expect(events.last['type'], 'mouse_button');
      expect(events.last['button'], 'right');
      expect(events.last['down'], isFalse);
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
      expect(find.textContaining('setup-windows.ps1'), findsOneWidget);

      await tester.tap(find.text('macOS'));
      await tester.pumpAndSettle();
      expect(find.textContaining('setup.sh'), findsOneWidget);

      await tester.tap(find.text('Pair Your First PC'));
      await tester.pumpAndSettle();
      expect(paired, isTrue);
    });
  });

  group('IdentityStore fallback recovery', () {
    test('falls back cleanly when Keychain throws -34018 entitlement error',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final store = IdentityStore(storage: const _ThrowingSecureStorage());

      final id1 = await store.loadOrCreateIdentity('Mac-Test');
      final id2 = await store.loadOrCreateIdentity('Mac-Test');
      expect(id1.deviceId, equals(id2.deviceId));
      expect(id1.publicKeyB64, equals(id2.publicKeyB64));

      const host = PairedHost(
        hostId: 'h-mac-1',
        name: 'Mac Mini',
        ed25519PubB64: 'pub-key',
        endpoints: HostEndpoints(lan: ['192.168.1.11:47989']),
        macAddrs: [],
      );
      await store.savePairedHost(host);
      final hosts = await store.loadPairedHosts();
      expect(hosts.length, 1);
      expect(hosts.first.hostId, 'h-mac-1');
    });
  });

  group('PairInfo model', () {
    test('parses zero-camera pair_info_response payload cleanly', () {
      final info = PairInfo.fromJson({
        'v': 1,
        'host_id': 'de94c3bf-5b5c-4452-bbbf-fc71881fbfde',
        'host_name': 'Mac-Studio',
        'ed25519_pub': 'abc123',
        'lan_addrs': ['192.168.1.11:47989'],
        'tailscale_ip': '100.73.249.98',
        'magic_dns': 'mac-studio.ts.net',
        'mac_addrs': ['AA:BB:CC:DD:EE:FF'],
        'pairing_active': true,
      });
      expect(info.hostName, 'Mac-Studio');
      expect(info.pairingActive, isTrue);
      expect(info.endpoints.lan, ['192.168.1.11:47989']);
      expect(info.endpoints.tailscaleIp, '100.73.249.98');
    });
  });

  group('Tailscale detection and probe state', () {
    test('detects 100.64.0.0/10 Tailscale CGNAT and fd7a IPv6 addresses', () {
      expect(TailscaleCliReader.isTailscaleIpv4('100.64.0.1'), isTrue);
      expect(TailscaleCliReader.isTailscaleIpv4('100.73.249.98'), isTrue);
      expect(TailscaleCliReader.isTailscaleIpv4('100.127.255.254'), isTrue);
      expect(TailscaleCliReader.isTailscaleIpv4('100.63.255.1'), isFalse);
      expect(TailscaleCliReader.isTailscaleIpv4('100.128.0.1'), isFalse);
      expect(TailscaleCliReader.isTailscaleIpv4('192.168.1.11'), isFalse);

      expect(
        TailscaleCliReader.isTailscaleIpv6('fd7a:115c:a1e0::ab12:cd34'),
        isTrue,
      );
      expect(TailscaleCliReader.isTailscaleIpv6('fe80::1'), isFalse);
    });

    test('HostProbeResult tracks dual LAN and Tailscale reachability', () {
      const probe = HostProbeResult(
        status: HostStatus.online,
        path: ConnectionPath.lan,
        activeEndpoint: '192.168.1.11:47989',
        lanReachable: true,
        lanEndpoint: '192.168.1.11:47989',
        tailscaleReachable: true,
        tailscaleEndpoint: '100.73.249.98:47989',
      );
      expect(probe.lanReachable, isTrue);
      expect(probe.tailscaleReachable, isTrue);
      expect(probe.tailscaleEndpoint, '100.73.249.98:47989');
    });
  });

  group('Keyboard bridge, Android soft IME, and macOS presets', () {
    test('maps physical symbols, numpad, media keys, and ASCII modifier combos',
        () {
      expect(
        KeyboardBridge.physicalKeyToDomCode(PhysicalKeyboardKey.minus),
        'Minus',
      );
      expect(
        KeyboardBridge.physicalKeyToDomCode(PhysicalKeyboardKey.equal),
        'Equal',
      );
      expect(
        KeyboardBridge.physicalKeyToDomCode(PhysicalKeyboardKey.metaRight),
        'MetaRight',
      );
      expect(
        KeyboardBridge.physicalKeyToDomCode(PhysicalKeyboardKey.numpadEnter),
        'NumpadEnter',
      );
      expect(
        KeyboardBridge.physicalKeyToDomCode(
            PhysicalKeyboardKey.mediaPlayPause),
        'MediaPlayPause',
      );
      expect(KeyboardBridge.asciiCharToDomKey('c'),
          (code: 'KeyC', shift: false));
      expect(KeyboardBridge.asciiCharToDomKey('C'),
          (code: 'KeyC', shift: true));
      expect(KeyboardBridge.asciiCharToDomKey('?'),
          (code: 'Slash', shift: true));
    });

    test('SoftKeyboardTextDiff handles empty backspace, autocorrect, and IME text',
        () {
      // Deleting sentinel when field looks empty still emits 1 Backspace.
      final emptyBs = SoftKeyboardTextDiff.diff('', '');
      expect(emptyBs.backspaceCount, 1);
      expect(emptyBs.insertedText, '');

      // Normal append with sentinel intact.
      final typed = SoftKeyboardTextDiff.diff(
          'hel', '${SoftKeyboardTextDiff.sentinel}hello');
      expect(typed.backspaceCount, 0);
      expect(typed.insertedText, 'lo');
      expect(typed.normalizedCurrent, 'hello');

      // Autocorrect replacing suffix "teh" -> "the".
      final corrected = SoftKeyboardTextDiff.diff(
          'teh', '${SoftKeyboardTextDiff.sentinel}the');
      expect(corrected.backspaceCount, 2);
      expect(corrected.insertedText, 'he');
    });

    testWidgets(
        'RemoteKeyboardController sends soft Enter, sticky Ctrl+C, and macOS presets',
        (tester) async {
      final events = <Map<String, dynamic>>[];
      final mods = StickyModifierController();
      final ctrl = RemoteKeyboardController(modifiers: mods);
      addTearDown(ctrl.dispose);

      // Typing with sticky Ctrl armed sends real KeyEvent ControlLeft+KeyC then releases Ctrl.
      for (final evt in mods.toggle(ModifierKey.ctrl)) {
        events.add(evt);
      }
      ctrl.handleSoftTextChange(
        '${SoftKeyboardTextDiff.sentinel}c',
        emit: events.add,
      );
      expect(
        events.where((e) => e['type'] == 'key_event' && e['code'] == 'KeyC').length,
        2,
      );
      expect(mods.stateOf(ModifierKey.ctrl), StickyState.off);

      // Soft Enter sends KeyEvent Enter down+up and resets controller with sentinel.
      events.clear();
      ctrl.handleSoftEnter(emit: events.add);
      expect(events.map((e) => '${e['code']}:${e['down']}').toList(), [
        'Enter:true',
        'Enter:false',
      ]);
      expect(ctrl.textController.text, SoftKeyboardTextDiff.sentinel);

      // Preset Copy maps to Cmd+C on macOS hosts and Ctrl+C on Windows/Linux hosts.
      expect(
        resolvePresetKeysForHost(presetShortcuts[0], isMacHost: true),
        const ['MetaLeft', 'KeyC'],
      );
      expect(
        resolvePresetKeysForHost(presetShortcuts[0], isMacHost: false),
        const ['ControlLeft', 'KeyC'],
      );
    });
  });

  group('Session Resume & Keyframe Safety', () {
    test('PocketDeskSession handles keyframe/resume/dispose safely offline',
        () async {
      const host = PairedHost(
        hostId: 'h-mac-resume',
        name: 'MacStudio',
        ed25519PubB64: 'pub',
        endpoints: HostEndpoints(
          lan: ['192.168.1.11:47989'],
          tailscaleIp: '100.73.249.98',
        ),
        macAddrs: ['AA:BB:CC:DD:EE:FF'],
      );
      final session = PocketDeskSession(
        host: host,
        connectionPath: ConnectionPath.lan,
      );

      // Should not throw when data channel/renderer are uninitialized.
      session.requestKeyframe();
      session.wakeDisplay();
      session.sleepDisplay();
      session.setKeepAwake(true);
      await session.refreshOnResume();
      await session.dispose();
      // Subsequent calls after dispose must be safe no-ops.
      session.requestKeyframe();
      session.wakeDisplay();
      await session.refreshOnResume();
    });

    test('sendShortcut emits running modifier bitmasks cleanly', () {
      final events = <Map<String, dynamic>>[];
      final mods = StickyModifierController();
      final ctrl = RemoteKeyboardController(modifiers: mods);
      addTearDown(ctrl.dispose);

      ctrl.sendShortcut(
        const ['MetaLeft', 'ShiftLeft', 'KeyP'],
        emit: events.add,
      );
      expect(
        events.map((e) => '${e['code']}:${e['down']}:${e['modifiers']}').toList(),
        [
          'MetaLeft:true:8',
          'ShiftLeft:true:12',
          'KeyP:true:12',
          'KeyP:false:12',
          'ShiftLeft:false:8',
          'MetaLeft:false:0',
        ],
      );
    });

    test('hardwareModifierBitMask handles idle and release masking safely', () {
      expect(
        RemoteKeyboardController.hardwareModifierBitMask(
          releasingDomCode: 'ShiftLeft',
        ),
        0,
      );
    });
  });
}

class _ThrowingSecureStorage extends FlutterSecureStorage {
  const _ThrowingSecureStorage();

  PlatformException _err() => PlatformException(
        code: 'Unexpected security result code',
        message: 'A required entitlement is not present.',
        details: '-34018',
      );

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      throw _err();

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      throw _err();

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      throw _err();
}
