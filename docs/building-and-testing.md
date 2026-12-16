# Building & Testing PocketDesk

This guide documents every build, cross-compilation, unit test, integration test, and UI snapshot test across the Rust host workspace (`host/`) and Flutter client (`client/`).

## 1. Host Agent (`host/`)

### Prerequisites
- **Rust:** `1.84.0+` (`host/Cargo.lock` pins transitive dependencies cleanly for `rustc 1.84.0`; preserve `Cargo.lock` instead of running an unpinned `cargo update`).
- **Windows builds / cross-checks:** MSVC Build Tools (on native Windows) or `mingw-w64` + `rustup target add x86_64-pc-windows-gnu` (on macOS/Linux).
- **Linux builds / cross-checks:** `rustup target add x86_64-unknown-linux-gnu` (`libclang` / X11 headers if linking binaries natively on Linux).

### Commands
```bash
cd host

# Run all workspace unit + WebRTC end-to-end tests
cargo test --workspace

# Build release host agent
cargo build --release -p pd-agent

# Cross-compile check for Windows target (Tray, Service, DXGI, Media Foundation, SendInput)
cargo check --target x86_64-pc-windows-gnu --workspace

# Cross-compile check for Linux platform crates (xrandr/Wayland, uinput/xdotool, VAAPI/NVENC probes)
cargo check --target x86_64-unknown-linux-gnu -p pd-capture -p pd-input -p pd-system
```

### Runtime Smoke Checks
```bash
# Inspect OS permissions, available hardware encoders, LAN/Tailscale IPs, and generate pairing QR
cargo run -p pd-agent -- --setup-check --print-qr

# Run headless WoL proxy (e.g. Raspberry Pi on home LAN + Tailscale)
cargo run --release -p pd-agent -- --headless-proxy --port 47989
```

---

## 2. Flutter Client (`client/`)

### Prerequisites
- **Flutter SDK:** `3.24+` (tested with Flutter `3.50.3` / Dart `3.14.3`)
- **Android:** Android SDK Platform 35/36, OpenJDK 17 (`client/android/build.gradle.kts` normalizes subproject `compileSdk` to `36` for `bonsoir_android` / `desktop_drop`).
- **iOS / macOS:** Xcode 15+ and CocoaPods (`1.17+`). `client/ios/Podfile` sets `platform :ios, '15.5'` required by `google_mlkit_barcode_scanning` / `mobile_scanner`. See [iOS Client Setup (Zero-Fee / $0)](setup/ios.md) for all three $0 iOS build/run paths (Personal Team, `x86_64`/Rosetta Simulator, and unsigned `.ipa`).
- **Windows / Linux Desktop Client:** Standard Flutter desktop toolchains (`flutter config --enable-windows-desktop` / `--enable-linux-desktop`).

### Environment Variables (macOS Apple Silicon + External Storage Example)
If building on a Mac where Xcode or SDKs live on an external volume (or when `xcode-select -p` points to `/Library/Developer/CommandLineTools`):
```bash
export ANDROID_HOME=/Volumes/SamsungT7/Applications/android-sdk
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
export DEVELOPER_DIR=/Volumes/SamsungT7/Applications/Xcode.app/Contents/Developer
```

### Commands
```bash
cd client

# Static analysis
flutter analyze --no-pub --no-fatal-infos

# All unit, widget, and golden UI snapshot tests
flutter test --no-pub

# Build Android debug APK
flutter build apk --debug

# Build macOS desktop app
# Note: with mixed CocoaPods + SwiftPM plugins on Xcode 27+, use CocoaPods mode cleanly:
flutter config --no-enable-swift-package-manager
flutter build macos --debug
```

### Zero-Fee ($0) iOS Build, Lint & Packaging Commands
All three zero-fee iOS paths work without paid Apple Developer secrets (see [docs/setup/ios.md](setup/ios.md) for full instructions, `CoreSimulator` mismatch notes, and sideloading steps):

```bash
# 1. Lint Info.plist and sync CocoaPods (from repo root)
plutil -lint client/ios/Runner/Info.plist
flutter config --no-enable-swift-package-manager
(cd client && flutter pub get)
(cd client/ios && pod install)

# 2. Compile unsigned iOS Runner bundles (Debug & Release)
(cd client && flutter build ios --debug --no-codesign --no-pub)
(cd client && flutter build ios --release --no-codesign --no-pub)

# 3. x86_64 / Rosetta iOS Simulator (Debug; auto-falls back to xcodebuild check if CoreSimulator is out of date)
./scripts/ios-sim-x86.sh
./scripts/ios-sim-x86.sh --build-only

# 4. Build unsigned .ipa for AltStore / SideStore / Sideloadly (also runs in .github/workflows/ios-unsigned-ipa.yml)
./scripts/ios-unsigned-ipa.sh   # outputs client/build/ios/pocketdesk-client-ios-unsigned.ipa

# 5. Unified installer wrappers (runs analyze + tests first unless --skip-tests is passed)
./scripts/install-client.sh --ios
./scripts/install-client.sh --ios-ipa
```

## 3. UI Visual Snapshots (Golden Tests)
`client/test/widget_ui_preview_test.dart` renders dark translucent `HomeScreen`, portrait phone `SessionScreen` (showing top-aligned video + bottom trackpad/scroll strip/dock), landscape/foldable split views, and tablet `2×2` split-screen grids headlessly via `flutter test`, saving PNG goldens under `client/test/goldens/`.
