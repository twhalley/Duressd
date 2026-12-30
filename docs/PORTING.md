# Porting duressd to other distributions

duressd was developed and validated on **Arch Linux**. This document maps what
is already distro-agnostic versus what is Arch-specific, so a port to Debian/
Ubuntu, Fedora, or others is a checklist rather than an archaeology dig.

> Status: **boot trigger now covers all three mainstream initramfs generators —
> Arch (validated), Debian/Ubuntu + Fedora/RHEL (implemented, UNVALIDATED).** The
> runtime triggers and the wipe engine already run on any systemd distro. The
> wipe/preview core is a single shared file (`initramfs/duress-boot-lib`) sourced
> by all three: the Arch mkinitcpio hook, the Debian/Ubuntu **initramfs-tools**
> integration, and the Fedora/RHEL/openSUSE **dracut** module. The Debian and
> Fedora paths are written against the documented mechanisms but have **not** been
> booted on those distros yet — each must be validated in a VM before anyone
> relies on it (exactly how the Arch hook was built then validated). Still to do:
> per-distro update guard, debootstrap/mock builders, and `.deb`/`.rpm` packaging.

## What is already portable

These depend only on systemd + standard userspace (`cryptsetup`, `wipefs`,
`dd`, `blkdiscard`, `mdadm`, `dmsetup`, `findmnt`, `openssl`) and need no
per-distro work beyond ensuring the packages are installed:

| Component | Portable? | Notes |
|-----------|-----------|-------|
| Wipe engine (`src/handler`) | ✅ | Pure POSIX userspace; topology-independent (LUKS/RAID/LVM) |
| Boot-wipe core (`initramfs/duress-boot-lib`) | ✅ | Generator-agnostic POSIX-sh: `_duress_destroy` + depth wipe + EFI-entry clear + dry-run. Single audited copy, sourced by every initramfs integration |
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
| **Boot trigger** (initramfs duress passphrase) | mkinitcpio: `/etc/initcpio/{install,hooks}/duress`, `HOOKS=(… duress encrypt …)` in `/etc/mkinitcpio.conf`, rebuilt with `mkinitcpio -P` | **initramfs-tools** — *implemented (unvalidated)*: crypttab `keyscript=`, build hook `/etc/initramfs-tools/hooks/duress`, `update-initramfs -u` | **dracut** — *implemented (unvalidated)*: module `/usr/lib/dracut/modules.d/90duress/` (sources the shared core, resolves `rd.luks.uuid=`), rebuilt with `dracut -f` |
| **Update-survival guard** (re-warn if a kernel/initramfs update drops the hook) | pacman `PostTransaction` hook (`/usr/share/libalpm/hooks/`) → `src/duressd-update-guard` | `/etc/kernel/postinst.d/` drop-in, or an apt hook | `kernel-install` plugin, or a dnf `%posttrans` |
| **initramfs image path / list tool** | `/boot/initramfs-linux.img`, `lsinitcpio -l` | `/boot/initrd.img-$(uname -r)`, `lsinitramfs` | `/boot/initramfs-$(uname -r).img`, `lsinitrd` |
| **Test-image / golden builder** | `pacstrap` (`tests/physical/build-laptop-image.sh`, `tests/e2e/*`) | `debootstrap` | `dnf --installroot` / `mock` |
| **Packaging** | `install.sh` (and a future `PKGBUILD` / AUR) | `.deb` (`debian/` + `dpkg-buildpackage`) | `.rpm` (`.spec`) |

### Debian/Ubuntu boot trigger (implemented, UNVALIDATED)

`duressd install-luks-trigger` detects the initramfs generator: with no
`mkinitcpio` but `update-initramfs` present it routes to the initramfs-tools
integration (`_install_luks_initramfs_tools`). The pieces:

- **`initramfs/duress-keyscript`** → installed at `/lib/cryptsetup/scripts/duress`.
  A crypttab *keyscript* is the integration point: cryptroot runs it to obtain the
  key, so it prompts at the console, tests the entry against the baked Argon2id
  oracle (identical test to the Arch hook), and either `_duress_destroy` + powers
  off (duress) or emits the real passphrase on stdout for a normal unlock. A
  keyscript is preferred over a `scripts/init-premount`/`local-top` drop-in
  because its ordering is deterministic (cryptroot invokes it *to get the key*),
  whereas a plain pre-mount script has no guaranteed ordering before cryptroot.
- **`initramfs/initramfs-tools-hook`** → installed at
  `/etc/initramfs-tools/hooks/duress`. Run by `update-initramfs`, it bakes
  `cryptsetup`/`dd`/`poweroff`/`stty`, the shared core (`/duress-boot-lib`), the
  oracle (`/duress-oracle.luks`), and the depth/progress flags — mirroring the
  Arch build hook and reading the same `BOOT_WIPE_*` config keys.
