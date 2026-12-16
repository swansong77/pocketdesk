# Tailscale & Wake-on-LAN Setup

PocketDesk connects directly over your home LAN when local and seamlessly falls back to your **Tailscale tailnet** when away—without running vendor relays, coordination servers, or modifying Tailscale itself.

## 1. Tailscale Setup (Automated One-Stop or Manual)
1. **One-Stop Automated Setup:** Run our platform setup tool to install/verify Tailscale, ensure CLI `tailscale` is in `PATH`, sign in (`tailscale up`), and check your tailnet IP & MagicDNS alongside PocketDesk:
   - **macOS / Linux:** `./scripts/setup.sh` (or `--doctor` to verify anytime)
   - **Windows (PowerShell):** `.\scripts\setup-windows.ps1` (or `-Role Doctor`)
2. **Manual:** Install the official Tailscale app on every Windows/macOS/Linux host, phone, tablet, and optional WoL proxy, and sign into the same tailnet.
3. **Optional Tailscale CLI Discovery:** On desktop OSes (macOS/Windows/Linux), `pocketdesk_client` and `pd-agent` automatically query `tailscale status --json` so peers appear with their `100.x.y.z` tailnet IPs and MagicDNS names (`host.tailnet.ts.net`).
4. **Mobile Compatibility:** Because mobile OS sandboxes do not let third-party apps invoke the local Tailscale binary, `pd-agent` embeds its Tailscale IP + MagicDNS name inside the one-time QR pairing payload. Paired phones try LAN first (`<1s`), then immediately dial Tailscale directly over the OS WireGuard tunnel.
5. **Tailscale ACLs:** Default allow-all personal tailnets work immediately. If you customize ACLs, permit TCP `47989` and UDP between your personal client devices and hosts.

## 2. Direct LAN Wake-on-LAN vs. Remote Tailscale WoL Proxy

| Where You Are | Why Standard WoL Works/Fails | How PocketDesk Solves It |
|---|---|---|
| **On Home LAN (Wi-Fi)** | Subnet UDP broadcast (`255.255.255.255:9` / `192.168.x.255:9`) reaches the wired Ethernet NIC directly | Client sends a 102-byte magic packet directly to the host's pinned MAC address(es) |
| **Away on LTE / Coffee Shop Wi-Fi (Tailscale)** | Tailscale L3 point-to-point WireGuard tunnels **drop Ethernet L2/broadcast magic packets** | Client sends an Ed25519-signed `WakeRequest` (`PD-WOL-V1`) over TLS 1.3 (`47989/TCP`) to an always-on **paired WoL Proxy** on the home LAN, which verifies the signature & replay nonce and broadcasts the UDP magic packet locally |

## 3. Setting Up & Selecting a WoL Proxy
1. Pick any always-on wired device on both your home LAN and Tailscale tailnet (Raspberry Pi, NAS, Linux server, or secondary Mac/PC):
   - Dedicated headless box: `pd-agent --headless-proxy --port 47989 --print-qr`
   - Normal always-on host: regular `pd-agent --serve` automatically supports WoL proxy requests from paired peers too.
2. Pair that proxy device in PocketDesk (scan its QR code).
3. On your target desktop's card in PocketDesk **Home → `⋯` → Settings / WoL Proxy**, select that proxy device.
4. Tapping **Wake** transitions the host card cleanly through `Asleep/Offline → Waking…` while polling health (`HealthPing`/`HealthPong` over TLS) every ~1.5 seconds until `pd-agent` comes online, then optionally auto-connects.
