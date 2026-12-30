import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/app/theme.dart';
import 'package:pocketdesk_client/app/widgets.dart';
import 'package:pocketdesk_client/core/config/dock_config.dart';
import 'package:pocketdesk_client/core/config/letterbox_solver.dart';
import 'package:pocketdesk_client/core/input/trackpad_controller.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/features/session/letterbox_panels.dart';
import 'package:pocketdesk_client/features/session/movable_dock.dart';
import 'package:pocketdesk_client/features/session/split_screen_coordinator.dart';

Future<void> _loadAppFonts() async {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
      '${Directory.current.parent.parent.path}/flutter';
  final fontsDir = '$flutterRoot/bin/cache/artifacts/material_fonts';
  if (!Directory(fontsDir).existsSync()) return;

  Future<ByteData> readFont(String name) async {
    final bytes = await File('$fontsDir/$name').readAsBytes();
    return ByteData.sublistView(bytes);
  }

  final roboto = FontLoader('Roboto')
    ..addFont(readFont('Roboto-Regular.ttf'))
    ..addFont(readFont('Roboto-Medium.ttf'))
    ..addFont(readFont('Roboto-Bold.ttf'));
  await roboto.load();

  final icons = FontLoader('MaterialIcons')
    ..addFont(readFont('MaterialIcons-Regular.otf'));
  await icons.load();
}

class _TolerantGoldenComparator extends LocalFileComparator {
  static double get _precisionTolerance => Platform.isMacOS ? 0.005 : 0.04;

