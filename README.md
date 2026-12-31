# PocketDesk

Private, zero-backend, cross-platform remote desktop for your own PCs across **home LAN** and **Tailscale**.

**[Product Website](https://swansong77.github.io/pocketdesk-website/)** · **[Getting Started Guide](docs/getting-started.md)** · **[Latest Downloads](https://github.com/swansong77/pocketdesk/releases/latest)**

- **Zero third-party relays, vendor servers, accounts, or telemetry** — every byte flows directly device-to-device.
- **Mutual Ed25519 device authentication** pinned via one-time QR pairing or **6-digit Quick Code** (zero-camera devices), even inside your Tailscale tailnet.
- **WebRTC media & DataChannels** (`< 60 ms` glass-to-glass LAN target) with hardware-backed encoding probes (`VideoToolbox` / `MediaFoundation` / `VAAPI` / `NVENC`) + OpenH264 software fallback, Opus audio streaming, adaptive FPS/bitrate, Trackpad & Touch modes, sticky-modifier soft keyboard, macOS lock-screen dual-layer ASCII typing, and Bluetooth HID pass-through.
- **Wake-on-LAN, Tailscale WoL Proxy & Host Display Controls:** Direct multi-MAC dual-broadcast LAN magic packets (`v0.1.27+`), one-command always-on WoL proxy deployment ([`scripts/deploy-wake-proxy.sh`](scripts/deploy-wake-proxy.sh)), prebuilt multi-arch Home Assistant OS Add-on (`ha-addon-wol-proxy/`), dark-screen `CGVirtualDisplay` capture on macOS when external HDMI/DP monitors sleep, and in-session **Wake Display / Sleep Display / Keep Display Awake** controls.
- **Version Identification, Branded Icons & Logs:** Host (`pd-agent --version`, `--setup-check`, menu bar/tray, optional protocol `host_version`) and client (`vX.Y.Z` on Home, PC cards, Settings, Session Menu, and Stats HUD) clearly expose versions to catch mismatches. Clients ship branded multi-platform icons as **`PocketDesk`** (`PocketDesk.app` on macOS 12.0+ Monterey–current) and hosts as **`PocketDesk Host`**. Built-in **Logs & Diagnostics** sheet (plus `scripts/view-logs.sh`), **Open-Source Licenses**, **Privacy Summary**, and `SHA256SUMS.txt` release checksums.
- **Smooth Controls & Input:** Vertical mouse wheel scrolls the host window instead of zooming (`v0.1.28+`, keeping 2-finger pinch-to-zoom & Zoom Slider intact), Trackpad & Touch modes, sticky-modifier soft keyboard, macOS lock-screen dual-layer ASCII typing, and Bluetooth HID pass-through.
- **Movable Dock & Smart Letterbox Tool Panels:** Edge-snapping top/bottom dock per device and orientation, auto-hide, shortcut recorder, host app launcher with icon extraction, per-app auto-switching profiles, JSON import/export, and aspect-preserving black-bar tool panels (`Trackpad`, `Scroll Strip`, `Shortcut Grid`, `Media & Volume`, `Zoom Slider`) with draggable floating overlay fallback.
- **Split Screen & Multi-PC Control:** 2-pane side-by-side, 2-pane stacked, and 2×2 grid layouts on phones/foldables/tablets/desktops, tap-to-focus outlines, maximize/swap controls, and automatic unfocused-pane FPS throttling (`60 fps` focused / `12 fps` unfocused).
- **Phase 3 Polish:** App-aware command presets, dictation-to-PC text injection, opt-in biometric unlock (Keystore/Keychain-backed), audio mute toggle, haptics, live WebRTC telemetry HUD, mobile resume keyframe recovery, and Android home-screen widget.

## Documentation Index

| Guide | Contents |
|---|---|
| [Getting Started Guide](docs/getting-started.md) | Quickstart for Windows/macOS/Linux hosts, mobile/desktop clients, QR pairing, and gestures ([Web Page](docs/index.html)) |
| [Architecture Overview](docs/architecture.md) | Host Rust crates, Flutter modules, threading/RTP pipeline, UI tokens |
| [Wire & Security Protocol](docs/protocol.md) | `v1` framing, QR schema, Ed25519 signatures, DTLS binding, all DataChannel JSON messages |
| [Security Model](docs/security.md) | Threat model, Keystore/Keychain storage, replay protection, biometric unlock model |
| [Dock, Profiles & Letterbox Panels](docs/dock-and-panels.md) | Movable dock, shortcut recorder, per-app profiles, `LetterboxLayoutSolver`, split screen |
| [Building & Testing Guide](docs/building-and-testing.md) | Rust workspace tests, Windows/Linux cross-checks, Flutter Android/iOS/macOS builds |
| [Windows Host Setup](docs/setup/windows.md) | DXGI/MF, firewall ports `47989/TCP` + UDP ICE, Tray UI (`--tray`), Windows Service |
| [macOS Host Setup](docs/setup/macos.md) | Screen Recording, Accessibility, Local Network, VideoToolbox H.264 |
| [Linux Host Setup](docs/setup/linux.md) | X11/Wayland outputs, `/dev/uinput`, VAAPI/NVENC probes, Raspberry Pi WoL proxy |
| [iOS Client Setup ($0 Paths)](docs/setup/ios.md) | Free Personal Apple ID signing, `x86_64`/Rosetta Simulator, unsigned `.ipa` for AltStore/Sideloadly |
| [Tailscale & Wake-on-LAN](docs/setup/tailscale-wol.md) | Tailscale MagicDNS/IP pairing, BIOS/NIC WoL settings, **easy wake host deployment** (`scripts/deploy-wake-proxy.sh`), in-session Wake Display |
| [Home Assistant (Raspberry Pi)](docs/setup/home-assistant.md) | Native **Home Assistant OS Add-on** (`ha-addon-wol-proxy/`) + optional YAML dashboard button |
| [Changelog](docs/CHANGELOG.md) | Complete release history from `v0.1.6` through `v0.1.31` |
| [License (MIT)](LICENSE) · [Security Policy](SECURITY.md) · [Contributing](CONTRIBUTING.md) | Open-source license, vulnerability disclosure, and contributor guide |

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

## Install & Run via GitHub

### Option A: One-Stop Setup Tools (Host, Client, Tailscale, Firewall & Diagnostics)

Each one-stop setup script installs/checks **official Tailscale**, installs **PocketDesk Host (`pd-agent`)** and/or **Desktop Client**, configures firewall/`/dev/uinput` permissions, enables **host auto-start after server/PC reboot** (also toggleable via `pd-agent --enable-autostart` / `--disable-autostart` or the native Menu Bar / System Tray menu), and runs diagnostics (`--doctor`):

**Windows 10/11 (PowerShell — Host, Client, or Both + Tailscale):**
```powershell
irm https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup-windows.ps1 | iex
```
Or non-interactively:
```powershell
# Host + Client + Tailscale + Custom Folder + Firewall + Start Hosting
.\scripts\setup-windows.ps1 -Role Both -InstallDir D:\Apps\PocketDesk -ConfigureFirewall -StartServe
.\scripts\setup-windows.ps1 -Role Doctor
```

**macOS / Linux (Host, Client, Both, WoL Proxy, Android/iOS + Tailscale):**
```bash
# Interactive one-stop setup (lets you choose Role + Standard vs Custom install folder)
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash

# Non-interactive examples (including custom external-drive install location):
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash -s -- --role both --install-dir /Volumes/MyDrive/Applications/PocketDesk --yes
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/deploy-wake-proxy.sh | bash -s -- --firewall
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash -s -- --role client --android --ios --yes
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash -s -- --doctor
```

*(Minimal legacy host bootstrappers remain at `scripts/bootstrap-windows.ps1` and `scripts/bootstrap-github.sh`.)*

### Option B: Prebuilt GitHub Release Artifacts (`v*` Tags / Releases)
Publishing a version tag (`git tag v0.1.0 && git push origin v0.1.0`) or dispatching `.github/workflows/release.yml` produces ready-to-run artifacts on GitHub Releases:

| Target | Release Asset | Execution |
|---|---|---|
| **Windows Host** | `pocketdesk-host-windows-x86_64.zip` | Unzip and run `pd-agent.exe --tray` or `--serve --print-qr` |
| **macOS Host** | `pocketdesk-host-macos-arm64.tar.gz` | Extract and run `./pd-agent --setup-check --serve --print-qr` |
| **Linux Host / Proxy** | `pocketdesk-host-linux-x86_64.tar.gz` | Extract and run `./pd-agent --serve --print-qr` or `--headless-proxy` |
| **Android Client** | `pocketdesk-client-android.apk` | Sideload APK directly onto Android phone/tablet |
| **Windows Client** | `pocketdesk-client-windows-x86_64.zip` | Unzip and run `pocketdesk_client.exe` |
| **macOS Client** | `pocketdesk-client-macos.zip` | Extract and open **`PocketDesk.app`** (macOS 12.0+ Monterey–current, Intel & Apple Silicon; run `xattr -dr com.apple.quarantine PocketDesk.app` if downloaded via Safari) |
| **Linux Client** | `pocketdesk-client-linux-x86_64.tar.gz` | Extract and run `./pocketdesk_client` |
| **iOS Client ($0)** | `pocketdesk-client-ios-unsigned.ipa` (GitHub Release & `.github/workflows/ios-unsigned-ipa.yml`) or source (`client/ios`) | Sideload cleaned unsigned `.ipa` via **AltStore Classic** (`scripts/deploy-altstore.sh`) or **SideStore + WireGuard** (`scripts/deploy-sidestore.sh`) — see [iOS Setup](docs/setup/ios.md) |
| **Checksums (`v0.1.29+`)** | `SHA256SUMS.txt` | Verify download integrity (`shasum -a 256 -c SHA256SUMS.txt --ignore-missing`) |

### Option C: Clone & Run Local Scripts
```bash
git clone https://github.com/swansong77/pocketdesk.git
cd pocketdesk
```

```bash
# Run all host Rust + Flutter client tests (add --cross for Windows/Linux cross-checks)
./scripts/run-tests.sh --cross

# Build & install pd-agent on macOS/Linux (add --proxy-service for background WoL proxy)
./scripts/install-host.sh

# Build & test Flutter client (--android, --macos, --ios, --ios-ipa, or --linux)
./scripts/install-client.sh --android

# Zero-fee ($0) iOS Simulator (x86_64/Rosetta) & unsigned .ipa packager
./scripts/ios-sim-x86.sh
./scripts/ios-unsigned-ipa.sh

# Print setup diagnostics, generate pairing QR, and start hosting
./scripts/pair-and-serve.sh
```

### Direct Manual Commands

#### 1. Host Agent (`pd-agent`)
```bash
cd host
cargo test --workspace
cargo run --release -p pd-agent -- --setup-check --serve --print-qr
```

#### 2. Client (`pocketdesk_client`)
```bash
cd client
flutter test --no-pub
flutter run -d android   # or ios / macos / windows / linux
```
Scan the host terminal QR code (or paste the JSON QR payload in desktop/simulator setups) to pin Ed25519 keys and connect over LAN or Tailscale.
