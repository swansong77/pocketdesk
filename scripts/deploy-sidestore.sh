#!/usr/bin/env bash
# PocketDesk One-Stop SideStore Deploy / Installation Script (macOS & Linux)
#
# Installs the official SideStore companion installer (iloader) plus the latest
# SideStore.ipa and PocketDesk unsigned iOS IPA into a single self-contained
# directory — locally or on a remote Mac/Linux host over SSH / Tailscale.
#
# Zero paid Apple Developer account required ($0).
#
# Local usage:
#   ./scripts/deploy-sidestore.sh --install-dir /Volumes/Sam990Evo/app/SideStore
#   ./scripts/deploy-sidestore.sh --install-dir /Volumes/Sam990Evo/app/SideStore --launch
#
# Remote deploy over SSH / Tailscale:
#   ./scripts/deploy-sidestore.sh --host swansong@swansong-macm.donkey-atria.ts.net \
#     --install-dir /Volumes/Sam990Evo/app/SideStore
#
# Other commands:
#   ./scripts/deploy-sidestore.sh --install-dir /Volumes/Sam990Evo/app/SideStore --status
#   ./scripts/deploy-sidestore.sh --install-dir /Volumes/Sam990Evo/app/SideStore --uninstall
set -euo pipefail

POCKETDESK_REPO="${POCKETDESK_REPO:-swansong77/pocketdesk}"
ILOADER_REPO="${ILOADER_REPO:-nab138/iloader}"
SIDESTORE_REPO="${SIDESTORE_REPO:-SideStore/SideStore}"

INSTALL_DIR=""
REMOTE_HOST=""
SSH_OPTS=""
POCKETDESK_TAG="latest"
SIDESTORE_TAG="stable"
INCLUDE_ALPHA=0
SKIP_POCKETDESK=0
SKIP_SIDESTORE=0
SYMLINK_APPS=0
LAUNCH_AFTER=0
ACTION="deploy"

info() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '  \033[1;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '  \033[1;33m[!]\033[0m %s\n' "$*"; }
err()  { printf '  \033[1;31m[ERR]\033[0m %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: deploy-sidestore.sh [options]

Options:
  --install-dir <DIR>       Target directory for iloader, IPAs, and helper scripts
                            (macOS default: ~/Applications/SideStore; Linux: ~/.local/share/SideStore)
  --host <USER@HOST>        Deploy onto a remote Mac/Linux host via SSH (e.g. Tailscale MagicDNS)
  --ssh-opts "<OPTS>"       Extra options passed to ssh (e.g. "-i ~/.ssh/id_ed25519")
  --pocketdesk-tag <TAG>    PocketDesk release tag to fetch (default: latest)
  --sidestore-tag <TAG>     SideStore release tag (default: stable; skips prerelease/"DO NOT USE")
  --sidestore-alpha         Allow latest SideStore prerelease (e.g. 0.7.0-alpha)
  --skip-pocketdesk         Do not download pocketdesk-client-ios-unsigned.ipa
  --skip-sidestore          Do not download SideStore.ipa (iloader can also download it directly)
  --symlink-apps            (macOS) Also symlink /Applications/iloader.app -> <DIR>/iloader.app
  --launch                  (macOS) Launch iloader.app and open the ipa/ folder in Finder after install
  --status                  Show installed versions, paths, Tailscale status, and connected iOS devices
  --uninstall               Remove the installed files in <DIR> (and optional /Applications symlink)
  -h, --help                Show this help
EOF
}

# Preserve original arguments in case we re-invoke ourselves over SSH.
ORIG_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install-dir) INSTALL_DIR="${2:?missing install dir}"; shift 2 ;;
    --host) REMOTE_HOST="${2:?missing host}"; shift 2 ;;
    --ssh-opts) SSH_OPTS="${2:?missing ssh opts}"; shift 2 ;;
    --pocketdesk-tag) POCKETDESK_TAG="${2:?missing pocketdesk tag}"; ORIG_ARGS+=("--pocketdesk-tag" "$2"); shift 2 ;;
    --sidestore-tag) SIDESTORE_TAG="${2:?missing sidestore tag}"; ORIG_ARGS+=("--sidestore-tag" "$2"); shift 2 ;;
    --sidestore-alpha) INCLUDE_ALPHA=1; ORIG_ARGS+=("--sidestore-alpha"); shift ;;
    --skip-pocketdesk) SKIP_POCKETDESK=1; ORIG_ARGS+=("--skip-pocketdesk"); shift ;;
    --skip-sidestore) SKIP_SIDESTORE=1; ORIG_ARGS+=("--skip-sidestore"); shift ;;
    --symlink-apps) SYMLINK_APPS=1; ORIG_ARGS+=("--symlink-apps"); shift ;;
    --launch) LAUNCH_AFTER=1; ORIG_ARGS+=("--launch"); shift ;;
    --status) ACTION="status"; ORIG_ARGS+=("--status"); shift ;;
    --uninstall) ACTION="uninstall"; ORIG_ARGS+=("--uninstall"); shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

