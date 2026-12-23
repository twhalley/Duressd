# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

_Nothing released yet._

## [1.0.0] - 2026-12-22

First tagged release. `duressd` is a duress / anti-coercion disk-wipe daemon for
Linux (developed and validated on Arch).

### Added

- **Daemon + CLI architecture** — a root daemon reached over a `0600` Unix
  control socket, a per-connection handler, and a `duressd` CLI with an
  interactive menu and subcommands.
- **Four trigger paths** — local CLI (`trigger`), remote SSH forced-command
  (`install-ssh-trigger` / `trigger-remote`), PAM login duress passphrase
  (`install-login-trigger`), and a boot-time initramfs LUKS duress passphrase
  (`install-luks-trigger`, depths `header` / `traces` / `full`).
- **Phased wipe chain** — Phase 1 cryptographic destruction (`luksErase`,
  always, so data is unrecoverable even if later phases are interrupted);
  optional Phase 1.5 boot artifacts, Phase 1.6 hardware (TPM) keys, Phase 1.7
  Secure Boot keys, Phase 2 LUKS-header overwrite, Phase 2.5 RAID teardown,
  Phase 3 full-device overwrite; Phase 4 power off. The live-root disk is skipped
  so a committed wipe cannot abort itself.
- **Safe rehearsal** — `dry-run` (lists every real target, touches nothing) and
  `test` / `dwipe_test` (non-destructive wipe of a throwaway scratch container).
- **Forensic verifier** — `verify-wipe <device>` read-only PASS/FAIL audit, plus
  a bootable verifier ISO (`make verify-iso`) for the authoritative live check.
- **Configuration** — `configure`, `change-passphrase`, `unconfigure`,
  `passgen`; LUKS-passphrase or custom-passphrase auth; per-path countdowns.
- **Diagnostics** — `status`, `health`, `scan`, `logs`, `verify`.
- **Packaging / integration** — systemd unit, pacman update guard that refuses
  to leave the boot trigger disarmed after an initramfs rebuild, shell aliases
  (bash/zsh/fish), and desktop shortcuts.
- **Tests** — shellcheck lint, bats unit tests, loop-device integration tests,
  and a KVM end-to-end harness.
- **`version` command** reporting the running `duressd` version.
- Project `LICENSE` (MIT) and `SECURITY.md` disclosure policy.

[Unreleased]: https://github.com/twhalley/Duressd/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/twhalley/Duressd/releases/tag/v1.0.0
