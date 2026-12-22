#!/usr/bin/env bats
# CONFIGURE / VERIFY over the real wire format, with REAL cryptsetup.
# Unit tests stub cryptsetup and set argv directly, which hid two bugs: an
# invalid luksFormat flag, and empty wire fields being dropped by the parser.

load 'helpers'

setup()    { int_setup; DURESSD_RUNDIR="$(mktemp -d)"; DURESSD_CFGDIR="$(mktemp -d)"; export DURESSD_RUNDIR DURESSD_CFGDIR; }
teardown() { rm -rf "$DURESSD_RUNDIR" "$DURESSD_CFGDIR"; int_teardown; }

b() { printf '%s' "$1" | base64 -w0; }
# daemon FIELD… — send one tab-joined command line to a fresh handler.
daemon() { local IFS=$'\t'; printf '%s\n' "$*" | env -u DURESSD_LIB_ONLY bash "$INT_REPO_ROOT/src/handler"; }

@test "custom: configure, verify, reject a wrong passphrase, reconfigure" {
    loop="$(new_loop 48)"; export DURESSD_TARGET_DEVICES="$loop"
    run daemon CONFIGURE "" "$(b custom)" "$(b Strongpass123)" false false 7 true false false
    [ "$status" -eq 0 ]
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=custom"
    assert_output_contains "WIPE_BOOT_ARTIFACTS=true"
    assert_output_contains "WIPE_COUNTDOWN=7"

    run daemon VERIFY "$(b Strongpass123)"
    [ "$status" -eq 0 ]
    run daemon VERIFY "$(b wrong-passphrase)"
    [ "$status" -ne 0 ]

    # Full wire order: luks type duress overwrite full countdown boot hw sb raid
    #                  countdown_pam boot_show_progress [current-passphrase for re-auth]
    run daemon CONFIGURE "" "$(b custom)" "$(b Otherpass456)" false false 0 false false false false 0 false "$(b Strongpass123)"
    [ "$status" -eq 0 ]
    run daemon VERIFY "$(b Otherpass456)"
    [ "$status" -eq 0 ]
}

@test "luks: configure finds the container, verify works, device is untouched" {
    loop="$(new_loop 48)"; export DURESSD_TARGET_DEVICES="$loop"
    printf 'unlock-me' | cryptsetup luksFormat "${LUKS_FAST[@]}" --key-file=- "$loop"
    run daemon CONFIGURE "$(b unlock-me)" "$(b luks)" "" false false 7 true false false
    [ "$status" -eq 0 ]
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "VERIFY_DEVICE=$loop"
    assert_output_contains "WIPE_COUNTDOWN=7"
    run daemon VERIFY "$(b unlock-me)"
    [ "$status" -eq 0 ]
    assert_is_luks "$loop"
}

@test "luks: refused with a clear reason when the host has no LUKS container" {
    loop="$(new_loop 48)"; export DURESSD_TARGET_DEVICES="$loop"
    run daemon CONFIGURE "$(b x)" "$(b luks)" "" false false 0
    [ "$status" -ne 0 ]
    assert_output_contains "only a custom passphrase"
}
