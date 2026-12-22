#!/usr/bin/env bats
# CLI-side tests for the menu commands' own logic: scan/status payload parsing
# and the interactive configure flow (custom-pin confirmation re-prompt).

load '../lib/common'

_make_socket() { python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$1"; }

setup() {
    setup_stubs
    export DURESSD_SOCKET="$DURESSD_TESTROOT/control.sock"
    _make_socket "$DURESSD_SOCKET"
    load_cli
    REPLY_WIRE=""
    socat() { cat >/dev/null 2>&1; printf '%b' "$REPLY_WIRE"; }
}
teardown() { teardown_stubs; }

# ── scan ──────────────────────────────────────────────────────────────────────
@test "cmd_scan reports the count and devices from the daemon OK" {
    REPLY_WIRE='OK\tcount=2 devices=/dev/sda2,/dev/sdb1\n'
    run cmd_scan
    assert_ok
    assert_output_contains "Found"
    assert_output_contains "/dev/sda2,/dev/sdb1"
}

@test "cmd_scan fails when the daemon does not respond" {
    REPLY_WIRE=''
    run cmd_scan
    assert_fail
}

# ── status ────────────────────────────────────────────────────────────────────
@test "cmd_status renders the configuration fields from the daemon OK" {
    REPLY_WIRE='OK\tstate=IDLE configured=true password_type=custom verify_device=none wipe_full_device=false wipe_boot_artifacts=true wipe_hardware_keys=false wipe_countdown=5\n'
    run cmd_status
    assert_ok
    assert_output_contains "custom"
    assert_output_contains "IDLE"
}

@test "cmd_status fails when the daemon does not respond" {
    REPLY_WIRE=''
    run cmd_status
    assert_fail
}

# ── configure: custom-pin confirmation ────────────────────────────────────────
# read_pass / ask / send_cmd are stubbed so no socket or TTY is needed. NB: the
# CLI reads these via $(...) command substitution (a subshell), so a plain shell
# counter would not advance — read_pass uses a FILE-backed index, and ask keys off
# the prompt text (stateless). A mismatched confirmation must RE-PROMPT (not abort
# and discard every answer), then proceed once the pins match.
#   PI: file holding the next read_pass index.  PASS_Q: the ordered passphrases.
_cfg_stubs() {
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    read_pass() { local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { case "$1" in *Choice*) printf '2' ;; *Countdown*) printf '0' ;; *) printf 'n' ;; esac; }
}

@test "configure custom: a mismatched confirmation re-prompts, then succeeds" {
    PASS_Q=( "typo-one" "typo-two" "Strongpass123" "Strongpass123" )
    _cfg_stubs
    CONFIGURE_ARGS="$DURESSD_TESTROOT/cfgargs"
    send_cmd() {
        shift                                   # colour
        local c="$1"; shift
        case "$c" in
            STATUS)    printf 'configured=false\n' ;;
            CONFIGURE) printf '%s\n' "$*" > "$CONFIGURE_ARGS" ;;
        esac
        return 0
    }

    run cmd_configure
    assert_ok
    assert_output_contains "do not match"       # the mismatch was caught + re-prompted
    # The CONFIGURE command carried the *matched* passphrase, not the typo.
    local want; want=$(printf '%s' "Strongpass123" | base64 -w0)
    run cat "$CONFIGURE_ARGS"
    assert_output_contains "$want"
    local typo; typo=$(printf '%s' "typo-one" | base64 -w0)
    refute_output_contains "$typo"
}

@test "configure custom: gives up after 3 bad confirmations" {
    PASS_Q=( "a1" "b1" "a2" "b2" "a3" "b3" )
    _cfg_stubs
    send_cmd() { return 0; }

    run cmd_configure
    assert_fail
    assert_output_contains "Too many attempts"
}

@test "configure custom: a too-short pin is rejected and re-prompted" {
    PASS_Q=( "short" "short" "Strongpass123" "Strongpass123" )
    _cfg_stubs
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=false\n'; return 0; }

    run cmd_configure
    assert_ok
    assert_output_contains "too short"
}

