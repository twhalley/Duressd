#!/usr/bin/env bats
# Unit tests for cmd_passgen — the passphrase generator. Interactive `ask` is
# overridden to pick a type. openssl is stubbed (emits deterministic bytes).

load '../lib/common'

setup() { setup_stubs; load_cli; }
teardown() { teardown_stubs; }

@test "passgen base64 emits a passphrase via openssl rand -base64" {
    ask() { printf '1'; }                          # choose Base64
    run cmd_passgen
    assert_ok
    stub_called_with openssl "rand -base64 18"
}

@test "passgen hex emits a passphrase via openssl rand -hex" {
    ask() { printf '2'; }                          # choose Hex
    run cmd_passgen
    assert_ok
    stub_called_with openssl "rand -hex 16"
}

@test "passgen defaults to base64 for an invalid choice" {
    ask() { printf 'x'; }                          # invalid → default 1
    run cmd_passgen
    assert_ok
    stub_called_with openssl "rand -base64 18"
}

# ── diceware (choice 3) — hardened against a short/empty list ──────────────────
@test "passgen diceware draws words from the list" {
    ask() { printf '3'; }
    export DURESSD_WORDLIST="$DURESSD_TESTROOT/words"
    printf 'alpha\nbravo\ncharlie\ndelta\n' > "$DURESSD_WORDLIST"
    run cmd_passgen
    assert_ok
    assert_output_contains "alpha"            # stub draws line 1 deterministically
}

@test "passgen diceware fails cleanly on an empty word list" {
    ask() { printf '3'; }
    export DURESSD_WORDLIST="$DURESSD_TESTROOT/empty"; : > "$DURESSD_WORDLIST"
    run cmd_passgen
    assert_fail
    assert_output_contains "empty"
}

@test "passgen diceware never silently shortens on a blank line (bounded retry)" {
    ask() { printf '3'; }
    export DURESSD_WORDLIST="$DURESSD_TESTROOT/blankhead"
    printf '\nbravo\ncharlie\n' > "$DURESSD_WORDLIST"   # line 1 blank; stub always draws line 1
    run cmd_passgen
    assert_fail
    assert_output_contains "Could not draw 4"
}

@test "passgen diceware missing word list fails with the real path" {
    ask() { printf '3'; }
    export DURESSD_WORDLIST="$DURESSD_TESTROOT/nope"
    run cmd_passgen
    assert_fail
    assert_output_contains "not found: $DURESSD_TESTROOT/nope"
}
