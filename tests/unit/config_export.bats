#!/usr/bin/env bats
# Unit tests for `duressd export-config` / `import-config` (portable config
# backup for the reinstall kit). These exercise the CLI functions directly via
# load_cli; the root requirement is enforced in ensure_daemon_access (not called
# here), so these run unprivileged.

load '../lib/common'

setup()    { setup_stubs; load_cli; }
teardown() { teardown_stubs; }

@test "export-config writes an archive containing config and passphrase.luks" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\n' > "$DURESSD_CFGDIR/config"
    printf 'fake-oracle-bytes' > "$DURESSD_CFGDIR/passphrase.luks"
    local out="$DURESSD_TESTROOT/export.tar.gz"
    run cmd_export_config "$out"
    assert_ok
    [ -f "$out" ]
    run tar -tzf "$out"
    assert_output_contains "config"
    assert_output_contains "passphrase.luks"
}

@test "export-config fails cleanly when the system is not configured" {
    rm -f "$DURESSD_CFGDIR/config"
    run cmd_export_config "$DURESSD_TESTROOT/x.tar.gz"
    assert_fail
    assert_output_contains "Not configured"
}

@test "export-config warns that the archive holds the passphrase oracle" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\n' > "$DURESSD_CFGDIR/config"
    printf 'oracle' > "$DURESSD_CFGDIR/passphrase.luks"
    run cmd_export_config "$DURESSD_TESTROOT/e.tar.gz"
    assert_ok
    assert_output_contains "passphrase oracle"
}

@test "import-config restores config + passphrase into an empty config dir" {
    local src="$DURESSD_TESTROOT/src"; mkdir -p "$src"
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\n' > "$src/config"
    printf 'oracle' > "$src/passphrase.luks"
    local arc="$DURESSD_TESTROOT/a.tar.gz"
    tar -czf "$arc" -C "$src" config passphrase.luks
    rm -f "$DURESSD_CFGDIR/config"
    run cmd_import_config "$arc"
    assert_ok
    [ -f "$DURESSD_CFGDIR/config" ]
    [ -f "$DURESSD_CFGDIR/passphrase.luks" ]
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "CONFIGURED=true"
}

@test "import-config refuses to overwrite an existing config without --force" {
    printf 'CONFIGURED=true\n' > "$DURESSD_CFGDIR/config"
    local src="$DURESSD_TESTROOT/src"; mkdir -p "$src"; printf 'CONFIGURED=true\n' > "$src/config"
    local arc="$DURESSD_TESTROOT/a.tar.gz"; tar -czf "$arc" -C "$src" config
    run cmd_import_config "$arc"
    assert_fail
    assert_output_contains "refusing to overwrite"
}

@test "import-config --force overwrites an existing config" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=luks\n' > "$DURESSD_CFGDIR/config"
    local src="$DURESSD_TESTROOT/src"; mkdir -p "$src"
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\n' > "$src/config"
    local arc="$DURESSD_TESTROOT/a.tar.gz"; tar -czf "$arc" -C "$src" config
    run cmd_import_config --force "$arc"
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=custom"
}

@test "import-config rejects an archive that is not a duressd export" {
    local src="$DURESSD_TESTROOT/src"; mkdir -p "$src"; printf 'hello\n' > "$src/notconfig"
    local arc="$DURESSD_TESTROOT/bad.tar.gz"; tar -czf "$arc" -C "$src" notconfig
    rm -f "$DURESSD_CFGDIR/config"
    run cmd_import_config "$arc"
    assert_fail
    assert_output_contains "not a duressd export"
}

@test "import-config rejects a config file that lacks the CONFIGURED= marker" {
    local src="$DURESSD_TESTROOT/src"; mkdir -p "$src"; printf 'rm -rf /\n' > "$src/config"
    local arc="$DURESSD_TESTROOT/evil.tar.gz"; tar -czf "$arc" -C "$src" config
    rm -f "$DURESSD_CFGDIR/config"
    run cmd_import_config "$arc"
    assert_fail
    assert_output_contains "does not look like a duressd config"
}

@test "export then import round-trips config + oracle byte-for-byte to a new dir" {
    printf 'CONFIGURED=true\nPASSWORD_TYPE=custom\nWIPE_FULL_DEVICE=true\n' > "$DURESSD_CFGDIR/config"
    printf 'ORACLE-BYTES-123' > "$DURESSD_CFGDIR/passphrase.luks"
    local before; before=$(sha256sum "$DURESSD_CFGDIR/config" "$DURESSD_CFGDIR/passphrase.luks" | awk '{print $1}')
    local arc="$DURESSD_TESTROOT/rt.tar.gz"
    run cmd_export_config "$arc"; assert_ok
    export DURESSD_CFGDIR="$DURESSD_TESTROOT/cfg2"; mkdir -p "$DURESSD_CFGDIR"
    run cmd_import_config "$arc"; assert_ok
    local after; after=$(sha256sum "$DURESSD_CFGDIR/config" "$DURESSD_CFGDIR/passphrase.luks" | awk '{print $1}')
    [ "$before" = "$after" ]
}
