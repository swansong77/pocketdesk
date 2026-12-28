#!/usr/bin/env bash
# PocketDesk One-Stop AltStore Classic (AltServer) Deploy / Installation Script (macOS)
#
# Installs official AltServer.app plus the latest PocketDesk unsigned iOS IPA
# into a single self-contained directory — locally or on a remote Mac over SSH / Tailscale.
#
# Why AltStore Classic?
#   - Zero paid Apple Developer account required ($0).
#   - Zero VPN helper app required (unlike SideStore, LocalDevVPN/StosVPN were removed
#     from the App Store) and ZERO VPN conflict with Tailscale!
#
# Local usage:
#   ./scripts/deploy-altstore.sh --install-dir /Volumes/Sam990Evo/app/AltStore
#   ./scripts/deploy-altstore.sh --install-dir /Volumes/Sam990Evo/app/AltStore --launch
#
# Remote deploy over SSH / Tailscale:
#   ./scripts/deploy-altstore.sh --host swansong@swansong-macm.donkey-atria.ts.net \
#     --install-dir /Volumes/Sam990Evo/app/AltStore
#
# Other commands:
#   ./scripts/deploy-altstore.sh --install-dir /Volumes/Sam990Evo/app/AltStore --status
#   ./scripts/deploy-altstore.sh --install-dir /Volumes/Sam990Evo/app/AltStore --uninstall
set -euo pipefail

POCKETDESK_REPO="${POCKETDESK_REPO:-swansong77/pocketdesk}"
ALTSERVER_URL="${ALTSERVER_URL:-https://cdn.altstore.io/file/altstore/altserver.zip}"

INSTALL_DIR=""
REMOTE_HOST=""
SSH_OPTS=""
POCKETDESK_TAG="latest"
SKIP_POCKETDESK=0
SYMLINK_APPS=0
LAUNCH_AFTER=0
ACTION="deploy"

info() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '  \033[1;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '  \033[1;33m[!]\033[0m %s\n' "$*"; }
err()  { printf '  \033[1;31m[ERR]\033[0m %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: deploy-altstore.sh [options]

Options:
  --install-dir <DIR>       Target directory for AltServer.app, IPAs, and helper scripts
                            (default: ~/Applications/AltStore)
  --host <USER@HOST>        Deploy onto a remote Mac via SSH (e.g. Tailscale MagicDNS)
  --ssh-opts "<OPTS>"       Extra options passed to ssh (e.g. "-i ~/.ssh/id_ed25519")
  --pocketdesk-tag <TAG>    PocketDesk release tag to fetch (default: latest)
  --skip-pocketdesk         Do not download pocketdesk-client-ios-unsigned.ipa
  --symlink-apps            Also symlink /Applications/AltServer.app -> <DIR>/AltServer.app
  --launch                  Launch AltServer.app and open the ipa/ folder in Finder after install
  --status                  Show installed versions, Tailscale status, and connected iOS devices
  --uninstall               Remove the installed files in <DIR> (and optional /Applications symlink)
  -h, --help                Show this help
EOF
}

ORIG_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install-dir) INSTALL_DIR="${2:?missing install dir}"; shift 2 ;;
    --host) REMOTE_HOST="${2:?missing host}"; shift 2 ;;
    --ssh-opts) SSH_OPTS="${2:?missing ssh opts}"; shift 2 ;;
    --pocketdesk-tag) POCKETDESK_TAG="${2:?missing pocketdesk tag}"; ORIG_ARGS+=("--pocketdesk-tag" "$2"); shift 2 ;;
    --skip-pocketdesk) SKIP_POCKETDESK=1; ORIG_ARGS+=("--skip-pocketdesk"); shift ;;
    --symlink-apps) SYMLINK_APPS=1; ORIG_ARGS+=("--symlink-apps"); shift ;;
    --launch) LAUNCH_AFTER=1; ORIG_ARGS+=("--launch"); shift ;;
    --status) ACTION="status"; ORIG_ARGS+=("--status"); shift ;;
    --uninstall) ACTION="uninstall"; ORIG_ARGS+=("--uninstall"); shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

