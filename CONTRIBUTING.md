# Contributing to PocketDesk

Thank you for helping improve PocketDesk!

## Development Setup

See [docs/building-and-testing.md](docs/building-and-testing.md) for full toolchain prerequisites and build commands.

Quick summary:
- **Host (`host/`):** Rust `1.84.0+` (`host/Cargo.lock` pins versions cleanly for `1.84.0` — avoid unpinned `cargo update`).
- **Client (`client/`):** Flutter `3.24+` (tested with `3.50.3`).

## Important Compatibility Rules

1. **Preserve macOS 12.0+ Monterey support (`x86_64` & `arm64`):**
   - Keep `path_provider_foundation` and `shared_preferences_foundation` pinned to `<2.6.0` in `client/pubspec.yaml` (`dependency_overrides`) so `objective_c.framework` (`minos 13.0`) is never pulled in.
   - Keep `<key>FLTEnableImpeller</key><false/>` in `client/macos/Runner/Info.plist` (Skia renderer prevents Intel macOS 12 hangs).
   - Do **not** add plugins that pull `objective_c.framework` (such as `package_info_plus`).
   - Run `scripts/verify-macos-minos.sh` on macOS release builds.
2. **Preserve zero-backend privacy:**
   - Do not add vendor relays, telemetry, analytics SDKs, crash reporters, or external STUN/TURN servers (`ice_servers: []`).
3. **Keep version identifiers synchronized:**
   - `host/Cargo.toml` (+ `host/Cargo.lock`)
   - `client/pubspec.yaml`
   - `client/lib/core/config/app_version.dart`
   - `ha-addon-wol-proxy/config.yaml`
   - `scripts/setup.sh` & `scripts/install-host.sh` (`CFBundleShortVersionString` / `CFBundleVersion`)
   - `docs/CHANGELOG.md`

## Running Checks Before Opening a PR

```bash
# Shell scripts + Rust workspace + pd-agent --setup-check + Flutter tests/goldens
./scripts/run-tests.sh

# Static analysis
cd client && flutter analyze --no-pub --no-fatal-infos
```

## Commit Style

Keep commit messages concise and imperative, describing *what* changed and *why*. Do not include AI attribution trailers (`Co-authored-by`, `Generated-by`, etc.).

## Security Reports

Please follow [SECURITY.md](SECURITY.md) rather than filing public issues for security vulnerabilities.
