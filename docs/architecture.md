# PocketDesk Architecture

PocketDesk maintains strict boundaries between **capture**, **encoding**, **transport/signaling**, **input injection**, **OS integration**, **dock/letterbox configuration**, and **Flutter UI**.

```text
+-----------------------------------------------------------------------------+
| Flutter Client (Android / iOS / macOS / Windows / Linux)                   |
|  - features/{home,pairing,session,settings}                                 |
|  - core/config      : DockProfile, AppProfileRule, LetterboxLayoutSolver    |
|  - core/input       : TrackpadController, TouchMapper, StickyModifiers      |
|  - core/discovery   : Bonsoir mDNS, Tailscale CLI/IP probe, LAN & Proxy WoL |
|  - core/protocol    : Ed25519 identity + flutter_secure_storage, TLS signer |
|  - core/transport   : flutter_webrtc PeerConnection + FileTransfer          |
+-------------------------------------+---------------------------------------+
                                      |
          1) TLS 1.3 + Ed25519        |  2) WebRTC ICE / DTLS-SRTP (Direct LAN
             Port 47989/TCP           |     or Tailscale WireGuard UDP, 0 STUN/TURN)
                                      v
+-----------------------------------------------------------------------------+
| Rust Host Agent (`host/crates/*`)                                           |
|  - pd-agent     : CLI, guided `--setup-check`, `--tray`, `--service`,       |
|                   `--headless-proxy`                                        |
|  - pd-signaling : rustls TLS 1.3 listener, Ed25519 mutual auth, mDNS        |
|  - pd-webrtc    : Dedicated capture+encode OS thread, H.264 & Opus tracks,  |
|                   4 DataChannels, AdaptiveQualityController                 |
|  - pd-capture   : DXGI (Win) / CGDisplay (macOS) / xrandr+Wayland (Linux)   |
|  - pd-encode    : VideoToolbox (macOS) / MF Probe (Win) / OpenH264 fallback |
|  - pd-input     : SendInput (Win) / CGEvent (macOS) / uinput+xdotool (Linux)|
|  - pd-system    : Apps+Icons, Foreground watcher, Power, WoL, Clipboard     |
|  - pd-protocol  : Wire enums, Ed25519 domain signatures, ReplayGuard, JSON  |
+-----------------------------------------------------------------------------+
```

## 1. Host Crates (`host/crates/*`)

| Crate | Responsibility | Key Types / Entrypoints |
|---|---|---|
| `pd-protocol` | Canonical wire structs, Ed25519 signing/verification helpers, QR schema, replay guard, dock JSON | `SignalingMessage`, `InputMessage`, `ControlMessage`, `QrPairingPayload`, `ReplayGuard`, `DockLayoutExport` |
| `pd-capture` | Monitor enumeration and frame grabber emitting `CapturedFrame` (`Bgra8` / `Rgba8`) | `ScreenCapturer`, `DxgiCapturer` (Win), `MacOsCapturer` + `VirtualDisplayGuard` + `KeepAwakeGuard` (macOS dark-screen `CGVirtualDisplay` capture & IOKit/HID wake), `LinuxCapturer`, `SyntheticCapturer` |
| `pd-encode` | Hardware/software video encoding to Annex-B H.264 access units + capability probes | `VideoEncoder`, `VideoToolboxEncoder` (macOS), `OpenH264Encoder`, `probe_available_encoders()` |
| `pd-input` | Low-latency OS mouse, scroll, keycode, Unicode text, and sticky-modifier reset injection | `InputInjector`, `WindowsInputInjector`, `MacOsInputInjector`, `LinuxInputInjector`, `RecordingInjector` |
| `pd-system` | Paired peer JSON store, WoL magic packets, Tailscale CLI status, installed apps + PNG icon extraction, foreground window detection, power actions, clipboard, SHA-256 file receiver, OS permission checks | `PeerStore`, `send_magic_packet()`, `enumerate_installed_apps()`, `get_focused_app()`, `FileTransferReceiver`, `check_host_permissions()` |
| `pd-webrtc` | `webrtc-rs` PeerConnection setup, bounded capture/encode thread, H.264 + Opus RTP sample pumps, DataChannel dispatch, adaptive FPS/bitrate control | `HostWebRtcSession`, `AdaptiveQualityController` |
| `pd-signaling` | Ephemeral `rcgen`/`rustls` TLS 1.3 TCP server, mutual Ed25519 challenge-response, WoL proxy handler, `_pocketdesk._tcp.local.` mDNS advertiser | `run_signaling_server()`, `MdnsAdvertiser` |
| `pd-agent` | User-facing CLI binary (`--version`), guided setup report, QR terminal renderer, macOS menu bar (`tray_macos` with `Cmd+R`/`Cmd+Q`), Win32 Tray UI (`tray_win`), Win32 SCM service wrapper (`service_win`), reboot auto-start (`autostart`) | `main.rs`, `--serve`, `--tray`, `--service`, `--headless-proxy`, `--enable-autostart` |

## 2. Real-Time Media & Threading Model

To keep glass-to-glass LAN latency under 60 ms without starving the Tokio async executor:

1. **Pre-allocated Transceivers & Tracks:** `HostWebRtcSession::create` registers codecs and attaches both the H.264 `TrackLocalStaticSample` and Opus audio `TrackLocalStaticSample` **before** calling `set_remote_description(offer)`.
2. **Dedicated OS Capture+Encode Thread:** Screen capture (`CGDisplayCreateImage` / DXGI) and video encoding (`VideoToolbox` / `OpenH264`) are CPU/GPU-blocking operations and run on a dedicated `std::thread` (`pd-webrtc-capture`).
3. **Bounded 2-Frame Queue + Drop Policy:** Frames pass across a `tokio::sync::mpsc::channel(2)`. If the RTP sender stalls, new frames trigger `try_send` drop-newest or keyframe recovery rather than accumulating latency bufferbloat.
4. **Adaptive Quality Controller:** `AdaptiveQualityController` tracks `ControlMessage::SetStreamQuality`, encode durations, and focused/unfocused split-screen hints, stepping bitrate (e.g. `12,000 kbps` down to `800 kbps`) and FPS (`60` / `30` / `12 fps`).

## 3. WebRTC DataChannels

PocketDesk creates four specialized DataChannels per PeerConnection:

| Channel | Ordering / Retransmits | Traffic Carried |
|---|---|---|
| `input_unreliable` | `ordered: false`, `maxRetransmits: 0` | High-frequency `PointerMove`, `PointerAbs`, `Scroll` deltas (dropped rather than queued if congested) |
| `input_reliable` | `ordered: true` | `MouseButton`, `KeyEvent`, `TextInput`, `ModifierReset` (never dropped or reordered) |
| `control` | `ordered: true` | `ListMonitors`/`SelectMonitor`, `RequestKeyframe`, `WakeDisplay`/`SleepDisplay`/`SetKeepAwake`/`HostSpecialAck`, `ListApps`/`LaunchApp`, `FocusedAppChanged`, `GetAppCommands`, `ClipboardSync`/`ClipboardPull`, `SetStreamQuality`, `SetAudioMute`, `BiometricUnlock`, `PowerCommand`, `StatsReport` |
| `file` | `ordered: true` | `FileTransferHeader` (UUID + SHA-256), base64 `FileTransferChunk`s, `FileTransferAck` |

## 4. Client Modules & Visual Design System

- **Dark Surface Language (`client/lib/app/theme.dart`):**
  - Canvas background: `#07080B`
  - Translucent floating surface: `#151821` (with backdrop blur & `1 px` `0x22FFFFFF` hairline border)
  - Primary electric cyan accent: `#3DD6F5`
  - Online/Healthy emerald: `#35D07F`
- **Landscape / Portrait Contiguous Workspace:** In portrait phone view, default `VideoAlignment.topOrLeft` docks the remote desktop at the top edge while preserving its exact aspect ratio, merging all black-bar space into a contiguous bottom thumb-reach zone managed by `LetterboxLayoutSolver`.
- **Responsive Layouts:** Automatically switches between single-pane phone, dual-pane stacked/side-by-side foldables/desktops, and `2×2` grid on tablets (`MultiSessionScreen` + `SplitScreenCoordinator`).
- **Version Identity (`client/lib/core/config/app_version.dart`):** Pure-Dart version constant (`kPocketDeskClientVersion`) kept in sync with `pubspec.yaml` via unit test — avoids adding `package_info_plus` so no `objective_c.framework` (`minos 13.0`) enters macOS bundles.
- **macOS 12.0+ Monterey Compatibility:** Pins `path_provider_foundation` and `shared_preferences_foundation` `<2.6.0` in `client/pubspec.yaml` and sets `FLTEnableImpeller = false` in `client/macos/Runner/Info.plist` (Skia renderer instead of Impeller `MetalSDF` for Intel `x86_64` macOS 12.7.6 stability).