# ── install-shortcuts: use a terminal that exists, not x-terminal-emulator ─────
@test "install-shortcuts writes launchers using an available terminal" {
    export HOME="$DURESSD_TESTROOT/home"; mkdir -p "$HOME"
    export DURESSD_TERMINAL=faketerm
    printf '#!/bin/sh\n' > "$STUB_BIN/faketerm"; chmod +x "$STUB_BIN/faketerm"
    run cmd_install_shortcuts
    assert_ok
    [ -f "$HOME/Desktop/duressd-test.desktop" ]
    [ -f "$HOME/Desktop/duressd-wipe.desktop" ]
    run cat "$HOME/Desktop/duressd-test.desktop"
    assert_output_contains "Exec=faketerm -e sh -c 'duressd test"
    refute_output_contains "x-terminal-emulator"
}

# ── logs: N must be coerced to an integer (journalctl -n needs one) ────────────
@test "logs coerces a non-numeric N to the default 50" {
    printf '#!/bin/sh\necho "ARGS: $*"\n' > "$STUB_BIN/journalctl"; chmod +x "$STUB_BIN/journalctl"
    run cmd_logs "garbage;rm -rf"
    assert_ok
    assert_output_contains "last 50 lines"
}

@test "logs passes a numeric N through unchanged" {
    printf '#!/bin/sh\necho "ARGS: $*"\n' > "$STUB_BIN/journalctl"; chmod +x "$STUB_BIN/journalctl"
    run cmd_logs "7"
    assert_ok
    assert_output_contains "last 7 lines"
}

# ── change-passphrase: re-prompt + min-length (CLI side) ──────────────────────
@test "change-passphrase: a mismatched new pin re-prompts, then succeeds" {
    PASS_Q=( "old-current-pass" "newtypo-a" "newtypo-b" "Brandnewpass9" "Brandnewpass9" )
    _cfg_stubs
    SENT="$DURESSD_TESTROOT/sent"
    # change-passphrase now probes STATUS first (configured? custom vs luks type).
    send_cmd() {
        shift                               # colour
        local c="$1"; shift
        case "$c" in
            STATUS)            printf 'configured=true password_type=custom verify_device=none\n' ;;
            CHANGE_PASSPHRASE) printf '%s\n' "$*" > "$SENT" ;;
        esac
        return 0
    }
    run cmd_change_passphrase
    assert_ok
    assert_output_contains "do not match"
    local want; want=$(printf '%s' "Brandnewpass9" | base64 -w0)
    run cat "$SENT"
    assert_output_contains "$want"
}

@test "change-passphrase: a too-short new pin re-prompts (not accepted)" {
    PASS_Q=( "old-current-pass" "short" "short" "Brandnewpass9" "Brandnewpass9" )
    _cfg_stubs
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=true password_type=custom\n'; return 0; }
    run cmd_change_passphrase
    assert_ok
    assert_output_contains "too short"
}

@test "change-passphrase: reusing the current pin re-prompts" {
    PASS_Q=( "old-current-pass" "old-current-pass" "old-current-pass" "Brandnewpass9" "Brandnewpass9" )
    _cfg_stubs
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=true password_type=custom\n'; return 0; }
    run cmd_change_passphrase
    assert_ok
    assert_output_contains "same as the current"
}

@test "change-passphrase: refuses early when NOT configured (no new-pin prompt)" {
    _cfg_stubs
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=false\n'; return 0; }
    run cmd_change_passphrase
    assert_fail
    assert_output_contains "Not configured"
    refute_output_contains "Replacing the custom duress passphrase"
}

@test "change-passphrase: LUKS-type config points at luksChangeKey, changes nothing" {
    _cfg_stubs
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=true password_type=luks verify_device=/dev/fakeX\n'; return 0; }
    run cmd_change_passphrase
    assert_ok
    assert_output_contains "luksChangeKey"
    assert_output_contains "/dev/fakeX"
    refute_output_contains "Replacing the custom duress passphrase"
}

