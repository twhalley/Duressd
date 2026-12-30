Name:           duressd
Version:        %{duressd_version}
Release:        1%{?dist}
Summary:        LUKS duress-wipe service with a boot-time trigger

License:        MIT
URL:            https://github.com/twhalley/Duressd
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch

Requires:       systemd
Requires:       socat
Requires:       cryptsetup
Requires:       util-linux
Requires:       device-mapper
Requires:       openssl
Requires:       coreutils
Recommends:     mdadm
Recommends:     efibootmgr
Recommends:     tpm2-tools
Suggests:       tor

# The initramfs templates under /usr/local/lib/duressd/initramfs are run INSIDE an
# initramfs (with its own busybox ash / dracut sh), never on the host. Suppress
# RPM's automatic interpreter dependency for the Arch hook's #!/usr/bin/ash
# shebang, which Fedora does not provide and which this package never needs.
%global __requires_exclude ^/usr/bin/ash$

%description
duressd arms a duress passphrase that erases LUKS key material (and, by
configuration, boot artefacts, TPM-sealed keys and the full device) instead of
unlocking. It can fire from the boot initramfs prompt, a local run, an SSH kill
switch, or a PAM login, and verifies the duress passphrase against an Argon2id
oracle so a normal unlock is never affected.

On Fedora/RHEL the boot trigger integrates with dracut as a systemd-ordered gate;
wire it up after install with: sudo duressd install-luks-trigger (fully automatic,
it rebuilds the initramfs — no crypttab edit needed).

%prep
%autosetup -n %{name}-%{version}

%build
# nothing to compile — shell + the shared boot-wipe core

%install
rm -rf %{buildroot}
sh packaging/stage.sh %{buildroot}

%files
%license LICENSE
%doc README.md SECURITY.md CHANGELOG.md docs/PORTING.md
%dir /usr/local/lib/duressd
%dir /usr/local/lib/duressd/initramfs
/usr/local/lib/duressd/daemon
/usr/local/lib/duressd/handler
/usr/local/lib/duressd/pam-duress
/usr/local/lib/duressd/duressd-update-guard
/usr/local/lib/duressd/initramfs/*
/usr/local/bin/duressd
%config(noreplace) /etc/systemd/system/duressd.service
%config(noreplace) /etc/systemd/system/duressd-health.service
%config(noreplace) /etc/systemd/system/duressd-health.timer
%config(noreplace) /etc/profile.d/duressd.sh

%post
# Private config/oracle dir (root-only); created here so its mode is guaranteed.
if [ ! -d /etc/duressd ]; then
    install -d -m 0700 -o root -g root /etc/duressd
fi
if [ -d /run/systemd/system ]; then
    systemctl daemon-reload || :
    systemctl enable --now duressd.service || :
    systemctl enable --now duressd-health.timer || :
fi
echo "  duressd installed. Next:  sudo duressd configure   then   sudo duressd install-luks-trigger"

%preun
# $1 == 0 → final removal (not an upgrade). Reverse triggers while the CLI still
# exists, then stop/disable the units. Skip reversals with DURESSD_KEEP_TRIGGERS=1.
if [ "$1" = 0 ]; then
    if [ "${DURESSD_KEEP_TRIGGERS:-}" != 1 ] && [ -x /usr/local/bin/duressd ]; then
        duressd install-luks-trigger  --uninstall 2>/dev/null || :
        duressd install-login-trigger --uninstall 2>/dev/null || :
        duressd install-ssh-trigger   --uninstall 2>/dev/null || :
    fi
    if [ -d /run/systemd/system ]; then
        systemctl disable --now duressd-health.timer 2>/dev/null || :
        systemctl disable --now duressd.service 2>/dev/null || :
    fi
fi

%postun
if [ -d /run/systemd/system ]; then
    systemctl daemon-reload || :
fi
# /etc/duressd (config + duress oracle) is deliberately left in place on removal.

# Update-survival guard (Fedora-native): fire after any transaction that touches
# /boot — i.e. kernel / dracut / kernel-core upgrades — and warn if the boot
# duress trigger looks silently dropped. Always exits 0.
%transfiletriggerin -- /boot
if [ -x /usr/local/lib/duressd/duressd-update-guard ]; then
    /usr/local/lib/duressd/duressd-update-guard || :
fi

%changelog
* Tue Dec 30 2026 twhalley <twhalley@users.noreply.github.com> - 1.0.0-1
- Initial RPM packaging (dracut boot trigger, systemd daemon, update-survival guard)
