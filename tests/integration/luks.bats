#!/usr/bin/env bats
# Loop-device integration: real LUKS destruction by the real handler functions.

load 'helpers'

setup()    { int_setup; }
teardown() { int_teardown; }

luks_format() { printf '%s' "$2" | cryptsetup luksFormat "${LUKS_FAST[@]}" --key-file=- "$1"; }

@test "phase1 destroys a real LUKS2 header (data cryptographically gone)" {
    loop="$(new_loop 48)"
    luks_format "$loop" "unlock-me"
    assert_is_luks "$loop"

    export DURESSD_TARGET_DEVICES="$loop"
    assert_safe_targets "$loop"
    phase1_crypto_destruction "$loop"

    refute_is_luks "$loop"
}

@test "phase2 header overwrite leaves no LUKS signature" {
    loop="$(new_loop 48)"
    luks_format "$loop" "unlock-me"

    export DURESSD_TARGET_DEVICES="$loop"
    assert_safe_targets "$loop"
    phase1_crypto_destruction "$loop"
    phase2_overwrite_headers "$loop"

    refute_is_luks "$loop"
    run wipefs -n "$loop"
    refute_output_contains "crypto_LUKS"
}

@test "phase3 overwrites the whole parent device" {
    loop="$(new_loop 48)"
    luks_format "$loop" "unlock-me"
    # Record a recognizable marker mid-device, then confirm it's gone after wipe.
    printf 'DURESSDMARKER' | dd of="$loop" bs=1 seek=1048576 conv=notrunc status=none

    export DURESSD_TARGET_DEVICES="$loop" WIPE_FULL_DEVICE=true
    assert_safe_targets "$loop"
    phase3_wipe_full_devices "$loop"

    run dd if="$loop" bs=1 skip=1048576 count=13 status=none
    refute_output_contains "DURESSDMARKER"
}

@test "safety rail refuses a non-loop target" {
    run assert_safe_targets /dev/sda
    [ "$status" -ne 0 ]
    [[ "$output" == *"REFUSING"* ]]
}

@test "safety rail refuses a loop device backed outside the workdir" {
    outside="$(mktemp /var/tmp/duressd-outside.XXXXXX.img)"
    truncate -s 8M "$outside"
    stray="$(losetup --find --show "$outside")"
    INT_LOOPS+=("$stray")
    run assert_safe_targets "$stray"
    [ "$status" -ne 0 ]
    rm -f "$outside"
}

# ── Phase 2: size measured from the container ─────────────────────────────────
# wipe_real on one loop; checks the byte range Phase 2 covered. $1 = expected MiB,
# rest = luksFormat options. blkdiscard is stubbed: on a loop it would zero
# everything and hide where the overwrite stopped.
_phase2_size_case() {
    local want="$1"; shift
    loop="$(new_loop 96)"
    printf '%s' k | cryptsetup luksFormat --batch-mode --pbkdf pbkdf2 \
        --pbkdf-force-iterations 1000 "$@" --key-file=- "$loop"
    measure_luks_headers "$loop"
    [ "${LUKS_HDR[$loop]}" -eq $(( want * 1048576 )) ]
    tr '\0' 'M' < /dev/zero 2>/dev/null | dd of="$loop" bs=1M count=96 iflag=fullblock status=none 2>/dev/null || true
    blkdiscard() { :; }
    export DURESSD_TARGET_DEVICES="$loop"; assert_safe_targets "$loop"
    phase2_overwrite_headers "$loop"
    # Last MiB of the header is gone; the first byte after it is untouched.
    run bash -c "dd if=$loop bs=1M skip=$(( want - 1 )) count=1 status=none | tr -d M | wc -c"
    [ "$output" -gt 1000000 ]
    run bash -c "dd if=$loop bs=1M skip=$want count=1 status=none | tr -d M | wc -c"
    [ "$output" -eq 0 ]
}
@test "phase2 covers exactly a LUKS1 header (2 MiB)"  { _phase2_size_case 2 --type luks1; }
@test "phase2 covers exactly a LUKS2 header (16 MiB)" { _phase2_size_case 16 --type luks2; }
@test "phase2 covers a LUKS2 header larger than 40 MiB" {
    _phase2_size_case 65 --type luks2 --luks2-metadata-size 512k --luks2-keyslots-size 64m
}
