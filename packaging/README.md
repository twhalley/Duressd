# Packaging duressd

Native packages for the two distro families whose boot trigger is VM-validated
(see [`../docs/PORTING.md`](../docs/PORTING.md)): a `.deb` for Debian/Ubuntu
(initramfs-tools) and an `.rpm` for Fedora/RHEL (dracut).

Both lay down the **same `/usr/local` tree** a from-source `install.sh` produces,
so a packaged install and a source install are byte-for-byte identical and the
validated boot triggers behave the same. The file layout lives in one place —
[`stage.sh`](stage.sh) — which both builds call; the per-distro bits are only the
metadata, maintainer scripts, and update-survival hook.

## Build

Build each package **on its target family** (the build tools are distro-specific):

```sh
# on Debian/Ubuntu  (needs: dpkg-deb, coreutils)
make deb        # → dist/duressd_<version>_all.deb

# on Fedora/RHEL   (needs: rpm-build, rpmdevtools)
make rpm        # → dist/duressd-<version>-1.noarch.rpm
```

Version comes from the top-level `VERSION` file. Output goes to `dist/`
(git-ignored); override with `OUTDIR=…`.

## Install

```sh
sudo dpkg -i dist/duressd_<version>_all.deb      # Debian/Ubuntu
sudo rpm  -i dist/duressd-<version>-1.noarch.rpm # Fedora/RHEL
# or: sudo dnf install ./dist/duressd-<version>-1.noarch.rpm   (pulls weak deps)
```

Post-install, the daemon + daily health timer are enabled and `/etc/duressd` is
created `0700`. Then arm it:

```sh
sudo duressd configure            # set the duress passphrase
sudo duressd install-luks-trigger # wire the boot trigger
#   Debian: also add the printed keyscript= option to /etc/crypttab, then
#           sudo update-initramfs -u   (the one manual, deliberately un-automated step)
#   Fedora: fully automatic — it rebuilds the initramfs for you
```

## Update-survival guard

Both packages install a hook that runs [`duressd-update-guard`](../src/duressd-update-guard)
after a kernel / initramfs upgrade and **warns (never fails the transaction)** if
the boot duress trigger looks silently dropped:

- **Debian** — an apt `DPkg::Post-Invoke-Success` snippet at
  `/etc/apt/apt.conf.d/80duressd`; checks the keyscript + the crypttab `keyscript=`
  entry survived.
- **Fedora** — an rpm `%transfiletriggerin -- /boot`, which fires after any
  transaction that touches `/boot` (kernel/dracut upgrades); checks the current
  initramfs still carries the 90duress module.

The one guard script is generator-aware (mkinitcpio / initramfs-tools / dracut) and
is reused by the existing Arch pacman hook too.

## Notes

- The packages install under `/usr/local` (not `/usr`) on purpose: duressd is
  distributed standalone, not through the distro archives, and `/usr/local` keeps it
  clearly separate from distro-managed files and identical to the source install.
  `lintian`/`rpmlint` will flag the `/usr/local` paths — expected, not a defect.
- Removal reverses the installed triggers first (while the CLI still exists), then
  disables the units. `/etc/duressd` (config + duress oracle) is **left in place**;
  remove it by hand if intended.