# ── status: armed-triggers panel + Secure Boot field ──────────────────────────
@test "status lists installed triggers (boot/pam/ssh) from the filesystem" {
    export DURESSD_INITCPIO_INSTALL="$DURESSD_TESTROOT/initcpio"
    export DURESSD_MKINITCPIO_CONF="$DURESSD_TESTROOT/mkinitcpio.conf"
    printf 'HOOKS=(base udev duress encrypt)\n' > "$DURESSD_MKINITCPIO_CONF"
    mkdir -p "$DURESSD_INITCPIO_INSTALL"; : > "$DURESSD_INITCPIO_INSTALL/duress"   # boot armed
    export DURESSD_PAM_FILE="$DURESSD_TESTROOT/system-auth"
    printf 'auth optional pam_exec.so expose_authtok /usr/local/lib/duressd/pam-duress\n' > "$DURESSD_PAM_FILE"
    export DURESSD_SSH_AUTHKEYS="$DURESSD_TESTROOT/authkeys"; : > "$DURESSD_SSH_AUTHKEYS"  # exists, no duress line
    REPLY_WIRE='OK\tstate=IDLE configured=true password_type=custom wipe_secureboot_keys=false\n'
    run cmd_status
    assert_ok
    assert_output_contains "Triggers installed"
    assert_output_contains "Boot hook"
    assert_output_contains "armed"
    assert_output_contains "Secure Boot"     # the new status field
}

# ── configure: full-device wipe shows a strong ETA warning (S5) ────────────────
@test "configure warns strongly when full-device wipe is chosen" {
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "my-luks-pass" )
    read_pass() { local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { case "$1" in *Choice*) printf '1' ;; *"Phase 3"*) printf 'y' ;; *Countdown*) printf '0' ;; *) printf 'n' ;; esac; }
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=false\n'; return 0; }
    run cmd_configure
    assert_ok
    assert_output_contains "likely will NOT finish"
}

# ── configure: password-type comes first; LUKS passphrase only on the luks path ─
# Regression for the reordered flow — the old code asked for the LUKS passphrase
# unconditionally (and discarded it for custom type).
@test "configure custom: NEVER prompts for the LUKS passphrase" {
    PROMPTS="$DURESSD_TESTROOT/prompts"; : > "$PROMPTS"
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "Strongpass123" "Strongpass123" )
    read_pass() { printf '%s\n' "$1" >> "$PROMPTS"; local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { case "$1" in *Choice*) printf '2' ;; *Countdown*) printf '0' ;; *) printf 'n' ;; esac; }
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=false\n'; return 0; }
    run cmd_configure
    assert_ok
    run cat "$PROMPTS"
    refute_output_contains "LUKS passphrase"      # custom never asks for it
    assert_output_contains "duress passphrase"
}

@test "configure luks: prompts for the LUKS passphrase and forwards it as argv[0]" {
    PROMPTS="$DURESSD_TESTROOT/prompts"; : > "$PROMPTS"
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "my-real-luks-pass" )
    read_pass() { printf '%s\n' "$1" >> "$PROMPTS"; local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { case "$1" in *Choice*) printf '1' ;; *Countdown*) printf '0' ;; *) printf 'n' ;; esac; }
    CONFIGURE_ARGS="$DURESSD_TESTROOT/cfgargs"
    send_cmd() {
        shift; local c="$1"; shift
        case "$c" in STATUS) printf 'configured=false\n' ;; CONFIGURE) printf '%s\n' "$*" > "$CONFIGURE_ARGS" ;; esac
        return 0
    }
    run cmd_configure
    assert_ok
    run cat "$PROMPTS"
    assert_output_contains "LUKS passphrase"
    local want; want=$(printf '%s' "my-real-luks-pass" | base64 -w0)
    run cat "$CONFIGURE_ARGS"
    assert_output_contains "$want"               # the LUKS passphrase IS sent on the luks path
}

# ── health: a missing-tool failure shows pacman + apt install commands ─────────
@test "health tool hint maps missing tools to Arch + Debian packages" {
    run _tool_pkg_hint "cryptsetup dmsetup wipefs lsblk"
    assert_ok
    assert_output_contains "pacman -S"
    assert_output_contains "device-mapper"        # dmsetup -> device-mapper (Arch)
    assert_output_contains "util-linux"           # wipefs/lsblk -> util-linux (deduped)
    assert_output_contains "apt install"
    assert_output_contains "dmsetup"              # dmsetup -> dmsetup (Debian)
}

