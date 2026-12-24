# PocketDesk Wire & Security Protocol (`v1`)

All PocketDesk control connections use **JSON over TLS 1.3** with an explicit **Ed25519 mutual authentication handshake** (`PROTOCOL_VERSION = 1`). No unauthenticated endpoint can invoke signaling, screen streaming, app listing, power commands, or Wake-on-LAN proxying—even on the local Tailscale tailnet.

## 1. TLS Transport & Length-Prefixed Framing

- **Default Port:** `47989/TCP` (`--port <u16>`).
- **TLS Certificate:** On startup, the host generates an ephemeral P-256 / ECDSA X.509 certificate (`rcgen`) with SANs for `localhost`, LAN IPs, Tailscale IPs, and MagicDNS names (`pd-signaling/src/lib.rs`).
- **Channel Binding (`tls_fp`):** Both client and host compute the **SHA-256 fingerprint** (lowercase hex, no colons) of the leaf DER server certificate. Every Ed25519 auth and pairing signature commits to `tls_fp`, preventing MITM attacks even with self-signed ephemeral certificates.
- **Record Framing (`pd-signaling/src/framing.rs` & `client/lib/core/protocol/signaling_client.dart`):**
  ```text
  +----------------------+----------------------------------+
  | length: uint32 (BE)  | UTF-8 JSON SignalingMessage      |
  | max = 4 MiB          | (no trailing newline required)   |
  +----------------------+----------------------------------+
  ```

## 2. One-Time QR & Zero-Camera Quick Code Pairing

The host generates a cryptographically random 16-byte `pair_token` **and** a 6-digit `short_code` valid for 300 seconds (`exp = unix_timestamp_now() + 300`).

### Zero-Camera Discovery (`PairInfoRequest` / `PairInfoResponse`)
Devices without a camera can query host identity metadata before submitting a 6-digit Quick Code (never leaks the secret token or code):
- **Client → Host:** `PairInfoRequest`
- **Host → Client:** `PairInfoResponse { v: 1, host_id, host_name, ed25519_pub, mac_addrs, lan_addrs, tailscale_ip, magic_dns, pairing_active, host_version? }`

### QR Payload (`QrPairingPayload`)

```json
{
  "v": 1,
  "host_id": "550e8400-e29b-41d4-a716-446655440000",
  "name": "Workstation-Win",
  "ed25519_pub": "<base64-32-bytes>",
  "endpoints": {
    "lan": ["192.168.1.42:47989"],
    "tailscale_ip": "100.84.12.9",
    "magic_dns": "workstation-win.tailnet.ts.net"
  },
  "mac_addrs": ["AA:BB:CC:DD:EE:FF"],
  "pair_token": "<base64-16-bytes>",
  "exp": 1797400000
}
```

### Pairing Exchange
1. Client connects over TLS 1.3 and extracts `tls_fp` from the peer certificate.
2. Client verifies `exp >= now` and signs with its own Ed25519 private key:
   - Domain string: `"PD-PAIR-V1" || pair_token || tls_fp || host_id || client_id` (UTF-8 concatenation).
3. Client sends `SignalingMessage::PairRequest { v: 1, client_id, client_name, client_pub_b64, pair_token, signature }`.
4. Host validates `pair_token` against active non-expired token, verifies `signature` against `client_pub_b64`, persists `(client_id, client_name, client_pub_b64)` into `PeerStore`, and consumes/rotates `pair_token`.
5. Host signs `"PD-PAIR-V1" || pair_token || tls_fp || host_id || client_id` with its Ed25519 private key and responds with `PairAck { v: 1, host_id, host_name, host_pub_b64, accepted: true, signature }`.
6. Client verifies `PairAck.signature` against the QR's `ed25519_pub` before pinning the host in `flutter_secure_storage`.

## 3. Per-Connection Mutual Authentication

Every subsequent connection (WebRTC signaling, status health ping, or Wake-on-LAN proxy dispatch) executes this 4-step challenge-response before any session message is accepted:

1. **Client → Host:** `AuthHello { v: 1, client_id, client_nonce }` (`client_nonce` = base64 32 random bytes).
2. **Host check:** Looks up `client_id` in `PeerStore`. Unknown IDs receive `AuthRejected { reason }` and the TCP socket closes immediately.
3. **Host → Client:** `AuthChallenge { v: 1, host_id, host_nonce, signature }` (`host_nonce` = base64 32 random bytes).
   - Host signs: `"PD-AUTH-HOST-V1" || client_nonce || host_nonce || tls_fp`.
4. **Client check & response:** Verifies `AuthChallenge.signature` using the pinned host `ed25519_pub`. If valid, replies `AuthVerify { signature }` where:
   - Client signs: `"PD-AUTH-CLIENT-V1" || client_nonce || host_nonce || tls_fp`.
5. **Host verification:** Verifies `AuthVerify.signature` against stored `client_pub_b64`, then replies `AuthOk { host_name, os, host_version? }`.

