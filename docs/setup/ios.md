# iOS Client Setup (Zero-Fee / $0 Paths)

PocketDesk builds, tests, and runs on iPhone and iPad **without a $99/year Apple Developer Program membership**. All core features—QR pairing, mDNS discovery, WebRTC H.264/Opus streaming, Dock & Letterbox panels, split screen, dictation, Keychain storage, and Face ID unlock—work with zero-fee ($0) tooling.

There are **three $0 ways** to build, test, and install the iOS client (`client/ios`):

| Path | Best For | Signing Required | Key Limitation |
|---|---|---|---|
| **[1. Personal Apple ID (Xcode)](#3-path-1--free-personal-apple-id-7-day-physical-device-signing)** | Local development & USB deployment to your own iPhone/iPad | Free Apple ID (Personal Team) | 7-day expiry; 3 active apps max; raw `255.255.255.255` WoL blocked |
| **[2. `x86_64` / Rosetta Simulator](#4-path-2--local-x86_64--rosetta-ios-simulator-workaround)** | Local Mac compile checks & UI/logic testing without a phone | None (`CODE_SIGNING_ALLOWED=NO`) | `Debug` only; no Camera/Face ID; requires matching host `CoreSimulator` |
| **[3. Unsigned `.ipa` (CI / Sideload)](#5-path-3--github-actions-unsigned-ipa-altstore--sideloadly)** | Installing on iOS from GitHub Actions or local macOS via AltStore / Sideloadly | None at build time; free Apple ID on sideload | 7-day refresh via AltStore / SideStore / Sideloadly |

---

## 1. Prerequisites

- **macOS & Xcode:** macOS with full Xcode 15+ installed (tested with Xcode `27.3` / `iPhoneOS27.3.sdk` and `iPhoneSimulator27.3.sdk`).
  - **External Xcode / `CommandLineTools` Note:** If `xcode-select -p` points to `/Library/Developer/CommandLineTools` (for example, when Xcode is installed on an external SSD rather than `/Applications/Xcode.app`), set `DEVELOPER_DIR` before running Xcode, CocoaPods, or Flutter iOS commands:
    ```bash
    export DEVELOPER_DIR=/Volumes/SamsungT7/Applications/Xcode.app/Contents/Developer
    ```
    All helper scripts (`./scripts/install-client.sh`, `./scripts/ios-sim-x86.sh`, `./scripts/ios-unsigned-ipa.sh`) automatically fall back to `/Volumes/SamsungT7/Applications/Xcode.app/Contents/Developer` when `xcode-select -p` points to Command Line Tools or is unset.
- **Flutter SDK:** Flutter `3.24+` (tested with `3.50.3` / Dart `3.14.3`). Disable Swift Package Manager for mixed CocoaPods + SwiftPM plugins cleanly:
  ```bash
  flutter config --no-enable-swift-package-manager
  ```
- **CocoaPods:** `1.17+` (`pod --version`). `client/ios/Podfile` sets `platform :ios, '15.5'`, which is required by `mobile_scanner` / `GoogleMLKit`.
- **Sync dependencies:**
  ```bash
  cd client
  flutter config --no-enable-swift-package-manager
  flutter pub get
  cd ios && pod install
  ```

---

## 2. iOS Permissions (`Info.plist`)

`client/ios/Runner/Info.plist` declares all six runtime usage descriptions / Bonjour service keys required by PocketDesk's plugins—with **no paid-only entitlements** (no `Runner.entitlements`, Push Notifications, Associated Domains, or App Groups):

| Key | Purpose |
|---|---|
| `NSCameraUsageDescription` | QR code pairing via `mobile_scanner` |
| `NSFaceIDUsageDescription` | Optional biometric unlock via `local_auth` |
| `NSLocalNetworkUsageDescription` | LAN discovery & direct WebRTC media/signaling via `bonsoir` |
| `NSBonjourServices` (`_pocketdesk._tcp`) | mDNS browsing for `pd-agent` hosts on the local network |
| `NSMicrophoneUsageDescription` | Voice dictation audio capture via `speech_to_text` |
| `NSSpeechRecognitionUsageDescription` | Apple on-device/cloud speech recognition via `speech_to_text` |

Verify `Info.plist` syntax after any edits:
```bash
plutil -lint client/ios/Runner/Info.plist
```

---

## 3. Path 1 — Free Personal Apple ID (7-Day Physical Device Signing)

Use this path when building directly from your Mac to a USB/Wi-Fi-paired iPhone or iPad with a standard free Apple ID.

### Setup & Signing
1. Compile the unsigned iOS bundle and verify Flutter dependencies first:
   ```bash
   ./scripts/install-client.sh --ios
   ```
2. Open the Xcode **workspace** (never `Runner.xcodeproj`):
   ```bash
   open client/ios/Runner.xcworkspace
   ```
3. Select the **Runner** target → **Signing & Capabilities**:
   - Check **Automatically manage signing**.
   - Under **Team**, sign in with your free Apple ID and select your **Personal Team**.
   - **Bundle Identifier conflict:** `client/ios/Runner.xcodeproj/project.pbxproj` defaults to `dev.pocketdesk.pocketdeskClient`. If Xcode reports that the bundle identifier is unavailable, change **Bundle Identifier** (`PRODUCT_BUNDLE_IDENTIFIER`) locally (for example, `dev.<yourname>.pocketdeskClient`).
   - Do **not** commit your personal `DEVELOPMENT_TEAM` or personal `PRODUCT_BUNDLE_IDENTIFIER` changes back to the repository.
   - Do **not** add paid-account capabilities such as Push Notifications, Associated Domains, or App Groups.
4. Connect your iPhone/iPad, select it as the run destination in Xcode, and press **Run (`Cmd+R`)** (or run `flutter run -d <device-id>` after Xcode provisions the profile).

### Trusting the Profile on iPhone / iPad (iOS 16+)
1. Enable **Developer Mode** in **Settings → Privacy & Security → Developer Mode** (reboot if prompted).
2. Trust your Personal Team certificate in **Settings → General → VPN & Device Management → Apple Development: `<your-apple-id>` → Trust**.
3. On first launch, accept prompts for **Local Network**, **Camera**, **Microphone**, **Speech Recognition**, and **Face ID** as you use each feature.

### Limitations
- **7-day expiry:** Apps signed with a free Personal Team expire after 7 days and must be re-deployed from Xcode (or refreshed with AltStore/Sideloadly).
- **App & App ID quotas:** Free Apple IDs are limited to **3 active sideloaded apps** at once and **10 App ID registrations per 7-day rolling window**.
- **No Apple Push Notifications / TestFlight / App Store:** Background APNs, TestFlight, and App Store distribution require a paid $99/yr membership.
- **Wake-on-LAN `255.255.255.255` Broadcast Restriction:** iOS restricts raw limited-broadcast UDP (`255.255.255.255`) on physical devices unless signed with the paid `com.apple.developer.networking.multicast` entitlement. In PocketDesk **Home → `⋯` (Host Settings)**:
  - Set **LAN Broadcast IP** to your router's **subnet-directed broadcast** address (for example, `192.168.1.255`), **or**
  - Select an always-on **Wake-on-LAN Proxy** (`pd-agent --headless-proxy` or another paired `pd-agent --serve` machine) over Tailscale/LAN—see [Tailscale & Wake-on-LAN Setup](tailscale-wol.md).

---

## 4. Path 2 — Local `x86_64` / Rosetta iOS Simulator Workaround

### Why `x86_64` and `Debug` Are Required on Apple Silicon
- **Missing `arm64` simulator slice in `GoogleMLKit`:** `mobile_scanner` pulls in `GoogleMLKit/BarcodeScanning` (`~> 7.0.0`), whose `GoogleMLKit` / `MLImage` binaries ship **only an `x86_64` slice** for `iphonesimulator` (no `arm64` simulator slice).
  - `client/ios/Podfile` works around this in `post_install` by ensuring `EXCLUDED_ARCHS[sdk=iphonesimulator*]` preserves `i386` alongside `arm64` (`$(inherited) i386 arm64`) across both `installer.pods_project.build_configurations` and every pod target's `build_configurations`, and clamps `IPHONEOS_DEPLOYMENT_TARGET` to at least `15.5`.
  - On Apple Silicon Macs, **Rosetta 2** executes the resulting `x86_64` iOS Simulator binary cleanly.
- **Why Simulator Builds Must Target `Debug`:** `client/ios/Runner.xcodeproj/project.pbxproj` sets `SUPPORTED_PLATFORMS = iphoneos;` on the `Profile` and `Release` configurations, whereas `Debug` supports both `iphoneos` and `iphonesimulator`.

### Usage (`./scripts/ios-sim-x86.sh`)
```bash
# Auto-detect simulator; falls back automatically to x86_64 Debug xcodebuild check if simctl cannot boot
./scripts/ios-sim-x86.sh

# Run only the x86_64 Debug iphonesimulator compilation check (no simulator launch)
./scripts/ios-sim-x86.sh --build-only
```

Under the hood, `--build-only` (and the automatic fallback) runs:
```bash
xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
```

### Local `CoreSimulator` Out-of-Date Warning
If your host macOS `CoreSimulator.framework` is older than the installed Xcode build (for example, macOS `27.2.1` with `CoreSimulator 1174.21.0` paired with Xcode `27.3` expecting `1215.3.0`), `xcrun simctl` reports:
```text
Domain: DVTCoreSimulatorAdditionsErrorDomain
Code: 3
CoreSimulator is out of date. Current version (1174.21.0) is older than build version (1215.3.0).
Simulator device support disabled.
```
- **Impact:** Booting or attaching a Simulator device via `xcrun simctl` or `flutter run` is disabled until macOS is updated (or a matching Xcode version for your macOS release is used).
- **What still works:** `xcodebuild` `Debug` `iphonesimulator` `x86_64` compilation **still succeeds** (exiting `0`). `./scripts/ios-sim-x86.sh` detects `CoreSimulator` version mismatches and `xcodebuild -checkFirstLaunchStatus` failures up front before falling back to `xcodebuild` `x86_64` compilation so it does not block on `xcodebuild -runFirstLaunch`, printing the diagnostic and passing cleanly.

### Simulator Hardware Limitations
- **No Camera QR scanning:** `mobile_scanner` cannot scan live camera video in the Simulator. On the pairing screen (**Scan Host QR Code**), tap **Paste JSON** in the top-right bar to open **Paste Pairing JSON** and paste the JSON printed by `pd-agent --serve --print-qr`.
- **No real Face ID hardware:** Biometric prompts are simulated (or disabled if not enrolled in the Simulator Features menu).

---

## 5. Path 3 — GitHub Actions Unsigned `.ipa` (AltStore / Sideloadly)

If you do not want to keep Xcode open on a Mac (or want reproducible release-mode builds from GitHub Actions), PocketDesk includes a zero-secret unsigned `.ipa` workflow and local packager.

### Option A: Download from GitHub Actions
The workflow [`.github/workflows/ios-unsigned-ipa.yml`](../../.github/workflows/ios-unsigned-ipa.yml) runs on `macos-latest` with **zero paid Apple Developer secrets** (`--no-codesign` only) on:
- Manual **Actions → iOS Unsigned IPA (Zero-Fee) → Run workflow** (`workflow_dispatch`, job **Build Unsigned iOS IPA (AltStore / Sideloadly)**)
- Version tags (`v*`)
- Pushes to `main` touching `client/ios/**`, `client/pubspec.yaml`, `client/pubspec.lock`, or `.github/workflows/ios-unsigned-ipa.yml`

Download the **`pocketdesk-client-ios-unsigned.ipa`** artifact from the workflow run.

### Option B: Build the Unsigned `.ipa` Locally (macOS)
```bash
# Direct script (outputs to client/build/ios/pocketdesk-client-ios-unsigned.ipa by default)
./scripts/ios-unsigned-ipa.sh

# Or specify a custom output path
./scripts/ios-unsigned-ipa.sh --output ~/Downloads/pocketdesk-client-ios-unsigned.ipa

# Or via install-client.sh (runs flutter analyze/test first unless --skip-tests is passed)
./scripts/install-client.sh --ios-ipa
```
The packager builds `flutter build ios --release --no-codesign --no-pub`, wraps `client/build/ios/iphoneos/Runner.app` inside `Payload/Runner.app`, and verifies `Payload/Runner.app/Info.plist` and `Payload/Runner.app/Runner` inside the `.ipa`.

### Sideloading with AltStore Classic (Recommended) vs SideStore / Sideloadly

> [!WARNING]
> **`LocalDevVPN` and `StosVPN` were removed from the Apple App Store.**
> - If you previously downloaded `LocalDevVPN`, you can still reinstall it from **App Store → Profile icon → Apps → Not on this iPhone**.
> - Otherwise, use **AltStore Classic** (recommended when using Tailscale) or **SideStore `0.7.0-alpha` + official `WireGuard` app**.

| Tool | Best For | Tailscale Compatibility | Refresh Requirement |
|---|---|---|---|
| **AltStore Classic** (`scripts/deploy-altstore.sh`) | Simplest setup & zero VPN juggling | **No VPN conflict** — Tailscale stays ON 24/7 | Home Wi-Fi with Mac running `AltServer` awake once every 7 days |
| **SideStore `0.7.0-alpha` + WireGuard** (`scripts/deploy-sidestore.sh --sidestore-alpha`) | Traveling away from home >7 days | Shares iOS's single VPN slot — toggle via Shortcuts automation | Refreshes anywhere with internet (enable **EMProxy (WireGuard) Server** & export `.conf`) |
| **Sideloadly** | Quick USB push from macOS/Windows | No VPN conflict | Re-push over USB/Wi-Fi every 7 days |

#### Option 1: AltStore Classic (One-Stop Script on macOS)
```bash
# Local Mac (default: ~/Applications/AltStore)
./scripts/deploy-altstore.sh --install-dir "$HOME/Applications/AltStore"

# Or deploy remotely over SSH / Tailscale
./scripts/deploy-altstore.sh --host user@my-mac.tailnet.ts.net --install-dir /Volumes/MyDrive/AltStore
```
1. Launch `AltServer.app` (no Mail plug-in needed on macOS 14+).
2. Connect your iPhone/iPad via USB, tap **Trust**, and enable **Finder → Show this iPhone when on Wi-Fi**.
3. Menu bar **AltServer** icon → **Install AltStore → `<your device>`** (free Apple ID + 2FA).
4. Trust the certificate under **Settings → General → VPN & Device Management** and enable **Developer Mode** (iOS 16+).
5. Install PocketDesk via **Option (`⌥`) + AltServer menu bar icon → Sideload `.ipa`…** (or AirDrop `pocketdesk-client-ios-unsigned.ipa` into Files and add via **AltStore → My Apps → `+`**).

#### Option 2: SideStore `0.7.0-alpha` + Official WireGuard App
```bash
./scripts/deploy-sidestore.sh --install-dir "$HOME/Applications/SideStore" --sidestore-alpha
```
1. Install the free **WireGuard** app from the App Store.
2. Run `iloader.app` with your iPhone/iPad plugged in via USB → **Install SideStore** (creates the pairing file automatically), then sideload `ipa/pocketdesk-client-ios-unsigned.ipa`.
3. In **SideStore → Settings → User Customizations**, toggle **EMProxy (WireGuard) Server** ON, tap **Export WireGuard Config**, and import the `.conf` into **WireGuard**.
4. To coexist with **Tailscale**, create an **iOS Shortcuts** automation (every 3 days or on charger, *Run Immediately*): Disconnect **Tailscale** → Connect **WireGuard (SideStore)** → Wait 5–10s → **SideStore Refresh All Apps** → Wait 30–60s → Connect **Tailscale**.

#### Unsigned `.ipa` Packaging Fix (`v0.1.29+`)
Starting with `v0.1.29`, `release.yml`, `ios-unsigned-ipa.yml`, and `scripts/ios-unsigned-ipa.sh` normalize permissions (`chmod -R a+rX`, fixing `Flutter.framework`'s `0700`/`0600` entries) and strip stale ad-hoc `_CodeSignature` / `LC_CODE_SIGNATURE` metadata from `App.framework` and `Flutter.framework` so sideloaders never fail with *"Unable to install Runner — its integrity could not be verified"*. Never open an unsigned `.ipa` directly from Files or Safari — it must be signed by AltServer, AltStore, SideStore, or Sideloadly.

All free-Apple-ID limits from [Path 1](#limitations) apply (7-day expiry, 3 active apps max including the store app itself, 10 App IDs per 7 days, and subnet-directed broadcast or Tailscale WoL proxy recommended instead of `255.255.255.255`).

---

## 6. Contributor Note (Git Commits)

When contributing changes back to `https://github.com/swansong77/pocketdesk` (`main`), keep commit messages clean with **zero AI trailers** (no `Co-authored-by`, `Generated-by`, or similar attribution trailers).
