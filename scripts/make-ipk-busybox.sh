#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_root="${PKG_ROOT:?PKG_ROOT must point to the staged package root}"
dist_dir="${DIST_DIR:-$repo_root/dist}"
busybox_version="${BUSYBOX_VERSION:-1.38.0}"
pkg_release="${PKG_RELEASE:-1}"
package_arch="${PACKAGE_ARCH:-armel}"
maintainer="${MAINTAINER:-BusyBox package maintainers}"

fail() {
    echo "make-ipk-busybox.sh: $*" >&2
    exit 1
}

case "$busybox_version" in
    ''|*[!A-Za-z0-9._-]*) fail "invalid BUSYBOX_VERSION: $busybox_version" ;;
esac
case "$pkg_release" in
    ''|*[!0-9]*) fail "invalid PKG_RELEASE: $pkg_release" ;;
esac
case "$package_arch" in
    ''|*[!A-Za-z0-9_-]*) fail "invalid PACKAGE_ARCH: $package_arch" ;;
esac

[ -f "$pkg_root/bin/busybox" ] || fail "missing $pkg_root/bin/busybox"

source_date_epoch="${SOURCE_DATE_EPOCH:-}"
if [ -z "$source_date_epoch" ]; then
    source_date_epoch="$(git -C "$repo_root" log -1 --format=%ct 2>/dev/null || date +%s)"
fi
case "$source_date_epoch" in
    ''|*[!0-9]*) fail "invalid SOURCE_DATE_EPOCH: $source_date_epoch" ;;
esac

if find "$pkg_root" \( -name 'libz.so*' -o -name 'libc.so*' -o -name 'libm.so*' \
    -o -name 'libpthread.so*' -o -name 'librt.so*' -o -name 'libdl.so*' \
    -o -name 'libutil.so*' -o -name 'libresolv.so*' -o -name 'libcrypto.so*' \
    -o -name 'libssl.so*' -o -name 'libpam.so*' -o -name 'ld-linux*' \) -print -quit |
    grep -q .; then
    fail "runtime libraries must not be bundled; they are provided by the target glibc"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/busybox-ipk.XXXXXX")"
trap 'rm -rf "$work"' EXIT

data="$work/data"
control="$work/control"
mkdir -p "$data" "$control"
cp -a "$pkg_root/." "$data/"

installed_size="$(du -sk "$data" | awk '{print $1 * 1024}')"
cat > "$control/control" <<EOF
Package: busybox
Version: ${busybox_version}-${pkg_release}
Essential: yes
SourceName: busybox
License: GPL-2.0-only
Section: base
Architecture: ${package_arch}
Installed-Size: ${installed_size}
Maintainer: ${maintainer}
Description: Tiny utilities for small and embedded systems
 BusyBox combines tiny versions of many common UNIX utilities into a
 single small executable. This package targets ARMv7-A EABI5 soft-float
 and dynamically links the target's glibc 2.30.
EOF

command -v python3 >/dev/null 2>&1 || fail "python3 is required"
printf '2.0\n' > "$work/debian-binary"

ipk_name="busybox_${busybox_version}-${pkg_release}_${package_arch}.ipk"
ipk_tmp="$work/$ipk_name"
SOURCE_DATE_EPOCH="$source_date_epoch" \
    python3 "$repo_root/scripts/ipk_archive.py" \
    "$control" "$data" "$work/debian-binary" "$ipk_tmp"

# Verify the archive before publishing it.
python3 "$repo_root/scripts/verify_ipk.py" \
    "$ipk_tmp" "$package_arch" "${busybox_version}-${pkg_release}" busybox

mkdir -p "$dist_dir"
ipk="$dist_dir/$ipk_name"
install -m 0644 "$ipk_tmp" "$ipk"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

ipk_sha="$(sha256_file "$ipk")"
ipk_size="$(wc -c < "$ipk" | tr -d ' ')"

{
    awk '/^Description:/ {exit} {print}' "$control/control"
    printf 'Filename: %s\nSize: %s\nSHA256sum: %s\n' "$ipk_name" "$ipk_size" "$ipk_sha"
    awk 'found || /^Description:/ {found=1; print}' "$control/control"
    printf '\n'
} > "$dist_dir/Packages"
gzip -n -9 -c "$dist_dir/Packages" > "$dist_dir/Packages.gz"

(
    cd "$dist_dir"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$ipk_name" Packages Packages.gz > SHA256SUMS
    else
        shasum -a 256 "$ipk_name" Packages Packages.gz > SHA256SUMS
    fi
)

echo "Created $ipk"
echo "SHA256: $ipk_sha"
