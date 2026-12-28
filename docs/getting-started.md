# Getting Started with PocketDesk

Control your own Windows, macOS, and Linux PCs from your phone, tablet, or another computer—**directly over your home LAN or your private Tailscale tailnet**, with **zero cloud accounts, relays, or subscriptions**.

---

## What You Need (2 Minutes)

1. **A PC you want to control** running the lightweight `pd-agent` host.
2. **A phone, tablet, or laptop** running the PocketDesk client app.
3. Both devices either on the **same Wi-Fi / LAN**, or signed into **your own Tailscale account**.

---

## Step 1 · One-Stop Setup (Host, Client & Tailscale)

Run the one-stop setup script on each PC—it automatically installs/verifies **Tailscale**, installs **PocketDesk Host (`pd-agent`)** and/or **Desktop Client**, configures firewall & input permissions, and runs a health check:

### Windows 10 / 11 (PowerShell)
```powershell
irm https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup-windows.ps1 | iex
```
Start the host and display your pairing QR code:
```powershell
pd-agent --setup-check --serve --print-qr
```
- **Daily background & reboot auto-start:** `pd-agent --tray` (toggle **Start Automatically on Restart** right from the tray menu), `pd-agent --enable-autostart`, or `pd-agent --install-service` (run as Admin to control UAC & lock screen and start before login).
- **Firewall & Tailscale:** `setup-windows.ps1` offers to install official Tailscale via `winget`, check `tailscale status --json`, and open `47989/TCP` in Windows Firewall.
- Full details: [Windows Host Setup](setup/windows.md)

### macOS (Apple Silicon & Intel)
```bash
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash
```
Or specify a custom install directory (for example an external drive or user folder without `sudo`), plus `--role host`, `--role client`, `--role both`, `--role proxy --service`, or `--doctor`:
```bash
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash -s -- --role both --install-dir /Volumes/SamsungT7/Applications/PocketDesk --yes
pd-agent --setup-check --serve --print-qr
```
- `setup.sh` ensures Tailscale is installed/linked (`tailscale` CLI in `PATH`), checks sign-in (`tailscale up`), and can install `/Applications/PocketDesk.app` cleanly.
- Grant **Screen Recording**, **Accessibility**, and **Local Network** permissions in **System Settings → Privacy & Security** when prompted.
- Full details: [macOS Host Setup](setup/macos.md)

### Linux (Desktop or Headless)
```bash
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash -s -- --role both --firewall
pd-agent --setup-check --serve --print-qr
```
- `setup.sh` checks/installs Tailscale (`tailscaled`), sets up `/dev/uinput` (`input` group + udev rule), opens `47989/tcp` on `ufw`/`firewalld`, and installs the desktop client launcher.
- `setup.sh` configures host auto-start on reboot by default (`LaunchAgent` on macOS, `systemd --user` + `loginctl enable-linger` on Linux; pass `--no-autostart` to opt out, or toggle **Start Automatically on Restart** from the Menu Bar / Dock).
- Full details: [Linux Host Setup](setup/linux.md)

---

## Step 2 · Install the PocketDesk Client

