#!/usr/bin/env bash
set -euo pipefail

# PocketDesk Host Agent installer for macOS & Linux.
# Usage:
#   ./scripts/install-host.sh [--prefix /usr/local/bin] [--proxy-service] [--skip-tests]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_DIR="$ROOT_DIR/host"
PREFIX="/usr/local/bin"
INSTALL_PROXY_SERVICE=0
SKIP_TESTS=0
CARGO_BIN="${CARGO_HOME:-$HOME/.cargo}/bin/cargo"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix)
      PREFIX="$2"
      shift 2
      ;;
    --proxy-service)
      INSTALL_PROXY_SERVICE=1
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    -h|--help)
      sed -n '4,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if ! command -v "$CARGO_BIN" >/dev/null 2>&1; then
  if command -v cargo >/dev/null 2>&1; then
    CARGO_BIN="$(command -v cargo)"
  else
    echo "Error: Rust/Cargo is required. Install via https://rustup.rs and re-run." >&2
    exit 1
  fi
fi

echo "==> PocketDesk Host Installer ($("$CARGO_BIN" --version))"
if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "==> Running workspace tests before install..."
  "$CARGO_BIN" test --manifest-path "$HOST_DIR/Cargo.toml" --workspace
fi

echo "==> Building pd-agent (--release)..."
"$CARGO_BIN" build --manifest-path "$HOST_DIR/Cargo.toml" --release -p pd-agent

BIN_SRC="$HOST_DIR/target/release/pd-agent"
if [[ ! -x "$BIN_SRC" ]]; then
  echo "Error: compiled binary not found at $BIN_SRC" >&2
  exit 1
fi

echo "==> Installing pd-agent into $PREFIX..."
mkdir -p "$PREFIX" 2>/dev/null || true
if [[ -w "$PREFIX" ]]; then
  cp "$BIN_SRC" "$PREFIX/pd-agent"
  chmod +x "$PREFIX/pd-agent"
else
  sudo install -m 0755 "$BIN_SRC" "$PREFIX/pd-agent"
fi

echo "==> Running host setup diagnostics..."
"$PREFIX/pd-agent" --setup-check || true

OS_NAME="$(uname -s)"
if [[ "$OS_NAME" == "Linux" ]]; then
  if [[ ! -w /dev/uinput ]]; then
    echo ""
    echo "[NOTE] /dev/uinput is not writable by $USER. To enable Wayland/X11 virtual input without root:"
    echo "  sudo usermod -aG input $USER"
    echo "  echo 'KERNEL==\"uinput\", MODE=\"0660\", GROUP=\"input\"' | sudo tee /etc/udev/rules.d/99-pocketdesk-uinput.rules"
    echo "  sudo udevadm control --reload-rules && sudo udevadm trigger"
  fi

  if [[ "$INSTALL_PROXY_SERVICE" -eq 1 ]]; then
    UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    mkdir -p "$UNIT_DIR"
    cat > "$UNIT_DIR/pocketdesk-wol-proxy.service" <<EOF
[Unit]
Description=PocketDesk Headless Tailscale WoL Proxy
After=network-online.target

[Service]
ExecStart=$PREFIX/pd-agent --headless-proxy --port 47989
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now pocketdesk-wol-proxy.service
    echo "==> Installed & started user systemd unit: pocketdesk-wol-proxy.service"
  fi
elif [[ "$OS_NAME" == "Darwin" ]]; then
  echo ""
  echo "[NOTE] Grant permissions in System Settings -> Privacy & Security when prompted:"
  echo "  1. Screen & System Audio Recording"
  echo "  2. Accessibility"
  echo "  3. Local Network"
  if [[ "$INSTALL_PROXY_SERVICE" -eq 1 ]]; then
    AGENT_PLIST="$HOME/Library/LaunchAgents/dev.pocketdesk.wol-proxy.plist"
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.pocketdesk.wol-proxy</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PREFIX/pd-agent</string>
    <string>--headless-proxy</string>
    <string>--port</string>
    <string>47989</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict>
</plist>
EOF
    launchctl unload "$AGENT_PLIST" >/dev/null 2>&1 || true
    launchctl load "$AGENT_PLIST"
    echo "==> Installed & loaded LaunchAgent: $AGENT_PLIST"
  fi
fi

echo ""
echo "Installed: $PREFIX/pd-agent"
echo "Quick start: pd-agent --serve --print-qr"
