# Security Policy

`duressd` is a duress / anti-coercion disk-wipe tool. Its entire purpose is the
**irreversible destruction of data** on demand. Please read this before
reporting.

## What is in scope

A vulnerability is a flaw that lets `duressd` behave contrary to its documented
guarantees. For example:

- A wipe that **fails to destroy** data it reports as destroyed (e.g. a LUKS key
  left recoverable after Phase 1, a device silently skipped).
- A wipe that **fires without the configured trigger** — e.g. a path that
  destroys data without the correct duress passphrase / without being armed, or
  that can be triggered by an unprivileged local user or an unauthenticated
  remote.
- **Disclosure of the duress passphrase** (or its hash in a form that makes the
  passphrase recoverable) to an unprivileged user, the logs, or the network.
- Privilege escalation through the daemon, the control socket, the PAM module,
  the SSH forced-command trigger, or the initramfs hook.
- The installer or update guard being coerced into running attacker-controlled
  code, or leaving a trigger silently disarmed after a legitimate update.

## What is NOT a vulnerability

- **Irreversible data loss is the intended behaviour.** A correctly triggered
  wipe destroying your data is not a bug.
- Needing root to reach the daemon, arm triggers, or run a real wipe.
- Data remnants on media whose firmware ignores `blkdiscard`/TRIM, or on
  hardware that cannot honour a secure erase — this is a device limitation that
  `duressd` documents, not a flaw in `duressd`.
- The fact that an adversary who images the disk *before* a trigger can tell
  `duressd` is installed. This is a documented limitation of the threat model,
  not a vulnerability (see the Security model section of the README).

## Reporting a vulnerability

Please report privately — **do not open a public issue** for a security flaw.

Use GitHub's private vulnerability reporting:

1. Go to the repository's **Security** tab.
2. Click **Report a vulnerability**.
3. Describe the issue, the affected version (`duressd version`), and, where
   possible, a minimal reproduction. A dry run (`duressd dry-run`) or a
   loop-device test case is ideal — **never** include a reproduction that wipes
   real data.

You will get an acknowledgement as soon as the report is triaged. Please allow a
reasonable period for a fix before any public disclosure.

## Supported versions

This is a single-maintainer project. Security fixes land on `main` and in the
next tagged release; older tags are not maintained. Always test an upgrade
against a throwaway container (`duressd test`) before relying on it.

| Version | Supported |
| ------- | --------- |
| `main` / latest release | ✅ |
| older tags | ❌ |
