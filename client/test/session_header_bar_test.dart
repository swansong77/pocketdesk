import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/features/session/session_header_bar.dart';

void main() {
  testWidgets('SessionHeaderBar sits above video frame without overlapping top menus',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool collapsed = false;
    bool openedMenu = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Column(
            children: [
              SessionHeaderBar(
                hostName: 'PocketDesk-macos',
                pathBadge: 'LAN',
                statusText: 'Connected',
                focusedExecutable: null,
                monitors: const [
                  MonitorInfo(
                    id: '1',
                    name: 'Main',
                    width: 1920,
                    height: 1080,
                    refreshHz: 60,
                    isPrimary: true,
                  ),
                  MonitorInfo(
                    id: '2',
                    name: 'Side',
                    width: 1920,
                    height: 1080,
                    refreshHz: 60,
                    isPrimary: false,
                  ),
                ],
                activeMonitorId: '1',
                isOnVirtualDisplay: false,
                showStatsOverlay: false,
                dictating: false,
                onDisconnect: () {},
                onSelectMonitor: (_) {},
                onWakeDisplay: () {},
                onRefresh: () {},
                onToggleStats: () {},
                onCollapse: () => collapsed = true,
                onOpenMenu: () => openedMenu = true,
              ),
              const Expanded(
                child: ColoredBox(
                  key: ValueKey('video_area'),
                  color: Colors.black,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final barRect = tester.getRect(find.byType(SessionHeaderBar));
    final videoRect = tester.getRect(find.byKey(const ValueKey('video_area')));
    expect(barRect.height, equals(kSessionHeaderBarHeight));
    expect(videoRect.top, greaterThanOrEqualTo(barRect.bottom));
    expect(find.text('PocketDesk-macos · LAN'), findsOneWidget);
    expect(find.text('Menu'), findsOneWidget);

    await tester.tap(find.byTooltip('Hide Top Bar (Fullscreen)'));
    await tester.pump();
    expect(collapsed, isTrue);

    await tester.tap(find.text('Menu'));
    await tester.pump();
    expect(openedMenu, isTrue);
  });

  testWidgets('SessionHeaderBar does not overflow on narrow 390px phone screen',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SessionHeaderBar(
            hostName: 'Very-Long-MacBook-Pro-Host-Name',
            pathBadge: 'Tailscale',
            statusText: 'Reconnecting...',
            focusedExecutable: 'Finder',
            monitors: const [
              MonitorInfo(
                id: '1',
                name: 'Main',
                width: 1920,
                height: 1080,
                refreshHz: 60,
                isPrimary: true,
              ),
              MonitorInfo(
                id: '2',
                name: 'Ext',
                width: 2560,
                height: 1440,
                refreshHz: 60,
                isPrimary: false,
              ),
            ],
            activeMonitorId: '1',
            isOnVirtualDisplay: true,
            showStatsOverlay: true,
            dictating: false,
            onDisconnect: () {},
            onSelectMonitor: (_) {},
            onWakeDisplay: () {},
            onRefresh: () {},
            onToggleStats: () {},
            onCollapse: () {},
            onOpenMenu: () {},
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('CollapsedSessionHandle expands bar and opens menu',
      (tester) async {
    bool expanded = false;
    bool openedMenu = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                bottom: 72,
                right: 12,
                child: CollapsedSessionHandle(
                  connected: true,
                  dictating: false,
                  onExpand: () => expanded = true,
                  onOpenMenu: () => openedMenu = true,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Show Top Bar'));
    await tester.pump();
    expect(expanded, isTrue);

    await tester.tap(find.text('Menu'));
    await tester.pump();
    expect(openedMenu, isTrue);
  });
}
