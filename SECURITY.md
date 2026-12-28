# Security Policy

PocketDesk is a zero-backend, peer-to-peer remote desktop tool. Every connection uses mutually pinned **Ed25519** device identities bound to ephemeral **TLS 1.3** certificates and **WebRTC DTLS-SRTP**. See the full threat model in [docs/security.md](docs/security.md).

## Supported Versions

Only the latest release receives security fixes and binary updates:

| Version | Supported |
|---|---|
| `v0.1.29` (latest) | Yes |
| `< v0.1.29` | No — please upgrade |

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately via **GitHub Security Advisories** (Repository → **Security** → **Report a vulnerability**):
https://github.com/swansong77/pocketdesk/security/advisories/new

Include as much of the following as practical:
- Affected component (`pd-agent`, `pd-signaling`, `pd-system`, Flutter client, HA add-on, or setup script)
- Version(s) and OS/platform
- Minimal reproduction steps or proof of concept
- Potential security impact

We aim to acknowledge reports within **72 hours** and coordinate a fix before public disclosure.

## Verifying Release Integrity

Starting with `v0.1.29`, every GitHub Release includes a **`SHA256SUMS.txt`** manifest covering all published binaries. Verify downloads before running:

```bash
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt --ignore-missing
# or on Linux:
sha256sum -c SHA256SUMS.txt --ignore-missing
```

```powershell
# Windows (PowerShell)
Get-FileHash .\pocketdesk-host-windows-x86_64.zip -Algorithm SHA256
```

## Security Best Practices
- Only expose TCP `47989` and WebRTC UDP on **Private** LAN or **Tailscale** interfaces — never port-forward to the public internet.
- On Windows, use the System Tray or Service modes only on trusted private networks.
- Revoke lost or retired devices immediately on the host: `pd-agent --list-peers` then `pd-agent --unpair <CLIENT_UUID>`.
- Only enable **Biometric Lock-Screen Unlock** on personal devices protected by strong screen lock + biometrics.
