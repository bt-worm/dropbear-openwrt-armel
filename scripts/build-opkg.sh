#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/opkg-rootfs}"
opkg_version="${OPKG_VERSION:-0.1.8}"
opkg_src="${OPKG_SRC:-$repo_root/src/opkg-${opkg_version}}"
patches_dir="${OPKG_PATCHES_DIR:-$repo_root/patches/opkg}"
packaging_rootfs="${OPKG_PACKAGING_ROOTFS:-$repo_root/packaging/opkg/rootfs}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-opkg.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
for tool in autoreconf automake autoconf libtoolize patch make; do
    command -v "$tool" >/dev/null 2>&1 || die "missing host tool: $tool"
done
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${opkg_src}/configure.ac" ] || die "opkg source not found: ${opkg_src}"
[ -d "${patches_dir}" ] || die "opkg patches directory not found: ${patches_dir}"
[ -d "${packaging_rootfs}/etc/opkg" ] || die "opkg packaging rootfs not found: ${packaging_rootfs}"

work_src="$build_dir/opkg-src"
rm -rf "$work_src" "$pkg_root"
mkdir -p "$work_src" "$pkg_root"
cp -a "$opkg_src/." "$work_src/"
rm -rf "$work_src/.git"

shopt -s nullglob
patches=("$patches_dir"/*.patch)
shopt -u nullglob
[ "${#patches[@]}" -gt 0 ] || die "no opkg patches found in ${patches_dir}"
while IFS= read -r patch_file; do
    echo "Applying $(basename "$patch_file")"
    patch -d "$work_src" -p1 --batch < "$patch_file"
done < <(printf '%s\n' "${patches[@]}" | LC_ALL=C sort)

grep -q 'HAVE_USIGN' "$work_src/configure.ac" || die "usign patch was not applied"
grep -q 'opkg_find_cmd' "$work_src/libopkg/opkg_cmd.c" || die "find patch was not applied"

host="${CROSS_HOST:-$("${cross_compile}gcc" -dumpmachine)}"
[ -n "$host" ] || die "cannot determine target triplet"
build_triplet="$(gcc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)"
cflags="-O2 --sysroot=${sysroot} -march=armv7-a -mfloat-abi=soft -ffile-prefix-map=${work_src}=opkg"
ldflags="--sysroot=${sysroot}"

(
    cd "$work_src"
    mkdir -p conf
    autoreconf -fi
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    STRIP="${cross_compile}strip" \
    CFLAGS="$cflags" \
    LDFLAGS="$ldflags" \
    ./configure \
        --host="$host" \
        --build="$build_triplet" \
        --prefix=/usr \
        --disable-curl \
        --disable-gpg \
        --disable-openssl \
        --disable-pathfinder \
        --enable-sha256 \
        --enable-usign \
        --disable-md5 \
        --with-opkgetcdir=/etc \
        --with-opkglockfile=/var/lock/opkg.lock

    make -C libbb -j"$jobs" HOST_CPU=armel
    make -C libopkg -j"$jobs" HOST_CPU=armel
    make -C src -j"$jobs" HOST_CPU=armel
    [ -f src/opkg-cl ] || die "opkg-cl binary was not built"
)

mkdir -p "$pkg_root/bin"
install -m 0755 "$work_src/src/opkg-cl" "$pkg_root/bin/opkg"
"${cross_compile}strip" --strip-unneeded "$pkg_root/bin/opkg"

cp -a "$packaging_rootfs/." "$pkg_root/"
mkdir -p "$pkg_root/etc/opkg/keys"
chmod 0755 "$pkg_root/usr/sbin/opkg-key" "$pkg_root/etc/uci-defaults/20_migrate-feeds"

[ -x "$pkg_root/bin/opkg" ] || die "opkg was not installed to /bin/opkg"
[ -x "$pkg_root/usr/sbin/opkg-key" ] || die "opkg-key was not staged"
[ -f "$pkg_root/etc/opkg.conf" ] || die "opkg.conf was not staged"

echo "opkg stage created at $pkg_root"
