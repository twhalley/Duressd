#!/usr/bin/env bats
# Unit tests for cmd_health output and overall status roll-up.

load '../lib/common'

setup() {
    setup_stubs; load_handler
    # Keep the boot-trigger drift check (handler check 6) deterministic: point its
    # paths at absent temp locations so it is a no-op unless a test opts in.
    export DURESSD_INITCPIO_INSTALL="$DURESSD_TESTROOT/initcpio-install"
    export DURESSD_MKINITCPIO_CONF="$DURESSD_TESTROOT/mkinitcpio.conf"
    export DURESSD_INITRAMFS_IMG="$DURESSD_TESTROOT/initramfs.img"
}
teardown() { teardown_stubs; }

arm_boot_hook() {   # create the install-hook marker that means "a boot trigger was installed"
    mkdir -p "$DURESSD_INITCPIO_INSTALL"
    : >"$DURESSD_INITCPIO_INSTALL/duress"
}

write_config() {
    cat >"$DURESSD_CFGDIR/config" <<EOF
CONFIGURED=true
PASSWORD_TYPE=custom
VERIFY_DEVICE=
OVERWRITE_LUKS_HEADER=false
WIPE_FULL_DEVICE=false
WIPE_COUNTDOWN=0
EOF
}

@test "cmd_health: all green when service up, configured, devices present" {
    export STUB_SYSTEMCTL_ISACTIVE_RC=0
    export STUB_LSBLK_NAME="/dev/sda2"
    export STUB_LUKS_DEVICES="/dev/sda2"
    write_config
    : >"$DURESSD_CFGDIR/passphrase.luks"
    run cmd_health
    assert_ok
    assert_output_contains "CHECK	ok	service_running"
    assert_output_contains "CHECK	ok	config_file"
    assert_output_contains "CHECK	ok	auth_backend"
    assert_output_contains "health=ok"
}

@test "cmd_health: fails when service down and unconfigured" {
    export STUB_SYSTEMCTL_ISACTIVE_RC=1
    export STUB_LUKS_DEVICES=""
    rm -f "$DURESSD_CFGDIR/config"
    run cmd_health
    assert_output_contains "CHECK	fail	service_running"
    assert_output_contains "CHECK	fail	config_file"
    assert_output_contains "health=fail"
}

@test "cmd_health: warns (not fails) when configured but no LUKS devices" {
    export STUB_SYSTEMCTL_ISACTIVE_RC=0
    export STUB_LUKS_DEVICES=""
    write_config
    : >"$DURESSD_CFGDIR/passphrase.luks"
    run cmd_health
    assert_output_contains "CHECK	warn	luks_devices"
    assert_output_contains "health=warn"
}

@test "cmd_health: no boot-trigger check when no boot trigger is installed" {
    export STUB_SYSTEMCTL_ISACTIVE_RC=0
    export STUB_LUKS_DEVICES="/dev/sda2" STUB_LSBLK_NAME="/dev/sda2"
    write_config
    : >"$DURESSD_CFGDIR/passphrase.luks"
    run cmd_health
    refute_output_contains "boot_trigger"
}

@test "cmd_health: boot trigger installed and armed in HOOKS → ok" {
    export STUB_SYSTEMCTL_ISACTIVE_RC=0
    export STUB_LUKS_DEVICES="/dev/sda2" STUB_LSBLK_NAME="/dev/sda2"
    write_config
    : >"$DURESSD_CFGDIR/passphrase.luks"
    arm_boot_hook
    printf 'HOOKS=(base udev autodetect modconf block duress encrypt filesystems)\n' \
        > "$DURESSD_MKINITCPIO_CONF"
    run cmd_health
    assert_output_contains "boot-time duress trigger is armed"
}

@test "cmd_health: boot trigger installed but 'duress' dropped from HOOKS → fail (drift)" {
    # The exact silent-disarm a manual mkinitcpio -P (or a .pacnew) causes: the
    # install hook is still present, but HOOKS lost 'duress'. health must flag it.
    export STUB_SYSTEMCTL_ISACTIVE_RC=0
    export STUB_LUKS_DEVICES="/dev/sda2" STUB_LSBLK_NAME="/dev/sda2"
    write_config
    : >"$DURESSD_CFGDIR/passphrase.luks"
    arm_boot_hook
    printf 'HOOKS=(base udev autodetect modconf block encrypt filesystems)\n' \
        > "$DURESSD_MKINITCPIO_CONF"
    run cmd_health
    assert_output_contains "installed but DISARMED"
    assert_output_contains "health=fail"
}
