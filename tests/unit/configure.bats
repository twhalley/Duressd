#!/usr/bin/env bats
# Unit tests for config file generation via cmd_configure.

load '../lib/common'

setup()    { setup_stubs; load_handler; export DURESSD_ALLOW_WEAK=1; }  # strength tests unset this
teardown() { teardown_stubs; }

b64() { printf '%s' "$1" | base64 -w0; }

@test "cmd_configure (custom) REJECTS a weak duress passphrase (remote-wipe risk)" {
    unset DURESSD_ALLOW_WEAK
    argv=( "$(b64 x)" "$(b64 custom)" "$(b64 short)" false false 0 )   # 'short' = 5 chars
    run cmd_configure
    assert_fail
    assert_output_contains "too short"
}

@test "cmd_configure (custom) accepts a strong (>=8) duress passphrase" {
    unset DURESSD_ALLOW_WEAK
    argv=( "$(b64 x)" "$(b64 custom)" "$(b64 correcthorse)" false false 0 )   # 12 chars
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=custom"
}

@test "cmd_configure (custom) writes a correct config file" {
    argv=( "$(b64 lukspass)" "$(b64 custom)" "$(b64 duresspass)" false false 5 )
    run cmd_configure
    assert_ok
    [ -f "$DURESSD_CFGDIR/config" ]
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "CONFIGURED=true"
    assert_output_contains "PASSWORD_TYPE=custom"
    assert_output_contains "OVERWRITE_LUKS_HEADER=false"
    assert_output_contains "WIPE_FULL_DEVICE=false"
    assert_output_contains "WIPE_COUNTDOWN=5"
    # Custom type creates the Argon2id keyslot container.
    stub_called_with cryptsetup luksFormat
}

@test "cmd_configure (custom) has no VERIFY_DEVICE (no scan needed)" {
    argv=( "$(b64 x)" "$(b64 custom)" "$(b64 secret)" false false 0 )
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "VERIFY_DEVICE="
    refute_output_contains "VERIFY_DEVICE=/dev"
}

@test "cmd_configure (luks) records the device the passphrase unlocks" {
    export STUB_LSBLK_NAME=$'/dev/sda1\n/dev/sda2'
    export STUB_LUKS_DEVICES="/dev/sda2"
    export STUB_VERIFY_OK_DEVICES="/dev/sda2"
    argv=( "$(b64 mylukskey)" "$(b64 luks)" "$(b64 '')" true false 0 )
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=luks"
    assert_output_contains "VERIFY_DEVICE=/dev/sda2"
    assert_output_contains "OVERWRITE_LUKS_HEADER=true"
}

@test "cmd_configure (luks) fails when the passphrase unlocks nothing" {
    export STUB_LSBLK_NAME=$'/dev/sda1\n/dev/sda2'
    export STUB_LUKS_DEVICES="/dev/sda2"
    export STUB_VERIFY_OK_DEVICES="/dev/nonexistent"
    argv=( "$(b64 wrongkey)" "$(b64 luks)" "$(b64 '')" false false 0 )
    run cmd_configure
    assert_fail
    assert_output_contains "did not match"
}

@test "cmd_configure (luks) on a host without LUKS says only custom can be used" {
    export STUB_LSBLK_NAME=/dev/sda1 STUB_LUKS_DEVICES=""
    argv=( "$(b64 x)" "$(b64 luks)" "" false false 0 )
    run cmd_configure
    assert_fail
    assert_output_contains "only a custom passphrase"
    [ ! -f "$DURESSD_CFGDIR/config" ]
}

# ── per-path countdown + boot-progress flag (argv[10]=countdown_pam, [11]=boot_progress) ─
@test "cmd_configure writes WIPE_COUNTDOWN_PAM and BOOT_WIPE_SHOW_PROGRESS" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" true false 10 true false false true 15 true )
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "WIPE_COUNTDOWN=10"
    assert_output_contains "WIPE_COUNTDOWN_PAM=15"
    assert_output_contains "BOOT_WIPE_SHOW_PROGRESS=true"
}

@test "cmd_configure: WIPE_COUNTDOWN_PAM defaults to the local countdown when omitted" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" true false 8 true false false true )
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "WIPE_COUNTDOWN=8"
    assert_output_contains "WIPE_COUNTDOWN_PAM=8"
    assert_output_contains "BOOT_WIPE_SHOW_PROGRESS=false"
}

@test "cmd_configure rejects a non-numeric PAM countdown" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" true false 10 true false false true "x[9]" true )
    run cmd_configure
    assert_fail
    assert_output_contains "Invalid PAM countdown"
}

@test "cmd_configure rejects a non-boolean boot-progress flag" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" true false 10 true false false true 10 maybe )
    run cmd_configure
    assert_fail
    assert_output_contains "Invalid boot-progress"
}

@test "cmd_status reports wipe_countdown_pam and boot_wipe_show_progress" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" true false 10 true false false true 15 true )
    run cmd_configure
    assert_ok
    run cmd_status
    assert_output_contains "wipe_countdown=10"
    assert_output_contains "wipe_countdown_pam=15"
    assert_output_contains "boot_wipe_show_progress=true"
}

# ── WIPE_ALL_DEVICES — scorched-earth scope flag (argv[12]) ────────────────────
@test "cmd_configure writes WIPE_ALL_DEVICES=true when requested" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" false false 10 false false false true 10 false true )
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "WIPE_ALL_DEVICES=true"
}

@test "cmd_configure defaults WIPE_ALL_DEVICES to false when the arg is omitted" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" false false 10 false false false true )
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "WIPE_ALL_DEVICES=false"
}

@test "cmd_configure rejects a non-boolean all-devices flag" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" false false 10 false false false true 10 false maybe )
    run cmd_configure
    assert_fail
    assert_output_contains "Invalid all-devices"
}

@test "cmd_status reports wipe_all_devices" {
    argv=( "$(b64 '')" "$(b64 custom)" "$(b64 Strongpass123)" false false 10 false false false true 10 false true )
    run cmd_configure
    assert_ok
    run cmd_status
    assert_output_contains "wipe_all_devices=true"
}
