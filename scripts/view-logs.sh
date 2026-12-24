#!/usr/bin/env bash
# PocketDesk Host / Server Log Viewer (macOS, Linux, Home Assistant OS).
#
# Usage:
#   ./scripts/view-logs.sh                  # Show last 100 lines
#   ./scripts/view-logs.sh -f               # Follow live logs
#   ./scripts/view-logs.sh -n 200 --errors  # Show last 200 warning/error lines
#   ./scripts/view-logs.sh --clear          # Safely truncate oversized macOS log files
set -euo pipefail

LINES=100
FOLLOW=0
ERRORS_ONLY=0
CLEAR=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--lines) LINES="${2:?missing line count}"; shift 2 ;;
    -f|--follow) FOLLOW=1; shift ;;
    --errors) ERRORS_ONLY=1; shift ;;
    --clear) CLEAR=1; shift ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

filter_stream() {
  if [[ "$ERRORS_ONLY" -eq 1 ]]; then
    grep -iE "warn|error|fail|reject|denied|unavailable|asleep|panic" --line-buffered || true
  else
    cat
  fi
}

OS_RAW="$(uname -s)"

if command -v ha >/dev/null 2>&1; then
  echo "==> Detected Home Assistant OS"
  SLUG="$(ha addons list --raw-json 2>/dev/null | grep -oE '[a-z0-9_]*pocketdesk_wol_proxy' | head -n 1 || true)"
  if [[ -n "$SLUG" ]]; then
    if [[ "$FOLLOW" -eq 1 ]]; then
      ha addons logs "$SLUG" --lines "$LINES" --follow | filter_stream
    else
      ha addons logs "$SLUG" --lines "$LINES" | filter_stream
    fi
  else
    echo "Add-on not installed yet. Supervisor logs:"
    ha supervisor logs --lines "$LINES" | filter_stream
  fi
  exit 0
fi

if [[ "$OS_RAW" == "Darwin" ]]; then
  LOG_DIR="$HOME/Library/Logs/PocketDesk"
  if [[ "$CLEAR" -eq 1 ]]; then
    for f in "$LOG_DIR"/*.log; do
      [[ -f "$f" ]] && : > "$f" && echo "Truncated: $f"
    done
    exit 0
  fi
  echo "==> macOS Host Logs ($LOG_DIR)"
  ls -lh "$LOG_DIR" 2>/dev/null || { echo "No logs found in $LOG_DIR"; exit 0; }
  FILES=()
  for f in "$LOG_DIR"/pocketdesk-host.stdout.log "$LOG_DIR"/pocketdesk-host.stderr.log "$LOG_DIR"/wol-proxy.stdout.log "$LOG_DIR"/wol-proxy.stderr.log; do
    [[ -f "$f" ]] && FILES+=("$f")
  done
  if [[ "${#FILES[@]}" -eq 0 ]]; then
    echo "No PocketDesk log files found in $LOG_DIR."
    exit 0
  fi
  if [[ "$FOLLOW" -eq 1 ]]; then
    tail -n "$LINES" -f "${FILES[@]}" | filter_stream
  else
    tail -n "$LINES" "${FILES[@]}" | filter_stream
  fi
  exit 0
fi

if [[ "$OS_RAW" == "Linux" ]] && command -v journalctl >/dev/null 2>&1; then
  echo "==> Linux systemd Logs"
  ARGS=(-n "$LINES" --no-pager)
  [[ "$FOLLOW" -eq 1 ]] && ARGS+=(-f)
  if systemctl is-active --quiet pocketdesk-wol-proxy.service 2>/dev/null; then
    journalctl -u pocketdesk-wol-proxy.service "${ARGS[@]}" | filter_stream
  else
    journalctl --user -u pocketdesk-agent.service "${ARGS[@]}" | filter_stream
  fi
  exit 0
fi

echo "No supported host log source detected. Run pd-agent directly to view stdout logs."
