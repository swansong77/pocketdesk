#!/usr/bin/env bash
set -euo pipefail

# PocketDesk x86_64/Rosetta iOS Simulator build & launch helper (zero-fee).
# Usage:
#   ./scripts/ios-sim-x86.sh [--build-only] [--no-pub] [--device <udid-or-name>] [--help]
#
# Notes:
#   - Uses Debug configuration (Profile/Release in Runner.xcodeproj target iphoneos only).
#   - Excludes arm64 simulator slices via client/ios/Podfile so GoogleMLKit links under x86_64.
#   - Automatically falls back to xcodebuild x86_64 iphonesimulator compile verification when
#     the host CoreSimulator service is out of date or no bootable iOS Simulator runtime exists.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIENT_DIR="$ROOT_DIR/client"
IOS_DIR="$CLIENT_DIR/ios"

XCRUN_SHIM_DIR=""
cleanup() {
  if [[ -n "$XCRUN_SHIM_DIR" ]]; then
    rm -rf "$XCRUN_SHIM_DIR"
  fi
}
trap cleanup EXIT

BUILD_ONLY=0
NO_PUB=0
TARGET_DEVICE=""

usage() {
  sed -n '4,12p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-only)
      BUILD_ONLY=1
      shift
      ;;
    --no-pub)
      NO_PUB=1
      shift
      ;;
    -d|--device)
      if [[ $# -lt 2 ]]; then
        echo "Error: $1 requires a device UDID or name." >&2
        exit 1
      fi
      TARGET_DEVICE="$2"
      shift 2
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
      if [[ -z "$TARGET_DEVICE" ]]; then
        TARGET_DEVICE="$1"
        shift
      else
        echo "Unexpected argument: $1" >&2
        usage >&2
        exit 1
      fi
      ;;
  esac
done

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

run_x86_sim_build() {
  echo "==> Running x86_64 iOS Simulator compile verification (Debug / iphonesimulator)..."
  cd "$IOS_DIR"
  xcodebuild \
    -workspace Runner.xcworkspace \
    -scheme Runner \
    -configuration Debug \
    -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' \
    ARCHS=x86_64 \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO \
    build
  echo ""
  echo "x86_64 iOS Simulator Debug build succeeded."
}

if [[ "$BUILD_ONLY" -eq 1 ]]; then
  run_x86_sim_build
  exit 0
fi

echo "==> Probing iOS Simulator runtimes and devices..."
ACTIVE_XCODE_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"

set +e
FIRST_LAUNCH_OUT="$(xcodebuild -checkFirstLaunchStatus 2>&1)"
FIRST_LAUNCH_RC=$?
set -e

CORESIM_PLIST="/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/Info.plist"
CORESIM_CUR=""
if [[ -f "$CORESIM_PLIST" ]]; then
  CORESIM_CUR="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$CORESIM_PLIST" 2>/dev/null || true)"
fi

CORESIM_EXP=""
if [[ -n "$ACTIVE_XCODE_DIR" && -f "$ACTIVE_XCODE_DIR/usr/bin/simctl" ]]; then
  CORESIM_EXP="$(sed -n 's/^EXPECTED_VERSION="\([^"]*\)"/\1/p' "$ACTIVE_XCODE_DIR/usr/bin/simctl" | head -n 1 || true)"
fi

CORESIM_VERSION_OLD=0
if [[ -n "$CORESIM_CUR" && -n "$CORESIM_EXP" ]]; then
  if ruby -e 'exit(Gem::Version.new(ARGV[0]) < Gem::Version.new(ARGV[1]) ? 0 : 1)' "$CORESIM_CUR" "$CORESIM_EXP" 2>/dev/null; then
    CORESIM_VERSION_OLD=1
  fi
fi

if [[ "$CORESIM_VERSION_OLD" -eq 1 || "$FIRST_LAUNCH_RC" -ne 0 ]]; then
  echo "" >&2
  echo "[WARNING] iOS Simulator runtime cannot be booted on this host (CoreSimulator out of date or Xcode first-launch incomplete)." >&2
  if [[ -n "$CORESIM_CUR" || -n "$CORESIM_EXP" ]]; then
    echo "  Host CoreSimulator CFBundleVersion: ${CORESIM_CUR:-unknown} (Xcode requires ${CORESIM_EXP:-unknown}; e.g. 1174.21.0 vs 1215.3.0)." >&2
  fi
  echo "  xcodebuild -checkFirstLaunchStatus exited with code $FIRST_LAUNCH_RC." >&2
  if [[ -n "$FIRST_LAUNCH_OUT" ]]; then
    printf '%s\n' "$FIRST_LAUNCH_OUT" | sed 's/^/    /' >&2
  fi
  DIRECT_SIMCTL="/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"
  if [[ -x "$DIRECT_SIMCTL" ]]; then
    DIRECT_SIMCTL_OUT="$("$DIRECT_SIMCTL" list devices 2>&1 || true)"
    if [[ -n "$DIRECT_SIMCTL_OUT" ]]; then
      echo "  Direct CoreSimulator simctl output:" >&2
      printf '%s\n' "$DIRECT_SIMCTL_OUT" | head -n 15 | sed 's/^/    /' >&2
    fi
  fi
  echo "" >&2
  echo "==> Falling back to x86_64 iphonesimulator xcodebuild compile verification..." >&2
  run_x86_sim_build
  exit 0
fi

run_with_timeout() {
  local timeout_s="$1"
  shift
  local out_file
  out_file="$(mktemp)"
  "$@" >"$out_file" 2>&1 &
  local cmd_pid=$!
  local elapsed=0
  while kill -0 "$cmd_pid" 2>/dev/null; do
    if [[ "$elapsed" -ge "$timeout_s" ]]; then
      kill -TERM "$cmd_pid" 2>/dev/null || true
      sleep 1
      kill -KILL "$cmd_pid" 2>/dev/null || true
      wait "$cmd_pid" 2>/dev/null || true
      cat "$out_file"
      rm -f "$out_file"
      return 124
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  local rc=0
  wait "$cmd_pid" || rc=$?
  cat "$out_file"
  rm -f "$out_file"
  return "$rc"
}

set +e
SIMCTL_DEVICES_OUT="$(run_with_timeout 15 xcrun simctl list devices available)"
SIMCTL_DEVICES_RC=$?
set -e

CORESIM_MISMATCH=0
if [[ "$SIMCTL_DEVICES_RC" -ne 0 ]] || printf '%s\n' "$SIMCTL_DEVICES_OUT" | grep -qiE \
  "CoreSimulator is out of date|DVTCoreSimulatorAdditionsErrorDomain|CoreSimulatorService connection became invalid|Unable to discover any Simulator runtimes|Unable to locate device set"; then
  CORESIM_MISMATCH=1
fi

if [[ "$CORESIM_MISMATCH" -eq 1 ]]; then
  echo "" >&2
  echo "[WARNING] iOS Simulator runtime cannot be booted on this host (CoreSimulator mismatch / unavailable)." >&2
  echo "  Known host mismatch on macOS 27.2.1 + Xcode 27.3: CoreSimulator 1174.21.0 vs required 1215.3.0." >&2
  echo "  Exact simctl output (exit $SIMCTL_DEVICES_RC):" >&2
  printf '%s\n' "$SIMCTL_DEVICES_OUT" | sed 's/^/    /' >&2
  echo "" >&2
  echo "==> Falling back to x86_64 iphonesimulator xcodebuild compile verification..." >&2
  run_x86_sim_build
  exit 0
fi

# Check that at least one iOS Simulator runtime is actually present & available.
set +e
SIMCTL_RUNTIMES_OUT="$(run_with_timeout 15 xcrun simctl list runtimes available)"
SIMCTL_RUNTIMES_RC=$?
set -e

if [[ "$SIMCTL_RUNTIMES_RC" -ne 0 ]] || ! printf '%s\n' "$SIMCTL_RUNTIMES_OUT" | grep -q "iOS "; then
  echo "" >&2
  echo "[WARNING] No bootable iOS Simulator runtime found via xcrun simctl." >&2
  if [[ -n "$SIMCTL_RUNTIMES_OUT" ]]; then
    printf '%s\n' "$SIMCTL_RUNTIMES_OUT" | sed 's/^/    /' >&2
  fi
  echo "==> Falling back to x86_64 iphonesimulator xcodebuild compile verification..." >&2
  run_x86_sim_build
  exit 0
fi

# Resolve simulator UDID (either requested device or first available iPhone).
SIM_UDID=""
if [[ -n "$TARGET_DEVICE" ]]; then
  if [[ "$TARGET_DEVICE" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
    SIM_UDID="$TARGET_DEVICE"
  else
    SIM_UDID="$(printf '%s\n' "$SIMCTL_DEVICES_OUT" | grep -F "$TARGET_DEVICE" | grep -Eo '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' | head -n 1 || true)"
  fi
fi

if [[ -z "$SIM_UDID" ]]; then
  SIM_UDID="$(printf '%s\n' "$SIMCTL_DEVICES_OUT" | grep -E "iPhone " | grep -Eo '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' | head -n 1 || true)"
fi

if [[ -z "$SIM_UDID" ]]; then
  echo "[WARNING] No available iPhone Simulator device found; falling back to x86_64 build verification." >&2
  run_x86_sim_build
  exit 0
fi

echo "==> Booting Simulator device $SIM_UDID (x86_64 / Rosetta)..."
xcrun simctl boot "$SIM_UDID" >/dev/null 2>&1 || true
if command -v arch >/dev/null 2>&1 && [[ "$(uname -m)" == "arm64" ]]; then
  arch -x86_64 open -a Simulator >/dev/null 2>&1 || open -a Simulator >/dev/null 2>&1 || true
else
  open -a Simulator >/dev/null 2>&1 || true
fi

cd "$CLIENT_DIR"
echo "==> Launching PocketDesk on Simulator ($SIM_UDID) via Flutter Debug..."
if command -v arch >/dev/null 2>&1 && [[ "$(uname -m)" == "arm64" ]]; then
  arch -x86_64 "$FLUTTER_BIN" run --debug --no-pub -d "$SIM_UDID"
else
  "$FLUTTER_BIN" run --debug --no-pub -d "$SIM_UDID"
fi
