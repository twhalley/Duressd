#!/usr/bin/env bats
# Unit tests for the boot hook's DRY-RUN mode: `duressd.dryrun` on the kernel
# cmdline makes the duress passphrase PREVIEW the wipe in green and destroy
# nothing (so you can verify the passphrase is recognised before relying on it).

load '../lib/common'

setup() {
    # Shim cryptsetup + dd + sync so we can assert what runs. All log to $CMDLOG.
    CMDLOG="$(mktemp)"
    SHIM="$(mktemp -d)"
    for c in cryptsetup dd sync; do
        cat > "$SHIM/$c" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "$c" "\$*" >> "$CMDLOG"
exit 0
EOF
        chmod +x "$SHIM/$c"
    done
    PATH="$SHIM:$PATH"
    # shellcheck disable=SC1090
    source "$REPO_ROOT/initramfs/duress-runtime-hook"
    CMDLINE="$(mktemp)"
    export DURESS_CMDLINE="$CMDLINE"
    # A fake efivarfs: the real run must never reach the host's firmware.
    export DURESS_EFIVARS="$(mktemp -d)"
    G=8be4df61-93ca-11d2-aa0d-00e098032b8c
    for v in Boot0000 Boot001A BootOrder BootNext BootCurrent BootOptionSupport Timeout PK db; do
        : > "$DURESS_EFIVARS/$v-$G"
    done
    : > "$DURESS_EFIVARS/Boot0001-ec87d643-eba4-4bb5-a1e5-3f3e36b20da9"   # vendor GUID
}
teardown() { rm -rf "$SHIM" "$DURESS_EFIVARS"; rm -f "$CMDLOG" "$CMDLINE"; }

# ── _duress_is_dryrun detection ──────────────────────────────────────────────
@test "is_dryrun: bare 'duressd.dryrun' on the cmdline → yes" {
    echo 'root=/dev/x quiet duressd.dryrun rw' > "$CMDLINE"
    run _duress_is_dryrun
    assert_ok
}

@test "is_dryrun: 'duressd.dryrun=1' → yes" {
    echo 'root=/dev/x duressd.dryrun=1' > "$CMDLINE"
    run _duress_is_dryrun
    assert_ok
}

@test "is_dryrun: absent → no" {
    echo 'root=/dev/x quiet rw' > "$CMDLINE"
    run _duress_is_dryrun
    assert_fail
}

@test "is_dryrun: a lookalike token (duressd.dryruns) does NOT match" {
    echo 'root=/dev/x duressd.dryruns=1' > "$CMDLINE"
    run _duress_is_dryrun
    assert_fail
}

@test "is_dryrun: missing cmdline file → no (fail safe: real wipe stays armed)" {
    export DURESS_CMDLINE=/nonexistent/cmdline
    run _duress_is_dryrun
    assert_fail
}

# ── _duress_destroy dry-run vs real ──────────────────────────────────────────
@test "dry run PREVIEWS in green and destroys NOTHING" {
    run _duress_destroy /dev/sdX 1
    assert_output_contains "DRY RUN"
    assert_output_contains "NOTHING was wiped"
    assert_output_contains $'\033[1;32m'                 # bright-green
    # not a single destructive command ran
    [ ! -s "$CMDLOG" ]
}

@test "real run erases the LUKS keyslots and overwrites the disk" {
    run _duress_destroy /dev/sdX 0
    run grep -E '^cryptsetup luksErase' "$CMDLOG"
    assert_ok
    run grep -E '^dd ' "$CMDLOG"
    assert_ok
    # the real path shows the generic error, never the green DRY RUN banner
    run grep -a 'DRY RUN' "$CMDLOG"
    assert_fail
}

@test "real run deletes the UEFI boot entries and no other EFI variable" {
    run _duress_destroy /dev/sdX 0
    assert_ok
    run ls "$DURESS_EFIVARS"
    for v in Boot0000 Boot001A BootOrder BootNext; do refute_output_contains "$v-$G"; done
    for v in BootCurrent BootOptionSupport Timeout PK db; do assert_output_contains "$v-$G"; done
    assert_output_contains "Boot0001-ec87d643"
}

@test "dry run keeps the UEFI boot entries" {
    run _duress_destroy /dev/sdX 1
    assert_output_contains "UEFI boot entry"
    [ -e "$DURESS_EFIVARS/Boot0000-$G" ]
    [ -e "$DURESS_EFIVARS/BootOrder-$G" ]
}

@test "real run on a BIOS system (no efivars) still completes" {
    rm -rf "$DURESS_EFIVARS"
    run _duress_destroy /dev/sdX 0
    assert_ok
}
