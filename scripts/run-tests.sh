#!/usr/bin/env bash
set -euo pipefail

# Unified test runner for PocketDesk (Rust host + Flutter client).
# Usage:
#   ./scripts/run-tests.sh [--host-only] [--client-only] [--cross] [--no-cross] [--update-goldens]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_DIR="$ROOT_DIR/host"
CLIENT_DIR="$ROOT_DIR/client"

RUN_HOST=1
RUN_CLIENT=1
RUN_CROSS="auto"
UPDATE_GOLDENS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host-only)      RUN_CLIENT=0; shift ;;
    --client-only)    RUN_HOST=0; shift ;;
    --cross)          RUN_CROSS=1; shift ;;
    --no-cross)       RUN_CROSS=0; shift ;;
    --update-goldens) UPDATE_GOLDENS=1; shift ;;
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

CARGO_BIN="${CARGO_HOME:-$HOME/.cargo}/bin/cargo"
if [[ ! -x "$CARGO_BIN" ]]; then
  CARGO_BIN="$(command -v cargo || true)"
fi

FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" && -x "/Volumes/SamsungT7/Applications/flutter/bin/flutter" ]]; then
  FLUTTER_BIN="/Volumes/SamsungT7/Applications/flutter/bin/flutter"
fi

if [[ "$RUN_HOST" -eq 1 ]]; then
  if [[ -z "$CARGO_BIN" || ! -x "$CARGO_BIN" ]]; then
    echo "Error: cargo not found." >&2
    exit 1
  fi
  echo "==> [Host] Checking shell script syntax..."
  bash -n "$ROOT_DIR"/scripts/*.sh

  echo "==> [Host] Running cargo test --workspace..."
  "$CARGO_BIN" test --manifest-path "$HOST_DIR/Cargo.toml" --workspace

  echo "==> [Host] Running pd-agent --setup-check..."
  "$CARGO_BIN" run --manifest-path "$HOST_DIR/Cargo.toml" -p pd-agent -- --setup-check

  RUSTUP_BIN="${RUSTUP_BIN:-$(dirname "$CARGO_BIN")/rustup}"
  if [[ "$RUN_CROSS" == "auto" && -x "$RUSTUP_BIN" ]]; then
    if "$RUSTUP_BIN" target list --installed 2>/dev/null | grep -q "x86_64-pc-windows-gnu"; then
      RUN_CROSS=1
    else
      RUN_CROSS=0
    fi
  fi

  if [[ "$RUN_CROSS" -eq 1 ]]; then
    echo "==> [Host] Cross-checking x86_64-pc-windows-gnu workspace (bins + tests)..."
    "$CARGO_BIN" check --manifest-path "$HOST_DIR/Cargo.toml" --target x86_64-pc-windows-gnu --workspace --tests

    echo "==> [Host] Cross-checking x86_64-unknown-linux-gnu platform crates..."
    "$CARGO_BIN" check --manifest-path "$HOST_DIR/Cargo.toml" --target x86_64-unknown-linux-gnu \
      -p pd-capture -p pd-input -p pd-system
  fi
fi

if [[ "$RUN_CLIENT" -eq 1 ]]; then
  if [[ -z "$FLUTTER_BIN" || ! -x "$FLUTTER_BIN" ]]; then
    echo "Error: flutter not found." >&2
    exit 1
  fi
  cd "$CLIENT_DIR"
  echo "==> [Client] Running flutter analyze..."
  "$FLUTTER_BIN" analyze --no-pub --no-fatal-infos

  if [[ "$UPDATE_GOLDENS" -eq 1 ]]; then
    echo "==> [Client] Updating golden PNGs..."
    "$FLUTTER_BIN" test --no-pub --update-goldens test/widget_ui_preview_test.dart
  fi

  echo "==> [Client] Running flutter test..."
  "$FLUTTER_BIN" test --no-pub
fi

echo ""
echo "All requested PocketDesk checks passed."
