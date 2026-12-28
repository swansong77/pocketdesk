# Home Assistant on Raspberry Pi — Wake-Host Setup

A Raspberry Pi running **Home Assistant OS (HAOS)** is an ideal always-on PocketDesk Wake-on-LAN proxy. Because HAOS has a read-only root OS, deploy it using the built-in **PocketDesk WoL Proxy Add-on** (no SSH or manual `systemd` needed).

---

## Option A (Recommended): PocketDesk WoL Proxy Home Assistant Add-on

Works natively with PocketDesk's **Wake** button, Ed25519 mutual authentication, replay protection, and automatic polling + connect over Tailscale.

### 1. Add the Repository in Home Assistant
1. Open Home Assistant → **Settings → Add-ons → Add-on Store**.
2. Click **`⋮`** (top-right) → **Repositories**.
3. Paste:
   ```text
   https://github.com/swansong77/pocketdesk
   ```
4. Click **Add**, close the dialog, and refresh the Add-on Store page.

### 2. Install & Start the Add-on
1. Find **PocketDesk WoL Proxy** and click **Install**.
   - *Uses prebuilt multi-arch images (`ghcr.io/swansong77/pocketdesk-wol-proxy-{arch}` for `aarch64` / `amd64`), built via `.github/workflows/ha-addon-images.yml` so install takes ~10 seconds with zero compiling on your Raspberry Pi.*
2. Toggle ON:
   - **Start on boot**
   - **Watchdog**
3. Leave default **Configuration** (`port: 47989`, `name: HomeAssistant-WoL-Proxy`, `print_qr: true`).
4. Click **Start**.

> [!NOTE]
> The add-on sets `host_network: true` (required for UDP Wake-on-LAN broadcasts onto your home LAN and sharing the Tailscale interface) and exports `HOME=/data` so `identity.json` and `peers.json` persist across restarts and updates.

### 3. Pair Once with PocketDesk (Zero SSH)
1. Open the add-on's **Log** tab. You will see:
   - **Quick Pair Code (no camera)** (6 digits, valid 5 minutes — restart the add-on to generate a fresh code if expired)
   - **QR Code**
   - **Pairing JSON**
2. Open **PocketDesk** on your phone/laptop → **Pair PC** → scan the QR, enter the 6-digit code with the Pi's LAN IP, or use **Paste JSON**.
3. Because Tailscale runs in its own Home Assistant add-on container, `pd-agent` cannot read the Tailscale CLI directly inside this container:
   - Open the **Tailscale** add-on (or Tailscale admin console) and copy your Raspberry Pi's **`100.x.y.z`** Tailscale IP.
   - In PocketDesk **Home**, tap **`⋯` → Settings** on `HomeAssistant-WoL-Proxy` and paste that IP into **Host Tailscale IP** (plus optional MagicDNS name).
4. On your **sleeping desktop PC's card** in PocketDesk, tap **`⋯` → Settings → Wake-on-LAN Proxy** and select **`HomeAssistant-WoL-Proxy`**.

### 4. Verify It Works Before Leaving Home
- Turn off Wi-Fi on your phone (use 4G/5G with Tailscale enabled).
- Sleep your wired desktop PC.
- Tap **Wake** on the desktop's card in PocketDesk:
  `PocketDesk → Tailscale (47989/TCP) → HA Pi WoL Proxy → UDP broadcast magic packet on home LAN → PC wakes → auto-connect!`

---

## Option B: Home Assistant OS Running in Docker / Debian (Non-HAOS)
If your Raspberry Pi runs standard Raspberry Pi OS / Debian + Home Assistant Container instead of HAOS, use the one-command host script:
```bash
git clone https://github.com/swansong77/pocketdesk.git
cd pocketdesk
./scripts/deploy-wake-proxy.sh --firewall
```
*(Cloning first is recommended on ARM/Raspberry Pi so it compiles `pd-agent` natively for `aarch64`/`armv7`.)*

---

## Option C (Optional Bonus): Native Home Assistant Dashboard Button
If you also want a **Wake PC** button inside your Home Assistant dashboard or automations (completely independent of PocketDesk), add this to `/config/configuration.yaml`:

```yaml
wake_on_lan:

button:
  - platform: wake_on_lan
    mac: "AA:BB:CC:DD:EE:FF"
    name: "Wake Desktop PC"
    host: "192.168.1.42"
    broadcast_address: "192.168.1.255"
```

Reload YAML (or restart Home Assistant). You can trigger that button from HA dashboards, Siri/Google Assistant, or automations—while **Option A** powers PocketDesk's built-in **Wake → Poll → Auto-Connect** button directly.

---

## Checking Server & Client Logs
- **Home Assistant Add-on (UI):** Open **Settings → Add-ons → PocketDesk WoL Proxy → Log**.
- **Home Assistant Terminal:**
  ```bash
  ha addons logs --lines 100 local_pocketdesk_wol_proxy  # or use the slug from 'ha addons list'
  ha supervisor logs --lines 100
  ```
- **Any Linux / macOS / HA host:** Run `./scripts/view-logs.sh` (supports `-f`, `-n 200`, `--errors`, and `--clear` on macOS).
- **PocketDesk Client (all platforms):** Open **Settings → Logs & Diagnostics** (or **Session Menu → View Client Logs & Diagnostics**) to filter (`All` / `Warnings+` / `Errors`) and **Copy** timestamped logs.

## Troubleshooting
| Issue | Fix |
|---|---|
| Pair code expired after 5 minutes | Click **Restart** on the **PocketDesk WoL Proxy** add-on and grab the new code from the **Log** tab. |
| GHCR image pull fails (unauthorized / denied) | Ensure `ghcr.io/swansong77/pocketdesk-wol-proxy-{aarch64,amd64}` package visibility is set to **Public** on GitHub Packages. |
| Unreachable over Tailscale from 4G/5G | Confirm the **Tailscale** add-on is running on Home Assistant, `host_network: true` is active, and you entered the Pi's `100.x.y.z` IP under `HomeAssistant-WoL-Proxy → ⋯ → Settings → Host Tailscale IP`. |
| Magic packets dispatched in log, PC stays asleep | Verify the Log tab shows `WoL dispatched for target=... mac=... bcast=...` (`v0.1.27+`). Make sure the desktop is on **built-in wired Ethernet** (USB Ethernet adapters often ignore WoL in sleep), enable **Wake on PCI-E / Magic Packet** in UEFI/BIOS, disable **ErP Ready (S4+S5)**, and disable **Windows Fast Startup**. |
| Raspberry Pi 3 / low RAM slow compile | Build on another machine or allow swap while the add-on compiles `pd-agent` once; after installation, runtime RAM usage is tiny (~10–20 MB). |
