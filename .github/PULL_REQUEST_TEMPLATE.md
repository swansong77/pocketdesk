## Summary
Describe what this PR changes and why.

## Verification
- [ ] `./scripts/run-tests.sh` passes
- [ ] `flutter analyze --no-pub --no-fatal-infos` shows no new warnings/errors
- [ ] Shell scripts pass `bash -n scripts/*.sh` (if modified)
- [ ] Documentation updated if behavior, flags, or setup changed

## Compatibility Checklist
- [ ] Preserves zero-backend privacy (no relays, telemetry, or external STUN/TURN)
- [ ] Preserves macOS 12.0+ Monterey compatibility (`<2.6.0` Foundation overrides, `FLTEnableImpeller=false`, no `objective_c.framework` plugins)
- [ ] No personal keys, tokens, or `DEVELOPMENT_TEAM` values committed
