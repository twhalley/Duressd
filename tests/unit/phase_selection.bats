#!/usr/bin/env bats
# Unit tests for wipe_real phase selection — which phases fire for each flag
# combination. Poweroff is suppressed by DURESSD_NO_POWEROFF (set in setup_stubs).

load '../lib/common'

setup() {
    setup_stubs
    load_handler
    # One discoverable LUKS device with a parent disk, for every case.
    export STUB_LSBLK_NAME="/dev/sda2"
    export STUB_LUKS_DEVICES="/dev/sda2"
    export STUB_PKNAME="sda"
    export STUB_LSBLK_NAMETYPE="sda disk"   # _disk_of walks /dev/sda2 → /dev/sda
    export STUB_SIZE=10485760   # 10 MiB → a single overwrite chunk
    export WIPE_RAID=false      # RAID teardown (Phase 2.5) off unless a test opts in
}
teardown() { teardown_stubs; }

@test "default flags: only Phase 1 runs (crypto destruction)" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false
    run wipe_real
    assert_ok
    assert_output_contains "Phase 1"
    refute_output_contains "Phase 2 — overwriting"
    refute_output_contains "Phase 3 — wiping full"
    stub_called wipefs
    stub_called_with cryptsetup luksErase
    stub_called dd              # Phase 1 now overwrites the LUKS header region (rand_write)
    stub_not_called blkdiscard  # blkdiscard is Phase 3 only
}

@test "overwrite-header flag: Phase 2 runs, Phase 3 does not" {
    export OVERWRITE_LUKS_HEADER=true WIPE_FULL_DEVICE=false
    run wipe_real
    assert_ok
    assert_output_contains "Phase 2 — overwriting"
    refute_output_contains "Phase 3 — wiping full"
    stub_called dd
    stub_called blkdiscard
}

@test "wipe-full flag: Phase 3 runs, Phase 2 is skipped" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=true
    run wipe_real
    assert_ok
    assert_output_contains "Phase 3 — wiping full"
    refute_output_contains "Phase 2 — overwriting"
    stub_called dd
    stub_called blkdiscard
}

@test "both flags: Phase 3 supersedes Phase 2" {
    export OVERWRITE_LUKS_HEADER=true WIPE_FULL_DEVICE=true
    run wipe_real
    assert_ok
    assert_output_contains "Phase 3 — wiping full"
    refute_output_contains "Phase 2 — overwriting"
}

@test "wipe-raid flag: Phase 2.5 RAID teardown runs, Phase 3 does not" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false WIPE_RAID=true
    run wipe_real
    assert_ok
    assert_output_contains "Phase 2.5 — dismantling RAID arrays"
    refute_output_contains "Phase 3 — wiping full"
}

@test "wipe-full flag implies the RAID teardown phase runs too" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=true WIPE_RAID=false
    run wipe_real
    assert_ok
    assert_output_contains "Phase 2.5 — dismantling RAID arrays"
    assert_output_contains "Phase 3 — wiping full"
}

@test "default flags: the RAID teardown phase does NOT run" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false WIPE_RAID=false
    run wipe_real
    assert_ok
    refute_output_contains "Phase 2.5 — dismantling RAID arrays"
}

# ── WIPE_ALL_DEVICES — scorched-earth scope (non-LUKS disks too) ───────────────
@test "wipe-all-devices forces Phase 3 + RAID teardown even with WIPE_FULL_DEVICE=false" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false WIPE_ALL_DEVICES=true
    run wipe_real
    assert_ok
    assert_output_contains "Phase 3 — wiping full"
    assert_output_contains "Phase 2.5 — dismantling RAID arrays"
    stub_called blkdiscard
}

@test "wipe-all-devices: a plain disk with NO LUKS header still gets Phase 3 wiped" {
    export STUB_LUKS_DEVICES=""                  # nothing encrypted on this box
    export STUB_LSBLK_NAMETYPE=$'/dev/sdb disk'  # one plain, unencrypted disk
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false WIPE_ALL_DEVICES=true
    run wipe_real
    assert_ok
    assert_output_contains "Phase 3 — wiping full"
    assert_output_contains "/dev/sdb"
    stub_called blkdiscard
}

@test "default scope (WIPE_ALL_DEVICES off): a plain non-LUKS disk is left untouched" {
    export STUB_LUKS_DEVICES="" STUB_LSBLK_NAMETYPE=$'/dev/sdb disk'
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false WIPE_ALL_DEVICES=false
    run wipe_real
    assert_ok
    refute_output_contains "Phase 3 — wiping full"
    refute_output_contains "/dev/sdb"
    stub_not_called blkdiscard
}

@test "poweroff is suppressed in test mode" {
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false
    run wipe_real
    assert_ok
    assert_output_contains "poweroff suppressed"
    stub_not_called systemctl   # phase4 never calls systemctl poweroff here
}

@test "no LUKS devices: Phase 1 reports nothing to wipe, still no poweroff crash" {
    export STUB_LUKS_DEVICES=""
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=false
    run wipe_real
    assert_ok
    assert_output_contains "no LUKS containers found"
}