Download the latest release binaries from **[GitHub Releases](https://github.com/swansong77/pocketdesk/releases/latest)**:

| Platform | Package | Install Method |
|---|---|---|
| **Android** | `pocketdesk-client-android.apk` | Open the APK on your phone/tablet and allow installs from your browser/files app. |
| **iOS / iPadOS (\$0)** | `pocketdesk-client-ios-unsigned.ipa` | Sideload with **AltStore Classic** (`scripts/deploy-altstore.sh`, zero VPN conflict with Tailscale) or **SideStore `0.7.0-alpha` + WireGuard** (`scripts/deploy-sidestore.sh`) ([iOS Setup Guide](setup/ios.md)). |
| **Windows Client** | `pocketdesk-client-windows-x86_64.zip` | Extract and launch `pocketdesk_client.exe`. |
| **macOS Client** | `pocketdesk-client-macos.zip` | Extract and open **`PocketDesk.app`** (macOS 12.0+ Monterey–current, Intel & Apple Silicon). If downloaded via Safari, run `xattr -dr com.apple.quarantine /Applications/PocketDesk.app` (or right-click → **Open**). |
| **Linux Client** | `pocketdesk-client-linux-x86_64.tar.gz` | Extract and run `./pocketdesk_client`. |

---

## Step 3 · Pair Once (QR Code, 6-Digit Quick Code, or JSON)

1. Make sure `pd-agent --serve --print-qr` (or **PocketDesk Host** tray/menu bar) is running on your PC.
2. Open **PocketDesk** on your phone/client and tap **Pair PC**.
3. Choose the easiest pairing method:
   - **Camera QR Scan:** Point your camera at the QR code shown by the host.
   - **Zero-Camera 6-Digit Quick Code:** Enter the host IP/hostname and the 6-digit code printed by the host menu bar/tray or terminal.
   - **Paste JSON:** Copy the pairing JSON payload on desktop/simulator setups.
4. Both devices exchange and pin **Ed25519 cryptographic identities**—unpaired devices are rejected even on the same Wi-Fi or tailnet.

---

## Step 4 · Connect Anywhere & Wake Hosts Easily

- **On Home Wi-Fi / LAN:** PocketDesk automatically discovers paired hosts over mDNS (`< 60 ms` glass-to-glass latency target).
- **Away from Home (Tailscale):** Install Tailscale normally on your PC and phone. PocketDesk probes LAN and Tailscale concurrently and falls back automatically when off-LAN.
- **Easy Wake-Host Deployment (Away from Home):** Standard Wake-on-LAN magic packets cannot traverse Tailscale alone. Deploy an always-on paired **WoL Proxy** on a Raspberry Pi, Linux mini PC, NAS, or always-on Mac in one command:
  ```bash
  curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/deploy-wake-proxy.sh | bash -s -- --firewall
  ```
  (On Windows: `.\scripts\setup-windows.ps1 -Role Proxy`. On **Home Assistant OS / Raspberry Pi**: install the **PocketDesk WoL Proxy** add-on — see [Home Assistant Setup](setup/home-assistant.md).) Pair the proxy once, then open **⋯ → Settings → Wake-on-LAN Proxy** on your desktop's card in PocketDesk. See [Tailscale & Easy Wake-Host Deployment](setup/tailscale-wol.md).
- **Wake a Dark/Locked Screen (Host Already Online):** Tap the **sun icon** in the top session pill, the **Wake Screen** banner on virtual displays, or **Menu → HOST SPECIAL COMMANDS** (`Wake Display`, `Sleep Display`, `Keep Display Awake`).

---

## Quick Gesture & Controls Guide

- **Trackpad Mode (Default):** 1-finger drag moves cursor · 1-finger tap clicks · 2-finger tap right-clicks · 2-finger drag scrolls · double-tap and hold drags windows.
- **Direct Touch Mode:** Tap anywhere on the stream to jump the cursor directly there. Switch modes anytime in the dock or **Session Menu**.
- **Movable Dock:** Drag the floating dock to snap it to the **top** or **bottom** edge; long-press or swipe the edge to auto-hide/show, or open **Dock Editor** to pin shortcuts & PC apps.
- **Smart Letterbox Panels:** PocketDesk never stretches or crops your desktop aspect ratio—leftover black bars on phones automatically host a trackpad surface, scroll strip, shortcut grid, or zoom slider.
- **Session Menu (`Menu` in HUD pill):** Switch displays, adjust streaming quality (`Auto`, `Ultra 60fps`, `Balanced 30fps`, `Data Saver 15fps`), mute PC audio, dictate text, unlock with Face ID / fingerprint, or send Sleep / Lock / Restart / Shut Down commands.

---

## Troubleshooting

**Checking Logs Anytime:**
- **Client (Android / iOS / macOS / Windows / Linux):** Open **Settings → Logs & Diagnostics** (or **Session Menu → View Client Logs & Diagnostics**) to filter and copy live logs.
- **Host / Server:** Run `./scripts/view-logs.sh` (`-f` to follow, `--errors` for warnings/errors, `--clear` to truncate oversized macOS logs), check the **Home Assistant Add-on Log tab**, or use `journalctl -u pocketdesk-wol-proxy.service` (Linux) / `~/Library/Logs/PocketDesk/` (macOS).

| Symptom | Fix |
|---|---|
| Camera error during QR scan | Grant Camera permission in OS Settings, or use **6-Digit Quick Code** / **Paste JSON**. |
| Host shows **Offline** on Wi-Fi | Confirm `pd-agent` is running (`pd-agent --setup-check`) and firewall allows TCP `47989` + UDP WebRTC on Private/Tailscale profiles. |
| macOS Gatekeeper *"Apple cannot check it for malicious software"* | Run `xattr -dr com.apple.quarantine /Applications/PocketDesk.app` (or right-click → **Open**). |
| macOS Monterey (12.x) Intel opens with no window | Use **`v0.1.26+`** (sets `FLTEnableImpeller = false` for Skia rendering and packages directly as `PocketDesk.app`). |
| Cyan scanning bar appears instead of desktop | Host fell back to `SyntheticCapturer` because Screen Recording permission is missing/stale after upgrade, or run `v0.1.25+` if the monitor was fully off at startup. |
| Display wake works once then stops | Update the host to **`v0.1.25+`** (releases prior IOKit wake assertions, sends a HID nudge, and keeps `CGVirtualDisplay` alive until the monitor returns). |
| Checking host/client version mismatch | Run `pd-agent --version` / `--setup-check`, check the Host menu bar/tray header, or view **Client / Host version** on Home PC cards, Session Menu, and Stats HUD (`v0.1.23+`). |
| iOS `"Unable to install Runner — its integrity could not be verified"` | Update to **`v0.1.29+`** (cleaned unsigned IPA permissions & signatures) and install via **AltStore Classic** (`Option` + Sideload `.ipa` or `+` inside AltStore) rather than opening the `.ipa` directly in Files/Safari. |
| Mouse wheel zooms instead of scrolling host window | Update the client to **`v0.1.28+`** (`scaleEnabled` only turns on for 2-finger touch pinch). |
| Verify release download integrity (`v0.1.29+`) | Download `SHA256SUMS.txt` from the release and run `shasum -a 256 -c SHA256SUMS.txt --ignore-missing` (macOS/Linux) or `Get-FileHash` (Windows). |
| Cursor moves, clicks fail on macOS | Enable **Accessibility** and **Screen Recording** for `PocketDesk Host.app` (and your terminal app if launched interactively). |
| Cannot wake desktop over 4G/5G | Enable Wake-on-LAN in BIOS + Ethernet adapter settings, and deploy an always-on WoL proxy using [`scripts/deploy-wake-proxy.sh`](../scripts/deploy-wake-proxy.sh). |
