# PocketDesk Changelog

Summary of notable releases from `v0.1.6` through `v0.1.31`.

## v0.1.31
- **Non-blocking docked session header bar (`SessionHeaderBar`):**
  - Replaced the floating top-left session pill that overlapped the host's macOS menu bar (`Apple`, app menu, `File`, `Edit`, `View`, `Window`, `Help`) and window buttons with a dedicated `40px` docked header strip strictly above the remote viewport.
  - Preserves pixel-accurate pointer mapping (`InteractiveViewer`, `LetterboxLayoutSolver`, and `RemotePointerDispatcher` compute coordinates strictly below the bar) and truncates long host/status strings cleanly on narrow screens.
  - Added one-tap **Hide Top Bar (Fullscreen)** toggle that expands video to 100% height and places a compact translucent **`Show Top Bar | Menu`** handle (`CollapsedSessionHandle`) in the bottom-right corner above the dock — keeping host top menus completely unobstructed even in fullscreen mode.
  - Shifted in-viewport overlays (Virtual Display banner, transfer banner, stats overlay, app command chips) cleanly below the docked bar and added 3 widget tests in `client/test/session_header_bar_test.dart`.

## v0.1.30
- **Security & reliability hardening:**
  - Hardened client `IdentityStore` fallback keystore (`pocketdesk_keystore_v1.json`) to atomic temp-file-then-rename writes with `0700` dir / `0600` file permissions and single-backup corrupt JSON recovery (`rename` to `.corrupt.<ts>`).
  - Enforced `MAX_REPLAY_ENTRIES = 4096` hard cap in `ReplayGuard` (`pd-protocol`) and a `10s` `INITIAL_HANDSHAKE_TIMEOUT` on `pd-signaling` to block stalled TLS handshakes.
  - Added a `3s` timeout and cached CLI binary path to `TailscaleCliReader.readStatus()`, preventing hung daemons from stalling host refreshes.
  - Replaced all 10 silent `catch (_) {}` blocks across `client/lib/` with structured/throttled `AppLogger` entries and replaced 21 panic-prone tray mutex `.lock().expect(...)` calls in `tray_macos.rs` and `tray_win.rs` with poison-recovering helpers.
  - Replaced `SocketAddr::parse().expect(...)` in `pd-agent/src/main.rs` with `SocketAddr::from(([0, 0, 0, 0], port))`.
- **Modular client architecture & bug fixes:**
  - Extracted `host_details_dialog.dart`, `host_settings_dialog.dart` (with `try/finally` controller disposal fixing a leak on early unmount), and `tailscale_peers_sheet.dart` out of `home_screen.dart` (~317 lines removed).
  - Added `_isRefreshing` re-entrancy guard and host list snapshot copy to `_refreshAllHosts()` so overlapping 4s polls never stack.
  - Fixed Windows backslash path splitting in `SessionScreen` file-drop status banner.
- **Design, accessibility & diagnostics:**
  - Raised `PocketDeskTheme.offline` contrast (`#7B8499` → `#8A94AB`) to pass WCAG AA across all surfaces.
  - Added `tooltip:` labels to 13 `IconButton`s across `widgets.dart`, `dock_editor_sheet.dart`, `letterbox_panels.dart`, and `multi_session_screen.dart`, plus `Semantics` on the circular Play/Pause control.
  - Added **`AppLogger.redact()`** and a **Copy Safe** button in `LogsViewerSheet` to mask LAN/Tailscale IPv4, MAC addresses, and `.ts.net` hostnames before sharing logs.
- **Tests, CI & privacy cleanup:**
  - Added Rust unit tests for `ReplayGuard` capacity cap and stalled TLS timeout, plus 7 new Flutter tests in `client/test/hardening_and_redaction_test.dart`.
  - Added `timeout-minutes` bounds (`20` Rust, `15` Flutter) to `.github/workflows/ci.yml`.
  - Replaced hardcoded local drive/IP references in `scripts/run-tests.sh`, `scripts/install-client.sh`, `scripts/ios-unsigned-ipa.sh`, `scripts/ios-sim-x86.sh`, `client/test/m5_polish_test.dart`, and `client/test/widget_ui_preview_test.dart` with dynamic sibling-dir paths and RFC 6598 placeholder `100.64.0.10`.

## v0.1.29
- **Commercial product polish & trust files:**
  - Added root [`LICENSE`](../LICENSE) (MIT), [`SECURITY.md`](../SECURITY.md) (vulnerability reporting + checksum verification), [`CONTRIBUTING.md`](../CONTRIBUTING.md), and structured GitHub issue/PR templates (`.github/ISSUE_TEMPLATE/`, `PULL_REQUEST_TEMPLATE.md`).
  - Added **About, Legal & Support** section to `AppSettingsSheet`: **Copy Diagnostics Summary**, **Privacy & Security Summary**, **Open-Source Licenses** (`showLicensePage`), and **Reset Local Preferences**.
  - Replaced default Flutter template icons across **Android, iOS, macOS, and Windows** with the branded PocketDesk monitor + cursor icon (matching `host/crates/pd-agent/src/ui_assets.rs`, opaque RGB `1024×1024` for iOS).
  - Removed template `TODO` comments in `client/android/app/build.gradle.kts` and cleared 16 non-SDK-breaking `flutter analyze` info diagnostics.
