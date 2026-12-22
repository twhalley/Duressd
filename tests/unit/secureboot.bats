#!/usr/bin/env bats
# Secure Boot key wipe (opt-in Phase 1.7) and the remote-countdown no-abort path.

load '../lib/common'

setup() {
    setup_stubs
    load_handler
    export STUB_LSBLK_NAME="/dev/sda2" STUB_LUKS_DEVICES="/dev/sda2" \
           STUB_PKNAME="sda" STUB_LSBLK_NAMETYPE="sda disk" STUB_SIZE=10485760
}
teardown() { teardown_stubs; }

# ── wipe_secureboot_keys ──────────────────────────────────────────────────────
@test "secureboot: dry-run previews the key clear and touches nothing" {
    export DURESSD_EFI_DIR="$DURESSD_TESTROOT"       # existing dir ⇒ an EFI system
    DRYRUN=1
    run wipe_secureboot_keys
    assert_ok
    assert_output_contains "clear Secure Boot keys"
    stub_not_called efi-updatevar
}

@test "secureboot: real run clears db, KEK and PK via efi-updatevar" {
    export DURESSD_EFI_DIR="$DURESSD_TESTROOT"
    DRYRUN=0
    run wipe_secureboot_keys
    assert_ok
    stub_called_with efi-updatevar "-f /dev/null db"
    stub_called_with efi-updatevar "-f /dev/null KEK"
    stub_called_with efi-updatevar "-f /dev/null PK"
}

@test "secureboot: no-op (no efi-updatevar) on a non-EFI system" {
    export DURESSD_EFI_DIR="$DURESSD_TESTROOT/not-efi"   # does not exist
    DRYRUN=0
    run wipe_secureboot_keys
    assert_ok
    assert_output_contains "not an EFI system"
    stub_not_called efi-updatevar
}

# ── phase selection ───────────────────────────────────────────────────────────
@test "wipe_real runs the Secure Boot phase only when WIPE_SECUREBOOT_KEYS=true" {
    export DURESSD_EFI_DIR="$DURESSD_TESTROOT" WIPE_SECUREBOOT_KEYS=true
    run wipe_real
    assert_ok
    stub_called_with efi-updatevar "-f /dev/null PK"
}

@test "wipe_real skips the Secure Boot phase by default" {
    export DURESSD_EFI_DIR="$DURESSD_TESTROOT"       # flag unset ⇒ false
    run wipe_real
    assert_ok
    stub_not_called efi-updatevar
}

# ── configure stores the flag ─────────────────────────────────────────────────
@test "configure persists WIPE_SECUREBOOT_KEYS from argv[8]" {
    # argv: luks type, no duress, 4 bool flags, countdown, wipe_boot, wipe_hw, wipe_sb
    argv=( "$(printf '%s' p | base64 -w0)" "$(printf '%s' luks | base64 -w0)" \
           "$(printf '%s' '' | base64 -w0)" false false 0 false false true )
    export STUB_VERIFY_OK_DEVICES="/dev/sda2"
    run cmd_configure
    assert_ok
    run grep '^WIPE_SECUREBOOT_KEYS=true' "$DURESSD_CFGDIR/config"
    assert_ok
}

# ── S3: remote trigger countdown does NOT abort on disconnect ──────────────────
@test "run_trigger remote mode: countdown is committed (no Ctrl-C abort)" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\nWIPE_COUNTDOWN=2\n' > "$DURESSD_CFGDIR/config"
    : > "$DURESSD_CFGDIR/passphrase.luks"
    export STUB_VERIFY_RC=0 DURESSD_EFI_DIR="$DURESSD_TESTROOT"
    argv=( "$(printf '%s' pass | base64 -w0)" remote )
    run run_trigger
    assert_ok
    assert_output_contains "remote — committed"
    refute_output_contains "Ctrl-C to abort"
}

@test "run_trigger interactive mode: countdown offers Ctrl-C abort" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\nWIPE_COUNTDOWN=2\n' > "$DURESSD_CFGDIR/config"
    : > "$DURESSD_CFGDIR/passphrase.luks"
    export STUB_VERIFY_RC=0 DURESSD_EFI_DIR="$DURESSD_TESTROOT"
    argv=( "$(printf '%s' pass | base64 -w0)" )          # no mode ⇒ local
    run run_trigger
    assert_ok
    assert_output_contains "Ctrl-C to abort"
}

@test "run_trigger pam mode: uses WIPE_COUNTDOWN_PAM and is committed (login — committed)" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\nWIPE_COUNTDOWN=0\nWIPE_COUNTDOWN_PAM=2\n' > "$DURESSD_CFGDIR/config"
    : > "$DURESSD_CFGDIR/passphrase.luks"
    export STUB_VERIFY_RC=0 DURESSD_EFI_DIR="$DURESSD_TESTROOT"
    argv=( "$(printf '%s' pass | base64 -w0)" pam )
    run run_trigger
    assert_ok
    assert_output_contains "login — committed"
    refute_output_contains "Ctrl-C to abort"
}

@test "run_trigger pam mode: falls back to WIPE_COUNTDOWN when WIPE_COUNTDOWN_PAM unset" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\nWIPE_COUNTDOWN=2\n' > "$DURESSD_CFGDIR/config"
    : > "$DURESSD_CFGDIR/passphrase.luks"
    export STUB_VERIFY_RC=0 DURESSD_EFI_DIR="$DURESSD_TESTROOT"
    argv=( "$(printf '%s' pass | base64 -w0)" pam )
    run run_trigger
    assert_ok
    assert_output_contains "login — committed"
}
