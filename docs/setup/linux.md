# Linux Host Setup (`X11`, `Wayland` & Headless WoL Proxy)

Linux supports both full interactive desktop hosting and zero-GUI **headless Tailscale WoL proxy** deployments (e.g., Raspberry Pi, home server, NAS container/host).

## 1. Interactive Desktop Requirements
- **Display Server:**
  - **X11:** Enumerates active monitors with `xrandr --current` and falls back to primary dimensions cleanly when running virtual displays.
  - **Wayland:** Detects `WAYLAND_DISPLAY` and integrates with PipeWire / XDG Desktop Portal ScreenCast (`org.freedesktop.portal.ScreenCast`).
- **Input Injection (`pd-input`):**
  - Prefers `/dev/uinput` kernel virtual HID device (works uniformly across both X11 and Wayland compositors without compositor-specific quirks).
  - Falls back to `xdotool` under X11 / XWayland when `/dev/uinput` is unavailable.
- **Hardware Video Probes (`pd-encode`):** Detects DRM/VAAPI render nodes (`/dev/dri/renderD128`) and NVIDIA device nodes (`/dev/nvidia0`), automatically falling back to bundled OpenH264 software encoding.

### Granting `/dev/uinput` Without Running as Root
```bash
sudo usermod -aG input $USER
# Persistent udev rule if needed:
echo 'KERNEL=="uinput", MODE="0660", GROUP="input"' | sudo tee /etc/udev/rules.d/99-pocketdesk-uinput.rules
sudo udevadm control --reload-rules && sudo udevadm trigger
```
Log out and back in, then verify:
```bash
cd host
cargo run --release -p pd-agent -- --setup-check --serve --print-qr
```

## 2. Firewall (`ufw` / `firewalld`)
Allow `47989/TCP` and WebRTC UDP on your LAN / Tailscale `tailscale0` interfaces:
```bash
sudo ufw allow in on tailscale0 to any port 47989 proto tcp
sudo ufw allow in on eth0 to any port 47989 proto tcp
```

## 3. Always-On Headless WoL Proxy (Raspberry Pi / Mini PC)
A dedicated Linux box on your home Ethernet LAN + Tailscale tailnet can wake sleeping Windows/Linux desktops while you are away from home without running any desktop environment (`DISPLAY` not required):

```bash
cargo build --release -p pd-agent
./target/release/pd-agent --headless-proxy --port 47989 --print-qr
```
Pair the proxy once by scanning its QR code in the PocketDesk client, then choose it in **Client Settings → WoL Proxy** for your wired desktops. Recommended `systemd` service unit:
```ini
[Unit]
Description=PocketDesk Headless Tailscale WoL Proxy
After=network-online.target tailscaled.service

[Service]
ExecStart=/usr/local/bin/pd-agent --headless-proxy --port 47989
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
```
