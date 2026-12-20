#!/usr/bin/env bats
# Loop-device integration: a REAL RAID6 array (mdadm) with LUKS layered on top,
# wiped by the real Phase 1 (crypto destruction) + Phase 3 (full-device overwrite
# + RAID teardown) functions. Proves the LUKS header is destroyed, the array is
# stopped, every member superblock is wiped, and the array cannot be reassembled
# from the raw members — all SCOPED to our loop devices via DURESSD_TARGET_DEVICES,
# so a host's own arrays (e.g. md127) and their member disks are never touched.

load 'helpers'

setup() { int_setup; }
teardown() {
    dmsetup remove --force duressd-rt 2>/dev/null || true
    # Stop any array this test may have left assembled BEFORE detaching the loops,
    # otherwise the members are busy and losetup -d fails.
    [[ -n "${ASSEMBLE_MD:-}" && -e "$ASSEMBLE_MD" ]] && mdadm --stop "$ASSEMBLE_MD" 2>/dev/null || true
    [[ -n "${MD:-}" && -e "$MD" ]] && mdadm --stop "$MD" 2>/dev/null || true
    mdadm --stop /dev/md/duressdtest 2>/dev/null || true
    int_teardown
}

@test "RAID6 + LUKS: phase1 erases the header, phase3 tears the array down" {
    command -v mdadm >/dev/null || skip "mdadm not available"

    # Four loop members — RAID6 needs a minimum of four devices.
    local -a LOOPS=()
    local n
    for n in 1 2 3 4; do LOOPS+=("$(new_loop 64)"); done

    # Build the array under a unique name so we never collide with a host array;
    # --assume-clean skips the initial resync (fast), --run starts it immediately.
    run mdadm --create /dev/md/duressdtest --name=duressdtest \
        --level=6 --raid-devices=4 --metadata=1.2 --assume-clean --run --force "${LOOPS[@]}"
    [ "$status" -eq 0 ] || skip "could not create RAID6 (kernel raid456 unavailable?): $output"
    udevadm settle 2>/dev/null || sleep 0.5
    MD="$(readlink -f /dev/md/duressdtest)"     # resolve /dev/md/NAME → /dev/md12X
    [ -b "$MD" ]

    # Sanity: every member carries a RAID superblock, and the array carries LUKS.
    run mdadm --examine "${LOOPS[0]}"; [ "$status" -eq 0 ]
    printf '%s' raidpass | cryptsetup luksFormat "${LUKS_FAST[@]}" --key-file=- "$MD"
    assert_is_luks "$MD"

    # Scope to OUR devices only. The safety rail vets each loop's backing file is
    # inside this run's workdir (it accepts loop devices; the array is built purely
    # on those vetted loops).
    export DURESSD_TARGET_DEVICES="$MD ${LOOPS[*]}"
    # shellcheck disable=SC2086
    assert_safe_targets ${LOOPS[*]}

    # Phase 1 — crypto destruction on the assembled array device.
    phase1_crypto_destruction "$MD"
    refute_is_luks "$MD"

    # Phase 3 — overwrite the array, stop it, wipe the member superblocks.
    phase3_wipe_full_devices "$MD"

    # The array is stopped — it is no longer an active array. (Assert via --detail
    # rather than node existence, which can trail mdadm --stop under udev.)
    udevadm settle 2>/dev/null || sleep 0.5
    run mdadm --detail "$MD"; [ "$status" -ne 0 ]

    # Every member superblock is wiped — mdadm --examine finds nothing.
    for member in "${LOOPS[@]}"; do
        run mdadm --examine "$member"
        [ "$status" -ne 0 ]
    done

    # And the array can no longer be reassembled from the raw members.
    ASSEMBLE_MD=/dev/md/duressdreasm
    run mdadm --assemble "$ASSEMBLE_MD" "${LOOPS[@]}"
    [ "$status" -ne 0 ]
}

