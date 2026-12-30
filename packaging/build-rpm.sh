#!/bin/sh
# shellcheck shell=sh
# packaging/build-rpm.sh — build duressd-<version>-1.noarch.rpm with rpmbuild.
#
# The file layout comes from packaging/stage.sh (invoked by the spec's %install),
# the metadata/scriptlets from packaging/rpm/duressd.spec. Run on a Fedora/RHEL
# host with rpm-build + rpmdevtools. Output goes to dist/ (override with OUTDIR=…).
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
OUTDIR="${OUTDIR:-$ROOT/dist}"
VERSION="$(cat "$ROOT/VERSION")"

command -v rpmbuild >/dev/null 2>&1 || { echo "rpmbuild not found — dnf install rpm-build rpmdevtools" >&2; exit 1; }

TOP="$(mktemp -d)"
trap 'rm -rf "$TOP"' EXIT
mkdir -p "$TOP/SOURCES" "$TOP/SPECS" "$TOP/BUILD" "$TOP/RPMS" "$TOP/SRPMS"

# source tarball with the expected top dir name duressd-<version>/
tarball="$TOP/SOURCES/duressd-${VERSION}.tar.gz"
if command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse >/dev/null 2>&1; then
    git -C "$ROOT" archive --format=tar.gz --prefix="duressd-${VERSION}/" -o "$tarball" HEAD
else
    # fallback: tar the working tree (excludes the usual heavy/private artefacts)
    tar --exclude-vcs --exclude='dist' --exclude='out' --exclude='*.raw' \
        --exclude='*.duress-key*' --transform "s,^\.,duressd-${VERSION}," \
        -czf "$tarball" -C "$ROOT" .
fi

cp "$HERE/rpm/duressd.spec" "$TOP/SPECS/"

rpmbuild \
    --define "_topdir $TOP" \
    --define "duressd_version $VERSION" \
    -bb "$TOP/SPECS/duressd.spec"

mkdir -p "$OUTDIR"
find "$TOP/RPMS" -name '*.rpm' -exec cp -v {} "$OUTDIR/" \;
echo "built into: $OUTDIR"
