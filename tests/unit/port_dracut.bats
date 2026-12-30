#!/usr/bin/env bats
# Unit tests for the Fedora/RHEL (dracut) LUKS-trigger install helpers. These
# exercise _install_luks_dracut / _uninstall_luks_dracut directly via load_cli,
# with every destination pointed at temp dirs and DURESSD_NO_DRACUT=1 so no real
# `dracut -f` runs. They cover the module-placement + config + guard logic that
# IS testable here; the boot-time gate behaviour is validated on a Fedora VM
# (systemd initramfs: a oneshot ordered Before=cryptsetup-pre.target).

load '../lib/common'

setup() {
    setup_stubs; load_cli
    export DURESSD_INITRAMFS_SRC="$REPO_ROOT/initramfs"
    export DURESSD_DRACUT_MODULES="$DURESSD_TESTROOT/dracut-modules"
    export DURESSD_DRACUT_LIBDIR="$DURESSD_TESTROOT/lib-duressd"
    export DURESSD_NO_DRACUT=1
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\n' > "$DURESSD_CFGDIR/config"
}
teardown() { teardown_stubs; }

@test "install places the dracut module (setup + hook) and shared core" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_dracut traces ""
    assert_ok
    [ -f "$DURESSD_DRACUT_MODULES/90duress/module-setup.sh" ]
    [ -f "$DURESSD_DRACUT_MODULES/90duress/duress-hook.sh" ]
    [ -f "$DURESSD_DRACUT_LIBDIR/duress-boot-lib" ]
    [ -x "$DURESSD_DRACUT_MODULES/90duress/duress-hook.sh" ]
}

@test "install ships the systemd-gate wrapper + unit into the module dir" {
    # module-setup.sh installs the gate only on a systemd initramfs, but the
    # installer stages the wrapper + unit into the module dir so it can.
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_dracut traces ""
    assert_ok
    [ -f "$DURESSD_DRACUT_MODULES/90duress/duressd-boot-gate" ]
    [ -x "$DURESSD_DRACUT_MODULES/90duress/duressd-boot-gate" ]
    [ -f "$DURESSD_DRACUT_MODULES/90duress/duressd-boot-gate.service" ]
}

@test "install succeeds in the default layout where libdir == src (no self-copy)" {
    # Regression: on a real install DURESSD_DRACUT_LIBDIR defaults to the same
    # dir as DURESSD_INITRAMFS_SRC, so a naive install(1) would copy the shared
    # core onto itself and error. The -ef guard must skip it.
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    export DURESSD_DRACUT_LIBDIR="$DURESSD_INITRAMFS_SRC"
    run _install_luks_dracut traces ""
    assert_ok
    [ -f "$DURESSD_DRACUT_MODULES/90duress/module-setup.sh" ]
    [ -f "$DURESSD_INITRAMFS_SRC/duress-boot-lib" ]   # original still there
}

@test "uninstall in the default layout keeps the install.sh-shipped shared core" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    export DURESSD_DRACUT_LIBDIR="$DURESSD_INITRAMFS_SRC"
    _install_luks_dracut traces "" >/dev/null 2>&1
    run _uninstall_luks_dracut
    assert_ok
    [ ! -d "$DURESSD_DRACUT_MODULES/90duress" ]
    [ -f "$DURESSD_INITRAMFS_SRC/duress-boot-lib" ]   # shipped original preserved
}

@test "install bakes BOOT_WIPE_DEPTH into the config for dracut -f" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_dracut header ""
    assert_ok
    run grep -E '^BOOT_WIPE_DEPTH=header$' "$DURESSD_CFGDIR/config"
    assert_ok
}

@test "install replaces an existing BOOT_WIPE_DEPTH rather than duplicating it" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    printf 'BOOT_WIPE_DEPTH=traces\n' >> "$DURESSD_CFGDIR/config"
    run _install_luks_dracut full ""
    assert_ok
    run bash -c "grep -cE '^BOOT_WIPE_DEPTH=' '$DURESSD_CFGDIR/config'"
    [ "$output" -eq 1 ]
    run grep -E '^BOOT_WIPE_DEPTH=full$' "$DURESSD_CFGDIR/config"
    assert_ok
}

@test "install skips the rebuild under DURESSD_NO_DRACUT and says so" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_dracut traces ""
    assert_ok
    assert_output_contains "Skipped dracut rebuild"
    assert_output_contains "UNVALIDATED"
    assert_output_contains "dryrun"
}

@test "install refuses when no custom passphrase is configured" {
    rm -f "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_dracut traces ""
    assert_fail
    assert_output_contains "No custom duress passphrase"
    [ ! -d "$DURESSD_DRACUT_MODULES/90duress" ]   # nothing installed on refusal
}

@test "install refuses when the port templates are missing" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    export DURESSD_INITRAMFS_SRC="$DURESSD_TESTROOT/empty"; mkdir -p "$DURESSD_INITRAMFS_SRC"
    run _install_luks_dracut traces ""
    assert_fail
    assert_output_contains "Port templates missing"
}

@test "uninstall removes the whole dracut module directory and the shared core" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    _install_luks_dracut traces "" >/dev/null 2>&1
    run _uninstall_luks_dracut
    assert_ok
    [ ! -d "$DURESSD_DRACUT_MODULES/90duress" ]
    [ ! -f "$DURESSD_DRACUT_LIBDIR/duress-boot-lib" ]
}
