# Tailscale & Easy Wake-Host Deployment

PocketDesk connects directly over your home LAN when local and seamlessly falls back to your **Tailscale tailnet** when away—without running vendor relays, coordination servers, or modifying Tailscale itself.

## 1. Choose the Right Wake Method

| Scenario | Host State | Wake Method |
|---|---|---|
| **Home Wi-Fi / LAN** | Asleep or Powered Off (wired Ethernet) | **Direct LAN WoL** — client sends a 102-byte UDP magic packet directly to the host's pinned MAC address(es). |
| **Away from Home (4G/5G / Tailscale)** | Asleep or Powered Off (wired Ethernet) | **Always-On WoL Proxy** — client sends an Ed25519-signed `WakeRequest` (`PD-WOL-V1`) over TLS 1.3 (`47989/TCP`) to a paired home proxy (`--headless-proxy`), which broadcasts the magic packet locally. |
| **Already Online, Screen Off / Locked** | Host running, monitor dark | **In-Session Wake Display** — tap the **sun icon**, the **Wake Screen** banner on virtual displays, or **Menu → HOST SPECIAL COMMANDS → Wake Display** (`WakeDisplay`). |

## 2. One-Command Easy Wake-Host Deployment

Pick any always-on wired device on both your home LAN and Tailscale tailnet (Raspberry Pi, Linux mini PC/NAS, always-on Mac, or secondary Windows PC):

### Linux / Raspberry Pi / macOS (`scripts/deploy-wake-proxy.sh`)
```bash
curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/deploy-wake-proxy.sh | bash -s -- --firewall
```
What it does automatically:
- Checks Tailscale status and prints your proxy's `100.x.y.z` IP and MagicDNS name.
- Installs prebuilt `pd-agent` (or builds from source on ARM/Raspberry Pi when cloned locally).
- Opens `47989/tcp` on `ufw` / `firewalld` when `--firewall` is passed.
- Creates and starts an auto-boot service (`pocketdesk-wol-proxy.service` on Linux `systemd`, or `dev.pocketdesk.wol-proxy` `LaunchAgent` on macOS).

Useful flags:
```bash
# Check proxy service, binary version, and Tailscale status
./scripts/deploy-wake-proxy.sh --status

# Test waking your desktop right now (before leaving home!)
./scripts/deploy-wake-proxy.sh --test-wake AA:BB:CC:DD:EE:FF 192.168.1.255

# Custom port or install directory
./scripts/deploy-wake-proxy.sh --port 47989 --install-dir "$HOME/.local/bin"

# Stop and remove the boot service
./scripts/deploy-wake-proxy.sh --uninstall
```

### Windows Always-On Proxy (`scripts/setup-windows.ps1`)
```powershell
.\scripts\setup-windows.ps1 -Role Proxy -ConfigureFirewall
```

### Home Assistant on Raspberry Pi (Native HAOS Add-on)
Add `https://github.com/swansong77/pocketdesk` in **Settings → Add-ons → Add-on Store → ⋮ → Repositories** and install **PocketDesk WoL Proxy** (`ha-addon-wol-proxy/`). See the full step-by-step guide: **[Home Assistant (Raspberry Pi) Setup](home-assistant.md)**.

*(Any normal always-on host running `pd-agent --serve` or `--tray` also handles signed `WakeRequest` proxy calls from paired peers automatically—you don't need a second binary if another PC at home stays on 24/7.)*

## 3. Pair & Wire the Proxy in PocketDesk (30 Seconds)
1. Generate a pairing code on the proxy (note: stop the background service briefly if port `47989` is already bound):
   ```bash
   pd-agent --headless-proxy --port 47989 --print-qr
   ```
2. Open **PocketDesk → Pair PC** and scan the QR code (or use the **6-digit Quick Code** / **Paste JSON**).
3. On your target desktop's card in PocketDesk **Home → `⋯` → Settings → Wake-on-LAN Proxy**, select the proxy device and verify its MAC address is recorded.
4. Tapping **Wake** transitions the host card through `Asleep/Offline → Waking…`, polling `HealthPing`/`HealthPong` over TLS every ~1.5 seconds until `pd-agent` comes online, then auto-connects.

## 4. Tailscale Setup Notes
1. **One-Stop Automated Setup:** Install/verify Tailscale alongside PocketDesk with `./scripts/setup.sh` (macOS/Linux) or `.\scripts\setup-windows.ps1` (Windows).
2. **Optional Tailscale CLI Discovery:** Desktop clients and `pd-agent` automatically query `tailscale status --json` to list `100.x.y.z` tailnet IPs and MagicDNS names (`host.tailnet.ts.net`).
3. **Mobile Compatibility:** Because mobile sandboxes cannot execute the local Tailscale binary, `pd-agent` embeds its Tailscale IP + MagicDNS name inside the pairing QR/`PairInfoResponse`. Android/iOS probe LAN and Tailscale concurrently and dial over the OS WireGuard VPN tunnel.
4. **Tailscale ACLs:** Default personal tailnets work out of the box. Custom ACLs should permit TCP `47989` and UDP between your personal devices.

## 5. Wake-on-LAN Troubleshooting Checklist
- **Multi-MAC & dual-broadcast behavior (`v0.1.27+`):** PocketDesk sends magic packets for **every** recorded MAC address and broadcasts to both `<subnet_broadcast>:9` (e.g., `192.168.1.255`) and `255.255.255.255:9`, logging every `WakeRequest` dispatch/rejection in `pd-signaling`.
- **USB Ethernet adapters:** Many USB/Thunderbolt Ethernet dongles ignore Wake-on-LAN packets in macOS/Windows deep sleep. Use **built-in wired Ethernet** whenever available.
- **Desktop never wakes even with `--test-wake`:** Verify wired Ethernet (Wi-Fi WoL rarely works from sleep/shutdown), enable **Wake on PCI-E / Magic Packet** in UEFI/BIOS, disable **ErP Ready (S4+S5)**, and disable **Windows Fast Startup**.
- **Mac host shows `MAC Addresses: []`:** Update to `v0.1.17+` (reads hardware MACs via `networksetup`) or pass `--mac AA:BB:CC:DD:EE:FF` explicitly.
- **Host is online, just dark/locked:** Use the in-session **sun icon** / **Wake Screen** button (`v0.1.22+` / repeated-wake fix in `v0.1.25+`). See [macOS Setup](macos.md#4-dark-screen-external-monitor-capture--display-wake-v0121v0125).
