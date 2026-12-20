#!/usr/bin/env bats
# Unit tests for the measured sizes (LUKS headers, RAID members) and for which disks
# Phase 3 overwrites fully. Real arrays are covered in tests/integration/raid.bats.

load '../lib/common'

setup() {
    setup_stubs
    load_handler
    export DURESSD_SYS_BLOCK="$DURESSD_TESTROOT/sys"
}
teardown() { teardown_stubs; }

# _fake_array LEVEL DISKS CHUNK LAYOUT DATA_OFFSET_SECTORS METADATA
_fake_array() {
    local md="$DURESSD_SYS_BLOCK/md0/md" m
    mkdir -p "$md" "$DURESSD_SYS_BLOCK/md0/slaves"
    echo "$1" > "$md/level"; echo "$2" > "$md/raid_disks"; echo "$3" > "$md/chunk_size"
    echo "$4" > "$md/layout"; echo "$6" > "$md/metadata_version"
    for m in sda2 sdb2; do
        mkdir -p "$md/dev-$m" "$DURESSD_SYS_BLOCK/md0/slaves/$m"
        echo "$5" > "$md/dev-$m/offset"
    done
    export STUB_LSBLK_NAMETYPE="/dev/md0 $1"
}
M=1048576

@test "header size: LUKS1 payload offset is in sectors, LUKS2 data offset in bytes" {
    cryptsetup() { printf 'Version:       \t1\nPayload offset:\t4096\nMK bits: 512\n'; }
    [ "$(_luks_header_bytes x)" = $(( 2 * M )) ]
    cryptsetup() { printf 'Version:       \t2\nData segments:\n  0: crypt\n\toffset: 16777216 [bytes]\nKeyslots:\n  0: luks2\n\tArea offset:32768 [bytes]\n'; }
    [ "$(_luks_header_bytes x)" = $(( 16 * M )) ]
}

@test "header size: unreadable or zero gives nothing (caller uses 40 MiB), huge is capped" {
    cryptsetup() { return 1; }
    [ -z "$(_luks_header_bytes x)" ]
    cryptsetup() { printf 'Data segments:\n  0: crypt\n\toffset: 0 [bytes]\n'; }
    [ -z "$(_luks_header_bytes x)" ]
    cryptsetup() { printf 'Data segments:\n  0: crypt\n\toffset: 9999999999 [bytes]\n'; }
    [ "$(_luks_header_bytes x)" = $(( 256 * M )) ]
}

@test "phase 2 falls back to 40 MiB and says so" {
    run phase2_overwrite_headers /dev/sda2
    assert_ok
    assert_output_contains "40 MiB (header size unreadable"
    stub_called_with openssl "rand $(( 40 * M ))"
}

@test "member share of a 16 MiB header: raid1 all, raid0/5/6/10 split by rows" {
    local md="$DURESSD_SYS_BLOCK/md0/md" c=524288 h=$(( 16 * M ))
    _fake_array raid1 2 0 0 0 1.2;    [ "$(_raid_share "$md" $h)" = $h ]
    _fake_array raid0 2 $c 0 0 1.2;   [ "$(_raid_share "$md" $h)" = $(( 8 * M )) ]
    _fake_array raid5 3 $c 2 0 1.2;   [ "$(_raid_share "$md" $h)" = $(( 8 * M )) ]
    _fake_array raid6 4 $c 2 0 1.2;   [ "$(_raid_share "$md" $h)" = $(( 8 * M )) ]
    _fake_array raid10 4 $c 258 0 1.2; [ "$(_raid_share "$md" $h)" = $(( 8 * M )) ]
    _fake_array raid5 4 $c 2 0 1.2;   [ "$(_raid_share "$md" $h)" = $(( 11 * c )) ]   # rounds up
}

@test "member sizes: data offset + header share at the start, 4 MiB at the end" {
    _fake_array raid1 2 0 0 264192 1.2
    LUKS_HDR[/dev/md0]=$(( 16 * M ))
    snapshot_raid
    [ "${RAID_ARRAYS[*]}" = /dev/md0 ]
    [ "${RAID_HEAD[/dev/sda2]}" = $(( 145 * M )) ]
    [ "${RAID_HEAD[/dev/sdb2]}" = $(( 145 * M )) ]
    [ "${RAID_TAIL[/dev/sda2]}" = $(( 4 * M )) ]
}

@test "member sizes: header not directly on the array adds 40 MiB; unknown offset uses 40 MiB" {
    _fake_array raid1 2 0 0 264192 1.2
    snapshot_raid
    [ "${RAID_HEAD[/dev/sda2]}" = $(( 169 * M )) ]
    rm "$DURESSD_SYS_BLOCK"/md0/md/dev-*/offset
    snapshot_raid
    [ "${RAID_HEAD[/dev/sda2]}" = $(( 40 * M )) ]
}

@test "member sizes: an array under the running root is only hit in its metadata" {
    _fake_array raid1 2 0 0 2048 1.2
    export STUB_FINDMNT=/dev/mapper/root STUB_LSBLK_NAME=/dev/md0
    snapshot_raid
    [ "${RAID_HEAD[/dev/sda2]}" = $(( 1 * M )) ]
    [ "${RAID_TAIL[/dev/sda2]}" = 0 ]
    echo 1.0 > "$DURESSD_SYS_BLOCK/md0/md/metadata_version"
    snapshot_raid
    [ "${RAID_TAIL[/dev/sda2]}" = 131072 ]
}

@test "a stale udev cache cannot hide a RAID label (the skipped-member bug)" {
    export STUB_FSTYPE=""                      # lsblk knows nothing …
    blkid() { echo linux_raid_member; }        # … but the disk says otherwise
    _has_raid_label /dev/sdb2
    blkid() { :; }
    run _has_raid_label /dev/sdb2; assert_fail
}

@test "LUKS on RAID: every member disk gets its tables wiped, none a full overwrite" {
    export STUB_LSBLK_NAME=/dev/md0 STUB_LUKS_DEVICES=/dev/md0 STUB_SIZE=10485760
    export STUB_LSBLK_NAMETYPE=$'md0 raid1\nsda2 part\nsda disk\nsdb2 part\nsdb disk'
    export OVERWRITE_LUKS_HEADER=false WIPE_FULL_DEVICE=true WIPE_BOOT_ARTIFACTS=false
    FULL="$DURESSD_TESTROOT/full"; TABLES="$DURESSD_TESTROOT/tables"
    phase3_wipe_full_devices() { echo "[$*]" > "$FULL"; }
    wipe_parent_tables()       { echo "[$*]" > "$TABLES"; }
    run wipe_real
    assert_ok
    [ "$(cat "$FULL")" = "[]" ]
    [ "$(cat "$TABLES")" = "[/dev/sda /dev/sdb]" ]
}

@test "dry run of the RAID teardown changes nothing" {
    _fake_array raid1 2 0 0 264192 1.2
    DRYRUN=1
    run phase3_wipe_full_devices
    assert_ok
    assert_output_contains "stop RAID array: /dev/md0"
    assert_output_contains "169 MiB + the end"
    stub_not_called mdadm; stub_not_called dd; stub_not_called wipefs; stub_not_called umount
}
