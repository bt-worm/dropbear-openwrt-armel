#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_root="${PKG_ROOT:?PKG_ROOT must point to the staged package root}"
dist_dir="${DIST_DIR:-$repo_root/dist}"
opkg_version="${OPKG_VERSION:-0.1.8}"
pkg_release="${PKG_RELEASE:-1}"
package_arch="${PACKAGE_ARCH:-armel}"
maintainer="${MAINTAINER:-opkg package maintainers}"

fail() {
    echo "make-ipk-opkg.sh: $*" >&2
    exit 1
}

case "$opkg_version" in
    ''|*[!A-Za-z0-9._-]*) fail "invalid OPKG_VERSION: $opkg_version" ;;
esac
case "$pkg_release" in
    ''|*[!0-9]*) fail "invalid PKG_RELEASE: $pkg_release" ;;
esac
case "$package_arch" in
    ''|*[!A-Za-z0-9_-]*) fail "invalid PACKAGE_ARCH: $package_arch" ;;
esac

[ -f "$pkg_root/bin/opkg" ] || fail "missing $pkg_root/bin/opkg"
[ -x "$pkg_root/usr/sbin/opkg-key" ] || fail "missing $pkg_root/usr/sbin/opkg-key"
[ -f "$pkg_root/etc/opkg.conf" ] || fail "missing $pkg_root/etc/opkg.conf"
[ -d "$pkg_root/etc/opkg/keys" ] || fail "missing $pkg_root/etc/opkg/keys"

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

work="$(mktemp -d "${TMPDIR:-/tmp}/opkg-ipk.XXXXXX")"
trap 'rm -rf "$work"' EXIT

data="$work/data"
control="$work/control"
mkdir -p "$data" "$control"
cp -a "$pkg_root/." "$data/"

installed_size="$(du -sk "$data" | awk '{print $1 * 1024}')"
cat > "$control/control" <<EOF
Package: opkg
Version: ${opkg_version}-${pkg_release}
Essential: yes
SourceName: opkg
License: GPL-2.0
Section: base
Architecture: ${package_arch}
Installed-Size: ${installed_size}
Maintainer: ${maintainer}
Description: Lightweight package management system
 opkg is the opkg Package Management System, for handling installation and
 removal of packages on a system. This package targets ARMv7-A EABI5
 soft-float and dynamically links the target's glibc 2.30.
EOF

cat > "$control/conffiles" <<'EOF'
/etc/opkg.conf
/etc/opkg/customfeeds.conf
EOF

command -v python3 >/dev/null 2>&1 || fail "python3 is required"
printf '2.0\n' > "$work/debian-binary"

ipk_name="opkg_${opkg_version}-${pkg_release}_${package_arch}.ipk"
ipk_tmp="$work/$ipk_name"
SOURCE_DATE_EPOCH="$source_date_epoch" \
    python3 "$repo_root/scripts/ipk_archive.py" \
    "$control" "$data" "$work/debian-binary" "$ipk_tmp"

# Verify the archive before publishing it.
python3 "$repo_root/scripts/verify_ipk.py" \
    "$ipk_tmp" "$package_arch" "${opkg_version}-${pkg_release}" opkg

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
