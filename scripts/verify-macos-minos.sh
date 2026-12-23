#!/usr/bin/env bash
set -euo pipefail

# Verifies that a built macOS PocketDesk client .app bundle is compatible with
# macOS Monterey (12.0+) and contains universal (x86_64 + arm64) binaries.
# Usage: ./scripts/verify-macos-minos.sh [--allow-single-arch] <path/to/pocketdesk_client.app> [max_minos]

ALLOW_SINGLE_ARCH=0
if [[ "${1:-}" == "--allow-single-arch" ]]; then
  ALLOW_SINGLE_ARCH=1
  shift
fi

APP_PATH="${1:-}"
MAX_MINOS="${2:-12.0}"

if [[ -z "$APP_PATH" || ! -d "$APP_PATH/Contents" ]]; then
  echo "Usage: $0 [--allow-single-arch] <path/to/pocketdesk_client.app> [max_minos]" >&2
  exit 1
fi

APP_PATH="$(cd "$APP_PATH" && pwd)"

if [[ -d "$APP_PATH/Contents/Frameworks/objective_c.framework" ]]; then
  echo "ERROR: Found objective_c.framework inside $APP_PATH." >&2
  echo "Flutter native_assets currently builds it with hardcoded minos 13.0 (Flutter #145104)," >&2
  echo "which silently breaks launch on macOS Monterey (12.x)." >&2
  exit 1
fi

PLIST="$APP_PATH/Contents/Info.plist"
PLIST_MIN="$(defaults read "$PLIST" LSMinimumSystemVersion 2>/dev/null || true)"
if [[ -z "$PLIST_MIN" ]]; then
  echo "ERROR: Missing LSMinimumSystemVersion in $PLIST" >&2
  exit 1
fi

python3 - "$APP_PATH/Contents" "$MAX_MINOS" "$PLIST_MIN" "$ALLOW_SINGLE_ARCH" <<'PY'
import os
import subprocess
import sys

contents_dir, max_minos_str, plist_min_str, allow_single = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"

def parse_ver(s: str):
    parts = [int(x) for x in s.strip().split(".")[:3]]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)

max_minos = parse_ver(max_minos_str)
plist_min = parse_ver(plist_min_str)
if plist_min > max_minos:
    print(f"ERROR: Info.plist LSMinimumSystemVersion={plist_min_str} exceeds {max_minos_str}", file=sys.stderr)
    sys.exit(1)

errors = []
checked = 0
for root, _, files in os.walk(contents_dir):
    for f in files:
        p = os.path.join(root, f)
        if os.path.islink(p):
            continue
        if not os.access(p, os.X_OK) and not p.endswith(".dylib"):
            continue
        try:
            kind = subprocess.check_output(["file", p], text=True, stderr=subprocess.DEVNULL)
        except Exception:
            continue
        if "Mach-O" not in kind:
            continue

        checked += 1
        rel = os.path.relpath(p, contents_dir)
        lipo = subprocess.check_output(["lipo", "-info", p], text=True, stderr=subprocess.DEVNULL).strip()
        archs = set(lipo.split(":")[-1].strip().split())
        if not allow_single and not {"x86_64", "arm64"}.issubset(archs):
            errors.append(f"{rel}: expected universal x86_64+arm64, found {sorted(archs)}")

        otool = subprocess.check_output(["otool", "-l", p], text=True, stderr=subprocess.DEVNULL)
        minos_vals = []
        for line in otool.splitlines():
            stripped = line.strip()
            if stripped.startswith("minos "):
                minos_vals.append(stripped.split()[1])
        if not minos_vals:
            # Older Mach-O using LC_VERSION_MIN_MACOSX
            lines = otool.splitlines()
            for idx, line in enumerate(lines):
                if "LC_VERSION_MIN_MACOSX" in line:
                    for j in range(idx + 1, min(idx + 6, len(lines))):
                        s = lines[j].strip()
                        if s.startswith("version "):
                            minos_vals.append(s.split()[1])
                            break
        if not minos_vals:
            errors.append(f"{rel}: could not determine minimum macOS version")
        for mv in minos_vals:
            if parse_ver(mv) > max_minos:
                errors.append(f"{rel}: minos {mv} exceeds allowed {max_minos_str}")

print(f"Checked {checked} Mach-O binaries (LSMinimumSystemVersion={plist_min_str}, max={max_minos_str}).")
if checked == 0:
    print("ERROR: No Mach-O binaries found.", file=sys.stderr)
    sys.exit(1)
if errors:
    for err in errors:
        print(f"ERROR: {err}", file=sys.stderr)
    sys.exit(1)
PY

if ! codesign --verify --deep --strict "$APP_PATH"; then
  echo "ERROR: codesign verification failed for $APP_PATH" >&2
  exit 1
fi

echo "OK: $APP_PATH passed macOS ${MAX_MINOS}+ universal & signature verification."