# ── configure: on a RECONFIGURE, the current passphrase is asked FIRST ─────────
# so a typo there never discards a full set of freshly entered new settings.
@test "configure reconfigure: current passphrase is asked before any new settings" {
    PROMPTS="$DURESSD_TESTROOT/prompts"; : > "$PROMPTS"
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "my-current-pass" "Brandnewpass9" "Brandnewpass9" )   # current, then new+confirm
    read_pass() { printf '%s\n' "$1" >> "$PROMPTS"; local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { case "$1" in *Choice*) printf '2' ;; *Countdown*) printf '0' ;; *) printf 'n' ;; esac; }
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=true\n'; return 0; }
    run cmd_configure
    assert_ok
    run cat "$PROMPTS"
    assert_output_contains "Current duress passphrase"
    [[ "${lines[0]}" == *"Current duress passphrase"* ]]   # it is the very FIRST prompt
}

# ── test: route on configured state, and never prompt-then-fail ───────────────
# Configured → verify the REAL passphrase then run the scratch wipe (no "adhoc").
# Unconfigured → offer a one-off custom-passphrase rehearsal (adhoc, confirmed).
@test "test (configured): sends TRIGGER_TEST with the passphrase and no adhoc flag" {
    SENT="$DURESSD_TESTROOT/sent"; : > "$SENT"
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "my-duress-pass" )
    read_pass() { local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    send_cmd() {
        shift; local c="$1"; shift
        [[ "$c" == STATUS ]] && { printf 'configured=true\n'; return 0; }
        printf '%s\t%s\n' "$c" "$*" > "$SENT"; return 0
    }
    run cmd_test
    assert_ok
    run cat "$SENT"
    assert_output_contains "TRIGGER_TEST"
    refute_output_contains "adhoc"
}

@test "test (unconfigured, custom choice): sends a confirmed one-off oracle rehearsal (adhoc)" {
    SENT="$DURESSD_TESTROOT/sent"; : > "$SENT"
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "oneoff-pass" "oneoff-pass" )           # set + confirm
    read_pass() { local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { printf '2'; }                            # choose the custom one-off path
    send_cmd() {
        shift; local c="$1"; shift
        [[ "$c" == STATUS ]] && { printf 'configured=false\n'; return 0; }
        printf '%s\t%s\n' "$c" "$*" > "$SENT"; return 0
    }
    run cmd_test
    assert_ok
    run cat "$SENT"
    assert_output_contains "TRIGGER_TEST"
    assert_output_contains "adhoc"
    # both the one-off passphrase AND its confirmation were forwarded
    local want; want=$(printf '%s' "oneoff-pass" | base64 -w0)
    assert_output_contains "$want"
}

@test "test (unconfigured, LUKS choice): sends a LUKS one-off rehearsal (adhoc-luks)" {
    SENT="$DURESSD_TESTROOT/sent"; : > "$SENT"
    PI="$DURESSD_TESTROOT/pi"; printf '0' > "$PI"
    PASS_Q=( "my-luks-key" )
    read_pass() { local i; i=$(<"$PI"); printf '%s' "${PASS_Q[$i]}"; printf '%s' "$(( i + 1 ))" > "$PI"; }
    ask() { printf '1'; }                            # choose the LUKS path
    send_cmd() {
        shift; local c="$1"; shift
        [[ "$c" == STATUS ]] && { printf 'configured=false\n'; return 0; }
        printf '%s\t%s\n' "$c" "$*" > "$SENT"; return 0
    }
    run cmd_test
    assert_ok
    run cat "$SENT"
    assert_output_contains "TRIGGER_TEST"
    assert_output_contains "adhoc-luks"
    local want; want=$(printf '%s' "my-luks-key" | base64 -w0)
    assert_output_contains "$want"
}

@test "test (unconfigured, declined): prompts nothing and sends no command" {
    SENT="$DURESSD_TESTROOT/sent"; : > "$SENT"
    read_pass() { printf 'SHOULD-NOT-BE-CALLED' > "$SENT"; printf 'x'; }
    ask() { printf 'n'; }                            # decline the one-off test
    send_cmd() {
        shift; local c="$1"; shift
        [[ "$c" == STATUS ]] && { printf 'configured=false\n'; return 0; }
        printf '%s\t%s\n' "$c" "$*" >> "$SENT"; return 0
    }
    run cmd_test
    assert_fail
    run cat "$SENT"
    refute_output_contains "TRIGGER_TEST"
    refute_output_contains "SHOULD-NOT-BE-CALLED"
}