  _TolerantGoldenComparator(super.testFile);

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    if (!result.passed && result.diffPercent <= _precisionTolerance) {
      return true;
    }
    if (!result.passed) {
      final error = await generateFailureOutput(result, golden, basedir);
      throw FlutterError(error);
    }
    return true;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final current = goldenFileComparator;
    if (current is LocalFileComparator) {
      goldenFileComparator = _TolerantGoldenComparator(
        current.basedir.resolve('widget_ui_preview_test.dart'),
      );
    }
    await _loadAppFonts();
  });

  testWidgets('renders Home PC cards UI golden', (tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    gradient: const LinearGradient(
                      colors: [Color(0xFF3DD6F5), Color(0xFF1E88E5)],
                    ),
                  ),
                  child: const Icon(Icons.desktop_windows_rounded,
                      size: 16, color: Color(0xFF041016)),
                ),
                const SizedBox(width: 10),
                const Text('PocketDesk'),
              ],
            ),
            actions: const [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 9),
                child: Icon(Icons.view_quilt_outlined, size: 21),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 9),
                child: Icon(Icons.hub_outlined, size: 21),
              ),
              Padding(
                padding: EdgeInsets.only(left: 9, right: 14),
                child:
                    Icon(Icons.fingerprint, color: PocketDeskTheme.accent, size: 22),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 92),
            children: [
              const Row(
                children: [
                  StatusPill(
                    icon: Icons.circle,
                    label: '3 Paired · 1 Online',
                    color: PocketDeskTheme.online,
                  ),
                  SizedBox(width: 8),
                  StatusPill(
                    icon: Icons.verified_user_outlined,
                    label: 'E2EE P2P',
                    color: PocketDeskTheme.accent,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              HostDeviceCard(
                name: 'Workstation-Win',
                subtitle: '192.168.1.42:47989',
                status: HostStatus.online,
                path: ConnectionPath.lan,
                hasWolProxy: true,
                onConnect: () {},
                onWake: () {},
              ),
              const SizedBox(height: 12),
              HostDeviceCard(
                name: 'Home-Linux-Server',
                subtitle: 'home-box.tailnet.ts.net',
                status: HostStatus.waking,
                path: ConnectionPath.tailscale,
                hasWolProxy: true,
                onConnect: () {},
                onWake: () {},
              ),
              const SizedBox(height: 12),
              HostDeviceCard(
                name: 'Mac-Studio',
                subtitle: '100.64.0.10',
                status: HostStatus.offline,
                path: ConnectionPath.tailscale,
                hasWolProxy: false,
                onConnect: () {},
                onWake: () {},
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () {},
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Pair PC'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/home_screen.png'),
    );
  });

  testWidgets('renders Portrait Session + Letterbox Panels + Movable Dock golden',
      (tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final bundle = DockLayoutBundle.defaults();
    final solution = LetterboxLayoutSolver.solve(
      viewportSize: const Size(412, 892),
      videoAspectRatio: 16 / 9,
      config: bundle.letterbox,
      bottomInset: 68,
    );
    final trackpad = TrackpadController(emit: (_) {});

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: PocketDeskTheme.bg,
          body: Stack(
            children: [
              // Simulated 16:9 remote desktop hero at top
              Positioned(
                left: solution.videoRect.left,
                top: solution.videoRect.top,
                width: solution.videoRect.width,
                height: solution.videoRect.height,
                child: const _SimulatedDesktopFrame(
                  label: 'Workstation-Win · 2560×1440',
                  sub: 'VS Code — main.rs',
                  active: true,
                ),
              ),
              // Smart Letterbox Tool Panels
              for (final p in solution.placements)
                LetterboxPanelView(
                  placement: p,
                  trackpad: trackpad,
                  shortcutItems: bundle.letterbox.shortcutGridItems,
                  currentZoom: 1.0,
                  onZoomChanged: (_) {},
                  onFitReset: () {},
                  onTriggerItem: (_) {},
                  onScrollDelta: (_, __) {},
                  onTapMediaKey: (_) {},
                ),
              // Top status + app-aware strip + live telemetry pill
              Positioned(
                top: 10,
                left: 10,
                child: SessionHudPill(
                  hostName: 'Workstation-Win',
                  pathLabel: 'LAN',
                  activeApp: 'Code.exe',
                  statsSummary: '60 fps · 14 ms · H264',
                  onBack: () {},
                ),
              ),
              // Movable Dock
              MovableDock(
                profile: bundle.profiles.first,
                placement: const DockPlacementPref(
                    edge: DockEdge.bottom, xFraction: 0.5),
                onPlacementChanged: (_) {},
                onItemTap: (_) {},
                onOpenEditor: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/session_portrait_letterbox.png'),
    );
  });

  testWidgets('renders 2x2 Split-Screen Multi-PC tablet golden', (tester) async {
    tester.view.physicalSize = const Size(1180, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final coord = SplitScreenCoordinator(
      initialPanes: [
        _mockPane('p1', 'Workstation-Win', ConnectionPath.lan),
        _mockPane('p2', 'Mac-Studio', ConnectionPath.lan),
        _mockPane('p3', 'Home-Linux', ConnectionPath.tailscale),
        _mockPane('p4', 'Build-Box', ConnectionPath.tailscale),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: PocketDeskTheme.bg,
          body: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _splitPaneMock(coord.panes[0], true)),
                      const SizedBox(width: 8),
                      Expanded(child: _splitPaneMock(coord.panes[1], false)),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _splitPaneMock(coord.panes[2], false)),
                      const SizedBox(width: 8),
                      Expanded(child: _splitPaneMock(coord.panes[3], false)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/split_screen_2x2.png'),
    );
  });

  testWidgets('renders Landscape Session + Pillar-Box Vertical Tools golden',
      (tester) async {
    tester.view.physicalSize = const Size(892, 412);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final bundle = DockLayoutBundle.defaults();
    final solution = LetterboxLayoutSolver.solve(
      viewportSize: const Size(892, 412),
      videoAspectRatio: 4 / 3,
      config: bundle.letterbox,
      bottomInset: 60,
    );
    final trackpad = TrackpadController(emit: (_) {});

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: PocketDeskTheme.bg,
          body: Stack(
            children: [
              Positioned(
                left: solution.videoRect.left,
                top: solution.videoRect.top,
                width: solution.videoRect.width,
                height: solution.videoRect.height,
                child: const _SimulatedDesktopFrame(
                  label: 'Workstation-Win · 1920×1440',
                  sub: 'Blender 4.3 · Scene',
                  active: true,
                ),
              ),
              Positioned(
                top: 10,
                left: 10,
                child: SessionHudPill(
                  hostName: 'Workstation-Win',
                  pathLabel: 'LAN',
                  statsSummary: '60 fps · H264',
                  onBack: () {},
                ),
              ),
              for (final p in solution.placements)
                LetterboxPanelView(
                  placement: p,
                  trackpad: trackpad,
                  shortcutItems: bundle.letterbox.shortcutGridItems,
                  currentZoom: 1.0,
                  onZoomChanged: (_) {},
                  onFitReset: () {},
                  onTriggerItem: (_) {},
                  onScrollDelta: (_, __) {},
                  onTapMediaKey: (_) {},
                ),
              MovableDock(
                profile: bundle.profiles.first,
                placement: const DockPlacementPref(
                    edge: DockEdge.bottom, xFraction: 0.16),
                onPlacementChanged: (_) {},
                onItemTap: (_) {},
                onOpenEditor: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/session_landscape_pillarbox.png'),
    );
  });

  testWidgets('renders Foldable Unfolded Dual-PC Side-by-Side golden',
      (tester) async {
    tester.view.physicalSize = const Size(841, 701);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final coord = SplitScreenCoordinator(
      initialPanes: [
        _mockPane('p1', 'Workstation-Win', ConnectionPath.lan),
        _mockPane('p2', 'Mac-Studio', ConnectionPath.tailscale),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: PocketDeskTheme.bg,
          body: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                const GlassSurface(
                  radius: 999,
                  padding: EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.view_column_rounded,
                          size: 15, color: PocketDeskTheme.accent),
                      SizedBox(width: 8),
                      Text(
                        '2-Side Split · Active: Workstation-Win (60 fps)',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _splitPaneMock(coord.panes[0], true)),
                      const SizedBox(width: 8),
                      Expanded(child: _splitPaneMock(coord.panes[1], false)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/foldable_side_by_side.png'),
    );
  });
}

class _SimulatedDesktopFrame extends StatelessWidget {
  final String label;
  final String sub;
  final bool active;

  const _SimulatedDesktopFrame({
    required this.label,
    required this.sub,
    required this.active,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: active
              ? const [Color(0xFF132238), Color(0xFF0A111E)]
              : const [Color(0xFF101520), Color(0xFF090C12)],
        ),
      ),
      child: Stack(
        children: [
          // Subtle simulated window card inside remote desktop
          Center(
            child: Container(
              width: 240,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: active ? 0.34 : 0.2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.white.withValues(alpha: active ? 0.12 : 0.06),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                              color: Color(0xFFFF5F56), shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                              color: Color(0xFFFFBD2E), shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                              color: Color(0xFF27C93F), shape: BoxShape.circle)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          sub,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 10.5, color: Colors.white60),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                      height: 6,
                      width: 170,
                      decoration: BoxDecoration(
                          color: Colors.white12,
                          borderRadius: BorderRadius.circular(3))),
                  const SizedBox(height: 6),
                  Container(
                      height: 6,
                      width: 120,
                      decoration: BoxDecoration(
                          color: PocketDeskTheme.accent.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(3))),
                  const SizedBox(height: 8),
                  Text(
                    label,
                    style:
                        const TextStyle(fontSize: 10.5, color: Colors.white54),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

SplitPaneTarget _mockPane(String id, String name, ConnectionPath path) {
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
    path: path,
  );
}

Widget _splitPaneMock(SplitPaneTarget pane, bool focused) {
  final isLan = pane.path == ConnectionPath.lan;
  return Container(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      border: Border.all(
        color: focused ? PocketDeskTheme.accent : PocketDeskTheme.border,
        width: focused ? 2.0 : 1.0,
      ),
      boxShadow: focused
          ? [
              BoxShadow(
                color: PocketDeskTheme.accent.withValues(alpha: 0.14),
                blurRadius: 16,
              ),
            ]
          : null,
    ),
    clipBehavior: Clip.antiAlias,
    child: Stack(
      children: [
        Positioned.fill(
          child: _SimulatedDesktopFrame(
            label: focused ? 'Interactive Focus · 60 fps' : 'Throttled · 12 fps',
            sub: '${pane.host.name} Desktop',
            active: focused,
          ),
        ),
        Positioned(
          top: 8,
          left: 8,
          child: GlassSurface(
            radius: 999,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: focused
                        ? PocketDeskTheme.online
                        : PocketDeskTheme.offline,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '${pane.host.name} · ${isLan ? "LAN" : "Tailscale"}',
                  style: const TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ),
        const Positioned(
          top: 8,
          right: 8,
          child: GlassSurface(
            radius: 999,
            padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.swap_horiz_rounded, size: 13, color: Colors.white70),
                SizedBox(width: 6),
                Icon(Icons.open_in_full_rounded,
                    size: 12, color: Colors.white70),
              ],
            ),
          ),
        ),
        Positioned(
          bottom: 8,
          right: 8,
          child: StatusPill(
            label: focused ? '60 fps · H264' : '12 fps',
            color: focused ? PocketDeskTheme.accent : PocketDeskTheme.offline,
          ),
        ),
      ],
    ),
  );
}
