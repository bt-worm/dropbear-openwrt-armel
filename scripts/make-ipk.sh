#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_root="${PKG_ROOT:?PKG_ROOT must point to the staged package root}"
dist_dir="${DIST_DIR:-$repo_root/dist}"
dropbear_version="${DROPBEAR_VERSION:-2026.95}"
pkg_release="${PKG_RELEASE:-1}"
package_arch="${PACKAGE_ARCH:-armel}"
maintainer="${MAINTAINER:-Dropbear package maintainers}"

fail() {
    echo "make-ipk.sh: $*" >&2
    exit 1
}

case "$dropbear_version" in
    ''|*[!0-9.]*) fail "invalid DROPBEAR_VERSION: $dropbear_version" ;;
esac
case "$pkg_release" in
    ''|*[!0-9]*) fail "invalid PKG_RELEASE: $pkg_release" ;;
esac
case "$package_arch" in
    ''|*[!A-Za-z0-9_-]*) fail "invalid PACKAGE_ARCH: $package_arch" ;;
esac

[ -f "$pkg_root/usr/sbin/dropbear" ] || fail "missing $pkg_root/usr/sbin/dropbear"
[ -x "$pkg_root/etc/init.d/dropbear" ] || fail "missing init script"

source_date_epoch="${SOURCE_DATE_EPOCH:-}"
if [ -z "$source_date_epoch" ]; then
    source_date_epoch="$(git -C "$repo_root" log -1 --format=%ct 2>/dev/null || date +%s)"
fi
case "$source_date_epoch" in
    ''|*[!0-9]*) fail "invalid SOURCE_DATE_EPOCH: $source_date_epoch" ;;
esac

if find "$pkg_root" -name 'libz.so*' -print -quit | grep -q .; then
    fail "libz must not be bundled; it is provided by the target zlib package"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/dropbear-ipk.XXXXXX")"
trap 'rm -rf "$work"' EXIT

data="$work/data"
control="$work/control"
mkdir -p "$data" "$control"
cp -a "$pkg_root/." "$data/"
install -m 0644 "$repo_root/packaging/conffiles" "$control/conffiles"
install -m 0755 "$repo_root/packaging/postinst" "$control/postinst"

installed_size="$(du -sk "$data" | awk '{print $1 * 1024}')"
cat > "$control/control" <<EOF
Package: dropbear
Version: ${dropbear_version}-${pkg_release}
Depends: zlib
SourceName: dropbear
License: MIT
Section: net
Architecture: ${package_arch}
Installed-Size: ${installed_size}
Maintainer: ${maintainer}
Description: Small SSH server and client with zlib support
 Dropbear is a lightweight SSH server and client. This package targets
 32-bit ARM EABI5 soft-float and dynamically links the target's glibc
 2.30, libcrypt, and zlib 1.2.13.
EOF

command -v python3 >/dev/null 2>&1 || fail "python3 is required"
printf '2.0\n' > "$work/debian-binary"

ipk_name="dropbear_${dropbear_version}-${pkg_release}_${package_arch}.ipk"
ipk_tmp="$work/$ipk_name"
SOURCE_DATE_EPOCH="$source_date_epoch" \
    python3 "$repo_root/scripts/ipk_archive.py" \
    "$control" "$data" "$work/debian-binary" "$ipk_tmp"

# Verify the archive before publishing it.
python3 "$repo_root/scripts/verify_ipk.py" \
    "$ipk_tmp" "$package_arch" "${dropbear_version}-${pkg_release}"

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
