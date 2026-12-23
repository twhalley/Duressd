# Porting duressd to other distributions

duressd was developed and validated on **Arch Linux**. This document maps what
is already distro-agnostic versus what is Arch-specific, so a port to Debian/
Ubuntu, Fedora, or others is a checklist rather than an archaeology dig.

> Status: **planning / not yet implemented.** The runtime triggers and the wipe
> engine already run on any systemd distro; the boot trigger, the update guard,
> the test-image builder, and packaging are the Arch-bound pieces that a port
> must replace. Tracked as the next roadmap milestone after Arch v1.

## What is already portable

These depend only on systemd + standard userspace (`cryptsetup`, `wipefs`,
`dd`, `blkdiscard`, `mdadm`, `dmsetup`, `findmnt`, `openssl`) and need no
per-distro work beyond ensuring the packages are installed:

| Component | Portable? | Notes |
|-----------|-----------|-------|
| Wipe engine (`src/handler`) | ✅ | Pure POSIX userspace; topology-independent (LUKS/RAID/LVM) |
| Daemon + control socket (`src/daemon`) | ✅ | systemd unit + root `0600` Unix socket |
| CLI (`src/cli`) | ✅ | Bash; no Arch-isms |
| Local trigger | ✅ | CLI → socket |
| Remote SSH trigger | ✅ | `authorized_keys` forced command — same everywhere |
| PAM login trigger | ✅ | `pam_exec` — works on any PAM stack; `install-login-trigger` edits the distro's PAM file |
| systemd units (`duressd.service`, `duressd-health.*`) | ✅ | All three target distros use systemd |
| `export-config` / `import-config` | ✅ | Plain tar of `/etc/duressd` |

## What is Arch-specific and must be ported

| Component | Arch mechanism | Debian/Ubuntu | Fedora/RHEL |
|-----------|----------------|---------------|-------------|
| **Boot trigger** (initramfs duress passphrase) | mkinitcpio: `/etc/initcpio/{install,hooks}/duress`, `HOOKS=(… duress encrypt …)` in `/etc/mkinitcpio.conf`, rebuilt with `mkinitcpio -P` | **initramfs-tools** (`/etc/initramfs-tools/hooks/` + `scripts/init-premount/`, `update-initramfs -u`) **or dracut** | **dracut** module (`/usr/lib/dracut/modules.d/NNduress/module-setup.sh`, `dracut -f`) |
| **Update-survival guard** (re-warn if a kernel/initramfs update drops the hook) | pacman `PostTransaction` hook (`/usr/share/libalpm/hooks/`) → `src/duressd-update-guard` | `/etc/kernel/postinst.d/` drop-in, or an apt hook | `kernel-install` plugin, or a dnf `%posttrans` |
| **initramfs image path / list tool** | `/boot/initramfs-linux.img`, `lsinitcpio -l` | `/boot/initrd.img-$(uname -r)`, `lsinitramfs` | `/boot/initramfs-$(uname -r).img`, `lsinitrd` |
| **Test-image / golden builder** | `pacstrap` (`tests/physical/build-laptop-image.sh`, `tests/e2e/*`) | `debootstrap` | `dnf --installroot` / `mock` |
| **Packaging** | `install.sh` (and a future `PKGBUILD` / AUR) | `.deb` (`debian/` + `dpkg-buildpackage`) | `.rpm` (`.spec`) |

### The health drift check is parameterised, but only Arch-aware so far

`cmd_health`'s boot-trigger drift check (handler check 6) and
`src/duressd-update-guard` both read three env-overridable paths that currently
default to the mkinitcpio layout:

- `DURESSD_MKINITCPIO_CONF` (default `/etc/mkinitcpio.conf`)
- `DURESSD_INITCPIO_INSTALL` (default `/etc/initcpio/install`)
- `DURESSD_INITRAMFS_IMG` (default `/boot/initramfs-linux.img`)

A port should detect the active initramfs generator and point these (and the
`grep` for the `duress` hook) at the right layout, or add a generator-specific
check alongside the mkinitcpio one.

## Suggested order

1. **Debian/Ubuntu boot trigger** via initramfs-tools (largest install base; the
   `scripts/init-premount/` hook maps cleanly onto the existing pre-root-mount
   logic in `initramfs/duress-runtime-hook`).
2. **Fedora boot trigger** via a dracut module.
3. **Per-distro update-survival guard** for each.
4. **`.deb` and `.rpm` packaging** (postinst enables `duressd.service` +
   `duressd-health.timer`, matching `install.sh`).
5. **Port the golden/e2e builder** to debootstrap so the boot trigger is
   CI-tested per distro, not just unit-tested.

## Invariants a port must not break

- **Phase 1 (`luksErase`) runs first**, before any slow overwrite — the
  interrupted-wipe guarantee (unit-tested in `tests/unit/phase_selection.bats`).
- The control socket stays **root-only** (`0600`).
- The config parser stays an **allowlist** — never `source` `/etc/duressd/config`.
- A weak duress passphrase stays rejected (min length), per-distro packaging
  included.
