# PocketDesk WoL Proxy (Home Assistant Add-on)

Always-on Wake-on-LAN proxy running directly on your Home Assistant Raspberry Pi (`aarch64`, `armv7`, or `amd64`) with `host_network: true` so it can broadcast LAN UDP magic packets and accept signed Wake requests over Tailscale.

## Configuration

| Option | Default | Description |
|---|---|---|
| `port` | `47989` | TCP port for TLS 1.3 + Ed25519 signaling and signed WoL requests |
| `name` | `HomeAssistant-WoL-Proxy` | Display name shown in PocketDesk |
| `print_qr` | `true` | Print pairing QR, 6-digit Quick Code, and Pairing JSON in the add-on Log tab on startup |

## Pairing Steps

1. Enable **Start on boot** and **Watchdog**, then start the add-on.
2. Open the **Log** tab and copy the **6-digit Quick Code** or **Pairing JSON** (or scan the QR code).
3. In **PocketDesk**, tap **Pair PC** and pair this add-on.
4. Because the Tailscale add-on runs in a separate container, open **`HomeAssistant-WoL-Proxy` → `⋯` → Settings** in PocketDesk and paste your Raspberry Pi's **Tailscale IP (`100.x.y.z`)**.
5. On your target sleeping desktop's card (**`⋯` → Settings → Wake-on-LAN Proxy**), select **`HomeAssistant-WoL-Proxy`**.

Identity keys and paired devices persist in `/data/.pocketdesk/` (`0700` dir / `0600` files in `v0.1.29+`) across restarts and upgrades.

Every `WakeRequest` dispatch, failure, or rejection is logged directly in the **Log** tab (`v0.1.27+`).

Full guide: https://github.com/swansong77/pocketdesk/blob/main/docs/setup/home-assistant.md
