#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/busybox-rootfs}"
busybox_version="${BUSYBOX_VERSION:-1.38.0}"
busybox_src="${BUSYBOX_SRC:-$repo_root/src/busybox-${busybox_version}}"
patches_dir="${BUSYBOX_PATCHES_DIR:-$repo_root/patches/busybox}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-busybox.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${busybox_src}/Makefile" ] || die "BusyBox source not found: ${busybox_src}"
[ -d "${patches_dir}" ] || die "BusyBox patches directory not found: ${patches_dir}"
[ -f "${repo_root}/ci/busybox.config" ] || die "BusyBox config not found: ci/busybox.config"

work_src="$build_dir/busybox-src"
rm -rf "$work_src" "$pkg_root"
mkdir -p "$work_src" "$pkg_root"
cp -a "$busybox_src/." "$work_src/"
rm -rf "$work_src/.git"

shopt -s nullglob
patches=("$patches_dir"/*.patch)
shopt -u nullglob
[ "${#patches[@]}" -gt 0 ] || die "no BusyBox patches found in ${patches_dir}"
while IFS= read -r patch_file; do
    echo "Applying $(basename "$patch_file")"
    patch -d "$work_src" -p1 --batch < "$patch_file"
done < <(printf '%s\n' "${patches[@]}" | LC_ALL=C sort)
[ -f "$work_src/networking/netmsg.c" ] || die "netmsg patch was not applied"
[ -f "$work_src/miscutils/lock.c" ] || die "lock patch was not applied"

cp "$repo_root/ci/busybox.config" "$work_src/.config"

cflags="-O2 --sysroot=${sysroot} -march=armv7-a -mfloat-abi=soft -ffile-prefix-map=${work_src}=busybox"
ldflags="--sysroot=${sysroot}"

(
    cd "$work_src"
    # The pinned config is complete; normalize without interactive prompts.
    make oldconfig ARCH=arm CROSS_COMPILE="$cross_compile" </dev/null >/dev/null

    make -j"$jobs" \
        ARCH=arm \
        CROSS_COMPILE="$cross_compile" \
        CC="${cross_compile}gcc" \
        AR="${cross_compile}ar" \
        RANLIB="${cross_compile}ranlib" \
        STRIP="${cross_compile}strip" \
        CONFIG_SYSROOT="$sysroot" \
        CONFIG_EXTRA_CFLAGS="$cflags" \
        CONFIG_EXTRA_LDFLAGS="$ldflags"
    [ -f busybox ] || die "BusyBox binary was not built"
    "${cross_compile}strip" --strip-unneeded busybox

    make \
        ARCH=arm \
        CROSS_COMPILE="$cross_compile" \
        CC="${cross_compile}gcc" \
        AR="${cross_compile}ar" \
        RANLIB="${cross_compile}ranlib" \
        STRIP="${cross_compile}strip" \
        CONFIG_PREFIX="$pkg_root" \
        install
)

[ -f "$pkg_root/bin/busybox" ] || die "BusyBox was not installed to /bin/busybox"

echo "BusyBox stage created at $pkg_root"