# ── dry-run / verify: refuse early when unconfigured, BEFORE asking for a pass ─
@test "dry-run (unconfigured): refuses early without prompting for a passphrase" {
    MARK="$DURESSD_TESTROOT/mark"; : > "$MARK"
    read_pass() { printf 'PROMPTED' >> "$MARK"; printf 'x'; }
    send_cmd() {
        shift; local c="$1"; shift
        [[ "$c" == STATUS ]] && { printf 'configured=false\n'; return 0; }
        printf 'SENT-%s' "$c" >> "$MARK"; return 0
    }
    run cmd_dryrun
    assert_fail
    assert_output_contains "Not configured"
    run cat "$MARK"
    refute_output_contains "PROMPTED"               # never asked for a passphrase
    refute_output_contains "SENT-TRIGGER_DRYRUN"    # never contacted the daemon to wipe
}

# ── configure / help: say which commands need sudo ────────────────────────────
@test "configure: on success, states which commands need sudo" {
    ask() { case "$1" in *Choice*) echo 2 ;; *) echo n ;; esac; }
    read_pass() { echo "correct-horse-battery"; }
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=false\n'; return 0; }
    run cmd_configure
    assert_ok
    assert_output_contains "Needs root (sudo)"
    assert_output_contains "Which commands need sudo"
}

@test "configure: a daemon failure still fails and skips the sudo summary" {
    ask() { case "$1" in *Choice*) echo 2 ;; *) echo n ;; esac; }
    read_pass() { echo "correct-horse-battery"; }
    send_cmd() { shift; [[ "$1" == STATUS ]] && { printf 'configured=false\n'; return 0; }; return 1; }
    run cmd_configure
    assert_fail
    [[ "$output" != *"Which commands need sudo"* ]]
}

@test "help: states which commands need sudo" {
    run usage
    assert_output_contains "Which commands need sudo"
}

# ── configure end to end: CLI → wire format → real handler dispatch ───────────
# Regression: the handler split the wire line with `IFS=<tab> read`, which drops
# EMPTY fields. CONFIGURE always has one (the passphrase for the type not chosen),
# so every later argument shifted and BOTH password types failed. Tests that set
# argv directly, or stub send_cmd, cannot see this.
_real_daemon() {
    socat() {
        bash -c 'DURESSD_LIB_ONLY=1 source "$REPO_ROOT/src/handler"; _is_block() { return 0; }; dispatch'
    }
}

@test "configure e2e custom: the daemon stores exactly the options chosen" {
    export STUB_LSBLK_NAME=/dev/fake1 STUB_LUKS_DEVICES=/dev/fake1
    PASS_Q=( "Strongpass123" "Strongpass123" ); _cfg_stubs; _real_daemon
    ask() { case "$1" in *Choice*) printf 2 ;; *"before the wipe"*) printf y ;; *abortable*) printf 7 ;; *committed*) printf 7 ;; *"Phase 1.5"*) printf y ;; *) printf n ;; esac; }
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=custom"
    assert_output_contains "OVERWRITE_LUKS_HEADER=false"
    assert_output_contains "WIPE_FULL_DEVICE=false"
    assert_output_contains "WIPE_ALL_DEVICES=false"
    assert_output_contains "WIPE_BOOT_ARTIFACTS=true"
    assert_output_contains "WIPE_HARDWARE_KEYS=false"
    assert_output_contains "WIPE_SECUREBOOT_KEYS=false"
    assert_output_contains "WIPE_COUNTDOWN=7"
}

@test "configure e2e: answering the all-drives prompt YES stores WIPE_ALL_DEVICES=true" {
    export STUB_LSBLK_NAME=/dev/fake1 STUB_LUKS_DEVICES=/dev/fake1
    PASS_Q=( "Strongpass123" "Strongpass123" ); _cfg_stubs; _real_daemon
    ask() { case "$1" in *Choice*) printf 2 ;; *"EVERY attached disk"*) printf y ;; *) printf n ;; esac; }
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "WIPE_ALL_DEVICES=true"
}

