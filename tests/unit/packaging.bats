#!/usr/bin/env bats
# Unit tests for the distro packaging:
#   • packaging/stage.sh lays the expected /usr/local tree (the single source of
#     truth both the .deb and .rpm builds use), with the right modes;
#   • the now generator-aware update guard (src/duressd-update-guard) handles the
#     initramfs-tools (Debian) and dracut (Fedora) layouts too, staying silent
#     when nothing is installed and ALWAYS exiting 0.

load '../lib/common'

GUARD="$REPO_ROOT/src/duressd-update-guard"
STAGE="$REPO_ROOT/packaging/stage.sh"

setup() {
    WORK="$(mktemp -d)"
    # Neutralise every generator branch by default; each test arms the one it needs.
    export DURESSD_INITCPIO_INSTALL="$WORK/none-mkinitcpio"; mkdir -p "$DURESSD_INITCPIO_INSTALL"
    export DURESSD_MKINITCPIO_CONF="$WORK/mkinitcpio.conf"
    export DURESSD_INITRAMFS_IMG="$WORK/absent.img"
    export DURESSD_IT_HOOK="$WORK/it-hook"            # absent → initramfs-tools branch off
    export DURESSD_IT_KEYSCRIPT="$WORK/duress"        # real one is /lib/cryptsetup/scripts/duress
    export DURESSD_CRYPTTAB="$WORK/crypttab"
    export DURESSD_DRACUT_MODDIR="$WORK/90duress"     # absent → dracut branch off
    export DURESSD_DRACUT_IMG="$WORK/absent-dracut.img"
}
teardown() { rm -rf "$WORK"; }

# ── stage.sh ───────────────────────────────────────────────────────────────────
@test "stage.sh lays the core files into DESTDIR with correct modes" {
    run sh "$STAGE" "$WORK/dest"
    assert_ok
    local d="$WORK/dest"
    [ -x "$d/usr/local/bin/duressd" ]
    [ -x "$d/usr/local/lib/duressd/daemon" ]
    [ -x "$d/usr/local/lib/duressd/handler" ]
    [ -x "$d/usr/local/lib/duressd/duressd-update-guard" ]
    [ -x "$d/usr/local/lib/duressd/pam-duress" ]
    [ -f "$d/etc/systemd/system/duressd.service" ]
    [ -f "$d/etc/systemd/system/duressd-health.timer" ]
    [ -f "$d/etc/profile.d/duressd.sh" ]
}

@test "stage.sh ships all three initramfs generator template sets" {
    run sh "$STAGE" "$WORK/dest"
    assert_ok
    local i="$WORK/dest/usr/local/lib/duressd/initramfs"
    # shared core + Arch
    [ -f "$i/duress-boot-lib" ] && [ -x "$i/duress-runtime-hook" ]
    # Debian initramfs-tools
    [ -x "$i/duress-keyscript" ] && [ -x "$i/initramfs-tools-hook" ]
    # Fedora dracut (incl. the systemd gate)
    [ -x "$i/dracut-module-setup" ] && [ -x "$i/dracut-duress-hook" ]
    [ -x "$i/duressd-boot-gate" ] && [ -f "$i/duressd-boot-gate.service" ]
}

@test "stage.sh does NOT create /etc/duressd (left to the maintainer scripts)" {
    run sh "$STAGE" "$WORK/dest"
    assert_ok
    [ ! -e "$WORK/dest/etc/duressd" ]
}

# ── guard: initramfs-tools (Debian) ─────────────────────────────────────────────
@test "guard silent when the initramfs-tools trigger isn't installed" {
    run bash "$GUARD"
    assert_ok
    [ -z "$output" ]
}

@test "guard silent when the initramfs-tools trigger is installed AND armed" {
    : > "$DURESSD_IT_HOOK"
    : > "$DURESSD_IT_KEYSCRIPT"; chmod +x "$DURESSD_IT_KEYSCRIPT"
    printf 'sda3_crypt UUID=abc none luks,keyscript=%s\n' "$DURESSD_IT_KEYSCRIPT" > "$DURESSD_CRYPTTAB"
    run bash "$GUARD"
    assert_ok
    refute_output_contains "DISARMED"
}

@test "guard WARNS (exit 0) when the keyscript was removed" {
    : > "$DURESSD_IT_HOOK"                              # trigger was installed
    rm -f "$DURESSD_IT_KEYSCRIPT"                       # keyscript gone
    printf 'sda3_crypt UUID=abc none luks,keyscript=%s\n' "$DURESSD_IT_KEYSCRIPT" > "$DURESSD_CRYPTTAB"
    run bash "$GUARD"
    assert_ok
    assert_output_contains "DISARMED"
    assert_output_contains "keyscript"
}

@test "guard WARNS (exit 0) when crypttab lost its keyscript= entry" {
    : > "$DURESSD_IT_HOOK"
    : > "$DURESSD_IT_KEYSCRIPT"; chmod +x "$DURESSD_IT_KEYSCRIPT"
    printf 'sda3_crypt UUID=abc none luks\n' > "$DURESSD_CRYPTTAB"   # keyscript= dropped
    run bash "$GUARD"
    assert_ok
    assert_output_contains "DISARMED"
    assert_output_contains "crypttab"
}

# ── guard: dracut (Fedora) ──────────────────────────────────────────────────────
@test "guard silent when the dracut module isn't installed" {
    run bash "$GUARD"
    assert_ok
    [ -z "$output" ]
}

@test "guard silent + exit 0 when the dracut module is installed (no lsinitrd here)" {
    mkdir -p "$DURESSD_DRACUT_MODDIR"; : > "$DURESSD_DRACUT_MODDIR/module-setup.sh"
    run bash "$GUARD"
    assert_ok                 # lsinitrd absent in the test env → image check skipped, never fails
}
