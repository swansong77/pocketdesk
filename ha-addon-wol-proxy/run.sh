#!/usr/bin/env sh
set -eu

OPTIONS_FILE="/data/options.json"
PORT="47989"
NAME="HomeAssistant-WoL-Proxy"
PRINT_QR="true"

if [ -f "$OPTIONS_FILE" ]; then
  PORT="$(jq -r '.port // 47989' "$OPTIONS_FILE")"
  NAME="$(jq -r '.name // "HomeAssistant-WoL-Proxy"' "$OPTIONS_FILE")"
  PRINT_QR="$(jq -r 'if .print_qr == false then "false" else "true" end' "$OPTIONS_FILE")"
fi

# Persist Ed25519 identity.json and paired peers.json inside HA's persistent /data volume.
export HOME="/data"
mkdir -p "$HOME/.pocketdesk"

echo "=== PocketDesk WoL Proxy (Home Assistant Add-on) ==="
echo "Version : $(/usr/local/bin/pd-agent --version 2>/dev/null || echo unknown)"
echo "Name    : ${NAME}"
echo "Port    : ${PORT}/tcp (host_network=true)"
echo "DataDir : ${HOME}/.pocketdesk"
echo "Note    : After pairing, set this Pi's Tailscale IP (100.x.y.z) in"
echo "          PocketDesk -> ${NAME} -> (...) -> Settings -> Host Tailscale IP."
echo "==================================================="

if [ "$PRINT_QR" = "true" ]; then
  exec /usr/local/bin/pd-agent --headless-proxy --port "$PORT" --name "$NAME" --print-qr
else
  exec /usr/local/bin/pd-agent --headless-proxy --port "$PORT" --name "$NAME"
fi