- **Security hardening (`PeerStore`):** Enforced owner-only Unix permissions (`0700` directory, `0600` `identity.json` / `peers.json`) and atomic temp-file-then-rename writes in `host/crates/pd-system/src/store.rs` with unit tests.
- **Unsigned iOS IPA packaging fix & release checksums:**
  - Normalized permissions (`chmod -R a+rX`) and stripped stale ad-hoc `_CodeSignature` / `LC_CODE_SIGNATURE` from embedded frameworks (`App.framework`, `Flutter.framework`) in `.github/workflows/release.yml`, `.github/workflows/ios-unsigned-ipa.yml`, and `scripts/ios-unsigned-ipa.sh` so AltStore / AltServer / Sideloadly can re-sign cleanly.
  - Added `SHA256SUMS.txt` generation and attachment to every GitHub Release.
  - Added `scripts/deploy-altstore.sh` and `scripts/deploy-sidestore.sh` (updated for WireGuard + EMProxy after App Store removal of `LocalDevVPN`/`StosVPN`).
- **Documentation overhaul:** Synced `README.md`, `docs/index.html`, `docs/getting-started.md`, `docs/setup/ios.md`, `docs/setup/tailscale-wol.md`, `docs/setup/home-assistant.md`, `docs/setup/macos.md`, `docs/security.md`, `docs/building-and-testing.md`, and `ha-addon-wol-proxy/DOCS.md` through `v0.1.29`.

## v0.1.28
- **Mouse wheel vertical scroll fix:** Vertical mouse wheel scrolls in `SessionScreen` now scroll the host window instead of zooming the client viewport (`InteractiveViewer` sets `scaleEnabled: _multiTouchActive` and `trackpadScrollCausesScale: false`, preserving 2-finger touchscreen pinch-to-zoom and Zoom Slider control).

## v0.1.27
- **Multi-MAC & dual-broadcast Wake-on-LAN:**
  - Client `wakeViaProxy()` and `wakeAndPollUntilOnline()` now send magic packets for **every** recorded MAC address (not just the first) and derive a directed subnet broadcast (e.g., `192.168.1.255`) from the host's LAN IP when `broadcastIp` is still the default `255.255.255.255`.
  - Host `pd-system/src/wol.rs` broadcasts to both `<broadcast_ip>:9` and `255.255.255.255:9`.
  - Host `pd-signaling` now logs every `WakeRequest` dispatch/failure/rejection (visible in the Home Assistant Add-on Log tab).
- **Client & Server Log Viewing:** Added pure-Dart `AppLogger` + **Logs & Diagnostics** sheet (`Settings → Logs & Diagnostics` and `Session Menu → View Client Logs & Diagnostics`), plus `scripts/view-logs.sh` for macOS, Linux, and Home Assistant OS.
- **Home Assistant OS Add-on (`ha-addon-wol-proxy/`):** Prebuilt native multi-arch Docker images (`aarch64` & `amd64`) published to `ghcr.io/swansong77/pocketdesk-wol-proxy-{arch}` via `.github/workflows/ha-addon-images.yml`.

## v0.1.26
- **macOS Monterey 12.7.6 Intel (`x86_64`) launch fix:** Added `<key>FLTEnableImpeller</key><false/>` to `client/macos/Runner/Info.plist` so macOS uses the Skia renderer instead of Impeller `MetalSDF` (which stalled on older Intel GPUs).
- **Direct `.app` bundle naming:** `.github/workflows/release.yml` now packages `pocketdesk-client-macos.zip` directly as **`PocketDesk.app`** (instead of `pocketdesk_client.app`).
- Verified all 15 universal (`x86_64`/`arm64`) Mach-O binaries in `PocketDesk.app` pass `scripts/verify-macos-minos.sh` (`minos <= 12.0`).

## v0.1.25
- **Repeated display wake reliability:** `wake_macos_display()` now releases the previous `IOPMAssertionDeclareUserActivity` ID (`LAST_WAKE_ASSERTION_ID`) before declaring a new one, posts a zero-delta HID mouse-move nudge (`CGEventPost`), and spawns `caffeinate -u -t 10`.
- **Dark-screen virtual-display fallback on startup:** `MacOsCapturer::new()` boots directly into a `CGVirtualDisplay` (`1920x1080 @ 60Hz`) when Screen Recording is granted and `CGGetActiveDisplayList()` returns 0 displays (external HDMI/DP monitor fully dark/off), preventing fallback to `SyntheticCapturer`.
- **Stale display ID & VD teardown guards:** Added `is_physical_asleep()`, periodic physical display re-probing when `physical_did == 0`, and honest wake status messages when waiting for monitor signal.
- **`SyntheticCapturer` wake/sleep wiring:** On macOS, `SyntheticCapturer::wake_display()` and `sleep_display()` now invoke `macos_virtual_display` and report Screen Recording/monitor hints instead of returning a silent no-op.

