#!/usr/bin/env bash
set -euo pipefail

# Convenience launcher for PocketDesk Host Agent (`pd-agent`).
# Usage:
#   ./scripts/pair-and-serve.sh [--proxy] [--port 47989] [--name MyPC] [--mac AA:BB:CC:DD:EE:FF]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_DIR="$ROOT_DIR/host"
PORT=47989
PROXY_ONLY=0
EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --proxy)
      PROXY_ONLY=1
      shift
      ;;
    --port)
      PORT="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '4,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

CARGO_BIN="${CARGO_HOME:-$HOME/.cargo}/bin/cargo"
if [[ ! -x "$CARGO_BIN" ]]; then
  CARGO_BIN="$(command -v cargo || true)"
fi

MODE_FLAG="--serve"
if [[ "$PROXY_ONLY" -eq 1 ]]; then
  MODE_FLAG="--headless-proxy"
fi

if command -v pd-agent >/dev/null 2>&1; then
  exec pd-agent --setup-check --print-qr "$MODE_FLAG" --port "$PORT" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
fi

exec "$CARGO_BIN" run --manifest-path "$HOST_DIR/Cargo.toml" --release -p pd-agent -- \
  --setup-check --print-qr "$MODE_FLAG" --port "$PORT" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