### Optional `host_version` Field (Added in `v0.1.23`)
`PairInfoResponse`, `AuthOk`, `HealthPong`, and `StatsReport` carry an optional backwards-compatible field:
```rust
#[serde(default, skip_serializing_if = "Option::is_none")]
host_version: Option<String>
```
Clients display `Host v<version>` when present (or `unknown` for pre-`0.1.23` hosts) without breaking older clients or hosts.

## 4. WebRTC SDP & DTLS Fingerprint Binding

Standard WebRTC SDP carries the DTLS certificate hash inside `a=fingerprint:sha-256 ...`. Both `SdpOffer` and `SdpAnswer` bind the SDP DTLS fingerprint to the authenticated TLS session nonces:

```text
payload = "PD-SDP-V1" || client_nonce || host_nonce || dtls_fingerprint
```

- Client signs `SdpOffer { sdp, dtls_fingerprint, signature }`.
- Host verifies `SdpOffer.signature` using the client's pinned Ed25519 key and asserts `sdp` contains the matching `dtls_fingerprint` line before passing the offer to `webrtc-rs`.
- Host returns `SdpAnswer { sdp, dtls_fingerprint, signature }` signed identically; client verifies before calling `setRemoteDescription`.

> ICE uses host & mDNS/Tailscale candidates only (`ice_servers: []`, zero external STUN/TURN servers).

## 5. Signed Wake-on-LAN Proxy (`WakeRequest`)

```json
{
  "v": 1,
  "requester_id": "<client_uuid>",
  "target_host_id": "<host_uuid>",
  "target_mac": "AA:BB:CC:DD:EE:FF",
  "broadcast_ip": "192.168.1.255",
  "timestamp": 1797400123,
  "nonce": "<base64-16-bytes>",
  "signature": "<base64-ed25519-sig>"
}
```

Signature message byte layout (`pd-protocol/src/auth.rs :: wol_signing_bytes`):
```text
"PD-WOL-V1" || requester_id (UTF-8) || target_host_id (UTF-8)
  || target_mac (UTF-8 uppercase) || broadcast_ip (UTF-8)
  || timestamp (int64 little-endian, 8 bytes) || nonce (UTF-8)
```

Proxy verification (`ReplayGuard`):
1. TLS connection is already mutually authenticated via `AuthHello`/`AuthVerify`.
2. `requester_id` matches a paired client in `PeerStore`.
3. `|now - timestamp| <= 60` seconds.
4. `nonce` is unseen within the active 60-second replay window.
5. `target_mac` parses as a valid 6-byte Ethernet MAC and broadcasts a 102-byte magic packet (`6× 0xFF` + `16× MAC`) over UDP (`port 9`) to `broadcast_ip:9` and fallback `255.255.255.255:9`.

## 6. Input & Control DataChannel Schemas

All messages encode with `"type"` in `snake_case`:

### `InputMessage` (`input_unreliable` / `input_reliable`)
- `pointer_move`: `{ "type": "pointer_move", "dx": f32, "dy": f32 }` *(unreliable)*
- `pointer_abs`: `{ "type": "pointer_abs", "x": 0..1, "y": 0..1, "monitor_id": string? }` *(unreliable)*
- `mouse_button`: `{ "type": "mouse_button", "button": "left|right|middle|back|forward", "down": bool }` *(reliable)*
- `scroll`: `{ "type": "scroll", "dx": f32, "dy": f32 }` *(unreliable)*
- `key_event`: `{ "type": "key_event", "code": "<USB/DOM KeyCode>", "down": bool, "modifiers": u8 }` *(reliable; bitmask: `1=Ctrl, 2=Shift, 4=Alt, 8=Meta`)*
- `text_input`: `{ "type": "text_input", "text": string }` *(reliable; UTF-8 / dictation / custom Unicode)*
- `modifier_reset`: `{ "type": "modifier_reset" }` *(reliable; releases stuck Shift/Ctrl/Alt/Win keys on disconnect/focus loss)*

### `ControlMessage` (`control`)
- Displays & Recovery: `list_monitors`, `monitors_list { monitors, active_id }`, `select_monitor { monitor_id }`, `request_keyframe`
- Host Special Display Controls (`v0.1.22`+): `wake_display`, `sleep_display`, `set_keep_awake { enabled }`, `host_special_ack { command, ok, message }`
- Adaptive Stream: `set_stream_quality { target_fps, max_bitrate_kbps, max_width? }`, `stats_report { fps, bitrate_kbps, encode_ms, codec, host_version? }`
- Audio & Unlock: `set_audio_mute { muted }`, `biometric_unlock { password }`
- Apps & Context: `list_apps`, `apps_list { apps }`, `launch_app { app_id_or_command }`, `focused_app_changed { app_id, title, executable }`, `get_app_commands { executable }`, `app_commands_list { executable, commands }`
- Clipboard: `clipboard_sync { text }`, `clipboard_pull`
- Power (requires confirmation): `power_command { action: "lock|sleep|restart|shutdown", confirmed: bool }`, `power_ack { action, accepted, message }`
- File Transfer (`file` channel): `file_transfer_header { transfer_id, filename, total_bytes, sha256_hex }`, `file_transfer_chunk { transfer_id, offset, data_b64, eof }`, `file_transfer_ack { transfer_id, accepted, saved_path?, message }`
