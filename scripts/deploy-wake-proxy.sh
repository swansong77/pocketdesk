#!/usr/bin/env bash
# PocketDesk Easy Wake-Host (WoL Proxy) Deployment Script for Linux / Raspberry Pi / macOS.
#
# Sets up an always-on device on your home LAN + Tailscale tailnet so you can wake
# sleeping desktops remotely over Tailscale with a single tap.
#
# One-liner usage:
#   curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/deploy-wake-proxy.sh | bash
#
# Examples:
#   ./scripts/deploy-wake-proxy.sh --firewall
#   ./scripts/deploy-wake-proxy.sh --port 47989 --install-dir "$HOME/.local/bin"
#   ./scripts/deploy-wake-proxy.sh --test-wake AA:BB:CC:DD:EE:FF 192.168.1.255
#   ./scripts/deploy-wake-proxy.sh --status
#   ./scripts/deploy-wake-proxy.sh --uninstall
set -euo pipefail

REPO="${POCKETDESK_REPO:-swansong77/pocketdesk}"
PORT=47989
INSTALL_DIR=""
CONFIGURE_FIREWALL=0
SKIP_TAILSCALE=0
NO_QR=0
ACTION="deploy"
TEST_MAC=""
TEST_BROADCAST="255.255.255.255"

info() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '  \033[1;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '  \033[1;33m[!]\033[0m %s\n' "$*"; }
err()  { printf '  \033[1;31m[ERR]\033[0m %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: deploy-wake-proxy.sh [options]

Options:
  --port <PORT>                Signaling/WoL proxy TCP port (default: 47989)
  --install-dir <DIR>          Where to install pd-agent (default: /usr/local/bin or ~/.local/bin)
  --firewall                   Open TCP <PORT> on ufw / firewalld (Linux)
  --skip-tailscale             Skip Tailscale check/installation
  --no-qr                      Do not print a pairing QR after starting the service
  --test-wake <MAC> [BCAST]    Send a direct LAN WoL magic packet now to verify wake works
  --status                     Show proxy service, Tailscale, and port status
  --uninstall                  Stop and remove the WoL proxy boot service
  -h, --help                   Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port) PORT="${2:?missing port}"; shift 2 ;;
    --install-dir) INSTALL_DIR="${2:?missing install dir}"; shift 2 ;;
    --firewall) CONFIGURE_FIREWALL=1; shift ;;
    --skip-tailscale) SKIP_TAILSCALE=1; shift ;;
    --no-qr) NO_QR=1; shift ;;
    --test-wake)
      ACTION="test-wake"
      TEST_MAC="${2:?missing MAC address}"
      if [[ $# -ge 3 && "$3" != --* ]]; then
        TEST_BROADCAST="$3"
        shift 3
      else
        shift 2
      fi
      ;;
    --status) ACTION="status"; shift ;;
    --uninstall) ACTION="uninstall"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

OS_RAW="$(uname -s)"
ARCH_RAW="$(uname -m)"

if [[ -z "$INSTALL_DIR" ]]; then
  if [[ -w /usr/local/bin ]]; then
    INSTALL_DIR="/usr/local/bin"
  elif [[ "$OS_RAW" == "Darwin" ]]; then
    INSTALL_DIR="/usr/local/bin"
  else
    INSTALL_DIR="$HOME/.local/bin"
  fi
fi

BIN_PATH="$INSTALL_DIR/pd-agent"
LINUX_UNIT="/etc/systemd/system/pocketdesk-wol-proxy.service"
MAC_LABEL="dev.pocketdesk.wol-proxy"
MAC_PLIST="$HOME/Library/LaunchAgents/${MAC_LABEL}.plist"
MAC_LOG_DIR="$HOME/Library/Logs/PocketDesk"

send_magic_packet() {
  local mac="$1"
  local bcast="$2"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$mac" "$bcast" <<'PY'
import re, socket, sys
mac = re.sub(r'[:\-.]', '', sys.argv[1])
bcast = sys.argv[2]
if len(mac) != 12:
    sys.exit(f"Invalid MAC address: {sys.argv[1]}")
raw = bytes.fromhex(mac)
pkt = b"\xff" * 6 + raw * 16
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
for target in {bcast, "255.255.255.255"}:
    sock.sendto(pkt, (target, 9))
sock.close()
print(f"Sent 102-byte WoL magic packet for {sys.argv[1]} to {bcast}:9 (and 255.255.255.255:9)")
PY
  elif command -v wakeonlan >/dev/null 2>&1; then
    wakeonlan -i "$bcast" "$mac"
  elif command -v etherwake >/dev/null 2>&1; then
    sudo etherwake "$mac"
  else
    err "Install python3, wakeonlan, or etherwake to run --test-wake."
    exit 1
  fi
}