## v0.1.24
- **App name polish across all platforms:**
  - Client displayed as **`PocketDesk`** across macOS (`Info.plist`, `MainMenu.xib`, `MainFlutterWindow.swift`), iOS (`Info.plist`), Windows (`main.cpp`, `Runner.rc`), and Linux (`my_application.cc` + `g_set_application_name`).
  - Host displayed consistently as **`PocketDesk Host`** across macOS menu bar/app menu/QR window (`tray_macos.rs`) and Windows tray/window/dialogs (`tray_win.rs`).
  - Added `Cmd+R` (`Show Pairing QR Code…`) and `Cmd+Q` (`Quit PocketDesk Host`) shortcuts to the macOS host app menu bar and cleaned up `(:port)` header spacing.

## v0.1.23
- **Host and client version identification:**
  - Synced `host/Cargo.toml` workspace version to match releases (`env!("CARGO_PKG_VERSION")`), enabled `pd-agent --version` / `-V`, and added `Host Version: v...` to `--setup-check`.
  - Added backwards-compatible optional `host_version: Option<String>` (`#[serde(default, skip_serializing_if = "Option::is_none")]`) to `PairInfoResponse`, `AuthOk`, `HealthPong`, and `StatsReport`.
  - Added pure-Dart `client/lib/core/config/app_version.dart` (no `package_info_plus` plugin, keeping macOS 12 compatibility) and surfaced `Client v...` / `Host v...` on the Home pill strip, PC cards, Host Details dialog, Settings sheet, Session Menu header, and Stats HUD.

## v0.1.22
- **Host Special Commands & wake banner:** Added `ControlMessage::WakeDisplay`, `SleepDisplay`, `SetKeepAwake { enabled }`, and `HostSpecialAck { command, ok, message }`.
- Added macOS IOKit wake (`IOPMAssertionDeclareUserActivity` + `caffeinate -u -t 10`), `pmset displaysleepnow`, and `KeepAwakeGuard` (`PreventUserIdleDisplaySleep`).
- Added top **Wake Screen** banner on virtual displays, top-chip sun icon button, and **HOST SPECIAL COMMANDS** section in the Session Menu.

## v0.1.21
- **macOS Monterey 12.x binary compatibility:** Pinned `path_provider_foundation` and `shared_preferences_foundation` `<2.6.0` in `client/pubspec.yaml` `dependency_overrides` to drop `objective_c.framework` (`minos 13.0`), and added `scripts/verify-macos-minos.sh`.
- **Dark-screen `CGVirtualDisplay` capture:** Automatically spins up a private `CGVirtualDisplay` when a connected external HDMI/DP monitor enters display-sleep so remote capture continues while keeping the physical screen dark.

## v0.1.18 – v0.1.20
- **Lock-screen typing & CapsLock sync (`v0.1.19`–`v0.1.20`):** Real macOS virtual keycodes + Shift flags + dual-layer ASCII Unicode text segments + CapsLock sync fix for lock-screen password entry.
- **Mobile resume recovery (`v0.1.18`):** Added `ControlMessage::RequestKeyframe`, `WidgetsBindingObserver`, and `PocketDeskSession.refreshOnResume()` to immediately recover video frames after unlocking/resuming Android/iOS.

## v0.1.13 – v0.1.17
- **macOS hardware MAC detection (`v0.1.17`):** Reads real hardware MAC addresses via `networksetup` when `ifconfig` redacts them.
- **Virtual keyboard & host keymaps (`v0.1.16`):** Fixed Android virtual keyboard typing/Enter, host keymaps, and shared split-screen input.
- **macOS upgrade/autostart canonicalization (`v0.1.15`):** Fixed LaunchAgent bundle lookup and capture recovery.
- **Android Tailscale VPN detection (`v0.1.14`):** Dual-path concurrent LAN + Tailscale probing and live VPN status indicators.
- **Zero-camera pairing (`v0.1.13`):** Added `PairInfoRequest` / `PairInfoResponse` and 6-digit Quick Code pairing for devices without cameras.

## v0.1.6 – v0.1.12
- Live WebRTC frame aspect-ratio locking (`v0.1.12`), desktop mouse hover/drag/right-click & macOS Keychain fallback (`v0.1.11`), macOS TCC permission probing/reset (`v0.1.10`), Windows cross-check CI (`v0.1.9`), reboot auto-start (`v0.1.8`), native macOS/Windows tray & menu bar UI (`v0.1.7`), and macOS cursor compositing + Retina 2× downscaling + RTCP PLI keyframes (`v0.1.6`).
