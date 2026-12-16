# PocketDesk

Private, zero-backend, cross-platform remote desktop for your own PCs across **home LAN** and **Tailscale**.

- **Zero third-party relays, vendor servers, accounts, or telemetry** — every byte flows directly device-to-device.
- **Mutual Ed25519 device authentication** pinned via one-time QR pairing, even inside your Tailscale tailnet.
- **WebRTC media & DataChannels** (`< 60 ms` glass-to-glass LAN target) with hardware-backed encoding probes (`VideoToolbox` / `MediaFoundation` / `VAAPI` / `NVENC`) + OpenH264 software fallback, Opus audio streaming, adaptive FPS/bitrate, Trackpad & Touch modes, sticky-modifier soft keyboard, and Bluetooth HID pass-through.
- **Wake-on-LAN & Tailscale WoL Proxy:** Direct LAN magic packets plus Ed25519-signed `WakeRequest` routed via `--headless-proxy` on any always-on paired device on your tailnet, with live `Online / Asleep / Offline / Waking…` polling and auto-connect.
- **Movable Dock & Smart Letterbox Tool Panels:** Edge-snapping top/bottom dock per device and orientation, auto-hide, shortcut recorder, host app launcher with icon extraction, per-app auto-switching profiles, JSON import/export, and aspect-preserving black-bar tool panels (`Trackpad`, `Scroll Strip`, `Shortcut Grid`, `Media & Volume`, `Zoom Slider`) with draggable floating overlay fallback.
- **Split Screen & Multi-PC Control:** 2-pane side-by-side, 2-pane stacked, and 2×2 grid layouts on phones/foldables/tablets/desktops, tap-to-focus outlines, maximize/swap controls, and automatic unfocused-pane FPS throttling (`60 fps` focused / `12 fps` unfocused).
- **Phase 3 Polish:** App-aware command presets, dictation-to-PC text injection, opt-in biometric unlock (Keystore/Keychain-backed), audio mute toggle, haptics, live WebRTC telemetry HUD, and Android home-screen widget.

## Documentation Index

| Guide | Contents |
|---|---|
| [Architecture Overview](docs/architecture.md) | Host Rust crates, Flutter modules, threading/RTP pipeline, UI tokens |
| [Wire & Security Protocol](docs/protocol.md) | `v1` framing, QR schema, Ed25519 signatures, DTLS binding, all DataChannel JSON messages |
| [Security Model](docs/security.md) | Threat model, Keystore/Keychain storage, replay protection, biometric unlock model |
| [Dock, Profiles & Letterbox Panels](docs/dock-and-panels.md) | Movable dock, shortcut recorder, per-app profiles, `LetterboxLayoutSolver`, split screen |
| [Building & Testing Guide](docs/building-and-testing.md) | Rust workspace tests, Windows/Linux cross-checks, Flutter Android/iOS/macOS builds |
| [Windows Host Setup](docs/setup/windows.md) | DXGI/MF, firewall ports `47989/TCP` + UDP ICE, Tray UI (`--tray`), Windows Service |
| [macOS Host Setup](docs/setup/macos.md) | Screen Recording, Accessibility, Local Network, VideoToolbox H.264 |
| [Linux Host Setup](docs/setup/linux.md) | X11/Wayland outputs, `/dev/uinput`, VAAPI/NVENC probes, Raspberry Pi WoL proxy |
| [Tailscale & Wake-on-LAN](docs/setup/tailscale-wol.md) | Tailscale MagicDNS/IP pairing, BIOS/NIC WoL settings, `--headless-proxy` |

## Repository Layout

```text
pocketdesk/
├── README.md
├── docs/                     # Architecture, protocol, security, dock/panels, OS setup guides
├── scripts/                  # One-command install, test runner, and host pairing launchers
├── host/                     # Rust Cargo workspace (8 crates)
│   └── crates/
│       ├── pd-protocol/      # Wire schemas, Ed25519 crypto, QR payload, dock JSON
│       ├── pd-capture/       # DXGI / CoreGraphics / X11-Wayland + synthetic test capturer
│       ├── pd-encode/        # VideoToolbox (macOS), MF probe (Win), OpenH264 H.264 encoder
│       ├── pd-input/         # SendInput (Win), CGEvent (macOS), uinput/xdotool (Linux)
│       ├── pd-system/        # Apps + icons, power, WoL, Tailscale, clipboard, file receiver, perms
│       ├── pd-webrtc/        # webrtc-rs PeerConnection, H.264/Opus tracks, DataChannels, adaptive QC
│       ├── pd-signaling/     # Ephemeral TLS 1.3 + Ed25519 listener, mDNS advertiser, E2E tests
│       └── pd-agent/         # CLI, Windows Tray / Service wrappers, headless WoL proxy
└── client/                   # Single Flutter codebase (Android, iOS, macOS, Windows, Linux)
    ├── lib/
    │   ├── app/              # Dark `#07080B` translucent theme
    │   ├── core/             # protocol, discovery, transport, input, config
    │   └── features/         # home, pairing, session (dock, letterbox, split screen), settings
    ├── android/              # Manifest, Gradle config, PocketDeskWidgetProvider.kt
    ├── ios/                  # Info.plist permissions, Podfile
    ├── macos/                # Debug/Release entitlements
    └── test/                 # Unit, widget, split-screen, and UI golden snapshot tests
```

## Quick Start

### Shell Scripts (Recommended)
```bash
# Run all host Rust + Flutter client tests (add --cross for Windows/Linux cross-checks)
./scripts/run-tests.sh --cross

# Build & install pd-agent on macOS/Linux (add --proxy-service for background WoL proxy)
./scripts/install-host.sh

# Build & test Flutter client (--android, --macos, --ios, or --linux)
./scripts/install-client.sh --android

# Print setup diagnostics, generate pairing QR, and start hosting
./scripts/pair-and-serve.sh
```

### 1. Run Host Agent (`pd-agent`)
```bash
cd host
cargo test --workspace
cargo run --release -p pd-agent -- --setup-check --serve --print-qr
```
- **Windows tray app:** `pd-agent.exe --tray` (or `--install-service` for lock-screen/UAC input).
- **Headless Tailscale WoL proxy (e.g. Raspberry Pi):** `pd-agent --headless-proxy --port 47989`

### 2. Run Client (`pocketdesk_client`)
```bash
cd client
flutter test --no-pub
flutter run -d android   # or ios / macos / windows / linux
```
Scan the host terminal QR code (or paste the JSON QR payload in desktop/simulator setups) to pin Ed25519 keys and connect over LAN or Tailscale.
