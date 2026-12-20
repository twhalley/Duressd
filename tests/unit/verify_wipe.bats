#!/usr/bin/env bats
# Tests for `duressd verify-wipe` — the read-only post-wipe audit.
#
# Every target here is a REGULAR FILE, not a block device, so: no root is
# needed, the daemon is never involved, and the byte-probe runs real dd against
# the fixture. The signature probes (blkid / cryptsetup isLuks / mdadm
# --examine) are driven by STUB_* variables keyed off the device path.

load '../lib/common'

setup() {
    setup_stubs
    load_cli
    DEV="$DURESSD_TESTROOT/disk.img"
}
teardown() { teardown_stubs; }

_zero_fixture() { head -c 2048 /dev/zero  > "$DEV"; }
_data_fixture() { head -c 2048 /dev/urandom > "$DEV"; }

# ── clean device → PASS ───────────────────────────────────────────────────────
@test "verify-wipe PASSES on a device with no surviving structures" {
    _zero_fixture
    run cmd_verify_wipe "$DEV"
    assert_ok
    assert_output_contains "PASS"
    assert_output_contains "no partition table found"
}

@test "verify-wipe default PASS prints the encrypted-payload deniability caveat" {
    _zero_fixture
    run cmd_verify_wipe "$DEV"
    assert_ok
    assert_output_contains "does NOT prove"
    assert_output_contains "--depth full"
}

@test "verify-wipe --depth full PASS states the payload region was overwritten" {
    _zero_fixture
    run cmd_verify_wipe "$DEV" --depth full
    assert_ok
    assert_output_contains "payload region was overwritten"
}

# ── partition table survives → FAIL ───────────────────────────────────────────
@test "verify-wipe FAILS when a partition table is still present" {
    _zero_fixture
    export STUB_BLKID='PTTYPE=gpt'
    run cmd_verify_wipe "$DEV"
    assert_fail
    assert_output_contains "FAIL"
    assert_output_contains "partition table is still present"
}

# ── filesystem signature survives → FAIL ──────────────────────────────────────
@test "verify-wipe FAILS when a filesystem signature survives" {
    _zero_fixture
    export STUB_BLKID=$'TYPE=ext4\nUSAGE=filesystem'
    run cmd_verify_wipe "$DEV"
    assert_fail
    assert_output_contains "ext4 signature is still present"
}

# ── LUKS header survives → FAIL (both detection paths) ─────────────────────────
@test "verify-wipe FAILS when blkid still sees a crypto_LUKS signature" {
    _zero_fixture
    export STUB_BLKID=$'TYPE=crypto_LUKS\nUSAGE=crypto'
    run cmd_verify_wipe "$DEV"
    assert_fail
    assert_output_contains "crypto_LUKS"
}

@test "verify-wipe FAILS when cryptsetup still recognises a LUKS header" {
    _zero_fixture
    export STUB_LUKS_DEVICES="$DEV"
    run cmd_verify_wipe "$DEV"
    assert_fail
    assert_output_contains "cryptsetup still recognises a LUKS header"
}

# ── RAID superblock survives → FAIL ───────────────────────────────────────────
@test "verify-wipe FAILS when a RAID superblock survives" {
    _zero_fixture
    export STUB_RAID_DEVICES="$DEV"
    run cmd_verify_wipe "$DEV"
    assert_fail
    assert_output_contains "mdadm still finds a RAID superblock"
}

# ── byte readout ──────────────────────────────────────────────────────────────
@test "verify-wipe reports a zeroed header region" {
    _zero_fixture
    run cmd_verify_wipe "$DEV"
    assert_ok
    assert_output_contains "first 4 MiB: zero"
}

@test "verify-wipe reports a non-zero header region without failing" {
    _data_fixture
    run cmd_verify_wipe "$DEV"
    assert_ok
    assert_output_contains "first 4 MiB: data"
}

# ── argument handling ─────────────────────────────────────────────────────────
@test "verify-wipe with no device argument errors out" {
    run cmd_verify_wipe
    assert_fail
    assert_output_contains "Usage"
}

@test "verify-wipe on a missing device errors out" {
    run cmd_verify_wipe "$DURESSD_TESTROOT/does-not-exist"
    assert_fail
    assert_output_contains "No such device"
}

@test "verify-wipe rejects an unknown option" {
    _zero_fixture
    run cmd_verify_wipe "$DEV" --bogus
    assert_fail
    assert_output_contains "Unknown option"
}

# ── JSON mode ─────────────────────────────────────────────────────────────────
@test "verify-wipe --json emits a pass verdict on a clean device" {
    _zero_fixture
    run cmd_verify_wipe "$DEV" --json
    assert_ok
    assert_output_contains '"verdict":"pass"'
    assert_output_contains '"check":"partition table"'
}

@test "verify-wipe --json emits a fail verdict and non-zero rc when structures remain" {
    _zero_fixture
    export STUB_RAID_DEVICES="$DEV"
    run cmd_verify_wipe "$DEV" --json
    assert_fail
    assert_output_contains '"verdict":"fail"'
}
