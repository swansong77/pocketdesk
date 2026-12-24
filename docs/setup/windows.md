# Windows Host Setup (`Windows 10 / Windows 11`)

Windows is the primary workstation host target for PocketDesk.

## 1. Prerequisites
- **OS:** Windows 10 (`1903+`) or Windows 11 (`x64` or `ARM64`).
- **GPU Drivers:** Up-to-date NVIDIA (`NVENC`), Intel (`QuickSync`), or AMD (`AMF`) drivers. Media Foundation queries hardware H.264 transforms first (`pd-encode/src/windows_mf.rs`) and falls back automatically to OpenH264 software encoding if none are available.
- **Rust Build Tools:** `rustup` + Visual Studio C++ Build Tools (Desktop development with C++), or download prebuilt `pd-agent.exe`.

## 2. Build & Guided Setup Check
```powershell
cd host
cargo test --workspace
cargo build --release -p pd-agent
.\target\release\pd-agent.exe --setup-check --print-qr
```

## 3. Running Modes

| Mode | Command | When to Use |
|---|---|---|
| **Interactive Console** | `pd-agent.exe --serve --print-qr` | Quick CLI start, terminal QR pairing, stdout diagnostics |
| **System Tray App** | `pd-agent.exe --tray` | Daily desktop use with **`PocketDesk Host v<version>`** tooltip/menu header, setup check & QR launch |
| **Headless WoL Proxy** | `.\scripts\setup-windows.ps1 -Role Proxy` | Always-on proxy to wake other sleeping LAN desktops over Tailscale |
| **Windows Service** | `pd-agent.exe --install-service` (Admin), then `sc start PocketDeskAgent` | Needed to receive input at the **Windows Lock Screen**, Ctrl+Alt+Del Secure Attention Sequence, and **UAC elevation prompts** |

> [!NOTE]
> Under Windows Session 0 isolation, an interactive tray process cannot inject keystrokes into elevated UAC dialogs or the Winlogon lock screen, whereas the `--service` helper bridges Session 0 cleanly. Always stop or uninstall (`--uninstall-service`) if no longer needed.

## 4. Windows Defender Firewall Rules
Allow inbound traffic on **Private** and **Tailscale** network profiles (do **not** expose on Public untrusted Wi-Fi):
- `47989/TCP` — TLS 1.3 + Ed25519 signaling, pairing, health pings, and WoL proxy listener.
- **Ephemeral UDP (`pd-agent.exe`)** — Direct WebRTC ICE/SRTP peer-to-peer media & DataChannels.

Example elevated PowerShell rules:
```powershell
New-NetFirewallRule -DisplayName "PocketDesk Signaling (TCP 47989)" -Direction Inbound -Protocol TCP -LocalPort 47989 -Action Allow -Profile Private
New-NetFirewallRule -DisplayName "PocketDesk Agent Media (UDP)" -Direction Inbound -Program "C:\Program Files\PocketDesk\pd-agent.exe" -Protocol UDP -Action Allow -Profile Private
```

## 5. Wake-on-LAN Checklist (Wired Desktop)
1. Enable **Wake on PCI-E / Power On By PCI-E** in UEFI/BIOS and disable **ErP Ready (S4+S5)** if it cuts standby NIC power.
2. Open **Device Manager → Network Adapters → <Ethernet NIC> → Properties**:
   - **Advanced:** Enable *Wake on Magic Packet* and *Shutdown Wake-On-Lan*.
   - **Power Management:** Check *"Allow this device to wake the computer"* and *"Only allow a magic packet to wake the computer"*.
3. Disable Windows **Fast Startup** (*Control Panel → Power Options → Choose what power buttons do*) if WoL fails after a normal Shutdown (hiberboot S4 quirks prevent some Realtek/Intel NICs from listening cleanly).
