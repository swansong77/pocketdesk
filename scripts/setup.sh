#!/usr/bin/env bash
set -euo pipefail

# PocketDesk One-Stop Setup Tool (macOS & Linux)
# Installs and verifies Tailscale, PocketDesk Host (pd-agent), and/or PocketDesk Client.
#
# Usage:
#   ./scripts/setup.sh [options]
#   curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup.sh | bash -s -- [options]
#
# Options:
#   --role <host|client|both|proxy|doctor>  Component(s) to set up (interactive if TTY & omitted)
#   --with-tailscale                        Install & sign into official Tailscale (default)
#   --no-tailscale                          Skip Tailscale setup (LAN-only)
#   --firewall                              Configure local firewall rule for 47989/TCP (Linux ufw/firewalld)
#   --autostart                             Enable auto-start on boot/restart (default for host/both/proxy)
#   --no-autostart                          Skip configuring automatic startup after reboot
#   --service                               Alias for --autostart (also used for headless WoL proxy service)
#   --android                               Download Android APK (and adb install if device connected)
#   --ios                                   Download unsigned iOS IPA for AltStore / Sideloadly
#   --from-source                           Build binaries from source instead of GitHub Releases
#   --start                                 Launch `pd-agent --setup-check --serve --print-qr` after install
#   --doctor                                Alias for `--role doctor` (verify Tailscale, host, client, perms)
#   --install-dir <dir>                     Custom base directory for binaries, apps/client & source (e.g. external SSD)
#   --prefix <dir>                          Host binary install directory (default: /usr/local/bin or <install-dir>/bin)
#   --apps-dir <dir>                        App/client install directory (default: /Applications or ~/.local/opt)
#   -y, --yes                               Accept defaults without interactive prompts
#   -h, --help                              Show this help text

REPO="swansong77/pocketdesk"
BRANCH="main"
ROLE=""
WITH_TAILSCALE=1
CONFIGURE_FIREWALL=0
INSTALL_SERVICE=0
AUTOSTART=""
GET_ANDROID=0
GET_IOS=0
FROM_SOURCE=0
START_HOST=0
AUTO_YES=0
INSTALL_DIR="${POCKETDESK_INSTALL_DIR:-}"
PREFIX="${POCKETDESK_PREFIX:-}"
APPS_DIR="${POCKETDESK_APPS_DIR:-}"
SRC_DIR="${POCKETDESK_DIR:-}"
DOWNLOADS_DIR="${POCKETDESK_DOWNLOADS:-$HOME/Downloads}"
CONFIG_PATHS_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/pocketdesk/install-paths"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --role)
      ROLE="${2:-}"
      shift 2
      ;;
    --host)            ROLE="host"; shift ;;
    --client)          ROLE="client"; shift ;;
    --both)            ROLE="both"; shift ;;
    --proxy)           ROLE="proxy"; INSTALL_SERVICE=1; shift ;;
    --doctor)          ROLE="doctor"; shift ;;
    --with-tailscale)  WITH_TAILSCALE=1; shift ;;
    --no-tailscale)    WITH_TAILSCALE=0; shift ;;
    --firewall)        CONFIGURE_FIREWALL=1; shift ;;
    --autostart)       AUTOSTART=1; INSTALL_SERVICE=1; shift ;;
    --no-autostart)    AUTOSTART=0; INSTALL_SERVICE=0; shift ;;
    --service)         INSTALL_SERVICE=1; AUTOSTART=1; shift ;;
    --android)         GET_ANDROID=1; shift ;;
    --ios)             GET_IOS=1; shift ;;
    --from-source)     FROM_SOURCE=1; shift ;;
    --start)           START_HOST=1; shift ;;
    --install-dir)     INSTALL_DIR="${2:-}"; shift 2 ;;
    --prefix)          PREFIX="${2:-}"; shift 2 ;;
    --apps-dir)        APPS_DIR="${2:-}"; shift 2 ;;
    -y|--yes)          AUTO_YES=1; shift ;;
    -h|--help)
      sed -n '4,27p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//' || true
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

OS_RAW="$(uname -s)"
ARCH_RAW="$(uname -m)"

log()  { printf "\033[1;36m==>\033[0m %s\n" "$*"; }
ok()   { printf "  \033[1;32m[OK]\033[0m %s\n" "$*"; }
warn() { printf "  \033[1;33m[!]\033[0m  %s\n" "$*"; }
fail() { printf "  \033[1;31m[X]\033[0m  %s\n" "$*" >&2; }

confirm() {
  local prompt="$1"
  if [[ "$AUTO_YES" -eq 1 || ! -t 0 ]]; then
    return 0
  fi
  read -r -p "$prompt [Y/n]: " ans
  [[ -z "$ans" || "$ans" =~ ^[Yy]$ ]]
}

