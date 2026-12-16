# Movable Dock, Profiles & Smart Letterbox Panels

PocketDesk adapts cleanly across phones, foldables, tablets, and desktops without ever cropping or distorting the remote screen.

## 1. Movable Floating Dock (`MovableDock`)

- **Edge Snapping & Persistence:** Drag the dock handle vertically to snap cleanly to either the **Top** (`DockEdge.top`) or **Bottom** (`DockEdge.bottom`) safe edge, and drag horizontally (`x_fraction`) to position it asymmetrically for left/right-handed thumb reach. Position is saved per `host_id` and screen orientation (`portrait` / `landscape`).
- **Auto-Hide & Edge Reveal:** When `autoHide` is enabled, the dock slides partially/fully clear after inactivity and reappears smoothly with a vertical edge swipe.
- **Four Item Types (`DockItemKind`):**
  1. `Shortcut` — Presets (`Copy`, `Paste`, `Undo`, `Redo`, `Alt+Tab`, `Win+Tab`, `Task Manager`, `Show Desktop`, `Screenshot`, `Ctrl+Alt+Del`, `Lock`, `Close`, `Snap Left`, `Snap Right`, `Switch Virtual Desktop`) plus a live **Shortcut Recorder** capturing custom key combinations + icon/label.
  2. `HostApp` — Apps enumerated directly from the host (`Start Menu .lnk`, `/Applications/*.app`, XDG `.desktop`) complete with extracted PNG icons; tapping focuses or launches the app.
  3. `CustomCommand` — Arbitrary executable or shell command pinned for one-tap execution.
  4. `Action` — Built-in session controls (`keyboard`, `trackpad_mode`, `touch_mode`, `monitors`, `fit`, `wake`, `sleep`, `split_screen`, `clipboard_push`, `clipboard_pull`, `app_commands`, `dictate`, `mute_audio`, `stats_hud`, `biometric_unlock`).

### Per-PC & Per-App Auto-Switching Profiles
- The host monitors foreground window changes (`get_focused_app()`) and emits `ControlMessage::FocusedAppChanged { app_id, title, executable }` over the `control` DataChannel.
- Each `AppProfileRule { host_id, match_executable, profile_id }` automatically activates matching dock profiles (e.g. a *VS Code* profile or *Photoshop* profile) while focused, returning to the host default when focus leaves.
- **JSON Import & Export (`DockLayoutExport`):** Full dock profiles, per-app rules, and letterbox settings serialize cleanly to versioned JSON (`schema_version: 1`) so layouts can be backed up or synced between your devices (`DockEditorSheet`).

## 2. Smart Letterbox Tool Panels (`LetterboxLayoutSolver`)

When a 16:9 or 21:9 desktop streams to a tall portrait phone (`~9:19.5`), standard centered letterboxing wastes nearly half the screen in split top/bottom black bars. PocketDesk solves this cleanly:

1. **No Stretching, No Cropping:** `LetterboxLayoutSolver.solve(...)` preserves exact remote monitor aspect ratio inside the safe work area (subtracting OS top inset and dock bottom inset).
2. **Contiguous Space Consolidation (`VideoAlignment.topOrLeft`):** By default in portrait, the remote desktop sits flush against the **top** of the work area (`y = topInset`). All unused height merges into **one contiguous bottom region** within comfortable one-handed thumb reach. In ultra-wide landscape/tablet layouts where side pillarboxes exist, free vertical strips appear beside the screen.
3. **Priority Fill Order (`LetterboxConfig.priorityOrder`):**
   - `PanelType.trackpad` — Relative cursor surface with tap-to-click & two-finger right-click/scroll.
   - `PanelType.scrollStrip` — High-precision notched vertical strip (when height/width suffices) or horizontal scroll strip along bottom letterbox bars.
   - `PanelType.shortcutGrid` — Secondary customizable button matrix independent from the floating dock.
   - `PanelType.mediaVolume` — One-tap Play/Pause, Next, Previous, Volume Up/Down/Mute hardware media keys.
   - `PanelType.zoomSlider` — Smooth pinch-free zoom slider with instant `Fit` button.
4. **Automatic Placement Rules:**
   - Tall remaining bottom area (`height >= 112 px`) places a horizontal `ScrollStrip` (`44–56 px`) next to a wide `Trackpad` when width allows, or packs secondary blocks/strips until usable pixels (`< 44 px`) are exhausted.
   - Left/right pillarboxes (`width >= 44 px`) prioritize vertical `ScrollStrip`s, `ZoomSlider`, or compact `ShortcutGrid` columns.
5. **Zero-Free-Space Overlay Fallback:** When zoomed in (`zoomScale > 1.0`) or streaming a screen matching the phone's aspect ratio, `placements` is empty. Tapping the **Tools** button in the dock (or two-finger long-press) opens the same tool panels as **draggable, resizable floating overlays** on top of the stream.

## 3. Split Screen & Multi-PC Control (`MultiSessionScreen`)

- **Supported Layouts (`SplitLayoutMode`):**
  - `Single` — Fullscreen single host.
  - `SideBySide` — Two live WebRTC streams left/right (ideal for tablets, foldables unfolded, and desktop client).
  - `Stacked` — Two live streams top/bottom (ideal for portrait phones/foldables).
  - `Grid2x2` — Four simultaneous live streams on tablets and desktops.
- **Tap-to-Focus Input & Bandwidth Policy:**
  - Tapping any pane assigns active mouse/keyboard/clipboard focus and highlights it with a crisp `#3DD6F5` border.
  - Each pane has **Maximize** and **Swap** controls.
  - Unfocused panes automatically receive `ControlMessage::SetStreamQuality { target_fps: 12, max_bitrate_kbps: 1500 }` while the focused pane runs at full `60 fps` / `8000 kbps`, keeping total tailnet/Wi-Fi bandwidth smooth.
