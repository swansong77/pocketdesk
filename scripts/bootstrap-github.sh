#!/usr/bin/env bash
set -euo pipefail

# Remote GitHub installer for PocketDesk (macOS & Linux).
# One-liner usage:
#   curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/bootstrap-github.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/bootstrap-github.sh | bash -s -- --proxy-service
#   curl -fsSL https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/bootstrap-github.sh | bash -s -- --client

REPO="swansong77/pocketdesk"
BRANCH="main"
INSTALL_MODE="host"
INSTALL_PROXY=0
FORCE_SOURCE=0
PREFIX="${POCKETDESK_PREFIX:-/usr/local/bin}"
SRC_DIR="${POCKETDESK_DIR:-$HOME/.pocketdesk}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --client)        INSTALL_MODE="client"; shift ;;
    --host)          INSTALL_MODE="host"; shift ;;
    --proxy-service) INSTALL_PROXY=1; shift ;;
    --source)        FORCE_SOURCE=1; shift ;;
    --prefix)        PREFIX="$2"; shift 2 ;;
    -h|--help)
      sed -n '3,8p' "$0" | sed 's/^# \{0,1\}//'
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

release_asset_for_host() {
  case "${OS_RAW}:${ARCH_RAW}" in
    Darwin:arm64)  echo "pocketdesk-host-macos-arm64.tar.gz" ;;
    Linux:x86_64)  echo "pocketdesk-host-linux-x86_64.tar.gz" ;;
    *)             echo "" ;;
  esac
}

install_from_source() {
  if ! command -v git >/dev/null 2>&1; then
    echo "Error: git is required for source install." >&2
    exit 1
  fi
  if [[ -d "$SRC_DIR/.git" ]]; then
    echo "==> Updating existing clone in $SRC_DIR..."
    git -C "$SRC_DIR" fetch --depth 1 origin "$BRANCH"
    git -C "$SRC_DIR" checkout -B "$BRANCH" "origin/$BRANCH"
  else
    echo "==> Cloning https://github.com/$REPO.git ($BRANCH) into $SRC_DIR..."
    git clone --depth 1 --branch "$BRANCH" "https://github.com/$REPO.git" "$SRC_DIR"
  fi

  if [[ "$INSTALL_MODE" == "client" ]]; then
    "$SRC_DIR/scripts/install-client.sh"
  else
    local args=(--prefix "$PREFIX" --skip-tests)
    if [[ "$INSTALL_PROXY" -eq 1 ]]; then
      args+=(--proxy-service)
    fi
    "$SRC_DIR/scripts/install-host.sh" "${args[@]}"
  fi
}

if [[ "$INSTALL_MODE" == "host" && "$FORCE_SOURCE" -eq 0 ]]; then
  ASSET="$(release_asset_for_host)"
  if [[ -n "$ASSET" ]]; then
    URL="https://github.com/$REPO/releases/latest/download/$ASSET"
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    echo "==> Checking GitHub Releases for prebuilt $ASSET..."
    if curl -fsSL "$URL" -o "$TMP_DIR/$ASSET" 2>/dev/null; then
      tar -xzf "$TMP_DIR/$ASSET" -C "$TMP_DIR"
      mkdir -p "$PREFIX" 2>/dev/null || true
      if [[ -w "$PREFIX" ]]; then
        install -m 0755 "$TMP_DIR/pd-agent" "$PREFIX/pd-agent"
      else
        sudo install -m 0755 "$TMP_DIR/pd-agent" "$PREFIX/pd-agent"
      fi
      echo "==> Installed prebuilt pd-agent to $PREFIX/pd-agent"
      "$PREFIX/pd-agent" --setup-check || true
      echo "Start hosting: pd-agent --serve --print-qr"
      exit 0
    fi
    echo "==> No matching prebuilt release asset yet; falling back to source build..."
  fi
fi

install_from_source
