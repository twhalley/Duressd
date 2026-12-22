#!/usr/bin/env bats
# Unit tests for the boot hook's depth-selected wipe (_duress_depth_wipe). The
# boot prompt itself can't be unit-tested, but the depth branching — header (no
# extra writes), full (whole disk), traces (dynamic head + BOUNDED tail), the
# geometry-unknown fallback, and the opt-in progress mode — is the
# security-critical part and IS testable.

load '../lib/common'

# Capture dd invocations into a log via a shim on PATH.
setup() {
    DDLOG="$(mktemp)"
    SHIM="$(mktemp -d)"
    cat > "$SHIM/dd" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$DDLOG"
exit 0
EOF
    chmod +x "$SHIM/dd"
    PATH="$SHIM:$PATH"
    # shellcheck disable=SC1090
    source "$REPO_ROOT/initramfs/duress-runtime-hook"
}
teardown() { rm -rf "$SHIM"; rm -f "$DDLOG"; }

# geometry: LUKS partition starts at 2,099,200 sectors (1 GiB), is 22 GiB, on a
# 48 GiB disk — so the post-LUKS gap is large (25 GiB), which the OLD unbounded
# tail would have ground through; the new tail is bounded to the last 32 MiB.
PSTART=2099200
PSIZE=46137344
DSIZE=100663296          # 48 GiB in 512-byte sectors → disk_mib = 49152
DISK_MIB=49152

@test "header depth issues NO further writes" {
    _duress_depth_wipe /dev/sda header "$PSTART" "$PSIZE" "$DSIZE" 0
    [ ! -s "$DDLOG" ]                                   # empty — nothing written
}

@test "full depth overwrites the whole disk (count = disk size)" {
    _duress_depth_wipe /dev/sda full "$PSTART" "$PSIZE" "$DSIZE" 0
    run grep -E "of=/dev/sda bs=1M seek=0 count=$DISK_MIB " "$DDLOG"
    assert_ok
}

@test "traces depth writes HEAD (count) AND a BOUNDED tail (last 32 MiB)" {
    _duress_depth_wipe /dev/sda traces "$PSTART" "$PSIZE" "$DSIZE" 0
    # HEAD: count = pstart/2048 + 1 = 1026 MiB, from offset 0
    run grep -E 'of=/dev/sda bs=1M seek=0 count=1026 ' "$DDLOG"
    assert_ok
    # TAIL: last 32 MiB only — seek = disk_mib - 32 = 49120, count = 32
    run grep -E 'of=/dev/sda bs=1M seek=49120 count=32 ' "$DDLOG"
    assert_ok
    # and it must NOT grind the whole post-LUKS gap (old unbounded tail seek=23553)
    run grep -E 'seek=23553' "$DDLOG"
    assert_fail
}

@test "traces with unreadable geometry falls back to a full overwrite" {
    _duress_depth_wipe /dev/sda traces 0 0 0 0
    run grep -E 'of=/dev/sda bs=4M conv=fsync' "$DDLOG"
    assert_ok                                           # full fallback
    run grep -E 'count=|seek=' "$DDLOG"
    assert_fail
}

@test "an unknown depth string is treated as traces (default branch)" {
    _duress_depth_wipe /dev/sda bogus "$PSTART" "$PSIZE" "$DSIZE" 0
    run grep -E 'seek=0 count=1026 ' "$DDLOG"
    assert_ok
}

@test "missing dsize/show args don't crash (default to 0 → safe fallback)" {
    _duress_depth_wipe /dev/sda traces "$PSTART" "$PSIZE"
    # no dsize → disk_mib 0 → head still written, tail skipped (not > 32)
    run grep -E 'seek=0 count=1026 ' "$DDLOG"
    assert_ok
}

@test "progress mode writes the HEAD region in 128 MiB chunks" {
    _duress_depth_wipe /dev/sda traces "$PSTART" "$PSIZE" "$DSIZE" 1
    run grep -cE 'bs=1M seek=[0-9]+ count=128 ' "$DDLOG"
    assert_ok
    [ "$output" -ge 2 ]                                 # chunked, not one big write
}
