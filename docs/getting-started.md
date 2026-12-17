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
| **iOS / iPadOS (\$0)** | `pocketdesk-client-ios-unsigned.ipa` | Sideload with **AltStore**, **SideStore**, or **Sideloadly** using a free Apple ID ([iOS Setup Guide](setup/ios.md)). |
| **Windows Client** | `pocketdesk-client-windows-x86_64.zip` | Extract and launch `pocketdesk_client.exe`. |
| **macOS Client** | `pocketdesk-client-macos.zip` | Extract and open `pocketdesk_client.app`. |
| **Linux Client** | `pocketdesk-client-linux-x86_64.tar.gz` | Extract and run `./pocketdesk_client`. |

---

## Step 3 · Pair Once with QR Code

1. Make sure `pd-agent --serve --print-qr` is running on your PC.
2. Open **PocketDesk** on your phone/client and tap **Pair PC**.
3. Point your camera at the QR code printed in the PC terminal (or tap **Paste JSON** on desktop/simulator setups).
4. Both devices exchange and pin **Ed25519 cryptographic identities**—unpaired devices are rejected even on the same Wi-Fi or tailnet.

---

## Step 4 · Connect Anywhere (Tailscale & Remote Wake-on-LAN)

- **On Home Wi-Fi / LAN:** PocketDesk automatically discovers paired hosts over mDNS (`< 60 ms` glass-to-glass latency target).
- **Away from Home (Tailscale):** Install Tailscale normally on your PC and phone. PocketDesk automatically tries your PC's Tailscale IP / MagicDNS name when off-LAN.
- **Wake a Sleeping Desktop Remotely:** Standard Wake-on-LAN magic packets cannot traverse Tailscale alone. Run an always-on paired device at home (e.g., Raspberry Pi, NAS, or always-on Mac/Linux/Windows box) in proxy mode:
  ```bash
  pd-agent --headless-proxy --port 47989
  ```
  Then open **⋯ → WoL Proxy & Biometrics** on your desktop's card in PocketDesk and select that proxy device. See [Tailscale & Wake-on-LAN](setup/tailscale-wol.md).

---

## Quick Gesture & Controls Guide

- **Trackpad Mode (Default):** 1-finger drag moves cursor · 1-finger tap clicks · 2-finger tap right-clicks · 2-finger drag scrolls · double-tap and hold drags windows.
- **Direct Touch Mode:** Tap anywhere on the stream to jump the cursor directly there. Switch modes anytime in the dock or **Session Menu**.
- **Movable Dock:** Drag the floating dock to snap it to the **top** or **bottom** edge; long-press or swipe the edge to auto-hide/show, or open **Dock Editor** to pin shortcuts & PC apps.
- **Smart Letterbox Panels:** PocketDesk never stretches or crops your desktop aspect ratio—leftover black bars on phones automatically host a trackpad surface, scroll strip, shortcut grid, or zoom slider.
- **Session Menu (`Menu` in HUD pill):** Switch displays, adjust streaming quality (`Auto`, `Ultra 60fps`, `Balanced 30fps`, `Data Saver 15fps`), mute PC audio, dictate text, unlock with Face ID / fingerprint, or send Sleep / Lock / Restart / Shut Down commands.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| Camera error during QR scan | Grant Camera permission in OS Settings, or copy the JSON payload shown by `pd-agent --print-qr` and use **Paste JSON**. |
| Host shows **Offline** on Wi-Fi | Confirm `pd-agent` is running (`pd-agent --setup-check`) and firewall allows TCP `47989` + UDP WebRTC on Private/Tailscale profiles. |
| Cursor moves, clicks fail on macOS | Enable **Accessibility** and **Screen Recording** for `pd-agent` (and your terminal app if launched interactively). |
| Cannot wake desktop over 4G/5G | Enable Wake-on-LAN in BIOS + Ethernet adapter settings, and configure an always-on `--headless-proxy` device on your home LAN. |
