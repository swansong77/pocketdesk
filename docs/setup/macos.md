# macOS Host Setup (`Apple Silicon & Intel`)

macOS 13+ hosts stream using **CoreGraphics / ScreenCaptureKit** (`pd-capture`), hardware-accelerated **VideoToolbox H.264** (`pd-encode`), **CGEvent** (`pd-input`), and CoreAudio (`pd-system`).

## 1. Prerequisites
- **OS:** macOS 13 (Ventura) or newer (`arm64` Apple Silicon or `x86_64`).
- **Xcode Command Line Tools:** `xcode-select --install` (for building host from source).

## 2. Build & Guided Setup Check
```bash
cd host
cargo test --workspace
cargo run --release -p pd-agent -- --setup-check --serve --print-qr
```

`pd-agent --setup-check` probes live permissions at startup (`CGPreflightScreenCaptureAccess()` and `AXIsProcessTrusted()`) and prints `[OK]` or `[ACTION NEEDED]` without crashing if permissions have not yet been toggled.

## 3. Required Privacy & Security Permissions
> [!IMPORTANT]
> **Why you may not see `pd-agent` in System Settings:**
> macOS **Screen Recording** and **Accessibility** list `.app` bundles rather than bare CLI binaries.
> - When launching `pd-agent` directly in a terminal, grant both permissions to your **terminal app** (`Terminal.app`, `iTerm.app`, etc.).
> - When installed via `scripts/setup.sh` or `scripts/install-host.sh`, PocketDesk also creates **`/Applications/PocketDesk Host.app`** so you can select **`PocketDesk Host`** directly with the **`+`** button in System Settings.
> - Run `pd-agent --request-permissions` to trigger the native macOS permission prompts automatically.

Grant access in **System Settings → Privacy & Security**:
1. **Screen & System Audio Recording:** Allows live desktop frame capture (`CGDisplayCreateImage`).
2. **Accessibility:** Allows mouse movement, scroll, keyboard shortcuts, and Unicode typing via `CGEventPost`.
3. **Local Network:** Allows mDNS `_pocketdesk._tcp.local.` advertisement and access to unredacted LAN MAC addresses.

After toggling permissions ON, quit and relaunch your terminal (or restart `PocketDesk Host`).

> [!NOTE]
> Ad-hoc / unsigned command-line binaries on recent macOS releases may have Ethernet MAC addresses reported as `02:00:00:00:00:00` by `ifconfig`. `pd-system` automatically filters redacted MACs; if you want WoL over LAN on a wired Mac, pass your real hardware MAC explicitly:
> ```bash
> pd-agent --serve --print-qr --mac AA:BB:CC:DD:EE:FF
> ```

## 4. Firewall
If **System Settings → Network → Firewall** is enabled, allow incoming connections for `pd-agent` so LAN clients and Tailscale peers can reach `47989/TCP` and WebRTC UDP ports.
