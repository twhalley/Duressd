#!/usr/bin/env bats
# CLI-side tests for send_cmd's daemon-response handling and the commands that
# gate on it (verify, health). Regression target: send_cmd used to default to
# SUCCESS, so a daemon that returned NEITHER OK nor ERROR — a crash, a socat
# timeout, a dropped connection, an empty reply — made the CLI report success.
# For `verify` that is "the passphrase passed even though nothing checked it."

load '../lib/common'

# A real AF_UNIX socket inode so send_cmd's `[[ -S $SOCKET ]]` guard passes.
_make_socket() { python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$1"; }

setup() {
    setup_stubs
    export DURESSD_SOCKET="$DURESSD_TESTROOT/control.sock"
    _make_socket "$DURESSD_SOCKET"
    load_cli
    # Drive the daemon reply: socat drains its stdin and prints $REPLY_WIRE
    # verbatim (printf %b expands the \t / \n in the canned wire format).
    REPLY_WIRE=""
    socat() { cat >/dev/null 2>&1; printf '%b' "$REPLY_WIRE"; }
}
teardown() { teardown_stubs; }

# ── send_cmd response semantics ───────────────────────────────────────────────
@test "send_cmd returns 0 and echoes the payload on OK" {
    REPLY_WIRE='OK\tconfigured=true state=IDLE\n'
    run send_cmd "" STATUS
    assert_ok
    assert_output_contains "configured=true"
}

@test "send_cmd returns non-zero on ERROR" {
    REPLY_WIRE='ERROR\tPassphrase incorrect\n'
    run send_cmd "" VERIFY abc
    assert_fail
    assert_output_contains "Passphrase incorrect"
}

@test "send_cmd returns NON-ZERO when the daemon sends nothing (the bug)" {
    REPLY_WIRE=''                      # crash / timeout / dropped connection
    run send_cmd "" VERIFY abc
    assert_fail
    assert_output_contains "No response from daemon"
}

@test "send_cmd returns non-zero when the control socket is missing" {
    rm -f "$DURESSD_SOCKET"
    run send_cmd "" STATUS
    assert_fail
    assert_output_contains "socket not found"
}

@test "send_cmd blames permissions, not the service, when the socket dir is root-only" {
    [[ $EUID -ne 0 ]] || skip "root can always traverse the socket directory"
    local d="$DURESSD_TESTROOT/locked"
    mkdir "$d"; SOCKET="$d/control.sock"; chmod 000 "$d"
    run send_cmd "" STATUS
    chmod 700 "$d"
    assert_fail
    assert_output_contains "run this command with sudo"
    [[ "$output" != *"socket not found"* ]]
}

@test "ensure_daemon_access fails fast off a terminal instead of prompting first" {
    [[ $EUID -ne 0 ]] || skip "root can always traverse the socket directory"
    local d="$DURESSD_TESTROOT/locked"
    mkdir "$d"; SOCKET="$d/control.sock"; chmod 000 "$d"
    run ensure_daemon_access configure </dev/null
    chmod 700 "$d"
    assert_fail
    assert_output_contains "run this command with sudo"
}

@test "ensure_daemon_access lets daemon-free commands through unprivileged" {
    local d="$DURESSD_TESTROOT/locked"
    mkdir "$d"; SOCKET="$d/control.sock"; chmod 000 "$d"
    run ensure_daemon_access passgen
    chmod 700 "$d"
    assert_ok
}

@test "send_cmd renders a PROGRESS/PLAN stream but still needs a terminal OK" {
    REPLY_WIRE='PROGRESS\t50\tworking\nPLAN\titem\twould wipe /dev/sda\nOK\tdone\n'
    run send_cmd "" TRIGGER_DRYRUN abc
    assert_ok
    assert_output_contains "would wipe /dev/sda"
}

@test "send_cmd treats a PROGRESS stream with NO terminal OK as failure" {
    REPLY_WIRE='PROGRESS\t50\tworking\n'   # daemon died mid-command
    run send_cmd "" TRIGGER_DRYRUN abc
    assert_fail
    assert_output_contains "No response from daemon"
}

# ── cmd_verify: success ONLY on a daemon OK ───────────────────────────────────
@test "cmd_verify reports success only on a daemon OK" {
    is_configured() { return 0; }          # gate passes; this test drives the VERIFY reply
    read_pass() { printf '%s' "goodpass"; }
    REPLY_WIRE='OK\tPassphrase verified\n'
    run cmd_verify
    assert_ok
    assert_output_contains "authentication is working correctly"
}

@test "cmd_verify reports FAILURE on a daemon ERROR (wrong passphrase)" {
    is_configured() { return 0; }          # gate passes; this test drives the VERIFY reply
    read_pass() { printf '%s' "wrongpass"; }
    REPLY_WIRE='ERROR\tPassphrase incorrect\n'
    run cmd_verify
    assert_fail
    assert_output_contains "verification failed"
}

@test "cmd_verify reports FAILURE when the daemon never responds (regression)" {
    is_configured() { return 0; }          # gate passes; this test drives the VERIFY reply
    read_pass() { printf '%s' "anypass"; }
    REPLY_WIRE=''
    run cmd_verify
    assert_fail
    assert_output_contains "verification failed"
}

# ── cmd_health: no response must fail, not silently pass ───────────────────────
@test "cmd_health FAILS when the daemon does not respond" {
    REPLY_WIRE=''
    run cmd_health
    assert_fail
    assert_output_contains "No response from daemon"
}

@test "cmd_health passes when all checks report ok" {
    REPLY_WIRE='CHECK\tok\tservice\trunning\nOK\thealth=ok\n'
    run cmd_health
    assert_ok
    assert_output_contains "All checks passed"
}

@test "cmd_health fails when a check reports fail" {
    REPLY_WIRE='CHECK\tfail\tauth_backend\tverify device missing\nOK\thealth=fail\n'
    run cmd_health
    assert_fail
    assert_output_contains "One or more checks failed"
}