# ── fast teardown across layouts, through the whole wipe_real chain ───────────
# $1 level  $2 metadata  $3 members  → builds LUKS directly on the array, fills every
# member's data area with a marker, wipes, and checks labels, header area and speed.
_fast_raid_case() {
    local level="$1" meta="$2" n="$3" i member
    command -v mdadm >/dev/null || skip "mdadm not available"
    local -a LOOPS=()
    for (( i = 0; i < n; i++ )); do LOOPS+=("$(new_loop 160)"); done
    run mdadm --create /dev/md/duressdtest --name=duressdtest --level="$level" \
        --raid-devices="$n" --metadata="$meta" --assume-clean --run --force "${LOOPS[@]}"
    [ "$status" -eq 0 ] || skip "could not create raid$level: $output"
    udevadm settle 2>/dev/null || sleep 0.5
    MD="$(readlink -f /dev/md/duressdtest)"
    printf '%s' raidpass | cryptsetup luksFormat "${LUKS_FAST[@]}" --key-file=- "$MD"
    assert_is_luks "$MD"
    # Keep the array in use, as a mounted data volume would.
    printf '%s' raidpass | cryptsetup open --key-file=- "$MD" duressd-rt

    export DURESSD_TARGET_DEVICES="$MD ${LOOPS[*]}" WIPE_FULL_DEVICE=true
    assert_safe_targets "${LOOPS[@]}"
    # shellcheck disable=SC2034  # read by the handler
    STATEFILE="$INT_WORKDIR/state"
    wipe_real

    udevadm settle 2>/dev/null || sleep 0.5
    [ ! -e /dev/mapper/duressd-rt ]
    for member in "${LOOPS[@]}"; do
        run mdadm --examine "$member"; [ "$status" -ne 0 ]
        run wipefs -n "$member"; refute_output_contains "linux_raid_member"
        run compgen -G "/sys/class/block/${member##*/}/holders/*"; [ "$status" -ne 0 ]
    done
    ASSEMBLE_MD=/dev/md/duressdreasm
    run mdadm --assemble "$ASSEMBLE_MD" "${LOOPS[@]}"; [ "$status" -ne 0 ]
    # Fast: the middle of a member is never written (backing files are sparse).
    run cmp -n 1048576 -i 125829120:0 "${LOOPS[0]}" /dev/zero; [ "$status" -eq 0 ]
}

@test "fast RAID teardown: raid1, label at the start (1.2)"  { _fast_raid_case 1 1.2 2; }
@test "fast RAID teardown: raid1, label at the end (1.0)"    { _fast_raid_case 1 1.0 2; }
@test "fast RAID teardown: raid1, old label at the end (0.90)" { _fast_raid_case 1 0.90 2; }
@test "fast RAID teardown: raid0"  { _fast_raid_case 0 1.2 2; }
@test "fast RAID teardown: raid5"  { _fast_raid_case 5 1.2 3; }
@test "fast RAID teardown: raid10" { _fast_raid_case 10 1.2 4; }

@test "fast RAID teardown: members of an array that is not assembled" {
    command -v mdadm >/dev/null || skip "mdadm not available"
    a="$(new_loop 160)"; b="$(new_loop 160)"
    run mdadm --create /dev/md/duressdtest --name=duressdtest --level=1 --raid-devices=2 \
        --metadata=1.2 --assume-clean --run --force "$a" "$b"
    [ "$status" -eq 0 ] || skip "could not create raid1: $output"
    mdadm --stop /dev/md/duressdtest
    export DURESSD_TARGET_DEVICES="$a $b"
    assert_safe_targets "$a" "$b"
    phase3_wipe_full_devices
    udevadm settle 2>/dev/null || sleep 0.5
    for m in "$a" "$b"; do run mdadm --examine "$m"; [ "$status" -ne 0 ]; done
}

@test "RAID teardown leaves an out-of-scope array alone" {
    command -v mdadm >/dev/null || skip "mdadm not available"
    a="$(new_loop 64)"; b="$(new_loop 64)"; other="$(new_loop 64)"
    run mdadm --create /dev/md/duressdtest --name=duressdtest --level=1 --raid-devices=2 \
        --metadata=1.2 --assume-clean --run --force "$a" "$b"
    [ "$status" -eq 0 ] || skip "could not create raid1: $output"
    export DURESSD_TARGET_DEVICES="$other"
    phase3_wipe_full_devices
    run mdadm --detail /dev/md/duressdtest; [ "$status" -eq 0 ]
    run mdadm --examine "$a"; [ "$status" -eq 0 ]
}
