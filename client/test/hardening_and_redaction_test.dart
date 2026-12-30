import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/config/app_logger.dart';
import 'package:pocketdesk_client/core/discovery/discovery_service.dart';
import 'package:pocketdesk_client/core/discovery/tailscale_cli_reader.dart';
import 'package:pocketdesk_client/core/protocol/identity_store.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/features/home/host_details_dialog.dart';
import 'package:pocketdesk_client/features/home/tailscale_peers_sheet.dart';
import 'package:pocketdesk_client/features/settings/logs_viewer_sheet.dart';

void main() {
  setUp(() {
    AppLogger.clear();
  });

  group('AppLogger.redact', () {
    test('masks LAN, Tailscale, MACs, and ts.net while preserving loopback', () {
      const sample =
          'Connected to my-box.tailnet.ts.net (100.64.0.10 / 192.168.1.42) '
          'mac=AA:BB:CC:DD:EE:FF alt=11-22-33-44-55-66 '
          'local=127.0.0.1 bind=0.0.0.0 bcast=255.255.255.255';
      final redacted = AppLogger.redact(sample);

      expect(redacted, contains('<host>.ts.net'));
      expect(redacted, contains('100.64.*.*'));
      expect(redacted, contains('192.168.*.*'));
      expect(redacted, contains('AA:BB:CC:**:**:**'));
      expect(redacted, contains('11-22-33-**-**-**'));
      expect(redacted, contains('127.0.0.1'));
      expect(redacted, contains('0.0.0.0'));
      expect(redacted, contains('255.255.255.255'));
      expect(redacted, isNot(contains('my-box.tailnet.ts.net')));
      expect(redacted, isNot(contains('DD:EE:FF')));
    });

    test('formatAll(redact: true) redacts logged entries end-to-end', () {
      AppLogger.info('net', 'Probing 192.168.1.42 via 100.64.0.9');
      final out = AppLogger.formatAll(redact: true);
      expect(out, contains('192.168.*.*'));
      expect(out, contains('100.64.*.*'));
      expect(out, isNot(contains('192.168.1.42')));
    });
  });

  group('IdentityStore hardened fallback keystore', () {
    test('writes atomically with 0600 permissions and no leftover temp files',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('pd_ks_test_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final ksFile = File('${tmpDir.path}/pocketdesk_keystore_v1.json');
      final store = IdentityStore(
        fallbackFileOverride: ksFile,
        preferFallback: true,
      );

      final id = await store.loadOrCreateIdentity('TestClient');
      expect(id.deviceId, isNotEmpty);
      expect(await ksFile.exists(), isTrue);

      final leftTemps = tmpDir
          .listSync()
          .where((e) => e.path.contains('.tmp.'))
          .toList();
      expect(leftTemps, isEmpty);

      if (!Platform.isWindows) {
        final stat = await Process.run('stat', ['-f', '%Lp', ksFile.path]);
        if (stat.exitCode == 0) {
          expect((stat.stdout as String).trim(), equals('600'));
        }
      }

      // Reload from disk in a fresh store instance.
      final store2 = IdentityStore(
        fallbackFileOverride: ksFile,
        preferFallback: true,
      );
      final reloaded = await store2.loadOrCreateIdentity('TestClient');
      expect(reloaded.deviceId, equals(id.deviceId));
    });

    test('backs up corrupt JSON keystore and logs warning without crashing',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('pd_ks_corrupt_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final ksFile = File('${tmpDir.path}/pocketdesk_keystore_v1.json');
      await ksFile.writeAsString('{broken-json');

      final store = IdentityStore(
        fallbackFileOverride: ksFile,
        preferFallback: true,
      );
      final id = await store.loadOrCreateIdentity('TestClient');
      expect(id.deviceId, isNotEmpty);

      final backups = tmpDir
          .listSync()
          .where((e) => e.path.contains('.corrupt.'))
          .toList();
      expect(backups, hasLength(1));
      expect(
        AppLogger.entries.any(
          (e) => e.tag == 'keystore' && e.level == AppLogLevel.warn,
        ),
        isTrue,
      );
    });
  });

  group('Extracted widgets and diagnostics UI', () {
    testWidgets('LogsViewerSheet shows Copy and Copy Safe buttons',
        (tester) async {
      AppLogger.info('test', 'Sample log line');
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: LogsViewerSheet())),
      );
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Copy Safe'), findsOneWidget);
    });

    testWidgets('showHostDetailsDialog renders version and key info',
        (tester) async {
      const host = PairedHost(
        hostId: '11111111-1111-1111-1111-111111111111',
        name: 'Workstation',
        ed25519PubB64: 'AAAA',
        endpoints: HostEndpoints(
          lan: ['192.168.1.42:47989'],
          tailscaleIp: '100.64.0.10',
        ),
        macAddrs: [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showHostDetailsDialog(
                  context: ctx,
                  host: host,
                  probe: const HostProbeResult(
                    status: HostStatus.online,
                    path: ConnectionPath.lan,
                    hostVersion: '0.1.28',
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Workstation'), findsOneWidget);
      expect(find.text('v0.1.28'), findsOneWidget);
      expect(find.text('Copy Key'), findsOneWidget);
    });

    testWidgets('showTailscalePeersSheet renders active tailscale state',
        (tester) async {
      const host = PairedHost(
        hostId: '22222222-2222-2222-2222-222222222222',
        name: 'Linux-Box',
        ed25519PubB64: 'BBBB',
        endpoints: HostEndpoints(
          lan: ['192.168.1.42:47989'],
          tailscaleIp: '100.64.0.20',
        ),
        macAddrs: [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showTailscalePeersSheet(
                  context: ctx,
                  snapshot: const TailscaleSnapshot(
                    available: true,
                    selfIp: '100.64.0.1',
                    vpnActive: true,
                    localInterface: 'utun4',
                  ),
                  hosts: const [host],
                  probes: const {},
                  onRefresh: () async {},
                  onConnectTailscale: (_) {},
                  onOpenHostSettings: (_) {},
                ),
                child: const Text('Open TS'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open TS'));
      await tester.pumpAndSettle();
      expect(find.text('Tailscale Active (100.64.0.1)'), findsOneWidget);
      expect(find.text('Linux-Box'), findsOneWidget);
      expect(find.text('Connect'), findsOneWidget);
    });
  });
}
