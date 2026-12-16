import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/config/dock_config.dart';
import 'package:pocketdesk_client/core/config/letterbox_solver.dart';

void main() {
  group('DockLayoutBundle', () {
    test('JSON export/import round-trips and rejects unknown version', () {
      final defaults = DockLayoutBundle.defaults();
      final json = defaults.toJsonPretty();
      final parsed = DockLayoutBundle.fromJsonString(json);
      expect(parsed.profiles.length, defaults.profiles.length);
      expect(parsed.letterbox.priorityOrder.length, 5);

      expect(
        () => DockLayoutBundle.fromJsonString('{"schema_version": 99}'),
        throwsFormatException,
      );
    });

    test('resolveActiveProfile switches automatically by focused executable',
        () {
      final defaults = DockLayoutBundle.defaults();
      const vscodeProf = DockProfile(
        id: 'vscode_prof',
        hostId: 'h1',
        name: 'VS Code',
        items: [],
      );
      final bundle = DockLayoutBundle(
        profiles: [...defaults.profiles, vscodeProf],
        appRules: const [
          AppProfileRule(
            hostId: 'h1',
            matchExecutable: 'Code.exe',
            profileId: 'vscode_prof',
          ),
        ],
        letterbox: defaults.letterbox,
      );

      final resolved = bundle.resolveActiveProfile(
        hostId: 'h1',
        focusedExecutable: 'Code.exe',
      );
      expect(resolved.id, 'vscode_prof');

      final fallback = bundle.resolveActiveProfile(
        hostId: 'h1',
        focusedExecutable: 'notepad.exe',
      );
      expect(fallback.id, 'default');
    });
  });

  group('LetterboxLayoutSolver', () {
    test('places trackpad, scroll strip, and shortcut grid in portrait bar',
        () {
      final cfg = DockLayoutBundle.defaults().letterbox;
      final sol = LetterboxLayoutSolver.solve(
        viewportSize: const Size(400, 840),
        videoAspectRatio: 16 / 9,
        config: cfg,
        bottomInset: 66,
      );

      // Strict aspect ratio preserved (400 / 225 == 16/9)
      expect(sol.videoRect.width / sol.videoRect.height, closeTo(16 / 9, 0.01));
      expect(sol.hasFreeSpacePanels, isTrue);
      expect(sol.placements.any((p) => p.type == PanelType.trackpad), isTrue);
      expect(sol.placements.any((p) => p.type == PanelType.scrollStrip), isTrue);
      expect(
          sol.placements.any((p) => p.type == PanelType.shortcutGrid), isTrue);
    });

    test('places vertical scroll strip in pillarboxed bars', () {
      const cfg = LetterboxConfig(
        alignment: VideoAlignment.center,
        priorityOrder: [PanelType.scrollStrip],
        shortcutGridItems: [],
      );
      final sol = LetterboxLayoutSolver.solve(
        viewportSize: const Size(1200, 600),
        videoAspectRatio: 4 / 3,
        config: cfg,
        bottomInset: 66,
      );

      expect(sol.placements.length, 1);
      expect(sol.placements.first.type, PanelType.scrollStrip);
      expect(sol.placements.first.orientation, StripOrientation.vertical);
    });

    test('returns empty placements when zoomed in leaving no free space', () {
      final cfg = DockLayoutBundle.defaults().letterbox;
      final sol = LetterboxLayoutSolver.solve(
        viewportSize: const Size(400, 840),
        videoAspectRatio: 16 / 9,
        config: cfg,
        zoomScale: 4.5,
      );
      expect(sol.hasFreeSpacePanels, isFalse);
    });
  });
}
