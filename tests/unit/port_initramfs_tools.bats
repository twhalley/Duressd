#!/usr/bin/env bats
# Unit tests for the Debian/Ubuntu (initramfs-tools) LUKS-trigger install helpers.
# These exercise _install_luks_initramfs_tools / _uninstall_luks_initramfs_tools
# directly via load_cli, with every destination pointed at temp dirs. They cover
# the file-placement + guard logic that IS testable here; the actual boot-time
# keyscript behaviour needs a Debian VM (the path is UNVALIDATED by design).

load '../lib/common'

setup() {
    setup_stubs; load_cli
    export DURESSD_INITRAMFS_SRC="$REPO_ROOT/initramfs"
    export DURESSD_INITRAMFSTOOLS_HOOKS="$DURESSD_TESTROOT/it-hooks"
    export DURESSD_KEYSCRIPT_DIR="$DURESSD_TESTROOT/cryptsetup-scripts"
    export DURESSD_INITRAMFSTOOLS_LIBDIR="$DURESSD_TESTROOT/lib-duressd"
    export DURESSD_CRYPTTAB="$DURESSD_TESTROOT/crypttab"
    printf 'cryptroot UUID=abcd none luks\n' > "$DURESSD_CRYPTTAB"
}
teardown() { teardown_stubs; }

@test "install places the build hook, keyscript, and shared core" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_initramfs_tools traces ""
    assert_ok
    [ -f "$DURESSD_INITRAMFSTOOLS_HOOKS/duress" ]
    [ -f "$DURESSD_KEYSCRIPT_DIR/duress" ]
    [ -f "$DURESSD_INITRAMFSTOOLS_LIBDIR/duress-boot-lib" ]
    [ -x "$DURESSD_KEYSCRIPT_DIR/duress" ]
}

@test "install succeeds in the default layout where libdir == src (no self-copy)" {
    # Regression: on a real install DURESSD_INITRAMFSTOOLS_LIBDIR defaults to the
    # same dir as DURESSD_INITRAMFS_SRC, so a naive install(1) would try to copy
    # the shared core onto itself and error out. The -ef guard must skip it.
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    export DURESSD_INITRAMFSTOOLS_LIBDIR="$DURESSD_INITRAMFS_SRC"
    run _install_luks_initramfs_tools traces ""
    assert_ok
    [ -f "$DURESSD_KEYSCRIPT_DIR/duress" ]
    [ -f "$DURESSD_INITRAMFS_SRC/duress-boot-lib" ]   # original still there
}

@test "uninstall in the default layout keeps the install.sh-shipped shared core" {
    # Mirror of the above: uninstall must not delete the original when
    # libdir == src — only trigger-owned copies get removed.
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    export DURESSD_INITRAMFSTOOLS_LIBDIR="$DURESSD_INITRAMFS_SRC"
    _install_luks_initramfs_tools traces "" >/dev/null 2>&1
    run _uninstall_luks_initramfs_tools
    assert_ok
    [ -f "$DURESSD_INITRAMFS_SRC/duress-boot-lib" ]   # shipped original preserved
}

@test "install prints the manual crypttab + update-initramfs steps" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_initramfs_tools full ""
    assert_ok
    assert_output_contains "keyscript="
    assert_output_contains "update-initramfs -u"
    assert_output_contains "UNVALIDATED"
    assert_output_contains "dryrun"
}

@test "install honours the depth argument in the printed config hint" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_initramfs_tools header ""
    assert_ok
    assert_output_contains "BOOT_WIPE_DEPTH=header"
}

@test "install refuses when no custom passphrase is configured" {
    rm -f "$DURESSD_CFGDIR/passphrase.luks"
    run _install_luks_initramfs_tools traces ""
    assert_fail
    assert_output_contains "No custom duress passphrase"
    [ ! -f "$DURESSD_INITRAMFSTOOLS_HOOKS/duress" ]   # nothing installed on refusal
}

@test "install refuses when the port templates are missing" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    export DURESSD_INITRAMFS_SRC="$DURESSD_TESTROOT/empty"; mkdir -p "$DURESSD_INITRAMFS_SRC"
    run _install_luks_initramfs_tools traces ""
    assert_fail
    assert_output_contains "Port templates missing"
}

@test "uninstall removes the hook, keyscript, and shared core" {
    printf 'oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    _install_luks_initramfs_tools traces "" >/dev/null 2>&1
    run _uninstall_luks_initramfs_tools
    assert_ok
    [ ! -f "$DURESSD_INITRAMFSTOOLS_HOOKS/duress" ]
    [ ! -f "$DURESSD_KEYSCRIPT_DIR/duress" ]
    assert_output_contains "update-initramfs -u"
}
