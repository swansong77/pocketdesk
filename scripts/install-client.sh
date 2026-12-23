#!/usr/bin/env bash
set -euo pipefail

# PocketDesk Flutter Client installer/builder.
# Usage:
#   ./scripts/install-client.sh [--android] [--macos] [--ios] [--ios-ipa] [--linux] [--skip-tests]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIENT_DIR="$ROOT_DIR/client"
XCRUN_SHIM_DIR=""
cleanup() {
  if [[ -n "$XCRUN_SHIM_DIR" ]]; then
    rm -rf "$XCRUN_SHIM_DIR"
  fi
}
trap cleanup EXIT

FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" && -x "/Volumes/SamsungT7/Applications/flutter/bin/flutter" ]]; then
  FLUTTER_BIN="/Volumes/SamsungT7/Applications/flutter/bin/flutter"
fi

if [[ -z "${PUB_CACHE:-}" && -d "/Volumes/SamsungT7/Applications/.pub-cache" ]]; then
  export PUB_CACHE="/Volumes/SamsungT7/Applications/.pub-cache"
fi

BUILD_ANDROID=0
BUILD_MACOS=0
BUILD_IOS=0
BUILD_IOS_IPA=0
BUILD_LINUX=0
SKIP_TESTS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --android) BUILD_ANDROID=1; shift ;;
    --macos)   BUILD_MACOS=1; shift ;;
    --ios)     BUILD_IOS=1; shift ;;
    --ios-ipa) BUILD_IOS_IPA=1; shift ;;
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
if [[ "$BUILD_ANDROID" -eq 0 && "$BUILD_MACOS" -eq 0 && "$BUILD_IOS" -eq 0 && "$BUILD_IOS_IPA" -eq 0 && "$BUILD_LINUX" -eq 0 ]]; then
  case "$(uname -s)" in
    Darwin) BUILD_MACOS=1 ;;
    Linux)  BUILD_LINUX=1 ;;
    *)      BUILD_ANDROID=1 ;;
  esac
fi

if [[ "$BUILD_MACOS" -eq 1 || "$BUILD_IOS" -eq 1 || "$BUILD_IOS_IPA" -eq 1 ]]; then
  ACTIVE_DEV_DIR="$(env -u DEVELOPER_DIR xcode-select -p 2>/dev/null || true)"
  if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    if [[ -z "$ACTIVE_DEV_DIR" || "$ACTIVE_DEV_DIR" == "/Library/Developer/CommandLineTools" ]]; then
      if [[ -d "/Volumes/SamsungT7/Applications/Xcode.app/Contents/Developer" ]]; then
        export DEVELOPER_DIR="/Volumes/SamsungT7/Applications/Xcode.app/Contents/Developer"
      fi
    fi
  else
    export DEVELOPER_DIR
  fi

  if [[ -n "${DEVELOPER_DIR:-}" && -d "$DEVELOPER_DIR" && "$DEVELOPER_DIR" != "$ACTIVE_DEV_DIR" ]]; then
    XCRUN_SHIM_DIR="$(mktemp -d)"
    printf '#!/usr/bin/env bash\nexport DEVELOPER_DIR=%q\nexec /usr/bin/xcrun "$@"\n' "$DEVELOPER_DIR" > "$XCRUN_SHIM_DIR/xcrun"
    chmod +x "$XCRUN_SHIM_DIR/xcrun"
    export PATH="$XCRUN_SHIM_DIR:$PATH"
  fi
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
  "$ROOT_DIR/scripts/verify-macos-minos.sh" --allow-single-arch "$CLIENT_DIR/build/macos/Build/Products/Debug/pocketdesk_client.app"
  echo "macOS app ready: $CLIENT_DIR/build/macos/Build/Products/Debug/pocketdesk_client.app"
fi

if [[ "$BUILD_IOS" -eq 1 ]]; then
  echo "==> Building iOS Debug bundle (--no-codesign)..."
  "$FLUTTER_BIN" config --no-enable-swift-package-manager >/dev/null
  "$FLUTTER_BIN" build ios --debug --no-codesign --no-pub
  echo "iOS Runner compiled cleanly. Open client/ios/Runner.xcworkspace in Xcode to sign with your Team."
fi

if [[ "$BUILD_IOS_IPA" -eq 1 ]]; then
  echo "==> Building & packaging unsigned iOS .ipa..."
  FLUTTER_BIN="$FLUTTER_BIN" "$ROOT_DIR/scripts/ios-unsigned-ipa.sh" --no-pub
fi

if [[ "$BUILD_LINUX" -eq 1 ]]; then
  echo "==> Building Linux Debug bundle..."
  "$FLUTTER_BIN" build linux --debug --no-pub
fi
