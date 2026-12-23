# duressd

A Linux system service that destroys every LUKS-encrypted volume on the machine and powers off immediately when a duress passphrase is entered.

Runs as a root `systemd` service. All control goes through a Unix socket served by `socat`. The CLI (`duressd`) speaks to the daemon over that socket and can be driven interactively or by script.

---

## How it works

```
duressd configure        ← store passphrase, choose wipe depth
         │
         ▼
  /etc/duressd/config    ← root-only, 0600

duressd trigger          ← enter duress passphrase
         │
         ▼
  daemon verifies pass   ← LUKS --test-passphrase OR Argon2id LUKS2 container
         │
         ├─ Phase 1 (always)
         │    lsblk → find all LUKS devices (partitions, md RAID, LVM, loop…)
         │    wipefs + luksErase + 16 MiB header overwrite on every device found
         │    close all dm-crypt mappings
         │
         ├─ Phase 1.5 (optional: wipe_boot_artifacts=true)
         │    scrub ESP + unencrypted /boot (Qubes, GRUB, systemd-boot)
         │    overwrite MBR / BIOS-boot gap (GRUB core.img)
         │    clear UEFI NVRAM boot entries
         │
         ├─ Phase 1.6 (optional: wipe_hardware_keys=true)
         │    tpm2_clear → evict TPM-sealed FDE keys
         │
         ├─ Phase 1.7 (optional: wipe_secureboot_keys=true)
         │    clear Secure Boot keys (db/KEK/PK), best-effort
         │
         ├─ Phase 2 (optional: overwrite_luks_header=true; skipped if Phase 3 is on)
         │    openssl rand | dd  →  each LUKS header region (measured size)
         │    blkdiscard
         │
         ├─ Phase 3 (optional: wipe_full_device=true)
         │    overwrite entire parent block device(s) with random data
         │    stop RAID arrays (mdadm --stop)
         │    wipefs on RAID member superblocks
         │
         └─ Phase 4 (always)
              sync
              systemctl poweroff --force --force
              echo o > /proc/sysrq-trigger  ← last resort
```

