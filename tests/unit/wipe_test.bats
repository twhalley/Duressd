#!/usr/bin/env bats
# Unit tests for wipe_test — the non-destructive `duressd test` path. It must
# exercise the real primitives (luksFormat → luksErase → wipefs) on a THROWAWAY
# /tmp scratch container ONLY, never a real block device, and always return the
# daemon to IDLE.

load '../lib/common'

setup() { setup_stubs; load_handler; }
# run_test_adhoc's oracle teardown uses a stubbed `shred` that cannot unlink, so
# sweep any /tmp oracle files it leaves behind (real `shred -u` removes them).
teardown() { teardown_stubs; rm -f /tmp/duressd-adhoc-* 2>/dev/null || true; }

@test "wipe_test scrubs a /tmp scratch container and completes" {
    run wipe_test
    assert_ok
    assert_output_contains "TEST_COMPLETE"
    # luksErase + wipefs ran against the /tmp scratch file
    run grep -E '^cryptsetup'$'\t''.*luksErase.*/tmp/duressd-test' "$DURESSD_STUB_LOG"
    assert_ok
    run grep -E '^wipefs'$'\t''.*/tmp/duressd-test' "$DURESSD_STUB_LOG"
    assert_ok
}

@test "wipe_test NEVER targets a real block device (/dev/...)" {
    run wipe_test
    assert_ok
    # /dev/zero is a legit dd SOURCE; assert nothing WRITES to a /dev device.
    run bash -c "grep -aE '/dev/' '$DURESSD_STUB_LOG' | grep -avE '/dev/(zero|urandom|null)'"
    assert_fail                                   # every op stayed on the /tmp scratch file
}

@test "wipe_test returns the daemon to IDLE" {
    run wipe_test
    assert_ok
    run get_state
    assert_output_contains "IDLE"
}

# ── run_test_adhoc — one-off test for an UNCONFIGURED system ──────────────────
# No stored oracle exists, so it builds a throwaway Argon2id oracle, verifies the
# CONFIRMATION against it (a mistyped confirm is rejected exactly as a wrong
# duress passphrase would be), then runs the standard scratch wipe.
@test "run_test_adhoc builds a one-off oracle, verifies the confirmation, then wipes scratch" {
    run run_test_adhoc "one-off-pass" "one-off-pass"
    assert_ok
    assert_output_contains "TEST_COMPLETE"
    # a throwaway oracle was built on a /tmp file (never the real config) …
    run grep -E '^cryptsetup'$'\t''.*luksFormat.*/tmp/duressd-adhoc' "$DURESSD_STUB_LOG"
    assert_ok
    # … and the scratch wipe chain ran (wipefs is unique to wipe_test)
    run grep -E '^wipefs'$'\t''.*/tmp/duressd-test' "$DURESSD_STUB_LOG"
    assert_ok
}

@test "run_test_adhoc REJECTS a mistyped confirmation and wipes NOTHING" {
    export STUB_VERIFY_RC=1                    # the one-off oracle rejects the confirmation
    run run_test_adhoc "one-off-pass" "typo"
    assert_fail
    assert_output_contains "confirmation did not match"
    # the scratch wipe (wipefs, unique to wipe_test) must never have run
    run grep -E '^wipefs' "$DURESSD_STUB_LOG"
    assert_fail
}

@test "run_test_adhoc never writes to a real block device (/dev/...)" {
    run run_test_adhoc "pw" "pw"
    assert_ok
    run bash -c "grep -aE '/dev/' '$DURESSD_STUB_LOG' | grep -avE '/dev/(zero|urandom|null)'"
    assert_fail
}

# ── run_test_adhoc_luks — one-off LUKS test for an UNCONFIGURED system ────────
# Verifies the passphrase against a real disk (read-only), then wipes scratch.
@test "run_test_adhoc_luks wipes scratch when the passphrase unlocks a disk" {
    export STUB_LSBLK_NAME=$'/dev/sda1\n/dev/sda2' STUB_LUKS_DEVICES="/dev/sda2" \
           STUB_VERIFY_OK_DEVICES="/dev/sda2"
    run run_test_adhoc_luks "my-luks-key"
    assert_ok
    assert_output_contains "/dev/sda2"             # reported the device it unlocked
    assert_output_contains "TEST_COMPLETE"
    run grep -E '^wipefs'$'\t''.*/tmp/duressd-test' "$DURESSD_STUB_LOG"
    assert_ok
}

@test "run_test_adhoc_luks REFUSES when the passphrase unlocks nothing, wipes NOTHING" {
    export STUB_LSBLK_NAME=$'/dev/sda1\n/dev/sda2' STUB_LUKS_DEVICES="/dev/sda2" \
           STUB_VERIFY_OK_DEVICES="/dev/nonexistent"
    run run_test_adhoc_luks "wrong-key"
    assert_fail
    assert_output_contains "did not unlock any LUKS container"
    run grep -E '^wipefs' "$DURESSD_STUB_LOG"      # scratch wipe never ran
    assert_fail
}