@test "configure e2e luks: the daemon stores exactly the options chosen" {
    export STUB_LSBLK_NAME=/dev/fake1 STUB_LUKS_DEVICES=/dev/fake1 STUB_VERIFY_OK_DEVICES=/dev/fake1
    PASS_Q=( "my-luks-pass" ); _cfg_stubs; _real_daemon
    ask() { case "$1" in *Choice*) printf 1 ;; *"before the wipe"*) printf y ;; *abortable*) printf 7 ;; *committed*) printf 7 ;; *"Phase 1.5"*) printf y ;; *) printf n ;; esac; }
    run cmd_configure
    assert_ok
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=luks"
    assert_output_contains "VERIFY_DEVICE=/dev/fake1"
    assert_output_contains "WIPE_FULL_DEVICE=false"
    assert_output_contains "WIPE_BOOT_ARTIFACTS=true"
    assert_output_contains "WIPE_COUNTDOWN=7"
}

@test "configure e2e reconfigure: the current passphrase arrives intact" {
    export STUB_LSBLK_NAME=/dev/fake1 STUB_LUKS_DEVICES=/dev/fake1
    PASS_Q=( "Strongpass123" "Strongpass123" ); _cfg_stubs; _real_daemon
    run cmd_configure
    assert_ok
    touch "$DURESSD_CFGDIR/passphrase.luks"      # the stubbed dd cannot create it
    PASS_Q=( "Strongpass123" "Otherpass456" "Otherpass456" ); printf 0 > "$PI"
    run cmd_configure
    assert_ok
    assert_output_contains "Already configured"
}

# ── no LUKS on the host: custom is the only type offered ──────────────────────
@test "configure (no LUKS on host): skips the type question, uses custom, warns" {
    export STUB_LSBLK_NAME=/dev/fake1 STUB_LUKS_DEVICES=""
    PASS_Q=( "Strongpass123" "Strongpass123" ); _cfg_stubs; _real_daemon
    ask() { case "$1" in *Choice*) printf 'ASKED' > "$DURESSD_TESTROOT/asked"; printf 1 ;; *Countdown*) printf 0 ;; *) printf n ;; esac; }
    run cmd_configure
    assert_ok
    assert_output_contains "only a custom passphrase can be used"
    assert_output_contains "will NOT erase the data"
    [ ! -e "$DURESSD_TESTROOT/asked" ]
    run cat "$DURESSD_CFGDIR/config"
    assert_output_contains "PASSWORD_TYPE=custom"
}

@test "configure (LUKS scan fails): both types are still offered" {
    send_cmd() { return 1; }
    run host_has_luks
    assert_ok
}

@test "test (no LUKS on host): does not accept the LUKS option" {
    SENT="$DURESSD_TESTROOT/sent"; : > "$SENT"
    ask() { printf 1; }
    read_pass() { printf x; }
    send_cmd() {
        case "$2" in
            STATUS) printf 'configured=false\n' ;;
            SCAN_LUKS) printf 'count=0 devices=none\n' ;;
            *) printf '%s' "$2" > "$SENT" ;;
        esac
    }
    run cmd_test
    assert_fail
    [ ! -s "$SENT" ]
}

@test "configure: wipe options are asked in the order the phases run" {
    ORDER="$DURESSD_TESTROOT/order"; : > "$ORDER"
    PASS_Q=( "Strongpass123" "Strongpass123" ); _cfg_stubs
    ask() {
        case "$1" in "Phase "*) set -- $1; printf '%s ' "$2" >> "$ORDER"; printf n ;; *Choice*) printf 2 ;; *) printf 0 ;; esac
    }
    send_cmd() { shift; [[ "$1" == STATUS ]] && printf 'configured=false\n'; return 0; }
    run cmd_configure
    assert_ok
    [ "$(cat "$ORDER")" = "1.5 1.6 1.7 2 2.5 3 " ]
}

# ── status: verify device ─────────────────────────────────────────────────────
@test "status: custom type says the verify device is not used; luks type shows it" {
    REPLY_WIRE='OK\tstate=IDLE configured=true password_type=custom verify_device=none\n'
    run cmd_status
    assert_output_contains "not used (custom passphrase)"
    REPLY_WIRE='OK\tstate=IDLE configured=true password_type=luks verify_device=/dev/sda2\n'
    run cmd_status
    assert_output_contains "/dev/sda2"
    refute_output_contains "not used"
}