**After Phase 1 the data is cryptographically irrecoverable** — the LUKS volume key is gone. Phases 2 and 3 add forensic deniability and physical overwrite, not additional secrecy. (This holds at the logical layer on all media, and at the *physical* layer on TRIM-honouring drives; see [Flash media & wear-levelling](#security-model) for the one caveat on USB/SD flash.)

---

## Requirements

| Tool | Package (Debian/Ubuntu) | Package (Arch) | Purpose |
|------|------------------------|----------------|---------|
| `socat` | `socat` | `socat` | Unix socket IPC |
| `cryptsetup` | `cryptsetup` | `cryptsetup` | LUKS verify + erase |
| `wipefs` | `util-linux` | `util-linux` | Remove filesystem signatures |
| `dmsetup` | `dmsetup` | `device-mapper` | Tear down dm-crypt mappings |
| `lsblk` | `util-linux` | `util-linux` | Enumerate block devices |
| `blkdiscard` | `util-linux` | `util-linux` | TRIM/UNMAP after wipe |
| `openssl` | `openssl` | `openssl` | Fast random data (AES-NI) |
| `findmnt` | `util-linux` | `util-linux` | Locate mountpoints |
| `shred` | `coreutils` | `coreutils` | Secure-erase passphrase file |
| `mdadm` *(optional)* | `mdadm` | `mdadm` | RAID teardown (Phase 3 only) |
| `efibootmgr` *(optional)* | `efibootmgr` | `efibootmgr` | Clear UEFI NVRAM entries (Phase 1.5) |
| `tpm2_clear` *(optional)* | `tpm2-tools` | `tpm2-tools` | Evict TPM-sealed FDE keys (Phase 1.6) |

`install.sh` checks for all required tools and prints the correct install command for your distro before aborting.

---

## Installation

### One-liner (recommended)

```bash
curl -sSL https://raw.githubusercontent.com/twhalley/Duressd/main/install.sh | sudo bash
```

Or with `wget`:

```bash
wget -qO- https://raw.githubusercontent.com/twhalley/Duressd/main/install.sh | sudo bash
```

When run this way `install.sh` detects that the `src/` tree is absent, downloads the full archive from GitHub automatically, and proceeds with the normal install. No separate bootstrap script needed.

> ⚠️ **`curl … | sudo bash` runs unverified code as root** and defaults to the moving `main` branch — there is no signature/checksum check. For a security tool, prefer **clone-review-run** (below), or at least pin a **reviewed tag** (e.g. `v1.0.0`) rather than `main`: `curl -sSL …/<TAG>/install.sh | DURESSD_REF=<TAG> sudo bash` (the bootstrap downloads the archive for `$DURESSD_REF`). See the [releases page](https://github.com/twhalley/Duressd/releases) for tags.

### Manual install

```bash
git clone https://github.com/twhalley/Duressd.git ~/Duressd
cd ~/Duressd
sudo bash install.sh install
sudo duressd configure
```

Run `install.sh` from inside the cloned folder. The commands in this README assume the clone is at `~/Duressd`; if yours is elsewhere, find it with:

```bash
find ~ -type d -iname duressd -not -path '*/.*' 2>/dev/null
```

`install.sh` copies binaries, installs the systemd unit, enables and starts the service, and installs shell aliases for bash, zsh, and fish.

```
sudo bash install.sh install     # install everything
sudo bash install.sh uninstall   # auto-reverses the boot/PAM/SSH triggers first, then removes everything (prompts before wiping config)
sudo bash install.sh status      # check all components are present and running
```

### Update

```bash
cd ~/Duressd
git switch main && git pull
sudo bash install.sh install
```

If you use the boot trigger, install it again afterwards, with the depth you chose (default `traces`). The boot image keeps the old version until you do:

```bash
sudo duressd install-luks-trigger --depth traces
```

The clone is only the source code. The configuration is stored separately in `/etc/duressd`.

### Uninstall

From the cloned repo:

```bash
cd ~/Duressd
sudo bash install.sh uninstall
```

This does the following, in order:

1. Removes the boot, login (PAM) and SSH triggers, if installed. This can rebuild the initramfs.
2. Stops and disables `duressd.service` and removes its unit file.
3. Removes `/usr/local/bin/duressd`, `/usr/local/lib/duressd`, the pacman hook and the shell aliases.
4. Asks whether to remove `/etc/duressd` (configuration and stored passphrase hash). The default is to keep it.

It does not remove desktop shortcuts. If you ran `duressd install-shortcuts`, delete them as your own user:

```bash
rm -f ~/Desktop/duressd-test.desktop ~/Desktop/duressd-wipe.desktop
```

To remove one trigger and keep duressd installed:

```bash
sudo duressd install-luks-trigger --uninstall    # boot
sudo duressd install-login-trigger --uninstall   # login (PAM)
sudo duressd install-ssh-trigger --uninstall     # SSH
```

To clear the configuration and keep duressd installed, run `sudo duressd unconfigure` (asks for the duress passphrase).

---

## Quick start

```bash
# 1. Configure your duress passphrase and wipe options
sudo duressd configure

# 2. Verify the passphrase was stored correctly
duressd verify

# 3. Preflight check — confirm everything is ready
duressd health

# 4. Dry run — exercise the full wipe chain on a throwaway container
duressd test

# 5. (Optional) Install shortcuts for your desktop
duressd install-shortcuts
```

---

## Configuration

Run `duressd configure` and answer the prompts. Settings are stored in `/etc/duressd/config` (root-only, mode `0600`).

### Password type

| Type | How it works | When to use |
|------|-------------|-------------|
| `luks` | The duress passphrase **is** your LUKS passphrase. Verified with `cryptsetup --test-passphrase` against your encrypted volume. | Simplest — one key. |
| `custom` | A separate passphrase hashed with **Argon2id** (stored as a LUKS2 keyslot in `/etc/duressd/passphrase.luks`). Zero extra dependencies — `cryptsetup` already does the KDF. | Recommended. Lets you give a different key under duress without revealing the main LUKS passphrase. |

If the system has no LUKS container, `configure` skips this question and uses `custom`, the only type that can work there.

> ⚠️ **Without LUKS, a trigger does not erase your data.** The wipe destroys LUKS volumes and the disks that hold them. With no LUKS container there are no target disks, so Phase 1, 2 and 3 have no data to wipe. The boot-artifact, TPM and Secure Boot options and the power-off still run.

### Wipe options

| Option | What it does | Speed |
|--------|-------------|-------|
| Phase 1 (always) | `wipefs` + `luksErase` on every LUKS container found | Fast — seconds |
| Wipe boot artifacts | Scrubs the ESP, unencrypted `/boot`, MBR / BIOS-boot gap, and UEFI NVRAM entries so **no bootable OS remains**. Essential for Qubes (unencrypted `/boot`). | Fast — seconds |
| Wipe hardware keys | `tpm2_clear` evicts TPM-sealed FDE keys so a TPM-auto-unlock key can never be reused | Instant |
| Overwrite LUKS header | `openssl rand` over each LUKS header region (measured per container) + `blkdiscard` | ~1–2 s per device |
| Wipe full device(s) | Fast RAID destruction, then a chunked random overwrite of the entire non-RAID parent disk(s) | RAID: seconds per disk. Other disks: slow — minutes per GB |

### Countdown

Set a countdown (e.g. `5` seconds) to allow aborting a real wipe by pressing `Ctrl-C` before the countdown expires. Disabled when set to `0`.

---

## CLI Reference

Run `duressd` with no arguments to open the interactive menu. Option `i` installs or removes the boot, login and SSH triggers and shows which are installed.

---

### Which commands need sudo

`duressd configure` prints this summary when it finishes, and `duressd --help` includes it.

| Command | sudo? |
|---|---|
| `configure`, `change-passphrase`, `unconfigure`, `status`, `health`, `scan`, `verify`, `dry-run`, `test`, `wipe-unused`, `trigger`, `install-ssh-trigger`, `install-luks-trigger`, `install-login-trigger`, interactive menu | Yes (on a terminal they ask for sudo themselves) |
| `verify-wipe <device>` | Yes, to read a block device's raw bytes (asks for sudo itself on a terminal) |
| `trigger-remote` | Yes (does not ask; fails without root) |
| `service start`/`stop`/`restart` | Yes |
| `passgen`, `help`, `service status` | No |
| `logs` | No, if your user can read the system journal (e.g. group `wheel`) |
| `install-shortcuts` | No (with sudo they go to root's Desktop) |

### `duressd status`

Shows the daemon state and the active configuration.

```
State:                         IDLE
Configured:                    yes
Password type:                 custom
Verify device:                 not used (custom passphrase)
Overwrite LUKS header:         false
Wipe boot artifacts:           true
Wipe hardware keys:            false
Wipe full device(s):           false
Countdown (s):                 5
```

**Verify device** is the LUKS disk your passphrase is checked against. It is set by `duressd configure` when the password type is `luks`. With a custom passphrase there is none, because the passphrase is checked against `/etc/duressd/passphrase.luks` instead. It is a status field, not a command; to test your passphrase, run `duressd verify`.

State values: `IDLE` · `WIPING` · `TESTING` · `PREP_WIPING` · `DONE`

---

### `duressd health`

Single-command preflight check. Reports pass/warn/fail for each component:

| Check | What is verified |
|-------|-----------------|
| `service_running` | `duressd.service` is active |
| `config_file` | `/etc/duressd/config` exists |
| `auth_backend` | LUKS device accessible (type=luks) or `passphrase.luks` present (type=custom) |
| `required_tools` | All wipe-chain binaries are on PATH |
| `luks_devices` | At least one LUKS container is discoverable |

```bash
duressd health
```

---

### `duressd verify`

**Non-destructive.** Tests that the stored passphrase is correct and that the authentication backend can validate it — without touching any real device. Run this after `configure` or `change-passphrase` to confirm authentication works.

```bash
duressd verify
```

---

### `duressd verify-wipe <device>`

**Read-only. Touches nothing — safe on any disk, including the live system disk.** Audits a device *after* a wipe and answers one question: can any tool still identify a structure on it? It probes for a LUKS header (via `cryptsetup isLuks`), a RAID superblock (`mdadm --examine`), a partition table and filesystem signatures (`blkid -p`) on the device and on any partition that still enumerates, and reports a byte readout of the first and last 4 MiB.

```bash
sudo duressd verify-wipe /dev/sdb              # audit a disk you just wiped
sudo duressd verify-wipe /dev/sdb --json       # machine-readable, exits non-zero on FAIL
sudo duressd verify-wipe /dev/sdb --depth full # phrase the caveat for a full-depth wipe
```

- **PASS** means no LUKS header, RAID superblock, partition table or filesystem signature remains — nothing is identifiable or mountable.
- **FAIL** means a recoverable structure survived; re-run the wipe (or use `--depth full`). The command exits non-zero so you can gate scripts on it.

> **A PASS is not proof the encrypted payload was erased.** With `--depth header` or `traces` the encrypted middle of a container is deliberately left as keyless high-entropy data (a deniability limit, not a confidentiality one — see [Security model](#security-model)). Only `--depth full` overwrites that region too; `verify-wipe` prints this caveat on every PASS.
>
> **This command is a quick in-place sanity check, not independent proof.** It cannot truly verify the live system disk — booted off it, the partitions are mounted and the kernel's view is cached, and after a *real* duress wipe the machine won't boot at all. For authoritative verification, boot the **verifier USB** and inspect the disk from outside: see [Verifying a real wipe](#verifying-a-real-wipe--the-authoritative-check-is-a-live-usb). It is also available from the interactive menu (`v`).

---

### `duressd configure`

Interactive wizard. Sets up the duress passphrase, wipe depth, and countdown. Safe to re-run — but on an **already-configured** system it first prompts for the **current** duress passphrase to authorize the change, so `configure` can't be used to silently re-key the oracle (that authorization is why re-keying goes through here or `change-passphrase`).

```
Choice [1/2]: 2
Duress passphrase: ••••••••
Confirm duress passphrase: ••••••••
Phase 1.5 — wipe boot artifacts? [y/N]: y
Phase 1.6 — clear hardware keys? [y/N]: n
Phase 1.7 — clear Secure Boot keys? [y/N]: n
Phase 2 — overwrite each LUKS header region? [y/N]: n
Phase 3 — overwrite entire parent disk(s) + fast RAID destruction? [y/N]: n
Countdown before real wipe (0 = disabled): 5
```

The daemon scans all block devices to find which one your LUKS passphrase unlocks. That device path is stored as `VERIFY_DEVICE` so future authentication is O(1).

---

### `duressd change-passphrase`

Atomically replaces the duress passphrase for `type=custom` configurations. Verifies the old passphrase, destroys the old Argon2id keyslot, creates a new one, then verifies the new one before reporting success.

For `type=luks` configurations use `cryptsetup luksChangeKey <device>` directly.

```bash
duressd change-passphrase
```

---

### `duressd unconfigure`

Erases the Argon2id keyslot container (`shred`), removes `/etc/duressd/config`. Requires the duress passphrase (or LUKS passphrase for `type=luks`).

---

### `duressd passgen`

Generates a strong random passphrase. Three modes:

| Mode | Example length | Source |
|------|---------------|--------|
| Base64 | 24 chars | `openssl rand -base64 18` |
| Hex | 32 chars | `openssl rand -hex 16` |
| Words | 4 words | `/usr/share/dict/words` via `openssl rand` indices |

```bash
duressd passgen
```

The passphrase is printed once and not stored — copy it before continuing.

---

### `duressd logs [N]`

Shows the last *N* lines (default 50) of the `duressd` service journal with colour-highlighted output — errors in red, warnings in yellow, start/stop events in green.

```bash
duressd logs
duressd logs 100
```

---

### `duressd dry-run`

**Non-destructive preview of a *real* trigger.** Runs the exact same discovery,
device scoping and phase-selection that a real wipe would — against your actual
configured targets — then lists precisely what each phase *would* destroy
(LUKS containers, ESP/`/boot`, MBR, BIOS-boot, UEFI NVRAM entries, TPM clear,
poweroff) **without touching anything**. Every line is shown in **green** and
the machine is never modified, discovered mappings are never closed, and the
state file is left untouched.

Because it reuses the real engine (only the destructive primitives are
neutered), the preview can never drift from what a real trigger does — it is the
best way to confirm a machine is configured to wipe what you expect.

```bash
duressd dry-run
```

It also works over SSH, so you can rehearse the remote kill switch harmlessly:

```bash
printf '%s' "$DURESS_PASS" | ssh -i duressd_duress -T root@host duressd trigger-remote --dry-run
```

> **`dry-run` vs `test`:** `dry-run` previews your *real* targets and changes
> nothing; `test` (below) actually wipes a *throwaway scratch container* to prove
> the wipe chain executes end-to-end. Both are safe and shown in green.

---

### `duressd test`  ·  alias: `dwipe_test`

**Non-destructive.** Allocates a 10 MiB throwaway LUKS2 file, runs `luksErase → wipefs` on it, and reports pass/fail. Your real data is never touched.

Displayed in **green** throughout. Use this regularly to confirm the wipe chain still works.

```bash
duressd test
# or
dwipe_test
```

---

### `duressd trigger`  ·  alias: `dwipe_real`

**Destructive — cannot be undone.**

Prompts for `WIPE` confirmation, then the duress passphrase. If a countdown is configured, it counts down on-screen. Pressing `Ctrl-C` during the countdown aborts cleanly without wiping.

Displayed in **red** throughout.

```bash
duressd trigger
# or
dwipe_real
```

---

### `duressd trigger-remote`  ·  `duressd install-ssh-trigger`

**Remote / non-interactive wipe** — a duress kill switch over SSH.

`trigger-remote` is `trigger` without prompts or the `WIPE` confirmation: it
takes the duress passphrase from `--passphrase-file`, `$DURESSD_PASS`, or stdin,
then fires the wipe. It needs root because the control socket is root-only, so
the SSH key must live in **root's** `authorized_keys`.

`install-ssh-trigger` sets that up for you — it generates an ed25519 keypair (or
takes `--pubkey`) and appends a `restrict`ed forced-command entry:

```bash
sudo duressd install-ssh-trigger
#   command="/usr/local/bin/duressd trigger-remote",restrict ssh-ed25519 AAAA… duressd-duress
```

The forced command embeds the **absolute** path to `duressd` on purpose: sshd runs
forced commands with a minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) that
excludes `/usr/local/bin`, so a bare `duressd` would be "command not found" and the
kill switch would silently do nothing. A multi-key `--pubkey` file is rejected (only
the first line would get the `restrict` prefix), and re-running never duplicates the
entry.

Then trigger the wipe from anywhere you can reach the host — the passphrase
travels over the encrypted SSH channel and is never stored on the machine:

```bash
printf '%s' "$DURESS_PASS" | ssh -i duressd_duress -T root@host
```

For a **key-only** kill switch (no passphrase needed at trigger time), use
`--embed-passphrase` — the passphrase is stored root-only on the machine and a
bare `ssh -i duressd_duress root@host` fires the wipe. Trade-off: anyone who
obtains that private key can wipe the machine.

> If a countdown is configured, keep the SSH session open during it — closing
> the connection aborts the wipe (the same abort that `Ctrl-C` gives locally).

Add **`--dry-run`** to `trigger-remote` to rehearse the remote path without
touching anything — the daemon streams a green preview of exactly what a real
remote trigger would destroy (see `duressd dry-run` above).

**Remove it:** `duressd install-ssh-trigger --uninstall` strips the forced-command
entry from `authorized_keys` (keeping your other keys), secure-erases any embedded
passphrase, and with `--tor` also removes the onion-service block from `torrc` and
the hidden-service directory. Idempotent; keeps a `.duressd.bak`.

---

### Remote trigger from an Android phone

The kill switch is just an SSH key with a forced command, so **any Android SSH
client works** — no companion app to install on the phone beyond a terminal or
SSH app. Two ways to reach the machine:

#### A. Direct SSH (host reachable on your LAN / VPN / port-forward)

1. **On the machine**, install the trigger. For a phone, the key-only mode is
   easiest — a bare connect fires the wipe, no passphrase to type on a
   touchscreen:
   ```bash
   sudo duressd install-ssh-trigger --embed-passphrase
   #   prints the private key it generated: ~/.ssh/duressd_duress
   ```
2. **Move the private key to the phone** over a trusted channel (USB/`adb push`,
   a one-time encrypted transfer — never leave a copy on the machine you might
   need to wipe). Store it in the app's protected keystore.
3. **Trigger** from any Android SSH app:
   - **Termux** (`pkg install openssh`): `ssh -i duressd_duress -T root@HOST`
   - **JuiceSSH / Termius / ConnectBot**: import `duressd_duress` as the
     identity, set the host user to `root`, connect. The forced command runs the
     wipe automatically — you don't get a shell.

   If you used the default (passphrase) mode instead of `--embed-passphrase`,
   send the duress passphrase on stdin. Read it from an environment variable or a
   file so the literal never lands in your shell history. In Termux:
   ```bash
   read -rs DURESS_PASS                                   # typed, not echoed, not in history
   printf '%s' "$DURESS_PASS" | ssh -i duressd_duress -T root@HOST
   ```

> Protect the phone-side key with the app's biometric/keystore lock. Anyone who
> gets both the phone **and** (for `--embed-passphrase`) can trigger the wipe —
> that's the whole point, but it means the phone is now a live kill switch.

#### B. SSH over Tor (host NOT reachable — no port-forwarding, works anywhere)

This exposes sshd as a **client-authorized v3 onion service**: the machine needs
no public IP or open port, and only someone holding the onion client-auth key
can even see the service (a second auth layer in front of the SSH key).

> ⚠️ **The onion forwards your ENTIRE sshd**, not just the duress key — every entry
> in `authorized_keys`, and password/root login if those are enabled, become
> reachable over Tor (gated only by the client-auth key). For this reason
> `install-ssh-trigger --tor` **refuses** when `PasswordAuthentication yes` is
> detected (`--force` to override). Set `PasswordAuthentication no` and ideally
> `PermitRootLogin prohibit-password` before exposing sshd this way. The client-auth
> keypair is generated **once and reused** on re-runs, so a redeploy won't silently
> invalidate a key you already distributed.

1. **On the machine:**
   ```bash
   sudo duressd install-ssh-trigger --embed-passphrase --tor
   ```
   It prints the **`.onion` address** and writes the operator client-auth secret
   to `/etc/duressd/tor-client-auth.private`. Move that file off the machine.
2. **On the phone**, use **Termux** (it has real `tor`/`torsocks`):
   ```bash
   pkg install openssh tor torsocks
   mkdir -p ~/.tor/onion_auth
   cp tor-client-auth.private ~/.tor/onion_auth/duressd.auth_private   # from step 1
   echo 'ClientOnionAuthDir ~/.tor/onion_auth' >> $PREFIX/etc/tor/torrc
   tor &            # or run the Orbot app instead of this line
   # then fire the wipe:
   torsocks ssh -i duressd_duress -T xxxxxxxx.onion
   ```
   (Prefer the **Orbot** app for the Tor connection? Put the client-auth key in
   Orbot's onion-auth settings and route the SSH app through Orbot's VPN mode
   instead of `torsocks`.)

Either way, add **`--dry-run`** on the far end first
(`… ssh … root@HOST duressd trigger-remote --dry-run`) to rehearse from the
phone with nothing destroyed.

---

### `duressd install-login-trigger`  ·  PAM login duress passphrase

Installs a PAM hook (`auth optional pam_exec.so … expose_authtok`) so that entering your **duress passphrase at a login prompt** fires the wipe. It is inserted **after `pam_unix`** (so the password is available to the hook) and is `optional`, so it never blocks or changes a normal login.

**Which login prompts does it cover?** By default it installs into the **shared `/etc/pam.d/system-auth`** stack, so it fires anywhere that stack is used:

| Login path | Covered? | Notes |
|---|---|---|
| Console / `getty` login | ✅ | |
| **SDDM / GDM / LightDM** (graphical login) | ✅ *(Arch default)* | e.g. `sddm` → `include system-login` → `include system-auth` |
| **KDE / GNOME lock screen** | ✅ *(usually)* | the screen locker's PAM file includes `system-auth` on Arch |
| `sudo` | ✅ | typing the duress passphrase to a `sudo` prompt also fires it |
| SSH with password auth | ✅ | **this is the footgun below** |

This breadth is deliberate for a duress trigger, but be aware: **the duress passphrase also wipes when typed at the lock screen or a `sudo` prompt.** If your display manager uses a standalone stack instead of `system-auth`, target it directly: `DURESSD_PAM_FILE=/etc/pam.d/sddm duressd install-login-trigger`.

**Verify it on your display manager WITHOUT wiping** (uses the built-in dry-run):
```bash
printf 'DURESSD_PAM_DRYRUN=1\nDURESSD_DEBUG_LOG=/tmp/duress.log\n' | sudo tee -a /etc/duressd/trigger.env
# → log out, type the DURESS passphrase at the SDDM prompt, log back in with the real one
sudo cat /tmp/duress.log      # shows the GREEN dry-run preview — NOTHING was wiped
sudo sed -i '/DURESSD_PAM_DRYRUN\|DURESSD_DEBUG_LOG/d' /etc/duressd/trigger.env   # re-arm the real wipe
```
If the log fires, that login path is wired correctly and the real trigger will work there.

> ⚠️ **Re-arm after testing — `DURESSD_PAM_DRYRUN=1` is a silent disarm.** While it is set, a duress passphrase typed at *any* login only **previews** and wipes **nothing** — a "verify" still appears to work, so it is easy to forget. `duressd status` and `duressd health` now print a loud **"PAM login trigger is in DRY-RUN (DISARMED)"** warning whenever it is set. Remove the two lines (as shown above) to re-arm the real trigger.

**Recovery if login ever breaks:** the hook is `auth optional`, so a missing or broken hook script cannot by itself block login. If a bad edit ever does lock you out, boot a rescue/USB or a single-user shell and restore the backup: `cp /etc/pam.d/system-auth.duressd.bak /etc/pam.d/system-auth`.

> **Fedora / RHEL (authselect) caveat.** Where `/etc/pam.d/system-auth` is an **authselect-managed symlink**, a manual edit can be silently reverted by the next `authselect apply-changes` (a routine update step) — disarming the trigger without warning. After install, confirm the `pam_exec` line survives an `authselect apply-changes`; if it doesn't, add the hook via an authselect **custom profile** instead of editing `system-auth` directly.

**Remove it:** `duressd install-login-trigger --uninstall` (strips the `pam_exec` line wherever it sits, leaves `pam_unix` intact; the inactive hook script stays in `/usr/local/lib/duressd` so the trigger can be installed again; idempotent, keeps a `.duressd.bak`).

> ⚠️ **Remote-wipe footgun — the guard exists for a reason.** The hook runs on **every** auth attempt, including **failed** ones, and sshd uses PAM. So if **SSH `PasswordAuthentication` is enabled**, an SSH login that submits the duress passphrase **fires the wipe even though the login fails** — anyone who can reach port 22 and guess/know the pin could **remote-wipe the machine**.
>
> For this reason `install-login-trigger` **refuses** when `PasswordAuthentication yes` is detected (`sshd -T`, then `sshd_config`/`.d`). Do one of:
> - **Key-only SSH (recommended):** `PasswordAuthentication no` in `sshd_config` → `systemctl reload sshd`. The trigger then only fires at the *physical console* / display manager.
> - **Accept the risk with `--force`** — only with a **strong** duress passphrase, never a short pin. A weak pin + password SSH is a network-reachable self-destruct.
>
> The **key-based** kill switch (`install-ssh-trigger`) is different: it's gated by possession of a dedicated SSH key, so a weak passphrase alone can't trigger it remotely.

---

### `duressd wipe-unused`

Fills unallocated sectors on every **currently mounted** LUKS volume with zeros, then deletes the fill file. Makes deleted files unrecoverable without triggering a full wipe.

Requires the duress passphrase.

---

### `duressd scan`

Walks the full block device tree via `lsblk` and runs `cryptsetup isLuks` on each node. Reports every device carrying a LUKS header — partitions, RAID arrays (`/dev/md*`), LVM logical volumes, loop devices, NVMe namespaces.

```bash
duressd scan
# Found 3 LUKS container(s): /dev/sda2 /dev/sdb1 /dev/md0
```

No passphrase required.

---

### `duressd install-shortcuts`

Writes two `.desktop` launchers to `~/Desktop/`:

| File | Colour | Action |
|------|--------|--------|
| `duressd-test.desktop` | Green icon | Opens terminal → `duressd test` |
| `duressd-wipe.desktop` | Red icon | Opens terminal → `duressd trigger` |

---

### `duressd service <action>`

Thin wrapper around `systemctl`:

```bash
duressd service status
duressd service restart
duressd service stop
```

---

## Shell aliases

Installed automatically during `install.sh install`. Active for all login shells after re-login or shell restart.

| Shell | Location | Notes |
|-------|----------|-------|
| bash | `/etc/profile.d/duressd.sh` | Sourced by all login shells |
| zsh | `/etc/profile.d/duressd.sh` | Sourced when zsh reads `/etc/profile` (default on most distros) |
| fish | `/etc/fish/conf.d/duressd.fish` | Installed automatically if `fish` is on PATH |

```bash
alias dwipe_test='duressd test'    # non-destructive dry run
alias dwipe_real='duressd trigger' # destructive real wipe
```

---

## Desktop shortcuts

Installed by `duressd install-shortcuts`. Double-click from any file manager or desktop:

- **duressd-test.desktop** — launches terminal in green test mode (safe)
- **duressd-wipe.desktop** — launches terminal in red real-wipe mode (destructive)

---

## The wipe chain in detail

### Phase 1 — Cryptographic destruction (always)

1. `lsblk -lnpo NAME` + `cryptsetup isLuks` → discover every LUKS device
   - Covers all device types: `sda1`, `nvme0n1p2`, `/dev/md0`, `/dev/mapper/vg-home`, `/dev/loop0` …
2. For each LUKS device:
   - `wipefs -a` — zeroes out filesystem and LUKS magic signatures
   - `cryptsetup luksErase` — overwrites all keyslots (destroys access to the volume key)
   - 16 MiB of random data over the start of the device, where the LUKS header and keyslots sit
3. Only then close the dm-crypt mappings (`umount --lazy`, `dmsetup remove --force`). The mapping holding the running root stays open until power-off.

The keys go first so that a failure while closing mappings cannot leave a header intact.

**After step 2 the data is cryptographically irrecoverable**, even if every raw sector on disk is forensically intact.

### Phase 1.5 — Boot-artifact wipe (optional)

Cryptographic destruction removes the *data*; this phase removes the *bootable OS and its traces* — important because much of the boot chain lives **outside** the LUKS container:

1. **ESP** — every EFI System Partition (`systemd-boot`, GRUB EFI, shim) is overwritten and its signatures cleared.
2. **`/boot`** — the unencrypted boot partition (kernels, initramfs, and Xen on Qubes) is overwritten. **Qubes and many LUKS setups keep `/boot` in the clear**, so Phase 1 alone leaves it intact.
3. **MBR / BIOS-boot gap** — legacy GRUB `stage1` and its embedded `core.img` in LBA0 and the alignment gap, plus any BIOS-boot partition, are overwritten.
4. **UEFI NVRAM** — boot entries are removed via `efibootmgr` (real EFI systems only).

### Phase 1.6 — Hardware-key eviction (optional)

`tpm2_clear` clears the TPM's storage hierarchy, rotating the SRK so any key sealed to the TPM (e.g. `systemd-cryptenroll --tpm2`, Clevis) can never be unsealed again — removing the auto-unlock path. Falls back to the firmware Physical Presence Interface if `tpm2-tools` is absent.

### Phase 1.7 — Secure Boot key wipe (optional, off by default)

Tries to clear the Secure Boot keys (db/KEK/PK). Best-effort: needs `efitools` or `sbctl`, and usually firmware Setup Mode. The machine will not Secure Boot until keys are enrolled again.

### Phase 2 — Header overwrite (optional)

Skipped when Phase 3 is enabled.

For each LUKS container, writes `openssl rand` output (AES-CTR via AES-NI, 5–10× faster than `/dev/urandom`) over the whole header region: everything before its encrypted data starts. The size is read from the container before Phase 1 erases it: typically 2 MiB for LUKS1 and 16 MiB for LUKS2, more with enlarged keyslots. If it cannot be read, 40 MiB is used.

On a default LUKS2 container this is the same 16 MiB Phase 1 already overwrote, so Phase 2 adds a second pass and the TRIM. It reaches further than Phase 1 only when the header is larger than 16 MiB. It then issues a `blkdiscard` TRIM command so the flash controller erases the cells.

### Phase 3 — Full device + RAID teardown (optional)

**RAID first (seconds per disk).** Whole RAID disks are not overwritten. Phase 1 already made the data unrecoverable; this removes the array itself:

1. Before Phase 1, each array's members, data offset and layout are read from the kernel.
2. Anything stacked on the array (mounts, LVM, dm-crypt) is taken down and the array is stopped.
3. On every member, random data goes over the start (RAID metadata plus that member's share of the LUKS header) and the last 4 MiB (label formats 0.90 and 1.0 sit at the end). If the sizes cannot be read, 40 MiB is used.
4. The superblock is zeroed, then the disk itself is re-read. This repeats, up to 5 times, until no RAID label is left and nothing has re-assembled the array.
5. Partition tables of every RAID disk holding LUKS are wiped last.

Arrays without LUKS are dismantled the same way, and so are members of arrays that are not assembled. Other, non-LUKS partitions on a RAID disk are not overwritten.

**Then the remaining disks that hold LUKS (slow).** Every sector is overwritten in 128 MiB chunks with progress, followed by `blkdiscard`. The disk holding the running system is skipped; use the boot trigger for that one.

> **System installed on RAID:** an array under the running system cannot be stopped. Its RAID metadata is overwritten, but the kernel can write the label back at power-off. The data is still unrecoverable.

### Phase 4 — Power off (always)

```bash
sync
systemctl poweroff --force --force   # calls reboot(RB_POWER_OFF) directly
sleep 3
echo o > /proc/sysrq-trigger          # immediate hardware power-off, no userspace
```

The double `--force` bypasses systemd's graceful shutdown sequence, which would try to stop this running daemon — a deadlock. SysRq `o` is the last resort if `systemctl` itself hangs.

---

## Security model

| Concern | Mitigation |
|---------|------------|
| Who can trigger a wipe? | Anyone who knows the duress passphrase — no sudo, no polkit |
| Passphrase storage | `custom` type: Argon2id LUKS2 keyslot in `/etc/duressd/passphrase.luks` (root `0600`). `luks` type: no stored secret — verified live against your LUKS volume |
| Wire security | Unix socket `0600` in `/run/duressd/` (`0700`). Only root can connect |
| Passphrase in memory | Passed as `--key-file=-` to cryptsetup stdin; never in argv/process list, never logged. **Exception:** `install-ssh-trigger --embed-passphrase` deliberately stores it in **cleartext** at `/etc/duressd/ssh-trigger.pass` (root `0600`, protected only by FDE + file mode) so the key alone can trigger |
| Config file | `/etc/duressd/config` — root `0600`. Contains only boolean flags and the verify-device path, never the passphrase |
| Re-keying the oracle | `configure` on an existing setup and `change-passphrase` both require the **current** passphrase; `CONFIGURE` can't silently overwrite the oracle |
| PAM login trigger armed? | `DURESSD_PAM_DRYRUN=1` in `trigger.env` **disarms** the login trigger (preview-only); `status`/`health` warn loudly when it is set |
| SIGPIPE / client disconnect | `trap '' SIGPIPE` in handler ensures a client crash never leaves the daemon in an inconsistent state. During countdown, `printf || exit 0` aborts a wipe if the client disconnects |

### Flash media & wear-levelling

The one real caveat to "the key is gone." Phase 1 (`luksErase`) overwrites the LUKS **keyslots** — the *logical* sectors holding the passphrase-wrapped copies of the volume key. On any device with a flash translation layer and wear-levelling (**USB sticks, SD cards, eMMC, SSD/NVMe**), a logical overwrite does **not** guarantee the *physical* cells holding the old keyslot are erased — the controller may service the write from a fresh cell and leave the stale one intact until it is garbage-collected. The only command that tells the controller to physically erase stale cells is **TRIM/UNMAP** (`blkdiscard`), which duressd issues on the full-device / `--depth full` paths.

| Media | Effect of Phase 1 |
|-------|-------------------|
| TRIM-honouring NVMe / SATA SSD | `blkdiscard` erases the stale cells — keyslots physically gone. **Strong guarantee.** |
| Typical USB stick / SD card | Usually **ignores** TRIM (the `blkdiscard` is a silent no-op) — an adversary with chip-off capability could recover the **old keyslot ciphertext**. |

**A recovered keyslot is not plaintext.** It is the volume key *wrapped* under your passphrase via Argon2id — useless on its own. The break is complete only if the adversary **also** gets the passphrase: a weak one brute-forced offline from the recovered keyslot, or one later coerced from you. duressd enforces a minimum passphrase length precisely to keep offline brute-force infeasible.

**Bottom line:** on TRIM-honouring media the erasure is physical and complete; on wear-levelled flash the hard guarantee is "the keyslots are logically destroyed and anything that survives is Argon2id-protected," not "the key material is physically gone." If your threat model includes chip-off forensics **and** a path to your passphrase, use a self-encrypting / TRIM-honouring drive and a strong duress passphrase.

### Deniability & discoverability

duressd is a **wipe mechanism, not a hidden feature** — this is a deliberate part of the threat model, not an oversight.

- **What duressd promises:** on a correct trigger it makes the encrypted data cryptographically unrecoverable (Phase 1, `luksErase`) — fast, and before any slow overwrite completes, so the guarantee holds even if power is cut mid-wipe.
- **What it does *not* promise:** that an adversary cannot tell it is installed. Anyone who images the disk *before* a trigger can see the `duressd` binary, the `duressd.service` unit, `/etc/duressd/`, the shell aliases, and — if the boot trigger is armed — the initramfs hook and the oracle file. From that they can infer that a duress passphrase exists, which may change how they coerce you.
- **No plausible deniability.** If your threat model requires that an adversary not *know* a duress capability exists, duressd does not provide that — a hidden-volume / deniable-wipe design is a different tool.
- **`traces` depth leaves encrypted data as keyless high-entropy bytes** — an examiner can still tell that an encrypted volume of size X existed and was crypto-erased. Use `--depth full` to erase that evidence too. See the boot trigger's [security notes](#triggering-via-luks-passphrase-at-boot) for the per-depth detail.

---

## Testing

duressd has a layered test pipeline — most of it runs with no privileges, and
the destructive tiers run only against throwaway loop devices or VMs, never the
host's disks. See **[docs/TESTING.md](docs/TESTING.md)** for details.

```bash
make test          # lint + unit tests (safe, no root) — the CI default
make lint          # shellcheck (static analysis)
make unit          # bats unit tests, all wipe binaries mocked
sudo make integration   # real LUKS on loopback devices — headers actually destroyed
sudo make e2e           # KVM: a booted encrypted OS wipes itself and won't reboot
make test-all      # every tier this host supports (skips KVM if no /dev/kvm)
```

Safety rail: every wipe phase honours `DURESSD_TARGET_DEVICES`, which the
integration harness sets to its loop devices, and a second guard refuses any
target that is not a loop device backed by the test's temp workdir.

For real-hardware acceptance testing (TPM, NVMe, real bootloaders, Qubes), see
**[docs/PHYSICAL-TESTING.md](docs/PHYSICAL-TESTING.md)** — a baseline/verify kit
that images the disk, runs the real wipe, then emits a pass/fail report.

### Verifying a real wipe — the authoritative check is a live USB

A wipe can only be **truly** verified from a *separate* boot environment. Running `duressd verify-wipe` on the installed system is a quick sanity check, but it cannot independently verify the system disk: while you are booted off it the partitions are mounted and the kernel's partition view is cached, and after a *real* duress wipe the machine won't boot at all. You have to inspect the quiescent disk from outside.

That's what the **verifier USB** is for. It's a bootable Arch live ISO with the repo and every read-only probe baked in:

```bash
# 1. Build the verifier ISO (needs root + the `archiso` package)
make verify-iso
#    → out/duressd-verify-*.iso
#    optional: SSH_PUBKEY=…  WIFI_SSID=…  WIFI_PASS=…  for hands-off access

# 2. Burn it to a USB stick (pick the stick BY MODEL — this ERASES it)
lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,RM
sudo dd if=out/duressd-verify-*.iso of=/dev/sdX bs=4M conv=fsync oflag=direct status=progress

# 3. Boot the wiped machine from the stick, then on the live env:
duressd-verify /dev/sdX          # read-only; full-disk audit + Markdown report
```

`duressd-verify` runs `tests/physical/verify-wipe.sh` against the real disk from outside: no LUKS header, no RAID superblock, no bootable filesystem signatures, a **full-disk plaintext-marker scan** (proves `/boot` and the ESP were scrubbed), and — with a baseline from `baseline.sh` — UEFI-NVRAM and TPM checks. It exits non-zero and prints a pasteable report on FAIL. Pair it with the manual reboot check: with the wiped disk as the only boot target, the machine must fail to boot any OS.

CI runs lint + unit and the loop-device integration tests on every push
(`.github/workflows/`); the KVM end-to-end suite is opt-in.

---

## Triggering via LUKS passphrase at boot

It is possible to fire a wipe when the duress passphrase is typed at the **full-disk-encryption boot prompt** — no terminal, no desktop, no login required — without patching or rebuilding cryptsetup.

> ### Which trigger for which disk?
> The **runtime** triggers (`duressd trigger`, the SSH/Tor kill switch, the PAM login hook) reliably and cleanly destroy **any LUKS volume that is *not* the running root** — data disks, external drives, RAID arrays, home/swap. That path is proven end-to-end.
>
> The **running root disk is the hard case**: the wipe runs from userspace on the very disk it is destroying. duressd handles it as robustly as possible — `luksErase` **and** a direct overwrite of the LUKS header (which works even while the mapping is open), the parent-disk partition-table overwrite deferred to the very last step, and a SysRq poweroff with a reboot fallback — so the **data is destroyed**. But finishing cleanly (scrub every boot artifact, guarantee a clean power-off) is inherently fragile there.
>
> **For the root disk, the boot-time hook below is the robust mechanism**: it runs in the initramfs *before* the root is ever mounted, so there is no live-root to saw through. Use the boot hook to wipe the root; use the runtime triggers to wipe everything else (and as a best-effort root wipe when you can't reach the boot prompt).

### How it works (initramfs hook)

LUKS2 supports up to 32 keyslots. The trick is to:

1. A separate Argon2id **oracle** (`/duress-oracle.luks`) holding the duress passphrase is baked into the initramfs at install time (it is *not* a keyslot on your data — see the Security note).
2. A custom **initramfs hook** runs *before* the standard `encrypt`/`cryptroot` script.
3. The hook tests the typed passphrase against the oracle with `cryptsetup open --test-passphrase`.
4. **If it matches → it destroys the disk and powers off**, before the filesystem is ever mounted. Because nothing is mounted yet, there is no live-root to starve, so it can wipe thoroughly and cleanly:
   - `luksErase` the LUKS keyslots (**data cryptographically unrecoverable, instantly**) + overwrite the LUKS header,
   - destroy the partition table — **primary GPT at the front *and* the backup GPT at the tail** → unpartitioned, unbootable,
   - delete every UEFI boot entry from the firmware,
   - then, per the configured **wipe depth** (below), scrub the OS traces,
   - `sync` and power off.
5. If it doesn't match → the hook exits cleanly and `encrypt` proceeds as normal (fail-safe: any misconfiguration also falls through to normal unlock).

No cryptsetup source changes are needed. The hook uses cryptsetup as shipped.

### Which systems it works on

The hook needs a busybox-based `mkinitcpio` image: `udev` and `encrypt` in `HOOKS`. On a systemd-based image (`systemd` / `sd-encrypt`) it would never run, so `install-luks-trigger` refuses and changes nothing, and `duressd status` flags an existing install as "will NOT fire". Check with:

```bash
grep -r ^HOOKS /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d/
```

The login and SSH triggers do not depend on this.

### Install, wipe depth, dry-run, remove (Arch / mkinitcpio)

```bash
sudo duressd install-luks-trigger                 # install (default depth: traces)
sudo duressd install-luks-trigger --depth header  # or header / traces / full
sudo duressd install-luks-trigger --uninstall     # clean removal
```

> **Surviving `pacman -Syu`.** The hook lives in admin-owned locations pacman never overwrites (`/etc/initcpio/{install,hooks}/duress`, your `/etc/mkinitcpio.conf` HOOKS line), and a kernel/mkinitcpio update **re-bakes** it into the new initramfs automatically. The only way an update drops it is if you overwrite `mkinitcpio.conf` with its `.pacnew` (losing the `duress` HOOKS entry) — so `install.sh` also installs a **pacman PostTransaction hook** that runs after `linux`/`mkinitcpio` upgrades and prints a loud warning if the boot trigger went missing, telling you to re-add it and run `mkinitcpio -P`. Merge `.pacnew` files carefully.

**Wipe depth** (`--depth`, baked into the initramfs; `BOOT_WIPE_DEPTH` in the config):

| Depth | What it overwrites | Speed |
|---|---|---|
| `header` | `luksErase` + LUKS header + partition tables (front + backup GPT) | seconds |
| **`traces`** *(default)* | the above **+ every non-encrypted region** — the head `[0 … LUKS start)` (GPT + ESP + `/boot`) and the tail `[LUKS end … disk end)`, sized from the partition geometry. Removes **all** cleartext OS traces **without** grinding the keyless encrypted data area | fast |
| `full` | the entire disk, byte for byte | slow (minutes → hours) |

All three make the data unrecoverable instantly (that's `luksErase`); depth only controls how much *residual trace* is scrubbed. `traces` is the sweet spot; `full` is for zero residual ciphertext.

**Dry-run — verify the duress passphrase is recognised WITHOUT wiping.** Add `duressd.dryrun` to the kernel command line (edit the boot entry with `e` at the systemd-boot menu, or keep a dedicated entry). Then typing the duress passphrase shows a **green** *"DRY RUN — duress passphrase recognised. NOTHING was wiped"* and re-prompts, so your normal passphrase still boots. It's cmdline-only on purpose — there is **no persistent dry-run flag**, so a real trigger can never be silently disarmed.

> Caveat: "can never be silently disarmed" holds only when the kernel command line is part of a **signed boot chain** (a signed UKI under Secure Boot — see below). On an unsigned/editable bootloader, an adversary who can edit the cmdline could add `duressd.dryrun` to neuter the boot trigger — though such an adversary can already replace the whole initramfs, so this grants no new capability.

**Uninstall** removes the `duress` token from `mkinitcpio.conf` `HOOKS` (wherever it sits — round-trips the line to its original), deletes the hook files, and regenerates the initramfs so the baked oracle is gone.

### Implementation sketch

**Debian/Ubuntu** (initramfs-tools):

```
/etc/initramfs-tools/hooks/duressd          ← copies binaries into initrd
/etc/initramfs-tools/scripts/local-top/duressd  ← runs at passphrase time
```

The `local-top` script runs before `cryptroot`, has access to block devices, and can call cryptsetup freely.

**Arch (mkinitcpio)** — this is the implemented path (`duressd install-luks-trigger`):

```
/etc/initcpio/install/duress   ← build hook (adds cryptsetup + the oracle to the initrd)
/etc/initcpio/hooks/duress     ← runtime hook (tests the passphrase before `encrypt`)
```

**Fedora / Qubes (dracut)** — not yet ported:

```
/etc/dracut.conf.d/duressd.conf       ← install_items += ...
/usr/lib/dracut/modules.d/99duressd/  ← hook module
```

### Security note

The duress passphrase is **not** a LUKS keyslot on your disk — the mkinitcpio hook matches it against a **separate Argon2id oracle** (`/duress-oracle.luks`, baked into the initramfs). So the duress passphrase **cannot decrypt the volume**; it can only *trigger the wipe*. Someone who learns it — or who boots a live OS to bypass the hook — still cannot read your data with it.

The real residual risk is different: the duress passphrase must remain **secret from an adversary who could coerce your *normal* passphrase from you but not the duress one**. Hardening:

- Use a duress passphrase distinct from your normal unlock key (`type=custom`, enforced ≥ 8 chars).
- Combine with a countdown so the wipe cannot be interrupted once started.
- Enable Phase 2 header overwrite / full-device wipe for defence-in-depth beyond the header erase.

**Two limitations you must plan around — the boot oracle is *not* a secret and *not* hidden:**

- **Offline brute-force.** The boot-time oracle (`/duress-oracle.luks`) is baked into the initramfs (`/boot/initramfs-linux.img`), which lives on the **unencrypted, world-readable `/boot`**. An adversary with disk access can copy it and brute-force the duress passphrase **offline**. Argon2id makes each guess expensive but does not make a weak passphrase safe. **Treat the boot-hook duress passphrase like a real key: high-entropy (a long random phrase), not a short human PIN.** The ≥ 8-char floor is a footgun guard, *not* a security level for the boot hook. (The runtime-side oracle `/etc/duressd/passphrase.luks` is mode `0600` and only exposed to a *running* root, so it is not offline-readable the same way — the initramfs copy is the exposed one.)
- **No deniability.** The hook and the oracle file are visible to anyone who inspects the initramfs. The boot trigger is a **wipe mechanism, not a hidden feature** — do not rely on an adversary *not knowing* a duress capability exists. If plausible deniability matters, the boot hook does not provide it. The runtime install is likewise overt (a `duressd` binary, a `duressd.service` unit, `/etc/duressd/`, shell aliases) — none of it is concealed.
- **Root disk: the boot hook is the thorough eraser, not the runtime trigger.** A runtime trigger (`duressd trigger`, SSH/PAM) reliably **destroys the data** on the root disk (`luksErase`) and removes its partition table, but it **cannot fully scrub the root disk's own `/boot`** (kernels + the initramfs oracle) — a full same-disk overwrite while `/` is live starves I/O and hangs on slow/shared media. So on the **root disk**, a daemon/PAM/SSH trigger may leave `/boot` remnants (including the oracle) past the first 32 MiB; the **boot-hook trigger** (which runs before `/` is mounted) is the mechanism that removes all `/boot` traces. Prefer the boot hook as the primary root-disk trigger. (Non-root/removable disks are fully scrubbed by the runtime trigger.)
- **UEFI NVRAM: cleared by the boot hook, and by the runtime path when Phase 1.5 is on.** Boot entries live in firmware, not on disk. The boot hook always deletes them, at every depth, through the kernel's `efivarfs`; the runtime boot-artifact phase uses `efibootmgr`. Firmware can add its own generic entries back on the next start (setup menu, network boot, detected drives).
- **`traces` depth leaves the encrypted region intact.** The default head+tail (`traces`) wipe removes every cleartext OS structure but leaves the encrypted middle as **keyless high-entropy data** — unreadable, but an examiner can still tell that *an encrypted volume of size X existed and was crypto-erased*. That is a deniability limit, not a confidentiality one; use **`--depth full`** to also erase that evidence.
- **Flash media (SSD/USB) physical remnants.** Wear-leveling and over-provisioning mean a logical overwrite — even `full` depth — can't reach retired/spare NAND cells. This is why `luksErase` (the crypto-erase) is the *guarantee*: any surviving remnant is keyless ciphertext. For belt-and-suspenders on the OS-trace bytes, use firmware ATA Secure Erase / NVMe Format.

### Secure Boot

The boot-time trigger lives in the **initramfs**, so under **Secure Boot** the initramfs must be part of a signed boot chain — either a signed **Unified Kernel Image** (`ukify` + `sbctl`/shim) or a signed kernel+initrd. On a machine with Secure Boot **enabled**, install the duress hook and then re-sign the boot chain exactly as you sign your normal kernel; the hook *logic* is unchanged, only the packaging (UKI + signature) differs. With Secure Boot **disabled** (as the golden test image is built), the hook works as-is.

Two clarifications:

- **duressd does not clear Secure Boot keys** (PK/KEK/db/dbx or enrolled MOK). Those are not secret data, and clearing them risks bricking boot — so they are intentionally left alone. The boot-artifact phase still deletes UEFI *boot entries* and scrubs the ESP.
- **The runtime triggers are unaffected by Secure Boot.** `duressd trigger`, the SSH/Tor remote kill switch, and the PAM login trigger are userspace wiping block devices — Secure Boot does not gate them. Only the *boot-prompt* trigger depends on the signed boot chain above.

### Status

**Implemented for mkinitcpio (Arch)** — `duressd install-luks-trigger` adds the duress keyslot and installs the hook; validated end-to-end by the in-VM golden boot test (`make vm-golden`): correct passphrase boots, duress passphrase wipes the header and the disk no longer boots. **dracut** (Fedora/Qubes) still needs a module port (see the Qubes notes). Debian/Ubuntu `initramfs-tools` is sketched above but not yet packaged.

---

## Potential improvements

### Trigger mechanisms

| Feature | Difficulty | Description |
|---------|-----------|-------------|
| **initramfs hook** | Medium | Intercept the LUKS passphrase at the boot prompt — wipe before the OS ever mounts. No cryptsetup patch needed (see section above). Requires generating a custom initrd on install. |
| **PAM module** | Medium | Trigger wipe when a "honeypot" username is entered at a login prompt via `pam_exec`. Works without unlocking a desktop session. |
| ~~**Duress SSH key**~~ | ✅ Done | `duressd install-ssh-trigger` installs a forced-command key; `duressd trigger-remote` is the non-interactive wipe. See below. |
| **Network kill-switch** | Medium | A lightweight UDP/HTTP listener that triggers wipe on receipt of a cryptographically signed token from a remote server. Useful when the machine goes missing. |
| **Dead man's switch** | Medium | Wipe if a heartbeat ping is not received within a configurable window. Pair with a mobile app or cron job on another machine — if you stop checking in, the machine wipes itself. |
| **USB kill key** | Easy | Monitor `udev` events; wipe when a specific USB device (identified by vendor/product ID or a secret file on the device) is inserted or *removed*. |
| **Bluetooth proximity** | Medium | Wipe when a paired Bluetooth device (phone) goes out of range for longer than N seconds. Acts as a passive dead man's switch. |
| **Browser trigger** | Easy | Tiny `socat`/`nc` HTTP listener on localhost only — visit a specific URL path to trigger wipe. Useful for bookmarks or scripts that can open URLs. |
| **TOTP / OTP code** | Medium | Support a time-based one-time password as the duress passphrase. Every 30 s the valid code changes — reduces replay risk if someone observes you typing it. |

### Wipe depth & hardware

| Feature | Difficulty | Description |
|---------|-----------|-------------|
| **SED / OPAL** | Hard | Issue a hardware `PSID revert` or `ATA Secure Erase` command to self-encrypting drives. Cryptographically instantaneous — the drive's internal key is gone in milliseconds. Falls back to software wipe if unsupported. |
| ~~**UEFI variable wipe**~~ | ✅ Done | Implemented in Phase 1.5 — UEFI NVRAM boot entries cleared via `efibootmgr`. |
| ~~**TPM key eviction**~~ | ✅ Done | Implemented in Phase 1.6 (`wipe_hardware_keys=true`) — `tpm2_clear` evicts TPM-sealed FDE keys. |
| **RAM scrub** | Hard | Write random patterns to all accessible RAM before poweroff. Mitigates cold-boot attacks. Requires a custom kernel module or early-exit userspace loop before the MMU shuts down. |
| ~~**Dynamic Phase 2 size**~~ | ✅ Done | Phase 2 overwrites each container's real header region instead of a fixed 40 MiB. |
| ~~**Fast RAID destruction**~~ | ✅ Done | Phase 3 destroys both ends of every RAID member and dismantles the array instead of overwriting whole RAID disks. |
| **Multi-pass overwrite** | Easy | Option to run DoD 5220.22-M (3-pass) or Gutmann (35-pass) instead of single-pass random. Mainly useful for rotational HDDs. |
| **NVMe Sanitize** | Easy | Issue `nvme sanitize` (crypto-erase or block-erase mode) to NVMe drives in addition to software wipe. Faster and more thorough than overwriting sectors. |

### Operational

| Feature | Difficulty | Description |
|---------|-----------|-------------|
| **Auto-test on boot** | Easy | Run a silent `TRIGGER_TEST` at service startup; write result and timestamp to the state file. `duressd health` reports whether the last boot-time test passed. |
| **`duressd schedule`** | Easy | Register a systemd timer that runs `duressd health` daily and writes failures to the journal. Optionally sends a desktop notification or email alert. |
| **`duressd export-key`** | Easy | Serialise the Argon2id container to a base64 blob (stdout or QR code). `duressd import-key` restores it. Lets you back up authentication without exposing the passphrase. |
| **Audit log** | Easy | Append a tamper-evident log entry (timestamp, command, outcome) for every authentication attempt and wipe event. Stored in `/var/log/duressd.log` (root-only). |
| **Encrypted config** | Medium | Wrap `/etc/duressd/config` in its own LUKS2 container so configuration (verify device path, wipe flags) is not readable without the duress passphrase. |
| **Multi-machine wipe** | Medium | After wiping locally, SSH to a list of configured hosts and run `duressd trigger` there too. Useful for setups where sensitive data lives on multiple machines. |
| **Config sync** | Medium | Encrypt and push the config to a remote endpoint (S3, SFTP, git) after each configure. Pull and restore on a fresh install without manual re-configuration. |

### UX / output

| Feature | Difficulty | Description |
|---------|-----------|-------------|
| **JSON output** | Easy | `--json` flag on `status`, `health`, and `scan` for scripting and monitoring integrations. |
| **systemd-notify** | Easy | Call `systemd-notify READY=1` from the daemon so the service shows a proper `active (running)` status in `systemctl status` rather than just `active`. |
| **`duressd lock`** | Easy | Require passphrase re-entry before any duressd command runs for N minutes — prevents an attacker with a logged-in terminal from running `duressd unconfigure`. |
| **TUI menu** | Medium | Replace the plain-text interactive menu with a `dialog`/`whiptail` TUI for a more polished experience on headless servers. |
| **Quiet / script mode** | Easy | `--quiet` flag that suppresses all output except the final OK/ERROR line. Makes duressd composable in larger scripts. |
| **Notification hooks** | Easy | `POST_WIPE_HOOK` config key — a shell command run just before Phase 4 (e.g. send a push notification, POST to a webhook, or write to a remote log). |

---

## Troubleshooting

**`sudo: ./install.sh: command not found`**
The terminal is not in the cloned folder, or `install.sh` has lost its executable permission. Change into the clone and run it through bash:
```bash
cd ~/Duressd
sudo bash install.sh install
```
If `~/Duressd` does not exist, clone it first (see [Manual install](#manual-install)).

**`no permission to reach the daemon socket`**
The control socket is root-only. On a terminal the CLI re-runs itself under `sudo`; from a script or pipe, call it with `sudo duressd …` yourself.

**`daemon socket not found`**
```bash
systemctl status duressd
journalctl -u duressd -n 30
```

**`Verification device '/dev/sdX' not found`**
The device path stored at configure time no longer exists (USB unplugged, renamed after kernel update). Re-run `duressd configure`.

**`Passphrase did not match any LUKS container`**
During configure with `type=luks`, the passphrase was tested against every LUKS device and failed all of them. Check you are using the correct LUKS passphrase, not the duress passphrase.

**RAID not wiped**
Phase 3 must be enabled (`wipe_full_device=true` in configure). `mdadm` must be installed (optional dep — `install.sh` warns if missing).

**`luksErase` fails silently**
Expected if `wipefs` already zeroed the LUKS magic. The data is already unrecoverable — luksErase is belt-and-suspenders.

**Countdown does not abort when I press Ctrl-C in a script**
Send `SIGINT` to the `socat` process that holds the socket connection. Closing the socket is what triggers the abort on the daemon side.

**One-liner installer fails with "extraction failed"**
The GitHub archive download was interrupted or the layout changed. Fall back to:
```bash
git clone https://github.com/twhalley/Duressd.git && cd Duressd && sudo bash install.sh
```

## Contributing

`main` is protected — changes land through a pull request, never a direct push.

- **Pull request required.** No direct pushes to `main`; force-pushes and branch deletion are blocked.
- **Signed commits required.** Every commit must carry a valid signature (`git config commit.gpgsign true`).
- **CI must pass.** The `lint + unit tests` check is required. Run it locally before pushing:
  ```bash
  make test     # shellcheck + bats unit tests — no root needed
  ```
  The loop-device integration job is advisory (it has a known udev-reassembly flake on shared runners) and is **not** a required check.
- Don't break the wipe-engine invariants — see [docs/PORTING.md](docs/PORTING.md#invariants-a-port-must-not-break).

## Portability

duressd's runtime triggers and wipe engine run on any systemd distribution; the boot trigger, the update-survival guard, and packaging are currently Arch-specific. See **[docs/PORTING.md](docs/PORTING.md)** for the full port map (Debian/Ubuntu via initramfs-tools, Fedora via dracut) and the suggested order.

## Related work

I also proposed and implemented the same **crypto-erase-first** duress wipe for **Tails** — a root D-Bus daemon (`org.boum.tails.Duress`) plus a Persistent Storage UI that erases persistent storage (and, optionally, the whole Tails USB) when a duress passphrase is entered, with a non-destructive test mode and the same `luksErase`-first guarantee duressd uses (merge request `!2828`). It was closed as a duplicate of Tails' long-standing request `#6582`.

- **Tails #21533 — Duress wipe (emergency erasure of persistent storage):** <https://gitlab.tails.net/tails/tails/-/work_items/21533>

## Security

Found a flaw where `duressd` behaves contrary to its documented guarantees (a
wipe that fails to destroy data, fires without its trigger, or leaks the duress
passphrase)? Please report it **privately** — see [SECURITY.md](SECURITY.md).
Irreversible data loss from a correctly triggered wipe is the intended
behaviour, not a vulnerability.

## License

Released under the [MIT License](LICENSE).

## Changelog

See [CHANGELOG.md](CHANGELOG.md).
