import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/app/theme.dart';
import 'package:pocketdesk_client/core/config/dock_config.dart';
import 'package:pocketdesk_client/core/config/letterbox_solver.dart';
import 'package:pocketdesk_client/core/input/trackpad_controller.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/features/session/letterbox_panels.dart';
import 'package:pocketdesk_client/features/session/movable_dock.dart';
import 'package:pocketdesk_client/features/session/split_screen_coordinator.dart';

Future<void> _loadAppFonts() async {
  const fontsDir =
      '/Volumes/SamsungT7/Applications/flutter/bin/cache/artifacts/material_fonts';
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

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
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
            backgroundColor: PocketDeskTheme.bg,
            title: const Text('PocketDesk'),
            actions: const [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: Icon(Icons.view_quilt_outlined),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: Icon(Icons.fingerprint, color: PocketDeskTheme.accent),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _previewPcCard(
                name: 'Workstation-Win',
                status: 'Online',
                statusColor: PocketDeskTheme.online,
                path: 'LAN Direct',
              ),
              const SizedBox(height: 12),
              _previewPcCard(
                name: 'Home-Linux-Server',
                status: 'Waking…',
                statusColor: PocketDeskTheme.warning,
                path: 'Tailscale',
              ),
              const SizedBox(height: 12),
              _previewPcCard(
                name: 'Mac-Studio',
                status: 'Offline',
                statusColor: PocketDeskTheme.offline,
                path: 'Tailscale',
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
    await tester.pumpAndSettle();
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
      bottomInset: 66,
    );
    final trackpad = TrackpadController(emit: (_) {});

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: const Color(0xFF07080B),
          body: Stack(
            children: [
              // Simulated 16:9 remote desktop hero at top
              Positioned(
                left: solution.videoRect.left,
                top: solution.videoRect.top,
                width: solution.videoRect.width,
                height: solution.videoRect.height,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF162238), Color(0xFF0E1420)],
                    ),
                  ),
                  child: const Center(
                    child: Text(
                      'Workstation-Win · 2560×1440 · 60fps',
                      style: TextStyle(color: Colors.white60, fontSize: 13),
                    ),
                  ),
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
              // Top status + app-aware strip + stats HUD
              Positioned(
                top: 8,
                left: 10,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xD9151821),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0x22FFFFFF)),
                      ),
                      child: const Text(
                        'Workstation-Win · LAN · Code.exe',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ),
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
          backgroundColor: const Color(0xFF07080B),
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
    // Use 4:3 classic workstation display or 16:10 vs ultra-wide viewport -> yields right-side pillarbox space.
    final solution = LetterboxLayoutSolver.solve(
      viewportSize: const Size(892, 412),
      videoAspectRatio: 4 / 3,
      config: bundle.letterbox,
      bottomInset: 58,
    );
    final trackpad = TrackpadController(emit: (_) {});

    await tester.pumpWidget(
      MaterialApp(
        theme: PocketDeskTheme.dark(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: const Color(0xFF07080B),
          body: Stack(
            children: [
              Positioned(
                left: solution.videoRect.left,
                top: solution.videoRect.top,
                width: solution.videoRect.width,
                height: solution.videoRect.height,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF152033), Color(0xFF0D131E)],
                    ),
                  ),
                  child: const Center(
                    child: Text(
                      'Workstation-Win · 1920×1440 · Landscape Pillar-Box',
                      style: TextStyle(color: Colors.white60, fontSize: 13),
                    ),
                  ),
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
                    edge: DockEdge.bottom, xFraction: 0.2),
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
          backgroundColor: const Color(0xFF07080B),
          body: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xD9151821),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x22FFFFFF)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.view_column_outlined,
                          size: 15, color: PocketDeskTheme.accent),
                      SizedBox(width: 6),
                      Text('Foldable Side-by-Side · 2 Active PCs',
                          style: TextStyle(fontSize: 12)),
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

Widget _previewPcCard({
  required String name,
  required String status,
  required Color statusColor,
  required String path,
}) {
  return Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration:
                    BoxDecoration(color: statusColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w600)),
                    Text(status,
                        style: TextStyle(fontSize: 12, color: statusColor)),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(path, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () {},
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Connect'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: () {},
                icon: const Icon(Icons.power_settings_new),
                label: const Text('Wake'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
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
  return Container(
    decoration: BoxDecoration(
      color: const Color(0xFF0E131D),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: focused ? PocketDeskTheme.accent : const Color(0x26FFFFFF),
        width: focused ? 2.0 : 1.0,
      ),
    ),
    child: Stack(
      children: [
        Center(
          child: Text(
            '${pane.host.name}\n${focused ? "Active Focus · 60fps" : "Background · 12fps"}',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: focused ? Colors.white : Colors.white54,
              fontSize: 14,
            ),
          ),
        ),
        Positioned(
          top: 8,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xBF141821),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${pane.host.name} · ${pane.path == ConnectionPath.lan ? "LAN" : "Tailscale"}',
              style: const TextStyle(fontSize: 11),
            ),
          ),
        ),
      ],
    ),
  );
}
