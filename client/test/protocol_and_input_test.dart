import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/input/modifier_state.dart';
import 'package:pocketdesk_client/core/input/touch_mapper.dart';
import 'package:pocketdesk_client/core/input/trackpad_controller.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';

void main() {
  group('QrPairingPayload', () {
    test('parses valid QR payload and rejects expired', () {
      final now = 1700000000;
      final raw = jsonEncode({
        'v': 1,
        'host_id': '550e8400-e29b-41d4-a716-446655440000',
        'name': 'Workstation',
        'ed25519_pub': 'AAAA',
        'endpoints': {
          'lan': ['192.168.1.10:47989'],
          'tailscale_ip': '100.64.0.10',
          'magic_dns': 'workstation.ts.net',
        },
        'mac_addrs': ['AA:BB:CC:DD:EE:FF'],
        'pair_token': 'tok123',
        'exp': now + 300,
      });

      final parsed = QrPairingPayload.fromQrJson(raw, nowUnixSecs: now + 10);
      expect(parsed.name, 'Workstation');
      expect(parsed.endpoints.tailscaleIp, '100.64.0.10');

      expect(
        () => QrPairingPayload.fromQrJson(raw, nowUnixSecs: now + 301),
        throwsFormatException,
      );
    });
  });

  group('TrackpadController', () {
    test('emits relative moves, left tap, and two-finger right tap', () {
      final emitted = <Map<String, dynamic>>[];
      final tp = TrackpadController(emit: emitted.add, sensitivity: 1.0);

      tp.onPointerDown(1, const Offset(100, 100));
      tp.onPointerMove(1, const Offset(120, 115));
      tp.onPointerUp(1);
      expect(emitted.any((e) => e['type'] == 'pointer_move'), isTrue);

      emitted.clear();
      tp.onPointerDown(2, const Offset(50, 50));
      tp.onPointerUp(2);
      expect(emitted.length, 2);
      expect(emitted[0]['button'], 'left');
      expect(emitted[0]['down'], true);
      expect(emitted[1]['down'], false);

      emitted.clear();
      tp.onPointerDown(3, const Offset(50, 50));
      tp.onPointerDown(4, const Offset(80, 50));
      tp.onPointerUp(3);
      tp.onPointerUp(4);
      expect(emitted.length, 2);
      expect(emitted[0]['button'], 'right');
    });
  });

  group('StickyModifierController', () {
    test('armed modifier releases after non-modifier key while locked persists',
        () {
      final ctrl = StickyModifierController();
      final armEvts = ctrl.toggle(ModifierKey.ctrl);
      expect(armEvts.single['down'], true);
      expect(ctrl.stateOf(ModifierKey.ctrl), StickyState.armed);

      final release = ctrl.consumeArmedAfterKey();
      expect(release.single['down'], false);
      expect(ctrl.stateOf(ModifierKey.ctrl), StickyState.off);

      ctrl.toggle(ModifierKey.shift); // armed
      ctrl.toggle(ModifierKey.shift); // locked
      expect(ctrl.stateOf(ModifierKey.shift), StickyState.locked);
      expect(ctrl.consumeArmedAfterKey(), isEmpty);
      expect(ctrl.stateOf(ModifierKey.shift), StickyState.locked);
    });
  });

  group('TouchCoordinateMapper', () {
    test('maps inside letterboxed video rect and ignores black bars', () {
      const view = Size(400, 800); // portrait phone
      const aspect = 16 / 9; // 400x225 centered at top=287.5

      final outside = TouchCoordinateMapper.toNormalizedRemote(
        localPointInVideoViewport: const Offset(200, 50),
        viewportSize: view,
        videoAspectRatio: aspect,
      );
      expect(outside, isNull);

      final center = TouchCoordinateMapper.toNormalizedRemote(
        localPointInVideoViewport: const Offset(200, 400),
        viewportSize: view,
        videoAspectRatio: aspect,
      );
      expect(center, isNotNull);
      expect(center!.dx, closeTo(0.5, 0.01));
      expect(center.dy, closeTo(0.5, 0.01));
    });
  });
}
