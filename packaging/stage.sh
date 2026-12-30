#!/bin/sh
# shellcheck shell=sh
# packaging/stage.sh DESTDIR — lay the duressd file tree into DESTDIR.
#
# Single source of truth for WHAT a package ships and WHERE. Both the .deb and
# the .rpm build call this; the install path layout mirrors install.sh's copy
# section exactly (prefix /usr/local, so a packaged install and a from-source
# install are byte-for-byte the same tree and the validated boot triggers keep
# working unchanged). This script only lays down files — it never runs systemctl,
# touches /etc/duressd, or edits a boot config; the maintainer scripts do that.
set -eu

DEST="${1:?usage: stage.sh DESTDIR}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"          # repo root (packaging/ is one level down)

lib="$DEST/usr/local/lib/duressd"
bin="$DEST/usr/local/bin"
units="$DEST/etc/systemd/system"
profd="$DEST/etc/profile.d"

# core daemon, handler, CLI
install -D -m0755 "$ROOT/src/daemon"  "$lib/daemon"
install -D -m0755 "$ROOT/src/handler" "$lib/handler"
install -D -m0755 "$ROOT/src/cli"     "$bin/duressd"

# update-survival guard (invoked by the per-distro package hook)
install -D -m0755 "$ROOT/src/duressd-update-guard" "$lib/duressd-update-guard"

# PAM duress helper (install-login-trigger wires it into the PAM stack)
install -D -m0755 "$ROOT/pam/pam-duress" "$lib/pam-duress"

# initramfs templates — install-luks-trigger copies the generator-appropriate
# ones into place. Shipped for all three generators; only the matching set is used.
install -D -m0644 "$ROOT/initramfs/duress-install-hook"       "$lib/initramfs/duress-install-hook"
install -D -m0755 "$ROOT/initramfs/duress-runtime-hook"       "$lib/initramfs/duress-runtime-hook"
install -D -m0644 "$ROOT/initramfs/duress-boot-lib"           "$lib/initramfs/duress-boot-lib"
install -D -m0755 "$ROOT/initramfs/duress-keyscript"          "$lib/initramfs/duress-keyscript"
install -D -m0755 "$ROOT/initramfs/initramfs-tools-hook"      "$lib/initramfs/initramfs-tools-hook"
install -D -m0755 "$ROOT/initramfs/dracut-module-setup"       "$lib/initramfs/dracut-module-setup"
install -D -m0755 "$ROOT/initramfs/dracut-duress-hook"        "$lib/initramfs/dracut-duress-hook"
install -D -m0755 "$ROOT/initramfs/duressd-boot-gate"         "$lib/initramfs/duressd-boot-gate"
install -D -m0644 "$ROOT/initramfs/duressd-boot-gate.service" "$lib/initramfs/duressd-boot-gate.service"

# shell aliases (bash/zsh login shells)
install -D -m0644 "$ROOT/src/aliases.sh" "$profd/duressd.sh"

# systemd units
install -D -m0644 "$ROOT/systemd/duressd.service"        "$units/duressd.service"
install -D -m0644 "$ROOT/systemd/duressd-health.service" "$units/duressd-health.service"
install -D -m0644 "$ROOT/systemd/duressd-health.timer"   "$units/duressd-health.timer"
