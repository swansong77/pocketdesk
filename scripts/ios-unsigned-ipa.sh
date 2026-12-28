#!/usr/bin/env bash
set -euo pipefail

# PocketDesk unsigned iOS .ipa builder & packager (zero-fee, for AltStore / Sideloadly).
# Usage:
#   ./scripts/ios-unsigned-ipa.sh [--output <path>] [--no-pub] [--help] [output_path]
#
# Defaults:
#   Output: client/build/ios/pocketdesk-client-ios-unsigned.ipa

CALLER_PWD="$(pwd)"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIENT_DIR="$ROOT_DIR/client"
IOS_DIR="$CLIENT_DIR/ios"

XCRUN_SHIM_DIR=""
STAGE_DIR=""
cleanup() {
  if [[ -n "$STAGE_DIR" ]]; then
    rm -rf "$STAGE_DIR"
  fi
  if [[ -n "$XCRUN_SHIM_DIR" ]]; then
    rm -rf "$XCRUN_SHIM_DIR"
  fi
}
trap cleanup EXIT

OUTPUT_IPA="$CLIENT_DIR/build/ios/pocketdesk-client-ios-unsigned.ipa"
OUTPUT_SET=0
NO_PUB=0

usage() {
  sed -n '4,9p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--output)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "Error: $1 requires a non-empty output file path." >&2
        exit 1
      fi
      OUTPUT_IPA="$2"
      OUTPUT_SET=1
      shift 2
      ;;
    --no-pub)
      NO_PUB=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ "$OUTPUT_SET" -eq 0 ]]; then
        if [[ -z "$1" ]]; then
          echo "Error: output file path must not be empty." >&2
          exit 1
        fi
        OUTPUT_IPA="$1"
        OUTPUT_SET=1
        shift
      else
        echo "Unexpected argument: $1" >&2
        usage >&2
        exit 1
      fi
      ;;
  esac
done

if [[ "$OUTPUT_IPA" != /* ]]; then
  OUTPUT_IPA="$CALLER_PWD/$OUTPUT_IPA"
fi

FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" && -x "/Volumes/SamsungT7/Applications/flutter/bin/flutter" ]]; then
  FLUTTER_BIN="/Volumes/SamsungT7/Applications/flutter/bin/flutter"
fi

if [[ -z "$FLUTTER_BIN" || ! -x "$FLUTTER_BIN" ]]; then
  echo "Error: Flutter SDK not found in PATH (or FLUTTER_BIN)." >&2
  exit 1
fi

if [[ -z "${PUB_CACHE:-}" && -d "/Volumes/SamsungT7/Applications/.pub-cache" ]]; then
  export PUB_CACHE="/Volumes/SamsungT7/Applications/.pub-cache"
fi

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

POD_BIN="${POD_BIN:-$(command -v pod || true)}"
if [[ -z "$POD_BIN" ]]; then
  for candidate in /opt/homebrew/bin/pod /usr/local/bin/pod; do
    if [[ -x "$candidate" ]]; then
      POD_BIN="$candidate"
      break
    fi
  done
fi

echo "==> Using Flutter: $FLUTTER_BIN"
if [[ -n "${DEVELOPER_DIR:-}" ]]; then
  echo "==> Using DEVELOPER_DIR: $DEVELOPER_DIR"
fi

cd "$CLIENT_DIR"
"$FLUTTER_BIN" config --no-enable-swift-package-manager >/dev/null

if [[ "$NO_PUB" -eq 0 ]]; then
  echo "==> Fetching Flutter dependencies..."
  "$FLUTTER_BIN" pub get
fi

cd "$IOS_DIR"
if [[ ! -f "Podfile.lock" || ! -f "Pods/Manifest.lock" ]] || ! cmp -s "Podfile.lock" "Pods/Manifest.lock"; then
  if [[ -z "$POD_BIN" || ! -x "$POD_BIN" ]]; then
    echo "Error: CocoaPods ('pod') not found in PATH." >&2
    exit 1
  fi
  echo "==> Syncing CocoaPods (pod install)..."
  "$POD_BIN" install
fi

cd "$CLIENT_DIR"
echo "==> Building unsigned Release iOS app bundle (--release --no-codesign)..."
"$FLUTTER_BIN" build ios --release --no-codesign --no-pub

APP_BUNDLE="$CLIENT_DIR/build/ios/iphoneos/Runner.app"
if [[ ! -d "$APP_BUNDLE" || ! -f "$APP_BUNDLE/Info.plist" ]]; then
  echo "Error: Expected Runner.app not found at $APP_BUNDLE" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d)"

mkdir -p "$STAGE_DIR/Payload"
cp -R "$APP_BUNDLE" "$STAGE_DIR/Payload/Runner.app"
chmod -R a+rX "$STAGE_DIR/Payload"
find "$STAGE_DIR/Payload" -name "_CodeSignature" -exec rm -rf {} +
for fw in "$STAGE_DIR/Payload/Runner.app/Frameworks"/*.framework; do
  [[ -d "$fw" ]] || continue
  fw_name="$(basename "$fw" .framework)"
  if [[ -f "$fw/$fw_name" ]]; then
    codesign --remove-signature "$fw/$fw_name" 2>/dev/null || true
  fi
done
if [[ "$(find "$STAGE_DIR/Payload" ! -perm -o+r | wc -l | tr -d ' ')" -ne 0 ]]; then
  echo "Error: Verification failed — unreadable files remain in Payload" >&2
  exit 1
fi
if [[ "$(find "$STAGE_DIR/Payload" -name "_CodeSignature" | wc -l | tr -d ' ')" -ne 0 ]]; then
  echo "Error: Verification failed — stale _CodeSignature remains in Payload" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUTPUT_IPA")"
rm -f "$OUTPUT_IPA"

echo "==> Packaging unsigned .ipa -> $OUTPUT_IPA..."
(
  cd "$STAGE_DIR"
  zip -qry "$OUTPUT_IPA" Payload
)

echo "==> Verifying .ipa archive contents..."
IPA_LISTING="$(unzip -l "$OUTPUT_IPA")"
if ! printf '%s\n' "$IPA_LISTING" | grep -qE 'Payload/Runner\.app/Info\.plist$'; then
  echo "Error: Verification failed — Payload/Runner.app/Info.plist missing in $OUTPUT_IPA" >&2
  exit 1
fi
if ! printf '%s\n' "$IPA_LISTING" | grep -qE 'Payload/Runner\.app/Runner$'; then
  echo "Error: Verification failed — Payload/Runner.app/Runner binary missing in $OUTPUT_IPA" >&2
  exit 1
fi

IPA_SIZE="$(du -sh "$OUTPUT_IPA" | awk '{print $1}')"
echo ""
echo "Unsigned iOS .ipa ready: $OUTPUT_IPA ($IPA_SIZE)"
echo "Sideload note: Install on your iPhone/iPad with a free Personal Apple ID via AltStore or Sideloadly (7-day re-sign)."
