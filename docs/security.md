# PocketDesk Security & Privacy Model

PocketDesk is designed around a **zero-trust network, pinned-device identity** architecture: even on your own Wi-Fi LAN or inside your Tailscale tailnet, no peer is trusted by IP address alone.

## 1. Threat Model & Assumptions

### What PocketDesk Protects Against
- **Unpaired peers on the same LAN or Tailscale tailnet:** Anyone scanning port `47989/TCP` without a pinned Ed25519 key in `PeerStore` fails `AuthHello` and is dropped immediately.
- **MITM on ephemeral TLS certificates:** Even though PocketDesk uses self-signed ephemeral TLS 1.3 certificates (so it needs zero central PKI or ACME/Let's Encrypt domain setup), every auth and pairing signature embeds `tls_fp` (SHA-256 of the TLS leaf certificate). An active MITM presenting a different TLS cert cannot forge the peer's Ed25519 signature over the true `tls_fp`.
- **WebRTC DTLS hijacking:** `PD-SDP-V1` binds each peer's Ed25519 identity to the exact WebRTC `a=fingerprint:sha-256` DTLS certificate hash exchanged inside the signaling envelope.
- **WoL Proxy replay attacks:** Every `WakeRequest` requires a recent UTC timestamp (`±60s`) and a unique 128-bit `nonce` checked by `ReplayGuard`.
- **Path-traversal / disk-fill attacks in file transfer:** `FileTransferReceiver` (`pd-system/src/files.rs`) strips directory components (`Path::file_name()`), rejects `..` or absolute paths, enforces transfer size bounds (`128 MiB` default safety ceiling), and verifies the full **SHA-256 digest** before finalizing the saved file.
- **Telemetry / metadata leakage:** Zero third-party analytics SDKs, crash reporters, stun/turn servers (`ice_servers: []`), or external HTTP calls exist anywhere in `host/` or `client/`.

### What Remains Outside Scope (Physical/Root Compromise)
- If an attacker already has full root/Administrator access to the host PC or an unlocked phone with biometric auth disabled, OS-level security boundaries are bypassed. Lock your devices and enable device passcodes / Tailscale key expiry per Tailscale best practices.

## 2. Key Generation & Secure Storage

| Platform | Identity Key Storage | Paired Peer Registry |
|---|---|---|
| **iOS** | iOS Keychain (`flutter_secure_storage`) | App sandboxed Keychain / secure preferences |
| **Android** | Android Keystore (`EncryptedSharedPreferences`) | `flutter_secure_storage` |
| **Windows / macOS / Linux Client** | OS Credential Store (`flutter_secure_storage`: Credential Manager / Keychain / libsecret) | `flutter_secure_storage` |
| **Host (`pd-agent`)** | Local config directory (`PeerStore::default_data_dir()`, `0700` on Unix) with `identity.json` / `peers.json` written atomically with owner-only `0600` permissions on Unix | `peers.json` (UUID, display name, base64 Ed25519 pubkey) |

### Revoking a Device
On the host PC:
```bash
pd-agent --list-peers
pd-agent --unpair <CLIENT_UUID>
```
On the client: swipe or select **Remove Host** in the Home screen `⋯` menu. Removal deletes both the pinned Ed25519 key and any optional stored lock-screen password.

## 3. Destructive Commands & Power Safety

- `ControlMessage::PowerCommand { action, confirmed }` refuses any `Sleep`, `Restart`, `Shutdown`, or `Lock` execution on the host (`pd-system/src/power.rs`) unless `confirmed == true`.
- Host display controls (`WakeDisplay`, `SleepDisplay`, `SetKeepAwake`) execute only over an already mutually-authenticated WebRTC `control` DataChannel and acknowledge status via `HostSpecialAck`.
- The Flutter client **never** dispatches a power command from a single tap; it requires confirmation in the bottom-sheet power menu, keeping normal in-session controls modal-free.
- File transfers write into the user's Downloads/PocketDesk inbox folder with sanitized filenames and atomic SHA-256 verification.

## 4. Opt-In Biometric Lock-Screen Unlock

PocketDesk supports an optional convenience feature to unlock a host PC remotely after local biometric verification on your phone/tablet:

1. **Explicit Opt-In + Warning:** Disabled by default. Enabling it for a host requires reading an explicit security notice stating that your PC login password will be stored encrypted inside your phone's secure hardware enclave (`Keychain` / `Keystore`), never in plaintext logs or on any server.
2. **Local Gate (`local_auth`):** Clicking **Biometric Unlock** prompts iOS Face ID / Touch ID or Android BiometricPrompt before `IdentityStore.readHostUnlockPassword()` unlocks the credential.
3. **End-to-End Encrypted Delivery:** The unlocked password is sent **only** over the already mutually-authenticated DTLS-SRTP WebRTC `control` DataChannel (`ControlMessage::BiometricUnlock`), typed into the host via `InputMessage::TextInput` semantics, and zeroed/never logged on disk by `pd-agent`.
4. **Recommendation:** Only enable on personal devices protected by strong phone biometrics + PIN, and disable if you lend out your phone/tablet.

## 5. Release Verification & Vulnerability Disclosure
- Starting with `v0.1.29`, every GitHub Release ships a **`SHA256SUMS.txt`** manifest covering all published binaries. Verify downloads before running:
  ```bash
  shasum -a 256 -c SHA256SUMS.txt --ignore-missing   # macOS / Linux
  ```
- Report security issues privately according to [`SECURITY.md`](../SECURITY.md) rather than opening public GitHub issues.
