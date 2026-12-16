#!/usr/bin/env bash
set -euo pipefail

# PocketDesk Flutter Client installer/builder.
# Usage:
#   ./scripts/install-client.sh [--android] [--macos] [--ios] [--linux] [--skip-tests]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIENT_DIR="$ROOT_DIR/client"
FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" && -x "/Volumes/SamsungT7/Applications/flutter/bin/flutter" ]]; then
  FLUTTER_BIN="/Volumes/SamsungT7/Applications/flutter/bin/flutter"
fi

BUILD_ANDROID=0
BUILD_MACOS=0
BUILD_IOS=0
BUILD_LINUX=0
SKIP_TESTS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --android) BUILD_ANDROID=1; shift ;;
    --macos)   BUILD_MACOS=1; shift ;;
    --ios)     BUILD_IOS=1; shift ;;
    --linux)   BUILD_LINUX=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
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

if [[ -z "$FLUTTER_BIN" || ! -x "$FLUTTER_BIN" ]]; then
  echo "Error: Flutter SDK not found in PATH (or FLUTTER_BIN)." >&2
  exit 1
fi

# Default target based on current host OS if none specified.
if [[ "$BUILD_ANDROID" -eq 0 && "$BUILD_MACOS" -eq 0 && "$BUILD_IOS" -eq 0 && "$BUILD_LINUX" -eq 0 ]]; then
  case "$(uname -s)" in
    Darwin) BUILD_MACOS=1 ;;
    Linux)  BUILD_LINUX=1 ;;
    *)      BUILD_ANDROID=1 ;;
  esac
fi

cd "$CLIENT_DIR"
echo "==> Fetching Flutter dependencies ($("$FLUTTER_BIN" --version | head -n 1))..."
"$FLUTTER_BIN" pub get

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "==> Running flutter analyze & tests..."
  "$FLUTTER_BIN" analyze --no-pub --no-fatal-infos
  "$FLUTTER_BIN" test --no-pub
fi

if [[ "$BUILD_ANDROID" -eq 1 ]]; then
  echo "==> Building Android Debug APK..."
  "$FLUTTER_BIN" build apk --debug --no-pub
  echo "APK ready: $CLIENT_DIR/build/app/outputs/flutter-apk/app-debug.apk"
fi

if [[ "$BUILD_MACOS" -eq 1 ]]; then
  echo "==> Building macOS Debug app (CocoaPods mode)..."
  "$FLUTTER_BIN" config --no-enable-swift-package-manager >/dev/null
  "$FLUTTER_BIN" build macos --debug --no-pub
  echo "macOS app ready: $CLIENT_DIR/build/macos/Build/Products/Debug/pocketdesk_client.app"
fi

if [[ "$BUILD_IOS" -eq 1 ]]; then
  echo "==> Building iOS Debug bundle (--no-codesign)..."
  "$FLUTTER_BIN" build ios --debug --no-codesign --no-pub
  echo "iOS Runner compiled cleanly. Open client/ios/Runner.xcworkspace in Xcode to sign with your Team."
fi

if [[ "$BUILD_LINUX" -eq 1 ]]; then
  echo "==> Building Linux Debug bundle..."
  "$FLUTTER_BIN" build linux --debug --no-pub
fi