# ── menu: triggers ────────────────────────────────────────────────────────────
# Runs the REAL menu as its own process with typed input, against a fake root.
_menu_env() {
    export DURESSD_PAM_FILE="$DURESSD_TESTROOT/pam" DURESSD_PAM_SRC="$REPO_ROOT/pam" \
           DURESSD_LIBDIR="$DURESSD_TESTROOT/lib" DURESSD_SSHD_PASSWORD_AUTH=no \
           DURESSD_SSH_AUTHKEYS="$DURESSD_TESTROOT/authkeys" HOME="$DURESSD_TESTROOT/home" \
           DURESSD_INITRAMFS_SRC="$REPO_ROOT/initramfs" \
           DURESSD_MKINITCPIO_CONF="$DURESSD_TESTROOT/mkinitcpio.conf" \
           DURESSD_INITCPIO_INSTALL="$DURESSD_TESTROOT/ic/install" \
           DURESSD_INITCPIO_HOOKS="$DURESSD_TESTROOT/ic/hooks"
    unset DURESSD_LIB_ONLY
    printf 'auth required pam_unix.so\n' > "$DURESSD_PAM_FILE"
    printf 'HOOKS=(base udev block encrypt filesystems)\n' > "$DURESSD_MKINITCPIO_CONF"
    : > "$DURESSD_CFGDIR/passphrase.luks"
}
_menu() { printf '%b' "$1" | bash "$REPO_ROOT/src/cli" 2>&1; }

@test "menu: installs then removes the login trigger" {
    _menu_env
    run _menu 'i\n2\ny\nq\nq\n'
    assert_ok
    grep -q pam_exec.so "$DURESSD_PAM_FILE"
    run _menu 'i\n5\ny\nq\nq\n'
    assert_ok
    run grep -q pam_exec.so "$DURESSD_PAM_FILE"; assert_fail
}

@test "menu: installs the boot trigger at the chosen depth, then removes it" {
    _menu_env
    run _menu 'i\n1\ny\nheader\nq\nq\n'
    assert_ok
    grep -q 'duress encrypt' "$DURESSD_MKINITCPIO_CONF"
    grep -q '^BOOT_WIPE_DEPTH=header' "$DURESSD_CFGDIR/config"
    run _menu 'i\n4\ny\nq\nq\n'
    assert_ok
    run grep -q duress "$DURESSD_MKINITCPIO_CONF"; assert_fail
}

@test "menu: boot trigger depth defaults to traces" {
    _menu_env
    run _menu 'i\n1\ny\n\nq\nq\n'
    assert_ok
    grep -q '^BOOT_WIPE_DEPTH=traces' "$DURESSD_CFGDIR/config"
}

@test "menu: installs then removes the SSH trigger" {
    _menu_env
    run _menu 'i\n3\ny\nq\nq\n'
    assert_ok
    grep -q 'trigger-remote' "$DURESSD_SSH_AUTHKEYS"
    run _menu 'i\n6\ny\nq\nq\n'
    assert_ok
    run grep -q 'trigger-remote' "$DURESSD_SSH_AUTHKEYS"; assert_fail
}

@test "menu: declining the confirmation installs nothing" {
    _menu_env
    run _menu 'i\n2\nn\n1\n\n3\n\nq\nq\n'
    assert_ok
    run grep -q pam_exec.so "$DURESSD_PAM_FILE"; assert_fail
    run grep -q duress "$DURESSD_MKINITCPIO_CONF"; assert_fail
    [ ! -e "$DURESSD_SSH_AUTHKEYS" ]
}

@test "menu: a refused trigger install returns to the menu" {
    _menu_env
    export DURESSD_SSHD_PASSWORD_AUTH=yes
    run _menu 'i\n2\ny\nq\nq\n'
    assert_ok                                   # reached the final q, not an abort
    assert_output_contains "REFUSING"
    run grep -q pam_exec.so "$DURESSD_PAM_FILE"; assert_fail
}
