# macOS Setup (`Host & Client — Apple Silicon & Intel`)

macOS hosts stream using **CoreGraphics / ScreenCaptureKit** (`pd-capture`), hardware-accelerated **VideoToolbox H.264** (`pd-encode`), **CGEvent** (`pd-input`), and CoreAudio (`pd-system`).

## 1. Prerequisites & Compatibility
- **macOS Host (`PocketDesk Host`):** macOS 12 (Monterey) or newer (`arm64` Apple Silicon or `x86_64`).
- **macOS Client (`PocketDesk.app`):** macOS 12.0+ Monterey–current (verified on **macOS 12.7.6 Intel `x86_64`**).
  - Uses `FLTEnableImpeller = false` in `Info.plist` (Skia renderer instead of Impeller `MetalSDF`, which can stall with no visible window on Intel macOS 12.x GPUs).
  - `client/pubspec.yaml` pins `path_provider_foundation` and `shared_preferences_foundation` `<2.6.0` so `objective_c.framework` (`minos 13.0`) is never bundled.
- **Xcode Command Line Tools:** `xcode-select --install` (for building host from source).

### Opening Downloaded `PocketDesk.app` (Gatekeeper)
Because PocketDesk is ad-hoc signed (not notarized with a paid Apple Developer ID), downloads via Safari carry `com.apple.quarantine` and show *"Apple cannot check it for malicious software."* Fix it once in Terminal:
```bash
curl -L -o /tmp/pocketdesk-client-macos.zip https://github.com/swansong77/pocketdesk/releases/latest/download/pocketdesk-client-macos.zip
rm -rf /Applications/PocketDesk.app
ditto -x -k /tmp/pocketdesk-client-macos.zip /Applications
xattr -dr com.apple.quarantine /Applications/PocketDesk.app
open /Applications/PocketDesk.app
```

## 2. Build, Version Check & Guided Diagnostics
```bash
pd-agent --version
pd-agent --setup-check --serve --print-qr
```
Or from source:
```bash
cd host
cargo test --workspace
cargo run --release -p pd-agent -- --setup-check --serve --print-qr
```

`pd-agent --setup-check` prints `Host Version: v...`, LAN/Tailscale IPs, hardware MAC addresses (via `networksetup` when `ifconfig` redacts them on `v0.1.17+`), encoders, auto-start status, and live permission checks (`CGPreflightScreenCaptureAccess()` and `AXIsProcessTrusted()`).

The **macOS menu bar app** shows **`PocketDesk Host v<version>`**, provides `Cmd+R` (**Show Pairing QR Code…**) and `Cmd+Q` (**Quit PocketDesk Host**), and offers quick copy actions for the 6-digit Quick Code, Pairing JSON, and host address.

## 3. Required Privacy & Security Permissions
> [!IMPORTANT]
> **Why you may not see `pd-agent` in System Settings:**
> macOS **Screen Recording** and **Accessibility** list `.app` bundles rather than bare CLI binaries.
> - When launching `pd-agent` directly in a terminal, grant both permissions to your **terminal app** (`Terminal.app`, `iTerm.app`, etc.).
> - When installed via `scripts/setup.sh` or `scripts/install-host.sh`, PocketDesk wraps **`/Applications/PocketDesk Host.app`** so you can select **`PocketDesk Host`** directly with the **`+`** button in System Settings.
> - After upgrading an ad-hoc signed binary, macOS TCC may invalidate prior grants. Use **Reset Stale Permissions & Open Settings…** in the menu bar, or avoid keeping duplicate old copies of `PocketDesk Host.app` (e.g., `/Applications/` vs an external drive).
> - Run `pd-agent --request-permissions` to trigger native prompts automatically.

Grant access in **System Settings → Privacy & Security**:
1. **Screen & System Audio Recording:** Allows live desktop frame capture (`CGDisplayCreateImage`).
2. **Accessibility:** Allows mouse movement, scroll, keyboard shortcuts, dual-layer lock-screen typing, and Unicode input via `CGEventPost`.
3. **Local Network:** Allows mDNS `_pocketdesk._tcp.local.` advertisement and direct LAN peer discovery.

After toggling permissions ON, quit and relaunch your terminal (or restart `PocketDesk Host`).

## 4. Dark-Screen External Monitor Capture & Display Wake (`v0.1.21`–`v0.1.25`)
When an external HDMI/DP monitor enters display-sleep (or is disconnected/powered off):
- `MacOsCapturer` automatically creates a private **`CGVirtualDisplay`** (`VirtualDisplayGuard`) so remote capture continues while the **physical monitor stays dark**.
- As of `v0.1.25`, even if `CGGetActiveDisplayList()` returns 0 displays at session startup, `MacOsCapturer::new()` boots straight into a `1920x1080 @ 60Hz` virtual display instead of falling back to the cyan-bar `SyntheticCapturer`.
- Tapping **Wake Screen** / the **sun icon** (or **Menu → HOST SPECIAL COMMANDS → Wake Display**) runs `wake_macos_display()`, which:
  1. Releases any prior `IOPMAssertionDeclareUserActivity` ID (`LAST_WAKE_ASSERTION_ID`) so repeated wakes never get stale/leaked.
  2. Declares fresh local user activity via IOKit.
  3. Posts a zero-delta HID mouse-move nudge (`CGEventPost`).
  4. Spawns `caffeinate -u -t 10`.
- **Sleep Display** invokes `pmset displaysleepnow` (turns off the monitor while keeping the Mac online).
- **Keep Display Awake** holds an IOKit `PreventUserIdleDisplaySleep` assertion (`KeepAwakeGuard`) for the duration of the session.

## 5. Logs & Hardware MAC Notes
- LaunchAgent logs live at `~/Library/Logs/PocketDesk/pocketdesk-host.{stdout,stderr}.log`. If `stdout.log` grows large over long WebRTC sessions, safely truncate it with `./scripts/view-logs.sh --clear` (or `: > ~/Library/Logs/PocketDesk/pocketdesk-host.stdout.log`).
- If `pd-agent --setup-check` still shows `MAC Addresses: []`, pass your wired Ethernet MAC explicitly for Wake-on-LAN:
  ```bash
  pd-agent --serve --print-qr --mac AA:BB:CC:DD:EE:FF
  ```

## 6. Firewall
If **System Settings → Network → Firewall** is enabled, allow incoming connections for `PocketDesk Host.app` / `pd-agent` so LAN clients and Tailscale peers can reach `47989/TCP` and WebRTC UDP ports.
