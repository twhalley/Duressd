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
    PASS_Q=( "my-luks-pass" "typo-one" "typo-two" "Strongpass123" "Strongpass123" )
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
    PASS_Q=( "my-luks-pass" "a1" "b1" "a2" "b2" "a3" "b3" )
    _cfg_stubs
    send_cmd() { return 0; }

    run cmd_configure
    assert_fail
    assert_output_contains "Too many attempts"
}

@test "configure custom: a too-short pin is rejected and re-prompted" {
    PASS_Q=( "my-luks-pass" "short" "short" "Strongpass123" "Strongpass123" )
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
    send_cmd() { shift 2; printf '%s\n' "$*" > "$SENT"; return 0; }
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
    send_cmd() { return 0; }
    run cmd_change_passphrase
    assert_ok
    assert_output_contains "too short"
}

@test "change-passphrase: reusing the current pin re-prompts" {
    PASS_Q=( "old-current-pass" "old-current-pass" "old-current-pass" "Brandnewpass9" "Brandnewpass9" )
    _cfg_stubs
    send_cmd() { return 0; }
    run cmd_change_passphrase
    assert_ok
    assert_output_contains "same as the current"
}

# ── status: armed-triggers panel + Secure Boot field ──────────────────────────
@test "status lists installed triggers (boot/pam/ssh) from the filesystem" {
    export DURESSD_INITCPIO_INSTALL="$DURESSD_TESTROOT/initcpio"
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