choose_role_interactive() {
  if [[ -n "$ROLE" ]]; then
    return
  fi
  if [[ ! -t 0 || "$AUTO_YES" -eq 1 ]]; then
    ROLE="host"
    return
  fi
  echo ""
  echo "PocketDesk One-Stop Setup ($OS_RAW / $ARCH_RAW)"
  echo "  1) Host PC        (share this computer + Tailscale + QR pairing)"
  echo "  2) Desktop Client (control other PCs + Tailscale)"
  echo "  3) Host + Client  (full two-way PC-to-PC + Tailscale)"
  echo "  4) WoL Proxy Node (always-on headless Tailscale Wake-on-LAN proxy)"
  echo "  5) Doctor Check   (verify Tailscale, host, client, firewall & permissions)"
  echo ""
  read -r -p "Select option [1-5, default 1]: " choice
  case "${choice:-1}" in
    1) ROLE="host" ;;
    2) ROLE="client" ;;
    3) ROLE="both" ;;
    4) ROLE="proxy"; INSTALL_SERVICE=1 ;;
    5) ROLE="doctor" ;;
    *) echo "Invalid selection: $choice" >&2; exit 1 ;;
  esac
}

expand_tilde() {
  local p="$1"
  if [[ "$p" == "~" ]]; then
    printf '%s\n' "$HOME"
  elif [[ "$p" == ~/* ]]; then
    printf '%s\n' "$HOME/${p#~/}"
  else
    printf '%s\n' "$p"
  fi
}

canonicalize_dir_path() {
  local raw="$1"
  raw="$(expand_tilde "$raw")"
  if [[ "$raw" == /* ]]; then
    if [[ -d "$raw" ]]; then
      (cd "$raw" && pwd -P)
    else
      printf '%s\n' "${raw%/}"
    fi
  else
    python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$raw" 2>/dev/null || printf '%s/%s\n' "$(pwd -P)" "${raw#./}"
  fi
}

resolve_install_paths() {
  if [[ "$ROLE" == "doctor" ]]; then
    if [[ -z "$INSTALL_DIR" && -z "$PREFIX" && -z "$APPS_DIR" && -f "$CONFIG_PATHS_FILE" ]]; then
      local saved_prefix="" saved_apps=""
      # shellcheck disable=SC1090
      source "$CONFIG_PATHS_FILE" || true
      if [[ "${saved_prefix:-}" == /* ]]; then
        PREFIX="$saved_prefix"
      else
        PREFIX="/usr/local/bin"
      fi
      if [[ "${saved_apps:-}" == /* ]]; then
        APPS_DIR="$saved_apps"
      elif [[ "$OS_RAW" == "Darwin" ]]; then
        APPS_DIR="/Applications"
      else
        APPS_DIR="$HOME/.local/opt"
      fi
    fi
  elif [[ -z "$INSTALL_DIR" && -z "$PREFIX" && -z "$APPS_DIR" && -t 0 && "$AUTO_YES" -eq 0 ]]; then
    local default_apps="/Applications"
    if [[ "$OS_RAW" != "Darwin" ]]; then
      default_apps="$HOME/.local/opt"
    fi
    echo ""
    echo "Installation Location:"
    echo "  1) Standard paths (bin: /usr/local/bin, apps/client: $default_apps)"
    echo "  2) Custom folder  (e.g. external drive or ~/PocketDesk — no root /Applications needed)"
    echo ""
    read -r -p "Select install location [1-2, default 1]: " loc_choice
    if [[ "${loc_choice:-1}" == "2" ]]; then
      read -r -p "Enter custom installation directory: " custom_input
      custom_input="$(expand_tilde "${custom_input:-}")"
      if [[ -z "$custom_input" ]]; then
        echo "Error: custom installation directory cannot be empty." >&2
        exit 1
      fi
      INSTALL_DIR="${custom_input%/}"
    fi
  fi

  if [[ -n "$INSTALL_DIR" ]]; then
    INSTALL_DIR="$(expand_tilde "$INSTALL_DIR")"
    INSTALL_DIR="${INSTALL_DIR%/}"
    PREFIX="${PREFIX:-$INSTALL_DIR/bin}"
    APPS_DIR="${APPS_DIR:-$INSTALL_DIR}"
    SRC_DIR="${SRC_DIR:-$INSTALL_DIR/src}"
  else
    PREFIX="${PREFIX:-/usr/local/bin}"
    if [[ "$OS_RAW" == "Darwin" ]]; then
      APPS_DIR="${APPS_DIR:-/Applications}"
    else
      APPS_DIR="${APPS_DIR:-$HOME/.local/opt}"
    fi
    SRC_DIR="${SRC_DIR:-$HOME/.pocketdesk}"
  fi

  PREFIX="$(canonicalize_dir_path "$PREFIX")"
  APPS_DIR="$(canonicalize_dir_path "$APPS_DIR")"
  SRC_DIR="$(canonicalize_dir_path "$SRC_DIR")"

  if [[ "$ROLE" != "doctor" ]]; then
    mkdir -p "$(dirname "$CONFIG_PATHS_FILE")"
    printf 'saved_prefix=%q\nsaved_apps=%q\n' "$PREFIX" "$APPS_DIR" > "$CONFIG_PATHS_FILE"
    log "Install paths -> bin: $PREFIX | apps/client: $APPS_DIR"
  fi
}

find_tailscale_bin() {
  if command -v tailscale >/dev/null 2>&1; then
    command -v tailscale
    return 0
  fi
  if [[ "$OS_RAW" == "Darwin" && -x "/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]]; then
    echo "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    return 0
  fi
  return 1
}

ensure_macos_tailscale_cli_symlink() {
  local ts_app_bin="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  if [[ "$OS_RAW" == "Darwin" && -x "$ts_app_bin" ]] && ! command -v tailscale >/dev/null 2>&1; then
    local target_dir="/usr/local/bin"
    if [[ -d "/opt/homebrew/bin" && -w "/opt/homebrew/bin" ]]; then
      target_dir="/opt/homebrew/bin"
    fi
    log "Linking Tailscale CLI into $target_dir/tailscale for PocketDesk discovery..."
    if [[ -w "$target_dir" ]]; then
      ln -sf "$ts_app_bin" "$target_dir/tailscale"
    else
      sudo mkdir -p "$target_dir"
      sudo ln -sf "$ts_app_bin" "$target_dir/tailscale"
    fi
  fi
}

install_tailscale() {
  local ts_bin
  if ts_bin="$(find_tailscale_bin)"; then
    ok "Tailscale found: $ts_bin"
  else
    log "Tailscale not detected; installing official Tailscale client..."
    if [[ "$OS_RAW" == "Darwin" ]]; then
      if command -v brew >/dev/null 2>&1; then
        brew install --cask tailscale || brew install tailscale
      else
        fail "Homebrew not found. Install Tailscale from https://tailscale.com/download/mac and re-run."
        return 1
      fi
    elif [[ "$OS_RAW" == "Linux" ]]; then
      if ! command -v curl >/dev/null 2>&1; then
        fail "curl is required to install Tailscale on Linux."
        return 1
      fi
      curl -fsSL https://tailscale.com/install.sh | sh
      if command -v systemctl >/dev/null 2>&1; then
        sudo systemctl enable --now tailscaled || true
      fi
    else
      fail "Unsupported OS for automatic Tailscale setup: $OS_RAW"
      return 1
    fi
    ts_bin="$(find_tailscale_bin)" || {
      fail "Tailscale installation finished, but CLI binary was not found."
      return 1
    }
  fi

  ensure_macos_tailscale_cli_symlink

  if [[ "$OS_RAW" == "Darwin" && -d "/Applications/Tailscale.app" ]]; then
    open -ga "/Applications/Tailscale.app" >/dev/null 2>&1 || true
    sleep 1
  fi

  # Check authentication / backend state cleanly with Python or grep.
  local status_json=""
  if status_json="$("$ts_bin" status --json 2>/dev/null || true)" && [[ -n "$status_json" ]]; then
    local state ip dns
    state="$(printf '%s' "$status_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("BackendState",""))' 2>/dev/null || true)"
    if [[ "$state" != "Running" ]]; then
      warn "Tailscale is installed (state: ${state:-Stopped}) but not connected."
      if confirm "Run 'tailscale up' now to sign in to your tailnet?"; then
        if [[ "$OS_RAW" == "Linux" ]]; then
          sudo "$ts_bin" up || true
        else
          "$ts_bin" up || true
        fi
        status_json="$("$ts_bin" status --json 2>/dev/null || true)"
      fi
    fi

    if [[ -n "$status_json" ]]; then
      ip="$(printf '%s' "$status_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); ips=(d.get("Self") or {}).get("TailscaleIPs") or []; print(next((x for x in ips if "." in x), ips[0] if ips else ""))' 2>/dev/null || true)"
      dns="$(printf '%s' "$status_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(((d.get("Self") or {}).get("DNSName") or "").rstrip("."))' 2>/dev/null || true)"
      if [[ -n "$ip" ]]; then
        ok "Tailscale active: $ip (${dns:-no-magicdns})"
      else
        warn "Tailscale not signed in yet. Open Tailscale or run 'tailscale up' later."
      fi
    fi
  else
    warn "Tailscale daemon is not responding yet. Start Tailscale.app (macOS) or 'sudo systemctl start tailscaled' (Linux), then run 'tailscale up'."
  fi
}

ensure_repo_clone() {
  local script_file="${BASH_SOURCE[0]:-}"
  if [[ -n "$script_file" && -f "$(cd "$(dirname "$script_file")/.." 2>/dev/null && pwd)/host/Cargo.toml" ]]; then
    SRC_DIR="$(cd "$(dirname "$script_file")/.." && pwd)"
    return 0
  fi
  if ! command -v git >/dev/null 2>&1; then
    fail "git is required for source installs."
    exit 1
  fi
  if [[ -d "$SRC_DIR/.git" ]]; then
    log "Updating clone in $SRC_DIR..."
    git -C "$SRC_DIR" fetch --depth 1 origin "$BRANCH"
    git -C "$SRC_DIR" checkout -B "$BRANCH" "origin/$BRANCH"
  else
    log "Cloning https://github.com/$REPO.git ($BRANCH) into $SRC_DIR..."
    git clone --depth 1 --branch "$BRANCH" "https://github.com/$REPO.git" "$SRC_DIR"
  fi
}

release_asset_for_host() {
  case "${OS_RAW}:${ARCH_RAW}" in
    Darwin:arm64) echo "pocketdesk-host-macos-arm64.tar.gz" ;;
    Linux:x86_64) echo "pocketdesk-host-linux-x86_64.tar.gz" ;;
    *)            echo "" ;;
  esac
}

configure_linux_firewall_and_uinput() {
  if [[ "$OS_RAW" != "Linux" ]]; then
    return 0
  fi
  if [[ ! -w /dev/uinput ]]; then
    warn "/dev/uinput is not writable by $USER."
    if confirm "Add udev rule for /dev/uinput and add $USER to 'input' group (requires sudo)?"; then
      sudo usermod -aG input "$USER"
      echo 'KERNEL=="uinput", MODE="0660", GROUP="input"' | sudo tee /etc/udev/rules.d/99-pocketdesk-uinput.rules >/dev/null
      sudo udevadm control --reload-rules && sudo udevadm trigger
      ok "Configured /dev/uinput rule (log out/in if group membership doesn't apply immediately)."
    fi
  else
    ok "/dev/uinput is writable."
  fi

  if [[ "$CONFIGURE_FIREWALL" -eq 1 ]] || command -v ufw >/dev/null 2>&1 || command -v firewall-cmd >/dev/null 2>&1; then
    if [[ "$CONFIGURE_FIREWALL" -eq 1 ]] || confirm "Allow PocketDesk port 47989/tcp in the local firewall?"; then
      if command -v ufw >/dev/null 2>&1; then
        sudo ufw allow 47989/tcp comment "PocketDesk signaling" || true
        sudo ufw allow in on tailscale0 to any comment "PocketDesk over Tailscale" || true
        ok "Configured ufw rules."
      elif command -v firewall-cmd >/dev/null 2>&1; then
        sudo firewall-cmd --permanent --add-port=47989/tcp || true
        sudo firewall-cmd --reload || true
        ok "Configured firewalld rule for 47989/tcp."
      fi
    fi
  fi
}

install_host_service() {
  local mode_args=("--serve" "--port" "47989")
  if [[ "$ROLE" == "proxy" ]]; then
    mode_args=("--headless-proxy" "--port" "47989")
  elif [[ "$OS_RAW" == "Darwin" ]]; then
    mode_args=("--tray" "--background" "--port" "47989")
  fi

  if [[ "$OS_RAW" == "Linux" ]] && command -v systemctl >/dev/null 2>&1; then
    local unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    mkdir -p "$unit_dir"
    cat > "$unit_dir/pocketdesk-host.service" <<EOF
[Unit]
Description=PocketDesk Host Agent (${mode_args[0]})
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$PREFIX/pd-agent ${mode_args[*]}
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
    if systemctl --user daemon-reload >/dev/null 2>&1; then
      if [[ "$START_HOST" -eq 0 ]]; then
        systemctl --user enable --now pocketdesk-host.service
      else
        systemctl --user enable pocketdesk-host.service
      fi
      if command -v loginctl >/dev/null 2>&1; then
        loginctl enable-linger "$USER" >/dev/null 2>&1 || true
      fi
      ok "Auto-start enabled: systemd user service pocketdesk-host.service (${mode_args[0]})"
    else
      warn "systemd --user is unavailable; falling back to XDG autostart."
      "$PREFIX/pd-agent" --enable-autostart || true
    fi
  elif [[ "$OS_RAW" == "Darwin" ]]; then
    local plist="$HOME/Library/LaunchAgents/dev.pocketdesk.agent.plist"
    local log_dir="$HOME/Library/Logs/PocketDesk"
    local agent_bin="$PREFIX/pd-agent"
    if [[ -x "$APPS_DIR/PocketDesk Host.app/Contents/MacOS/pd-agent" ]]; then
      agent_bin="$APPS_DIR/PocketDesk Host.app/Contents/MacOS/pd-agent"
    fi
    mkdir -p "$HOME/Library/LaunchAgents" "$log_dir"
    local prog_xml=""
    prog_xml="    <string>$agent_bin</string>"$'\n'
    for a in "${mode_args[@]}"; do
      prog_xml+="    <string>$a</string>"$'\n'
    done
    local process_type_xml=""
    if [[ "$ROLE" != "proxy" ]]; then
      process_type_xml=$'  <key>ProcessType</key>\n  <string>Interactive</string>\n'
    fi
    cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.pocketdesk.agent</string>
  <key>ProgramArguments</key>
  <array>
${prog_xml}  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
${process_type_xml}  <key>StandardOutPath</key><string>$log_dir/pocketdesk-host.stdout.log</string>
  <key>StandardErrorPath</key><string>$log_dir/pocketdesk-host.stderr.log</string>
</dict>
</plist>
EOF
    local uid
    uid="$(id -u)"
    launchctl enable "gui/$uid/dev.pocketdesk.agent" >/dev/null 2>&1 || true
    if [[ "$START_HOST" -eq 0 ]]; then
      launchctl bootout "gui/$uid" "$plist" >/dev/null 2>&1 || launchctl unload "$plist" >/dev/null 2>&1 || true
      launchctl bootstrap "gui/$uid" "$plist" >/dev/null 2>&1 || launchctl load -w "$plist" >/dev/null 2>&1 || true
    fi
    ok "Auto-start enabled on login/restart: $plist (${mode_args[*]})"
  fi
}

wrap_macos_host_app() {
  if [[ "$OS_RAW" != "Darwin" || ! -x "$PREFIX/pd-agent" ]]; then
    return 0
  fi
  local app_dir="$APPS_DIR/PocketDesk Host.app"
  local app_bin="$app_dir/Contents/MacOS/pd-agent"
  local plist="$app_dir/Contents/Info.plist"
  local tmp_plist tmp_work tmp_icns
  tmp_plist="$(mktemp)"
  tmp_work="$(mktemp -d)"
  tmp_icns="$tmp_work/AppIcon.icns"
  cat > "$tmp_plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>PocketDesk Host</string>
  <key>CFBundleExecutable</key><string>pd-agent</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>dev.pocketdesk.host</string>
  <key>CFBundleName</key><string>PocketDesk Host</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.21</string>
  <key>CFBundleVersion</key><string>22</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSScreenCaptureUsageDescription</key><string>PocketDesk Host captures your Mac screen to stream directly to your paired devices.</string>
  <key>NSLocalNetworkUsageDescription</key><string>PocketDesk Host advertises and accepts direct LAN connections from your paired devices.</string>
</dict>
</plist>
EOF
  if "$PREFIX/pd-agent" --export-icon "$tmp_work/base.png" >/dev/null 2>&1; then
    local iconset="$tmp_work/AppIcon.iconset"
    mkdir -p "$iconset"
    for sz in 16 32 128 256; do
      sips -z "$sz" "$sz" "$tmp_work/base.png" --out "$iconset/icon_${sz}x${sz}.png" >/dev/null 2>&1 || true
      sips -z "$((sz * 2))" "$((sz * 2))" "$tmp_work/base.png" --out "$iconset/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1 || true
    done
    iconutil -c icns "$iconset" -o "$tmp_icns" >/dev/null 2>&1 || true
  fi
  mkdir -p "$APPS_DIR" 2>/dev/null || true
  if [[ -w "$APPS_DIR" ]]; then
    mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
    install -m 0755 "$PREFIX/pd-agent" "$app_bin"
    install -m 0644 "$tmp_plist" "$plist"
    if [[ -f "$tmp_icns" ]]; then
      install -m 0644 "$tmp_icns" "$app_dir/Contents/Resources/AppIcon.icns"
    fi
    codesign --force --deep --sign - "$app_dir" >/dev/null 2>&1 || true
  else
    sudo mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
    sudo install -m 0755 "$PREFIX/pd-agent" "$app_bin"
    sudo install -m 0644 "$tmp_plist" "$plist"
    if [[ -f "$tmp_icns" ]]; then
      sudo install -m 0644 "$tmp_icns" "$app_dir/Contents/Resources/AppIcon.icns"
    fi
    sudo codesign --force --deep --sign - "$app_dir" >/dev/null 2>&1 || true
  fi
  rm -rf "$tmp_plist" "$tmp_work"
  if [[ -w "$PREFIX" ]]; then
    ln -sf "$app_bin" "$PREFIX/pd-agent"
  else
    sudo ln -sf "$app_bin" "$PREFIX/pd-agent"
  fi
  ok "Wrapped macOS Host app bundle: $app_dir"
}

probe_macos_app_permissions() {
  local app_dir="$APPS_DIR/PocketDesk Host.app"
  if [[ "$OS_RAW" != "Darwin" || ! -d "$app_dir" ]]; then
    return 1
  fi
  local tmp_perm
  tmp_perm="$(mktemp)"
  rm -f "$tmp_perm"
  open -W -n -g "$app_dir" --args --probe-permissions-file "$tmp_perm" >/dev/null 2>&1 || true
  if [[ -s "$tmp_perm" ]]; then
    cat "$tmp_perm"
    rm -f "$tmp_perm"
    return 0
  fi
  rm -f "$tmp_perm"
  return 1
}

parse_perm_json_flags() {
  python3 -c '
import json, sys
items = json.loads(sys.argv[1])
by_id = {x.get("id"): bool(x.get("granted")) for x in items}
print("screen=" + ("1" if by_id.get("screen_recording") else "0"))
print("ax=" + ("1" if by_id.get("accessibility") else "0"))
' "$1" 2>/dev/null || true
}

guide_macos_permissions() {
  if [[ "$OS_RAW" != "Darwin" ]]; then
    return 0
  fi
  local app_dir="$APPS_DIR/PocketDesk Host.app"
  local perm_json="" screen_ok="0" ax_ok="0"

  if perm_json="$(probe_macos_app_permissions)"; then
    local parsed
    parsed="$(parse_perm_json_flags "$perm_json")"
    screen_ok="$(printf '%s\n' "$parsed" | awk -F= '$1=="screen"{print $2}')"
    ax_ok="$(printf '%s\n' "$parsed" | awk -F= '$1=="ax"{print $2}')"
  else
    "$PREFIX/pd-agent" --request-permissions >/dev/null 2>&1 || true
    local check_out
    check_out="$("$PREFIX/pd-agent" --setup-check 2>/dev/null || true)"
    if ! printf '%s' "$check_out" | grep -q "ACTION NEEDED"; then
      screen_ok="1"
      ax_ok="1"
    fi
  fi

  if [[ "$screen_ok" == "1" && "$ax_ok" == "1" ]]; then
    ok "PocketDesk Host.app has Screen Recording & Accessibility permissions."
    return 0
  fi

  warn "PocketDesk Host.app needs macOS Screen Recording / Accessibility approval."
  echo "       (Updating an ad-hoc macOS app invalidates its previous System Settings approval.)"
  if [[ -d "$app_dir" ]]; then
    if [[ "$screen_ok" != "1" ]]; then
      tccutil reset ScreenCapture dev.pocketdesk.host >/dev/null 2>&1 || true
    fi
    if [[ "$ax_ok" != "1" ]]; then
      tccutil reset Accessibility dev.pocketdesk.host >/dev/null 2>&1 || true
    fi
    open -W -n -g "$app_dir" --args --request-permissions >/dev/null 2>&1 || true
  fi
  echo "       • Enable '$app_dir' in System Settings -> Privacy & Security:"
  [[ "$screen_ok" != "1" ]] && echo "         - Screen & System Audio Recording"
  [[ "$ax_ok" != "1" ]] && echo "         - Accessibility"

  if confirm "Open macOS System Settings -> Privacy & Security now?"; then
    [[ "$screen_ok" != "1" ]] && open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture" >/dev/null 2>&1 || true
    [[ "$ax_ok" != "1" ]] && open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" >/dev/null 2>&1 || true
  fi

  if [[ -t 0 && "$AUTO_YES" -eq 0 ]]; then
    read -r -p "After enabling PocketDesk Host.app in System Settings, press Enter to restart the host service..." _pause || true
    local uid
    uid="$(id -u)"
    if [[ -f "$HOME/Library/LaunchAgents/dev.pocketdesk.agent.plist" ]]; then
      launchctl kickstart -k "gui/$uid/dev.pocketdesk.agent" >/dev/null 2>&1 || true
    fi
  else
    echo "       • Once enabled, click 'Restart Host Service' in the PocketDesk Menu Bar icon (or re-run setup)."
  fi
}

stop_existing_host() {
  local was_running=0
  if pgrep -x pd-agent >/dev/null 2>&1; then
    was_running=1
  fi
  if [[ "$OS_RAW" == "Darwin" ]]; then
    local uid plist
    uid="$(id -u)"
    plist="$HOME/Library/LaunchAgents/dev.pocketdesk.agent.plist"
    if [[ -f "$plist" ]]; then
      launchctl bootout "gui/$uid" "$plist" >/dev/null 2>&1 || launchctl unload "$plist" >/dev/null 2>&1 || true
    fi
    pkill -x pd-agent >/dev/null 2>&1 || true
  elif [[ "$OS_RAW" == "Linux" ]]; then
    if command -v systemctl >/dev/null 2>&1; then
      systemctl --user stop pocketdesk-host.service >/dev/null 2>&1 || true
    fi
    pkill -x pd-agent >/dev/null 2>&1 || true
  fi
  if [[ "$was_running" -eq 1 ]]; then
    sleep 0.5
  fi
  printf '%s\n' "$was_running"
}

install_host() {
  log "Installing PocketDesk Host Agent (pd-agent)..."
  local was_running=0
  was_running="$(stop_existing_host)"
  local asset
  asset="$(release_asset_for_host)"
  local installed=0
  if [[ "$FROM_SOURCE" -eq 0 && -n "$asset" ]]; then
    local url="https://github.com/$REPO/releases/latest/download/$asset"
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    if curl -fsSL "$url" -o "$tmp_dir/$asset" 2>/dev/null; then
      tar -xzf "$tmp_dir/$asset" -C "$tmp_dir"
      mkdir -p "$PREFIX" 2>/dev/null || true
      if [[ -w "$PREFIX" ]]; then
        install -m 0755 "$tmp_dir/pd-agent" "$PREFIX/pd-agent"
      else
        sudo install -m 0755 "$tmp_dir/pd-agent" "$PREFIX/pd-agent"
      fi
      ok "Installed prebuilt pd-agent to $PREFIX/pd-agent"
      installed=1
    else
      warn "Could not download $asset from releases; falling back to source build."
    fi
    rm -rf "$tmp_dir"
  fi

  if [[ "$installed" -eq 0 ]]; then
    ensure_repo_clone
    "$SRC_DIR/scripts/install-host.sh" --prefix "$PREFIX" --app-dir "$APPS_DIR" --skip-tests
  fi

  wrap_macos_host_app
  configure_linux_firewall_and_uinput

  local has_existing_service=0
  if [[ "$OS_RAW" == "Darwin" && -f "$HOME/Library/LaunchAgents/dev.pocketdesk.agent.plist" ]]; then
    has_existing_service=1
  elif [[ "$OS_RAW" == "Linux" && -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/pocketdesk-host.service" ]]; then
    has_existing_service=1
  fi

  if [[ "$AUTOSTART" == "1" || "$INSTALL_SERVICE" -eq 1 || "$has_existing_service" -eq 1 ]]; then
    install_host_service
  elif [[ "$AUTOSTART" != "0" ]] && confirm "Auto-start PocketDesk Host automatically after restarting this computer?"; then
    install_host_service
  fi
  guide_macos_permissions

  if [[ "$START_HOST" -eq 0 && "$OS_RAW" == "Darwin" ]]; then
    local uid
    uid="$(id -u)"
    if [[ -f "$HOME/Library/LaunchAgents/dev.pocketdesk.agent.plist" ]]; then
      launchctl kickstart -k "gui/$uid/dev.pocketdesk.agent" >/dev/null 2>&1 || true
      ok "Restarted PocketDesk Host LaunchAgent service."
    elif [[ "$was_running" -eq 1 && -d "$APPS_DIR/PocketDesk Host.app" ]]; then
      open -g "$APPS_DIR/PocketDesk Host.app" >/dev/null 2>&1 || true
      ok "Restarted $APPS_DIR/PocketDesk Host.app."
    fi
  fi

  log "Running host setup diagnostics..."
  "$PREFIX/pd-agent" --setup-check || true
}

install_desktop_client() {
  log "Installing PocketDesk Desktop Client..."
  if [[ "$FROM_SOURCE" -eq 1 ]]; then
    ensure_repo_clone
    "$SRC_DIR/scripts/install-client.sh"
    return
  fi

  local tmp_dir
  tmp_dir="$(mktemp -d)"
  if [[ "$OS_RAW" == "Darwin" ]]; then
    local asset="pocketdesk-client-macos.zip"
    local url="https://github.com/$REPO/releases/latest/download/$asset"
    if curl -fsSL "$url" -o "$tmp_dir/$asset"; then
      ditto -xk "$tmp_dir/$asset" "$tmp_dir/out"
      local app_src
      app_src="$(find "$tmp_dir/out" -maxdepth 2 -name "*.app" | head -n 1)"
      if [[ -n "$app_src" ]]; then
        local target_app="$APPS_DIR/PocketDesk.app"
        mkdir -p "$APPS_DIR" 2>/dev/null || true
        rm -rf "$target_app" 2>/dev/null || sudo rm -rf "$target_app"
        if [[ -w "$APPS_DIR" ]]; then
          cp -R "$app_src" "$target_app"
          xattr -dr com.apple.quarantine "$target_app" 2>/dev/null || true
        else
          sudo cp -R "$app_src" "$target_app"
          sudo xattr -dr com.apple.quarantine "$target_app" 2>/dev/null || true
        fi
        ok "Installed client to $target_app"
      else
        fail "No .app bundle found inside $asset"
      fi
    else
      warn "Failed downloading $asset; building from source..."
      ensure_repo_clone
      "$SRC_DIR/scripts/install-client.sh" --macos
    fi
  elif [[ "$OS_RAW" == "Linux" && "$ARCH_RAW" == "x86_64" ]]; then
    local asset="pocketdesk-client-linux-x86_64.tar.gz"
    local url="https://github.com/$REPO/releases/latest/download/$asset"
    local install_dir="$APPS_DIR/pocketdesk-client"
    if curl -fsSL "$url" -o "$tmp_dir/$asset"; then
      rm -rf "$install_dir"
      mkdir -p "$install_dir" "$PREFIX" "$HOME/.local/bin" "$HOME/.local/share/applications" 2>/dev/null || mkdir -p "$install_dir" "$HOME/.local/bin" "$HOME/.local/share/applications"
      tar -xzf "$tmp_dir/$asset" -C "$install_dir"
      ln -sf "$install_dir/pocketdesk_client" "$HOME/.local/bin/pocketdesk_client"
      if [[ -w "$PREFIX" ]]; then
        ln -sf "$install_dir/pocketdesk_client" "$PREFIX/pocketdesk_client"
      fi
      cat > "$HOME/.local/share/applications/pocketdesk.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=PocketDesk
Comment=Private Remote Desktop over LAN and Tailscale
Exec=$install_dir/pocketdesk_client
Categories=Network;RemoteAccess;
Terminal=false
EOF
      ok "Installed client to $install_dir (symlinked at ~/.local/bin/pocketdesk_client)"
    else
      warn "Failed downloading $asset; building from source..."
      ensure_repo_clone
      "$SRC_DIR/scripts/install-client.sh" --linux
    fi
  else
    warn "No prebuilt desktop client archive for $OS_RAW/$ARCH_RAW; building from source..."
    ensure_repo_clone
    "$SRC_DIR/scripts/install-client.sh"
  fi
  rm -rf "$tmp_dir"
}

download_mobile_packages() {
  mkdir -p "$DOWNLOADS_DIR"
  if [[ "$GET_ANDROID" -eq 1 ]]; then
    local apk_path="$DOWNLOADS_DIR/pocketdesk-client-android.apk"
    log "Downloading Android APK to $apk_path..."
    curl -fsSL "https://github.com/$REPO/releases/latest/download/pocketdesk-client-android.apk" -o "$apk_path"
    ok "Saved: $apk_path"
    if command -v adb >/dev/null 2>&1; then
      local devs
      devs="$(adb devices | awk 'NR>1 && $2=="device" {print $1}')"
      if [[ -n "$devs" ]]; then
        if confirm "Detected Android device via adb ($devs). Install APK now?"; then
          adb install -r "$apk_path" && ok "Installed APK onto attached Android device."
        fi
      fi
    fi
  fi

  if [[ "$GET_IOS" -eq 1 ]]; then
    local ipa_path="$DOWNLOADS_DIR/pocketdesk-client-ios-unsigned.ipa"
    log "Downloading unsigned iOS IPA (\$0 sideload) to $ipa_path..."
    curl -fsSL "https://github.com/$REPO/releases/latest/download/pocketdesk-client-ios-unsigned.ipa" -o "$ipa_path"
    ok "Saved: $ipa_path"
    echo "    Sideload onto iPhone/iPad using AltStore, SideStore, or Sideloadly (free Apple ID)."
  fi
}

run_doctor() {
  echo ""
  log "PocketDesk One-Stop Doctor ($OS_RAW / $ARCH_RAW)"
  local ts_bin=""
  if ts_bin="$(find_tailscale_bin)"; then
    ok "Tailscale CLI: $ts_bin"
    local st
    st="$("$ts_bin" status --json 2>/dev/null || true)"
    if [[ -n "$st" ]]; then
      python3 -c '
import json, sys
d = json.loads(sys.argv[1])
s = d.get("Self") or {}
ips = s.get("TailscaleIPs") or []
ip4 = next((x for x in ips if "." in x), ips[0] if ips else "")
dns = (s.get("DNSName") or "").rstrip(".")
peers = [p for p in (d.get("Peer") or {}).values() if p.get("Online")]
state = d.get("BackendState", "")
print(f"       State={state} IP={ip4} MagicDNS={dns} OnlinePeers={len(peers)}")
' "$st" 2>/dev/null || true
    else
      warn "Tailscale daemon is not running or accessible."
    fi
  else
    warn "Tailscale is not installed."
  fi

  if [[ -x "$PREFIX/pd-agent" ]]; then
    ok "Host agent: $PREFIX/pd-agent"
    "$PREFIX/pd-agent" --setup-check || true
  elif command -v pd-agent >/dev/null 2>&1; then
    ok "Host agent: $(command -v pd-agent)"
    pd-agent --setup-check || true
  else
    warn "pd-agent not installed."
  fi

  if [[ "$OS_RAW" == "Darwin" ]]; then
    local app_perm_json=""
    if app_perm_json="$(probe_macos_app_permissions)"; then
      local parsed app_sc app_ax
      parsed="$(parse_perm_json_flags "$app_perm_json")"
      app_sc="$(printf '%s\n' "$parsed" | awk -F= '$1=="screen"{print $2}')"
      app_ax="$(printf '%s\n' "$parsed" | awk -F= '$1=="ax"{print $2}')"
      if [[ "$app_sc" == "1" ]]; then
        ok "PocketDesk Host.app Screen Recording: PASS"
      else
        warn "PocketDesk Host.app Screen Recording: ACTION NEEDED (enable '$APPS_DIR/PocketDesk Host.app', then Restart Host Service)"
      fi
      if [[ "$app_ax" == "1" ]]; then
        ok "PocketDesk Host.app Accessibility: PASS"
      else
        warn "PocketDesk Host.app Accessibility: ACTION NEEDED (enable '$APPS_DIR/PocketDesk Host.app', then Restart Host Service)"
      fi
    fi

    if [[ -d "$APPS_DIR/PocketDesk.app" ]]; then
      ok "Desktop client: $APPS_DIR/PocketDesk.app"
    elif [[ -d "/Applications/PocketDesk.app" ]]; then
      ok "Desktop client: /Applications/PocketDesk.app"
    else
      warn "PocketDesk desktop client not installed ($APPS_DIR/PocketDesk.app)."
    fi
  elif [[ "$OS_RAW" == "Linux" ]]; then
    if [[ -x "$APPS_DIR/pocketdesk-client/pocketdesk_client" ]]; then
      ok "Desktop client: $APPS_DIR/pocketdesk-client/pocketdesk_client"
    elif [[ -x "$HOME/.local/bin/pocketdesk_client" ]]; then
      ok "Desktop client: $HOME/.local/bin/pocketdesk_client"
    else
      warn "PocketDesk desktop client not installed ($APPS_DIR/pocketdesk-client)."
    fi
  fi
  echo ""
}

choose_role_interactive
resolve_install_paths

if [[ "$ROLE" == "doctor" ]]; then
  run_doctor
  exit 0
fi

if [[ "$WITH_TAILSCALE" -eq 1 ]]; then
  install_tailscale
fi

case "$ROLE" in
  host|proxy)
    install_host
    ;;
  client)
    install_desktop_client
    ;;
  both)
    install_host
    install_desktop_client
    ;;
  *)
    echo "Unknown role: $ROLE (expected host|client|both|proxy|doctor)" >&2
    exit 1
    ;;
esac

if [[ "$GET_ANDROID" -eq 1 || "$GET_IOS" -eq 1 ]]; then
  download_mobile_packages
fi

run_doctor

echo "Next steps:"
local_agent_cmd="pd-agent"
if ! command -v pd-agent >/dev/null 2>&1; then
  local_agent_cmd="$PREFIX/pd-agent"
  if [[ "$ROLE" == "host" || "$ROLE" == "both" || "$ROLE" == "proxy" ]]; then
    echo "  • Add binary folder to PATH:     export PATH=\"$PREFIX:\$PATH\""
  fi
fi
if [[ "$ROLE" == "host" || "$ROLE" == "both" ]]; then
  if [[ "$OS_RAW" == "Darwin" ]]; then
    echo "  • Open Host Menu Bar + QR GUI:   open \"$APPS_DIR/PocketDesk Host.app\""
  fi
  echo "  • Or start CLI + terminal QR:    $local_agent_cmd --setup-check --serve --print-qr"
elif [[ "$ROLE" == "proxy" ]]; then
  echo "  • Show WoL Proxy QR code:        $local_agent_cmd --headless-proxy --port 47989 --print-qr"
fi
if [[ "$ROLE" == "client" || "$ROLE" == "both" ]]; then
  if [[ "$OS_RAW" == "Darwin" ]]; then
    echo "  • Open PocketDesk Client:        open \"$APPS_DIR/PocketDesk.app\""
  else
    echo "  • Launch PocketDesk Client:      \"$APPS_DIR/pocketdesk-client/pocketdesk_client\""
  fi
fi

if [[ "$START_HOST" -eq 1 && ( "$ROLE" == "host" || "$ROLE" == "both" ) ]]; then
  exec "$PREFIX/pd-agent" --setup-check --serve --print-qr
fi