check_tailscale() {
  if [[ "$SKIP_TAILSCALE" -eq 1 ]]; then
    warn "Skipping Tailscale check (--skip-tailscale)."
    return
  fi
  info "Checking Tailscale..."
  local ts_bin=""
  if command -v tailscale >/dev/null 2>&1; then
    ts_bin="$(command -v tailscale)"
  elif [[ -x "/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]]; then
    ts_bin="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  fi

  if [[ -z "$ts_bin" ]]; then
    warn "Tailscale is not installed."
    if [[ "$OS_RAW" == "Linux" ]]; then
      info "Install Tailscale with: curl -fsSL https://tailscale.com/install.sh | sh && sudo tailscale up"
    else
      info "Install Tailscale from https://tailscale.com/download/mac or 'brew install --cask tailscale'"
    fi
    return
  fi

  ok "Tailscale found: $ts_bin"
  if command -v python3 >/dev/null 2>&1; then
    "$ts_bin" status --json 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    s = d.get("Self", {})
    ips = s.get("TailscaleIPs", [])
    dns = s.get("DNSName", "").rstrip(".")
    state = d.get("BackendState", "Unknown")
    print(f"       State={state} IP={ips[0] if ips else \"none\"} MagicDNS={dns or \"none\"}")
except Exception:
    print("       Run \"tailscale up\" to sign in to your tailnet.")
' || true
  fi
}

install_pd_agent() {
  mkdir -p "$INSTALL_DIR" 2>/dev/null || sudo mkdir -p "$INSTALL_DIR"
  if [[ -x "$BIN_PATH" ]]; then
    local ver
    ver="$("$BIN_PATH" --version 2>/dev/null || echo "unknown")"
    ok "Using existing $BIN_PATH ($ver)"
    return
  fi

  local asset=""
  if [[ "$OS_RAW" == "Darwin" && "$ARCH_RAW" == "arm64" ]]; then
    asset="pocketdesk-host-macos-arm64.tar.gz"
  elif [[ "$OS_RAW" == "Linux" && ( "$ARCH_RAW" == "x86_64" || "$ARCH_RAW" == "amd64" ) ]]; then
    asset="pocketdesk-host-linux-x86_64.tar.gz"
  fi

  if [[ -n "$asset" ]]; then
    info "Downloading prebuilt $asset from GitHub Releases..."
    local tmp
    tmp="$(mktemp -d)"
    if curl -fsSL "https://github.com/$REPO/releases/latest/download/$asset" -o "$tmp/$asset"; then
      tar -xzf "$tmp/$asset" -C "$tmp"
      local extracted
      extracted="$(find "$tmp" -maxdepth 2 -type f -name pd-agent | head -n 1)"
      if [[ -n "$extracted" ]]; then
        if [[ -w "$INSTALL_DIR" ]]; then
          cp "$extracted" "$BIN_PATH" && chmod 755 "$BIN_PATH"
        else
          sudo cp "$extracted" "$BIN_PATH" && sudo chmod 755 "$BIN_PATH"
        fi
        rm -rf "$tmp"
        ok "Installed $BIN_PATH ($("$BIN_PATH" --version 2>/dev/null || echo "pd-agent"))"
        return
      fi
    fi
    rm -rf "$tmp"
    warn "Prebuilt download failed; falling back to source build."
  else
    warn "No prebuilt archive for $OS_RAW/$ARCH_RAW (e.g. Raspberry Pi ARM); building from source."
  fi

  local script_dir repo_root
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  repo_root="$(cd "$script_dir/.." && pwd)"
  if [[ ! -f "$repo_root/host/Cargo.toml" ]]; then
    err "Clone https://github.com/$REPO first to build pd-agent for $OS_RAW/$ARCH_RAW."
    exit 1
  fi
  if ! command -v cargo >/dev/null 2>&1; then
    err "Rust cargo is required to build from source: https://rustup.rs"
    exit 1
  fi
  info "Building pd-agent in release mode..."
  cargo build --release --manifest-path "$repo_root/host/Cargo.toml" -p pd-agent
  if [[ -w "$INSTALL_DIR" ]]; then
    cp "$repo_root/host/target/release/pd-agent" "$BIN_PATH" && chmod 755 "$BIN_PATH"
  else
    sudo cp "$repo_root/host/target/release/pd-agent" "$BIN_PATH" && sudo chmod 755 "$BIN_PATH"
  fi
  ok "Built and installed $BIN_PATH"
}

configure_firewall() {
  if [[ "$CONFIGURE_FIREWALL" -ne 1 || "$OS_RAW" != "Linux" ]]; then
    return
  fi
  if command -v ufw >/dev/null 2>&1; then
    info "Configuring ufw for port $PORT/tcp..."
    sudo ufw allow in on tailscale0 to any port "$PORT" proto tcp || true
    sudo ufw allow "$PORT/tcp" || true
    ok "ufw rule added for $PORT/tcp"
  elif command -v firewall-cmd >/dev/null 2>&1; then
    info "Configuring firewalld for port $PORT/tcp..."
    sudo firewall-cmd --permanent --add-port="${PORT}/tcp" || true
    sudo firewall-cmd --reload || true
    ok "firewalld rule added for $PORT/tcp"
  else
    warn "No ufw/firewalld detected; ensure TCP $PORT is reachable on LAN & Tailscale."
  fi
}

install_service() {
  if [[ "$OS_RAW" == "Linux" ]]; then
    if ! command -v systemctl >/dev/null 2>&1; then
      warn "systemctl not found. Run manually: $BIN_PATH --headless-proxy --port $PORT"
      return
    fi
    local svc_user="${SUDO_USER:-$USER}"
    info "Installing systemd service pocketdesk-wol-proxy.service (user: $svc_user)..."
    sudo tee "$LINUX_UNIT" >/dev/null <<EOF
[Unit]
Description=PocketDesk Headless Tailscale WoL Proxy
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
Type=simple
User=$svc_user
ExecStart=$BIN_PATH --headless-proxy --port $PORT
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    sudo systemctl daemon-reload
    sudo systemctl enable --now pocketdesk-wol-proxy.service
    ok "Enabled and started pocketdesk-wol-proxy.service"
  elif [[ "$OS_RAW" == "Darwin" ]]; then
    mkdir -p "$HOME/Library/LaunchAgents" "$MAC_LOG_DIR"
    info "Installing macOS LaunchAgent $MAC_PLIST..."
    cat > "$MAC_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$MAC_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN_PATH</string>
    <string>--headless-proxy</string>
    <string>--port</string>
    <string>$PORT</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$MAC_LOG_DIR/wol-proxy.stdout.log</string>
  <key>StandardErrorPath</key><string>$MAC_LOG_DIR/wol-proxy.stderr.log</string>
</dict>
</plist>
EOF
    launchctl unload "$MAC_PLIST" >/dev/null 2>&1 || true
    launchctl load -w "$MAC_PLIST"
    ok "Enabled and started LaunchAgent $MAC_LABEL"
  else
    err "Unsupported OS: $OS_RAW (on Windows, run: scripts\\setup-windows.ps1 -Role Proxy)"
    exit 1
  fi
}

show_status() {
  info "PocketDesk WoL Proxy Status ($OS_RAW / $ARCH_RAW)"
  if [[ -x "$BIN_PATH" ]]; then
    ok "Binary: $BIN_PATH ($("$BIN_PATH" --version 2>/dev/null || echo "unknown"))"
  else
    warn "Binary not found at $BIN_PATH"
  fi
  check_tailscale
  if [[ "$OS_RAW" == "Linux" ]] && command -v systemctl >/dev/null 2>&1; then
    systemctl status pocketdesk-wol-proxy.service --no-pager -l 2>&1 | head -n 12 || true
  elif [[ "$OS_RAW" == "Darwin" ]]; then
    if launchctl list 2>/dev/null | grep -q "$MAC_LABEL"; then
      ok "LaunchAgent loaded: $MAC_LABEL"
    else
      warn "LaunchAgent not loaded: $MAC_LABEL"
    fi
  fi
}

uninstall_proxy() {
  info "Removing PocketDesk WoL Proxy service..."
  if [[ "$OS_RAW" == "Linux" ]] && command -v systemctl >/dev/null 2>&1; then
    sudo systemctl disable --now pocketdesk-wol-proxy.service 2>/dev/null || true
    sudo rm -f "$LINUX_UNIT"
    sudo systemctl daemon-reload
    ok "Removed pocketdesk-wol-proxy.service"
  elif [[ "$OS_RAW" == "Darwin" ]]; then
    launchctl unload -w "$MAC_PLIST" 2>/dev/null || true
    rm -f "$MAC_PLIST"
    ok "Removed $MAC_PLIST"
  fi
}

case "$ACTION" in
  test-wake)
    send_magic_packet "$TEST_MAC" "$TEST_BROADCAST"
    exit 0
    ;;
  status)
    show_status
    exit 0
    ;;
  uninstall)
    uninstall_proxy
    exit 0
    ;;
esac

info "Deploying PocketDesk Always-On Wake-on-LAN Proxy ($OS_RAW / $ARCH_RAW)"
check_tailscale
install_pd_agent
configure_firewall
install_service

echo ""
info "Next Steps (Takes 30 Seconds):"
echo "  1. Pair this proxy once with your phone/client:"
echo "       $BIN_PATH --headless-proxy --port $PORT --print-qr"
echo "     (Use the QR code, 6-digit Quick Code, or Paste JSON in PocketDesk.)"
echo "  2. In PocketDesk Home, open your sleeping PC's  ⋯ → Settings  and set:"
echo "       Wake-on-LAN Proxy = this device"
echo "  3. Test waking right now before leaving home:"
echo "       $0 --test-wake AA:BB:CC:DD:EE:FF"
echo ""

if [[ "$NO_QR" -eq 0 && -t 0 && -t 1 ]]; then
  read -r -p "Print a one-time pairing QR code now (note: temporarily binds port $PORT if service isn't stopped)? [y/N] " ans
  if [[ "${ans:-N}" =~ ^[Yy]$ ]]; then
    "$BIN_PATH" --headless-proxy --port "$PORT" --print-qr || warn "Stop the running service briefly if port $PORT is already bound."
  fi
fi
