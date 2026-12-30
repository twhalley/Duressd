#!/bin/sh
# shellcheck shell=sh
# packaging/build-deb.sh — build duressd_<version>_all.deb with dpkg-deb.
#
# No debhelper: the file layout comes from packaging/stage.sh, the metadata and
# maintainer scripts from packaging/debian/. Run on a Debian/Ubuntu host (or any
# host with dpkg-deb). Output goes to dist/ (override with OUTDIR=…).
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
OUTDIR="${OUTDIR:-$ROOT/dist}"
VERSION="$(cat "$ROOT/VERSION")"

command -v dpkg-deb >/dev/null 2>&1 || { echo "dpkg-deb not found — build on a Debian/Ubuntu host" >&2; exit 1; }

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

# 1. file tree (prefix /usr/local) — the shared stager
sh "$HERE/stage.sh" "$BUILD"

# 2. Debian-specific: the apt update-survival hook
install -D -m0644 "$HERE/debian/apt-80duressd" "$BUILD/etc/apt/apt.conf.d/80duressd"

# 3. control metadata + maintainer scripts
mkdir -p "$BUILD/DEBIAN"
# control, with Version injected from VERSION and Installed-Size computed
installed_kb="$(du -k -s "$BUILD" | cut -f1)"
{
    head -n 2 "$HERE/debian/control"                     # Package:, Architecture:
    echo "Version: $VERSION"
    echo "Installed-Size: $installed_kb"
    tail -n +3 "$HERE/debian/control"                    # the rest
} > "$BUILD/DEBIAN/control"

install -m0755 "$HERE/debian/postinst" "$BUILD/DEBIAN/postinst"
install -m0755 "$HERE/debian/prerm"    "$BUILD/DEBIAN/prerm"
install -m0755 "$HERE/debian/postrm"   "$BUILD/DEBIAN/postrm"
install -m0644 "$HERE/debian/conffiles" "$BUILD/DEBIAN/conffiles"

# 4. build
mkdir -p "$OUTDIR"
deb="$OUTDIR/duressd_${VERSION}_all.deb"
dpkg-deb --root-owner-group --build "$BUILD" "$deb"

echo "built: $deb"
dpkg-deb --info "$deb" | sed 's/^/  /'