# ---------------------------------------------------------------------------
# Remote SSH relay mode
# ---------------------------------------------------------------------------
if [[ -n "$REMOTE_HOST" ]]; then
  REMOTE_ARGS=()
  if [[ -n "$INSTALL_DIR" ]]; then
    REMOTE_ARGS+=("--install-dir" "$INSTALL_DIR")
  fi
  if [[ ${#ORIG_ARGS[@]} -gt 0 ]]; then
    REMOTE_ARGS+=("${ORIG_ARGS[@]}")
  fi

  info "Deploying SideStore remotely to ${REMOTE_HOST}..."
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

# ---------------------------------------------------------------------------
# Local installation
# ---------------------------------------------------------------------------
OS_RAW="$(uname -s)"
ARCH_RAW="$(uname -m)"

if [[ -z "$INSTALL_DIR" ]]; then
  if [[ "$OS_RAW" == "Darwin" ]]; then
    INSTALL_DIR="$HOME/Applications/SideStore"
  else
    INSTALL_DIR="$HOME/.local/share/SideStore"
  fi
fi

IPA_DIR="$INSTALL_DIR/ipa"
META_FILE="$INSTALL_DIR/installed-versions.txt"
APP_BUNDLE="$INSTALL_DIR/iloader.app"
APP_SYMLINK="/Applications/iloader.app"
LINUX_APPIMAGE="$INSTALL_DIR/iloader.AppImage"

gh_api_get() {
  local url="$1"
  local headers=(-fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: pocketdesk-deploy-sidestore")
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  curl "${headers[@]}" "$url"
}

resolve_release_asset() {
  local repo="$1"
  local tag_mode="$2"       # "latest", "stable", or explicit tag
  local asset_regex="$3"    # JS/Python regex matching asset name
  local allow_pre="$4"      # "1" or "0"

  local api_url payload
  if [[ "$tag_mode" == "latest" ]]; then
    api_url="https://api.github.com/repos/${repo}/releases/latest"
  elif [[ "$tag_mode" == "stable" ]]; then
    api_url="https://api.github.com/repos/${repo}/releases?per_page=15"
  else
    api_url="https://api.github.com/repos/${repo}/releases/tags/${tag_mode}"
  fi

  payload="$(gh_api_get "$api_url")"

  if [[ "$OS_RAW" == "Darwin" ]] && command -v osascript >/dev/null 2>&1; then
    JSON_INPUT="$payload" ASSET_RE="$asset_regex" ALLOW_PRE="$allow_pre" MODE="$tag_mode" \
      osascript -l JavaScript <<'EOF'
ObjC.import('Foundation');
var env = $.NSProcessInfo.processInfo.environment;
var raw = ObjC.unwrap(env.objectForKey('JSON_INPUT'));
var assetRe = new RegExp(ObjC.unwrap(env.objectForKey('ASSET_RE')));
var allowPre = ObjC.unwrap(env.objectForKey('ALLOW_PRE')) === '1';
var mode = ObjC.unwrap(env.objectForKey('MODE'));
var data = JSON.parse(raw);
var releases = Array.isArray(data) ? data : [data];
var found = null;
for (var i = 0; i < releases.length; i++) {
  var r = releases[i];
  if (r.draft) continue;
  if (mode === 'stable') {
    var name = (r.name || '') + ' ' + (r.tag_name || '');
    if (/do\s+not\s+use/i.test(name)) continue;
    if (!allowPre && (r.prerelease || /alpha|beta|rc/i.test(r.tag_name || ''))) continue;
  }
  var assets = r.assets || [];
  for (var j = 0; j < assets.length; j++) {
    if (assetRe.test(assets[j].name)) {
      found = r.tag_name + '\t' + assets[j].name + '\t' + assets[j].browser_download_url + '\t' + assets[j].size;
      break;
    }
  }
  if (found) break;
}
if (!found) {
  throw new Error('No matching release asset found for regex: ' + assetRe);
}
found;
EOF
  else
    JSON_INPUT="$payload" ASSET_RE="$asset_regex" ALLOW_PRE="$allow_pre" MODE="$tag_mode" \
      python3 - <<'EOF'
import json, os, re, sys
raw = os.environ['JSON_INPUT']
asset_re = re.compile(os.environ['ASSET_RE'])
allow_pre = os.environ['ALLOW_PRE'] == '1'
mode = os.environ['MODE']
data = json.loads(raw)
releases = data if isinstance(data, list) else [data]
for r in releases:
    if r.get('draft'):
        continue
    if mode == 'stable':
        label = f"{r.get('name', '')} {r.get('tag_name', '')}"
        if re.search(r'do\s+not\s+use', label, re.I):
            continue
        if not allow_pre and (r.get('prerelease') or re.search(r'alpha|beta|rc', r.get('tag_name', ''), re.I)):
            continue
    for a in r.get('assets', []):
        if asset_re.search(a.get('name', '')):
            print(f"{r['tag_name']}\t{a['name']}\t{a['browser_download_url']}\t{a['size']}")
            sys.exit(0)
sys.exit(f"No matching release asset found for regex: {asset_re.pattern}")
EOF
  fi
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
    local ts_ip ts_dns
    ts_ip="$("$ts_bin" ip -4 2>/dev/null | head -n 1 || true)"
    ts_dns="$("$ts_bin" status --self --json 2>/dev/null | grep -oE '"DNSName":"[^"]+"' | head -n 1 | cut -d'"' -f4 | sed 's/\.$//' || true)"
    if [[ -n "$ts_ip" ]]; then
      ok "Tailscale active: ${ts_ip}${ts_dns:+ (${ts_dns})}"
    else
      warn "Tailscale installed but not logged in / stopped."
    fi
  else
    warn "Tailscale not found (optional — PocketDesk works on LAN or Tailscale)."
  fi
}

check_ios_usb() {
  if [[ "$OS_RAW" == "Darwin" ]]; then
    local usb_match
    usb_match="$(system_profiler SPUSBDataType 2>/dev/null | grep -iE 'iPhone|iPad' | head -n 5 || true)"
    if [[ -n "$usb_match" ]]; then
      ok "iOS device detected on USB:"
      printf '%s\n' "$usb_match" | sed 's/^/       /'
    else
      warn "No iPhone/iPad currently detected on USB. Connect via USB when running iloader."
    fi
  else
    if command -v usbmuxd >/dev/null 2>&1 || pgrep -x usbmuxd >/dev/null 2>&1; then
      ok "usbmuxd available on Linux"
    else
      warn "usbmuxd not detected. Install usbmuxd/libimobiledevice before connecting your iPhone/iPad."
    fi
  fi
}

write_helpers() {
  local iloader_ver="$1"
  local sidestore_ver="$2"
  local pocketdesk_ver="$3"

  cat > "$META_FILE" <<EOF
host=$(hostname)
os=${OS_RAW}
arch=${ARCH_RAW}
install_dir=${INSTALL_DIR}
iloader_version=${iloader_ver}
sidestore_version=${sidestore_ver}
pocketdesk_version=${pocketdesk_ver}
updated_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF

  if [[ "$OS_RAW" == "Darwin" ]]; then
    cat > "$INSTALL_DIR/launch-iloader.command" <<EOF
#!/usr/bin/env bash
set -euo pipefail
DIR="\$(cd "\$(dirname "\$0")" && pwd)"
echo "==> Launching iloader (SideStore companion)..."
open "\$DIR/iloader.app"
open "\$DIR/ipa"
echo "    Connect your iPhone/iPad via USB, unlock it, and tap Trust."
echo "    In iloader: install SideStore (it creates the pairing file automatically),"
echo "    then sideload ipa/pocketdesk-client-ios-unsigned.ipa (or import it in SideStore)."
EOF
    chmod +x "$INSTALL_DIR/launch-iloader.command"
  else
    cat > "$INSTALL_DIR/launch-iloader.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
DIR="\$(cd "\$(dirname "\$0")" && pwd)"
exec "\$DIR/iloader.AppImage"
EOF
    chmod +x "$INSTALL_DIR/launch-iloader.sh"
  fi

  cat > "$INSTALL_DIR/README-SideStore.txt" <<EOF
SideStore + PocketDesk iOS Setup
================================
Installed at: ${INSTALL_DIR}
iloader:      ${iloader_ver}
SideStore:    ${sidestore_ver}
PocketDesk:   ${pocketdesk_ver}

First-time setup (connect iPhone/iPad via USB to this computer)
---------------------------------------------------------------
1. Unlock your iPhone/iPad and tap "Trust" when prompted.
2. Launch iloader:
   - macOS: double-click launch-iloader.command (or open iloader.app)
   - Linux: run ./launch-iloader.sh
3. Sign in to iloader with your free Apple ID (+ 2FA code).
   (No \$99/yr Apple Developer account required.)
4. Select your iPhone/iPad and choose "Install SideStore".
   iloader automatically signs SideStore and creates the device pairing file.
   (If you want to install PocketDesk right away, you can also pick
   ipa/pocketdesk-client-ios-unsigned.ipa in iloader — or add it inside SideStore.)

On your iPhone / iPad
---------------------
5. Trust your developer certificate:
   Settings -> General -> VPN & Device Management -> <your Apple ID> -> Trust
6. Enable Developer Mode (iOS 16+, reboots once):
   Settings -> Privacy & Security -> Developer Mode -> On
7. Local VPN helper note (IMPORTANT):
   LocalDevVPN and StosVPN were REMOVED from the Apple App Store.
   - If you previously downloaded LocalDevVPN, redownload it from:
     App Store -> Profile icon -> Apps -> Not on this iPhone
   - Otherwise, install the free official "WireGuard" app from the App Store
     and use SideStore 0.7.0-alpha (re-run deploy-sidestore.sh with --sidestore-alpha):
       a. SideStore -> Settings -> User Customizations -> EMProxy (WireGuard) Server -> ON
       b. Tap "Export WireGuard Config" and import the .conf file into WireGuard
       c. Turn the WireGuard SideStore tunnel ON while refreshing/installing apps
   - Alternative with zero VPN apps: use AltStore Classic (scripts/deploy-altstore.sh).
8. Open SideStore -> Settings -> sign in with the same Apple ID.
9. Tap the "7 Days" button on SideStore to verify refresh works.
10. Add PocketDesk (if not already installed in step 4):
    In SideStore -> My Apps -> "+" -> choose pocketdesk-client-ios-unsigned.ipa.

Using SideStore alongside Tailscale
-----------------------------------
iOS allows only one active VPN at a time. While using PocketDesk remotely,
keep Tailscale ON. To refresh SideStore apps every <=7 days without manual
toggling, create an iOS Shortcuts automation (e.g. every 3 days at 3 AM or
when plugged into a charger, "Run Immediately"):
  1. Disconnect VPN -> Tailscale
  2. Connect VPN -> WireGuard (SideStore tunnel) [or LocalDevVPN if previously owned]
  3. Wait 5-10 seconds
  4. SideStore -> Refresh All Apps
  5. Wait 30-60 seconds
  6. Connect VPN -> Tailscale

Wake-on-LAN note on iOS
-----------------------
Free Apple IDs cannot broadcast to 255.255.255.255. In PocketDesk Host Settings,
use your subnet broadcast (e.g. 192.168.1.255) or your always-on WoL Proxy
(e.g. HomeAssistant-WoL-Proxy over Tailscale using the Pi's 100.x.y.z IP).

Free Apple ID limits
--------------------
- 7-day certificate expiry (refreshed anywhere by SideStore)
- 3 active sideloaded apps max (SideStore = 1, PocketDesk = 1, 1 spare)
- 10 App ID registrations per rolling 7-day window

iloader logs (macOS)
--------------------
  ~/Library/Application Support/me.nabdev.iloader/logs/
EOF
}

show_status() {
  info "SideStore Deployment Status (${OS_RAW} / ${ARCH_RAW})"
  echo "  Host:        $(hostname)"
  echo "  Install dir: ${INSTALL_DIR}"
  if [[ -f "$META_FILE" ]]; then
    ok "Metadata found:"
    sed 's/^/       /' "$META_FILE"
  else
    warn "No installation metadata found at ${META_FILE}"
  fi
  if [[ "$OS_RAW" == "Darwin" ]]; then
    if [[ -d "$APP_BUNDLE" ]]; then
      ok "iloader.app: ${APP_BUNDLE}"
    else
      warn "iloader.app not found at ${APP_BUNDLE}"
    fi
    if [[ -L "$APP_SYMLINK" ]]; then
      ok "Symlink: ${APP_SYMLINK} -> $(readlink "$APP_SYMLINK")"
    fi
  else
    if [[ -x "$LINUX_APPIMAGE" ]]; then
      ok "iloader.AppImage: ${LINUX_APPIMAGE}"
    else
      warn "iloader.AppImage not found at ${LINUX_APPIMAGE}"
    fi
  fi
  if [[ -d "$IPA_DIR" ]]; then
    echo "  IPAs in ${IPA_DIR}:"
    ls -lh "$IPA_DIR" | tail -n +2 | sed 's/^/       /' || true
  fi
  check_tailscale
  check_ios_usb
}

do_uninstall() {
  info "Uninstalling SideStore workspace from ${INSTALL_DIR}..."
  if [[ -L "$APP_SYMLINK" ]]; then
    local target
    target="$(readlink "$APP_SYMLINK")"
    if [[ "$target" == "$APP_BUNDLE" ]]; then
      rm -f "$APP_SYMLINK"
      ok "Removed symlink ${APP_SYMLINK}"
    fi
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

# ---------------------------------------------------------------------------
# Deploy
# ---------------------------------------------------------------------------
PARENT_DIR="$(dirname "$INSTALL_DIR")"
if [[ ! -d "$PARENT_DIR" ]]; then
  err "Parent directory does not exist: ${PARENT_DIR}"
  err "Make sure the target drive/volume is mounted and try again."
  exit 1
fi

info "Setting up SideStore workspace on $(hostname) (${OS_RAW} / ${ARCH_RAW})"
echo "  Install directory: ${INSTALL_DIR}"
mkdir -p "$IPA_DIR"

# 1. Install iloader (official SideStore companion installer + pairing file manager)
ILOADER_VER="unknown"
if [[ "$OS_RAW" == "Darwin" ]]; then
  info "Resolving latest iloader release (${ILOADER_REPO})..."
  IFS=$'\t' read -r ILOADER_VER ILOADER_ASSET ILOADER_URL ILOADER_SIZE < <(
    resolve_release_asset "$ILOADER_REPO" "latest" '^iloader-darwin-universal\.app\.tar\.gz$' "0"
  )
  ok "Found iloader ${ILOADER_VER} (${ILOADER_ASSET}, ${ILOADER_SIZE} B)"

  TMP_TAR="$(mktemp "${INSTALL_DIR}/.iloader.XXXXXX")"
  TMP_EXTRACT="$(mktemp -d "${INSTALL_DIR}/.iloader-extract.XXXXXX")"
  trap 'rm -rf "$TMP_TAR" "$TMP_EXTRACT"' EXIT

  info "Downloading ${ILOADER_ASSET}..."
  download_verified "$ILOADER_URL" "$TMP_TAR" "$ILOADER_SIZE"

  info "Extracting iloader.app into ${INSTALL_DIR}..."
  tar -xzf "$TMP_TAR" -C "$TMP_EXTRACT"
  EXTRACTED_APP="$(find "$TMP_EXTRACT" -maxdepth 2 -name '*.app' | head -n 1)"
  if [[ -z "$EXTRACTED_APP" ]]; then
    err "Could not locate .app bundle inside ${ILOADER_ASSET}"
    exit 1
  fi
  rm -rf "$APP_BUNDLE"
  mv "$EXTRACTED_APP" "$APP_BUNDLE"
  xattr -dr com.apple.quarantine "$APP_BUNDLE" 2>/dev/null || true
  rm -rf "$TMP_TAR" "$TMP_EXTRACT"
  trap - EXIT
  ok "Installed ${APP_BUNDLE}"

  if [[ "$SYMLINK_APPS" -eq 1 ]]; then
    ln -sfn "$APP_BUNDLE" "$APP_SYMLINK"
    ok "Linked ${APP_SYMLINK} -> ${APP_BUNDLE}"
  fi
elif [[ "$OS_RAW" == "Linux" ]]; then
  case "$ARCH_RAW" in
    x86_64|amd64) ILOADER_RE='^iloader-linux-amd64\.AppImage$' ;;
    aarch64|arm64) ILOADER_RE='^iloader-linux-aarch64\.AppImage$' ;;
    *) err "Unsupported Linux architecture for iloader AppImage: ${ARCH_RAW}"; exit 1 ;;
  esac
  info "Resolving latest iloader release (${ILOADER_REPO})..."
  IFS=$'\t' read -r ILOADER_VER ILOADER_ASSET ILOADER_URL ILOADER_SIZE < <(
    resolve_release_asset "$ILOADER_REPO" "latest" "$ILOADER_RE" "0"
  )
  ok "Found iloader ${ILOADER_VER} (${ILOADER_ASSET}, ${ILOADER_SIZE} B)"
  info "Downloading ${ILOADER_ASSET}..."
  download_verified "$ILOADER_URL" "$LINUX_APPIMAGE" "$ILOADER_SIZE"
  chmod +x "$LINUX_APPIMAGE"
  ok "Installed ${LINUX_APPIMAGE}"
else
  err "Unsupported OS: ${OS_RAW}. Use macOS or Linux."
  exit 1
fi

# 2. Download SideStore.ipa (for manual / offline import if needed)
SIDESTORE_VER="skipped"
if [[ "$SKIP_SIDESTORE" -eq 0 ]]; then
  SS_MODE="$SIDESTORE_TAG"
  SS_PRE="0"
  if [[ "$INCLUDE_ALPHA" -eq 1 ]]; then
    SS_MODE="stable"
    SS_PRE="1"
  fi
  info "Resolving SideStore IPA (${SIDESTORE_REPO}, mode=${SS_MODE})..."
  IFS=$'\t' read -r SIDESTORE_VER SS_ASSET SS_URL SS_SIZE < <(
    resolve_release_asset "$SIDESTORE_REPO" "$SS_MODE" '^SideStore\.ipa$' "$SS_PRE"
  )
  ok "Found SideStore ${SIDESTORE_VER} (${SS_ASSET}, ${SS_SIZE} B)"
  info "Downloading SideStore.ipa..."
  download_verified "$SS_URL" "$IPA_DIR/SideStore.ipa" "$SS_SIZE"
  ok "Saved ${IPA_DIR}/SideStore.ipa"
fi

# 3. Download PocketDesk unsigned iOS IPA
POCKETDESK_VER="skipped"
if [[ "$SKIP_POCKETDESK" -eq 0 ]]; then
  info "Resolving PocketDesk iOS IPA (${POCKETDESK_REPO}, tag=${POCKETDESK_TAG})..."
  IFS=$'\t' read -r POCKETDESK_VER PD_ASSET PD_URL PD_SIZE < <(
    resolve_release_asset "$POCKETDESK_REPO" "$POCKETDESK_TAG" '^pocketdesk-client-ios-unsigned\.ipa$' "0"
  )
  ok "Found PocketDesk ${POCKETDESK_VER} (${PD_ASSET}, ${PD_SIZE} B)"
  info "Downloading pocketdesk-client-ios-unsigned.ipa..."
  download_verified "$PD_URL" "$IPA_DIR/pocketdesk-client-ios-unsigned.ipa" "$PD_SIZE"
  ok "Saved ${IPA_DIR}/pocketdesk-client-ios-unsigned.ipa"
fi

# 4. Write launcher, guide, and metadata
write_helpers "$ILOADER_VER" "$SIDESTORE_VER" "$POCKETDESK_VER"
ok "Created helper launcher & README-SideStore.txt in ${INSTALL_DIR}"

# 5. Summary & environment checks
echo ""
info "Installation complete!"
show_status
echo ""
echo "Next steps:"
if [[ "$OS_RAW" == "Darwin" ]]; then
  echo "  1. Plug your iPhone/iPad into $(hostname) via USB, unlock it, and tap Trust."
  echo "  2. Open:  open \"${APP_BUNDLE}\""
  echo "     (or double-click \"${INSTALL_DIR}/launch-iloader.command\")"
else
  echo "  1. Ensure usbmuxd is running and plug your iPhone/iPad in via USB."
  echo "  2. Run:   \"${INSTALL_DIR}/launch-iloader.sh\""
fi
echo "  3. Sign in with your free Apple ID in iloader -> Install SideStore."
echo "  4. Install PocketDesk from: ${IPA_DIR}/pocketdesk-client-ios-unsigned.ipa"
echo "  5. Full guide: ${INSTALL_DIR}/README-SideStore.txt"

if [[ "$LAUNCH_AFTER" -eq 1 && "$OS_RAW" == "Darwin" ]]; then
  info "Opening iloader.app and ipa folder..."
  open "$APP_BUNDLE" || warn "Could not open GUI app (are you in a headless SSH session?)."
  open "$IPA_DIR" || true
fi