if [[ -n "$REMOTE_HOST" ]]; then
  REMOTE_ARGS=()
  if [[ -n "$INSTALL_DIR" ]]; then
    REMOTE_ARGS+=("--install-dir" "$INSTALL_DIR")
  fi
  if [[ ${#ORIG_ARGS[@]} -gt 0 ]]; then
    REMOTE_ARGS+=("${ORIG_ARGS[@]}")
  fi

  info "Deploying AltStore Classic remotely to ${REMOTE_HOST}..."
  SSH_CMD=(ssh -o BatchMode=yes -o ConnectTimeout=10)
  if [[ -n "$SSH_OPTS" ]]; then
    # shellcheck disable=SC2206
    EXTRA_SSH_OPTS=($SSH_OPTS)
    SSH_CMD+=("${EXTRA_SSH_OPTS[@]}")
  fi
  SSH_CMD+=("$REMOTE_HOST")

  REMOTE_QUOTED=""
  for a in "${REMOTE_ARGS[@]}"; do
    REMOTE_QUOTED+=" $(printf '%q' "$a")"
  done
  "${SSH_CMD[@]}" "bash -s --${REMOTE_QUOTED}" < "$0"
  exit $?
fi

OS_RAW="$(uname -s)"
ARCH_RAW="$(uname -m)"
if [[ "$OS_RAW" != "Darwin" ]]; then
  err "deploy-altstore.sh targets macOS (AltServer.app). On Windows, download AltServer from https://altstore.io."
  exit 1
fi

if [[ -z "$INSTALL_DIR" ]]; then
  INSTALL_DIR="$HOME/Applications/AltStore"
fi

IPA_DIR="$INSTALL_DIR/ipa"
META_FILE="$INSTALL_DIR/installed-versions.txt"
APP_BUNDLE="$INSTALL_DIR/AltServer.app"
APP_SYMLINK="/Applications/AltServer.app"

gh_api_get() {
  local url="$1"
  local headers=(-fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: pocketdesk-deploy-altstore")
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  curl "${headers[@]}" "$url"
}

resolve_pocketdesk_ipa() {
  local tag_mode="$1"
  local api_url payload
  if [[ "$tag_mode" == "latest" ]]; then
    api_url="https://api.github.com/repos/${POCKETDESK_REPO}/releases/latest"
  else
    api_url="https://api.github.com/repos/${POCKETDESK_REPO}/releases/tags/${tag_mode}"
  fi
  payload="$(gh_api_get "$api_url")"
  JSON_INPUT="$payload" osascript -l JavaScript <<'EOF'
ObjC.import('Foundation');
var raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey('JSON_INPUT'));
var r = JSON.parse(raw);
var assets = r.assets || [];
var found = null;
for (var i = 0; i < assets.length; i++) {
  if (assets[i].name === 'pocketdesk-client-ios-unsigned.ipa') {
    found = r.tag_name + '\t' + assets[i].name + '\t' + assets[i].browser_download_url + '\t' + assets[i].size;
    break;
  }
}
if (!found) throw new Error('pocketdesk-client-ios-unsigned.ipa not found in release ' + r.tag_name);
found;
EOF
}

download_verified() {
  local url="$1"
  local dest="$2"
  local expected_size="${3:-0}"
  local tmp="${dest}.part"
  local progress_flag=(-sS)
  if [[ -t 2 ]]; then
    progress_flag=(--progress-bar)
  fi
  rm -f "$tmp"
  curl -fL --retry 3 --retry-delay 2 "${progress_flag[@]}" -o "$tmp" "$url"
  local actual_size
  actual_size="$(wc -c < "$tmp" | tr -d '[:space:]')"
  if [[ "$actual_size" -eq 0 ]]; then
    rm -f "$tmp"
    err "Downloaded file is empty: $url"
    exit 1
  fi
  if [[ "$expected_size" -gt 0 && "$actual_size" -ne "$expected_size" ]]; then
    rm -f "$tmp"
    err "Size mismatch for $(basename "$dest"): got ${actual_size} B, expected ${expected_size} B"
    exit 1
  fi
  mv -f "$tmp" "$dest"
}

check_tailscale() {
  local ts_bin=""
  if command -v tailscale >/dev/null 2>&1; then
    ts_bin="$(command -v tailscale)"
  elif [[ -x "/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]]; then
    ts_bin="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  fi
  if [[ -n "$ts_bin" ]]; then
    local ts_ip
    ts_ip="$("$ts_bin" ip -4 2>/dev/null | head -n 1 || true)"
    if [[ -n "$ts_ip" ]]; then
      ok "Tailscale active: ${ts_ip} (zero VPN conflict with AltStore Classic!)"
    else
      warn "Tailscale installed but not logged in / stopped."
    fi
  else
    warn "Tailscale not found (optional — PocketDesk works on LAN or Tailscale)."
  fi
}

check_ios_usb() {
  local usb_match
  usb_match="$(system_profiler SPUSBDataType 2>/dev/null | grep -iE 'iPhone|iPad' | head -n 5 || true)"
  if [[ -n "$usb_match" ]]; then
    ok "iOS device detected on USB:"
    printf '%s\n' "$usb_match" | sed 's/^/       /'
  else
    warn "No iPhone/iPad currently detected on USB. Connect via USB when installing AltStore."
  fi
}

show_status() {
  info "AltStore Classic Deployment Status (${OS_RAW} / ${ARCH_RAW})"
  echo "  Host:        $(hostname)"
  echo "  Install dir: ${INSTALL_DIR}"
  if [[ -f "$META_FILE" ]]; then
    ok "Metadata found:"
    sed 's/^/       /' "$META_FILE"
  else
    warn "No installation metadata found at ${META_FILE}"
  fi
  if [[ -d "$APP_BUNDLE" ]]; then
    ok "AltServer.app: ${APP_BUNDLE}"
  else
    warn "AltServer.app not found at ${APP_BUNDLE}"
  fi
  if [[ -L "$APP_SYMLINK" ]]; then
    ok "Symlink: ${APP_SYMLINK} -> $(readlink "$APP_SYMLINK")"
  fi
  if [[ -d "$IPA_DIR" ]]; then
    echo "  IPAs in ${IPA_DIR}:"
    ls -lh "$IPA_DIR" | tail -n +2 | sed 's/^/       /' || true
  fi
  check_tailscale
  check_ios_usb
}

do_uninstall() {
  info "Uninstalling AltStore Classic workspace from ${INSTALL_DIR}..."
  if [[ -L "$APP_SYMLINK" && "$(readlink "$APP_SYMLINK")" == "$APP_BUNDLE" ]]; then
    rm -f "$APP_SYMLINK"
    ok "Removed symlink ${APP_SYMLINK}"
  fi
  if [[ -d "$INSTALL_DIR" ]]; then
    rm -rf "$INSTALL_DIR"
    ok "Removed ${INSTALL_DIR}"
  else
    warn "${INSTALL_DIR} does not exist."
  fi
}

case "$ACTION" in
  status) show_status; exit 0 ;;
  uninstall) do_uninstall; exit 0 ;;
esac

PARENT_DIR="$(dirname "$INSTALL_DIR")"
if [[ ! -d "$PARENT_DIR" ]]; then
  err "Parent directory does not exist: ${PARENT_DIR}"
  exit 1
fi

info "Setting up AltStore Classic workspace on $(hostname) (${OS_RAW} / ${ARCH_RAW})"
echo "  Install directory: ${INSTALL_DIR}"
mkdir -p "$IPA_DIR"

TMP_ZIP="$(mktemp "${INSTALL_DIR}/.altserver.XXXXXX")"
TMP_EXTRACT="$(mktemp -d "${INSTALL_DIR}/.altserver-extract.XXXXXX")"
trap 'rm -rf "$TMP_ZIP" "$TMP_EXTRACT"' EXIT

info "Downloading AltServer.app from ${ALTSERVER_URL}..."
download_verified "$ALTSERVER_URL" "$TMP_ZIP" 0
ditto -x -k "$TMP_ZIP" "$TMP_EXTRACT"
APP_SRC="$(find "$TMP_EXTRACT" -maxdepth 2 -name "AltServer.app" | head -n 1)"
if [[ -z "$APP_SRC" ]]; then
  err "AltServer.app not found in downloaded archive"
  exit 1
fi
rm -rf "$APP_BUNDLE"
mv "$APP_SRC" "$APP_BUNDLE"
xattr -dr com.apple.quarantine "$APP_BUNDLE" 2>/dev/null || true
rm -rf "$TMP_ZIP" "$TMP_EXTRACT"
trap - EXIT

ALT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo unknown)"
ALT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo unknown)"
ok "Installed ${APP_BUNDLE} (v${ALT_VER}, build ${ALT_BUILD})"

if [[ "$SYMLINK_APPS" -eq 1 ]]; then
  ln -sfn "$APP_BUNDLE" "$APP_SYMLINK"
  ok "Linked ${APP_SYMLINK} -> ${APP_BUNDLE}"
fi

POCKETDESK_VER="skipped"
if [[ "$SKIP_POCKETDESK" -eq 0 ]]; then
  info "Resolving PocketDesk iOS IPA (${POCKETDESK_REPO}, tag=${POCKETDESK_TAG})..."
  IFS=$'\t' read -r POCKETDESK_VER PD_ASSET PD_URL PD_SIZE < <(resolve_pocketdesk_ipa "$POCKETDESK_TAG")
  ok "Found PocketDesk ${POCKETDESK_VER} (${PD_ASSET}, ${PD_SIZE} B)"
  download_verified "$PD_URL" "$IPA_DIR/pocketdesk-client-ios-unsigned.ipa" "$PD_SIZE"
  ok "Saved ${IPA_DIR}/pocketdesk-client-ios-unsigned.ipa"
fi

cat > "$META_FILE" <<EOF
host=$(hostname)
os=${OS_RAW}
arch=${ARCH_RAW}
install_dir=${INSTALL_DIR}
altserver_version=${ALT_VER}
altserver_build=${ALT_BUILD}
pocketdesk_version=${POCKETDESK_VER}
updated_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF

cat > "$INSTALL_DIR/launch-altserver.command" <<'LAUNCHER'
#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
echo "==> Launching AltServer (AltStore Classic)..."
open "$DIR/AltServer.app"
open "$DIR/ipa"
echo "    Look for the AltServer diamond icon in the macOS menu bar."
echo "    Connect your iPhone/iPad via USB, click the icon -> Install AltStore -> your device."
LAUNCHER
chmod +x "$INSTALL_DIR/launch-altserver.command"

cat > "$INSTALL_DIR/README-AltStore.txt" <<EOF
AltStore Classic + PocketDesk iOS Setup
======================================
Host:        $(hostname)
Install dir: ${INSTALL_DIR}
AltServer:   v${ALT_VER} (build ${ALT_BUILD})
PocketDesk:  ${POCKETDESK_VER}

No \$99/yr Apple Developer account required. No VPN helper app required.
Tailscale can stay ON 24/7 with zero VPN conflict.

1. Start AltServer
------------------
- Double-click launch-altserver.command (or open AltServer.app).
- macOS 14+: no Mail plug-in needed.
- Optional: menu bar icon -> Launch at Login for automatic weekly Wi-Fi refreshes.

2. Install AltStore onto your iPhone / iPad
-------------------------------------------
- Plug your iPhone/iPad in via USB and tap "Trust".
- Finder -> your device -> General -> check "Show this iPhone when on Wi-Fi".
- Menu bar AltServer icon -> Install AltStore -> <your device> (free Apple ID + 2FA).

3. Trust & Developer Mode (on iPhone / iPad)
--------------------------------------------
- Settings -> General -> VPN & Device Management -> <your Apple ID> -> Trust.
- Settings -> Privacy & Security -> Developer Mode -> On (reboots once).
- Open AltStore -> Settings -> sign in with the same Apple ID.

4. Install PocketDesk
---------------------
- Option A (USB): Hold Option while clicking AltServer menu bar icon -> Sideload .ipa...
  -> ${IPA_DIR}/pocketdesk-client-ios-unsigned.ipa
- Option B (on device): AirDrop/copy the .ipa to Files, then AltStore -> My Apps -> "+".
  (Use PocketDesk v0.1.29+ for cleaned unsigned IPA permissions/signatures.)

Free Apple ID limits: 7-day expiry (auto-refreshes over home Wi-Fi), 3 active apps max
(AltStore = 1, PocketDesk = 1, 1 spare), 10 App IDs per rolling 7 days.
EOF

echo ""
info "Installation complete!"
show_status

if [[ "$LAUNCH_AFTER" -eq 1 ]]; then
  info "Opening AltServer.app and ipa folder..."
  open "$APP_BUNDLE" || warn "Could not open GUI app (are you in a headless SSH session?)."
  open "$IPA_DIR" || true
fi