- The one boot-critical edit — adding `keyscript=/lib/cryptsetup/scripts/duress`
  to the root entry's options in `/etc/crypttab` — is left **manual** on this
  unvalidated path; `install-luks-trigger` prints the exact line. Auto-editing a
  boot config is deferred until the path is VM-validated.

**Validate before trusting it** (in a Debian/Ubuntu VM, never on a real box):
1. `duressd configure` (custom passphrase) → `duressd install-luks-trigger`.
2. Add the printed `keyscript=` option to `/etc/crypttab`, then `update-initramfs -u`.
3. Add `duressd.dryrun` to the kernel cmdline, reboot, enter the duress
   passphrase → confirm the GREEN preview and that **nothing** is destroyed, and
   that a normal passphrase still boots.
4. Only then test a real duress wipe on a throwaway VM disk.

### Fedora/RHEL/openSUSE boot trigger (implemented, UNVALIDATED)

`duressd install-luks-trigger` routes to the dracut integration
(`_install_luks_dracut`) when neither `mkinitcpio` nor `update-initramfs` is
present but `dracut` is. Unlike Debian this path is **fully automatic — no
crypttab edit**:

- **`initramfs/dracut-module-setup`** → installed as
  `/usr/lib/dracut/modules.d/90duress/module-setup.sh`. Its `check()`
  auto-includes the module whenever the oracle is present; `install()` bakes the
  shared core (`/duress-boot-lib`), the oracle, and the `BOOT_WIPE_*` flags (same
  config keys as the Arch/Debian hooks) and installs the runtime hook.
- **`initramfs/dracut-duress-hook`** → the runtime hook. It resolves the LUKS
  device from the existing `rd.luks.uuid=` (and `rd.luks.name=`) cmdline, prompts,
  tests the same Argon2id oracle, and either `_duress_destroy` + powers off
  (duress) or opens the volume itself as `luks-<uuid>` so the crypt module's
  unlock is satisfied (normal).
- `install-luks-trigger` writes `BOOT_WIPE_DEPTH` into the config and runs
  `dracut -f` (skip with `DURESSD_NO_DRACUT` for tests). Seams:
  `DURESSD_DRACUT_MODULES`, `DURESSD_DRACUT_LIBDIR`.

**Known open question to settle in the VM:** the exact dracut **hook stage** that
pre-empts the crypt unlock differs between a systemd-in-initramfs build (Fedora
default, LUKS opened by `systemd-cryptsetup@.service` from `rd.luks.uuid=`) and
the legacy crypt module. The first cut installs the hook in `pre-mount`; if the
duress prompt does not appear before the normal unlock, move the stage earlier or
integrate with `systemd-cryptsetup`. A wrong stage fails **safe** (normal unlock
still works; the duress check just does not fire).

**Validate before trusting it** (in a Fedora VM, never on a real box):
1. `duressd configure` (custom passphrase) → `duressd install-luks-trigger`
   (installs the module + runs `dracut -f`; no crypttab edit).
2. Add `duressd.dryrun` to the kernel cmdline, reboot, enter the duress
   passphrase → confirm the GREEN preview, that **nothing** is destroyed, and that
   a normal passphrase still boots. If the prompt never appears, tune the hook
   stage (above) and `dracut -f` again.
3. Only then test a real duress wipe on a throwaway VM disk.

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

1. ~~**Debian/Ubuntu boot trigger** via initramfs-tools~~ — **implemented**
   (keyscript + build hook). **Validate in a Debian VM**, then auto-edit
   `/etc/crypttab` from `install-luks-trigger` once proven.
2. ~~**Fedora boot trigger** via a dracut module~~ — **implemented** (module +
   hook on the shared core, resolves `rd.luks.uuid=`). **Validate in a Fedora
   VM**, settling the hook-stage question above.
3. **Per-distro update-survival guard** for each.
4. **`.deb` and `.rpm` packaging** (postinst enables `duressd.service` +
   `duressd-health.timer`, matching `install.sh`).
5. **Port the golden/e2e builder** to debootstrap/mock so the boot trigger is
   CI-tested per distro, not just unit-tested.

## Invariants a port must not break

- **The wipe/preview logic stays in `initramfs/duress-boot-lib` — one copy.** A
  new generator sources it; it does not fork the destruction code. The boot-hook
  unit tests (`tests/unit/boot_hook_*.bats`) run against the lib.
- **Phase 1 (`luksErase`) runs first**, before any slow overwrite — the
  interrupted-wipe guarantee (unit-tested in `tests/unit/phase_selection.bats`).
- The control socket stays **root-only** (`0600`).
- The config parser stays an **allowlist** — never `source` `/etc/duressd/config`.
- A weak duress passphrase stays rejected (min length), per-distro packaging
  included.
