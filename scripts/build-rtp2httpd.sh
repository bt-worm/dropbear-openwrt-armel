#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/rtp2httpd-rootfs}"
rtp2httpd_src="${RTP2HTTPD_SRC:-$repo_root/src/rtp2httpd}"
rtp2httpd_version="${RTP2HTTPD_VERSION:-3.18.0}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-rtp2httpd.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
command -v cmake >/dev/null 2>&1 || die "cmake is required"
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${rtp2httpd_src}/CMakeLists.txt" ] || die "rtp2httpd source not found: ${rtp2httpd_src}"
[ -f "${rtp2httpd_src}/src/embedded_web.h" ] ||
    die "rtp2httpd source has no committed embedded web header"
[ -f "${rtp2httpd_src}/rtp2httpd.conf" ] || die "rtp2httpd default config not found"
[ -f "${rtp2httpd_src}/openwrt-support/rtp2httpd/files/rtp2httpd.init" ] ||
    die "upstream OpenWrt init script not found"
[ -f "${rtp2httpd_src}/openwrt-support/rtp2httpd/files/rtp2httpd.conf" ] ||
    die "upstream OpenWrt UCI config not found"

cmake_build="$build_dir/rtp2httpd-build"
rm -rf "$cmake_build" "$pkg_root"
mkdir -p "$cmake_build" "$pkg_root"

# Use the upstream committed embedded_web.h (web player enabled). Building the
# web UI is not required in CI, so no Node/pnpm dependency is needed.
export RELEASE_VERSION="$rtp2httpd_version"
cmake -S "$rtp2httpd_src" -B "$cmake_build" \
    -DCMAKE_SYSTEM_NAME=Linux \
    -DCMAKE_SYSTEM_PROCESSOR=arm \
    -DCMAKE_C_COMPILER="${cross_compile}gcc" \
    -DCMAKE_AR="${cross_compile}ar" \
    -DCMAKE_RANLIB="${cross_compile}ranlib" \
    -DCMAKE_STRIP="${cross_compile}strip" \
    -DCMAKE_SYSROOT="$sysroot" \
    -DCMAKE_FIND_ROOT_PATH="$sysroot" \
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_INSTALL_SYSCONFDIR=/etc \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="-march=armv7-a -mfloat-abi=soft" \
    -DENABLE_WEB_PLAYER=ON \
    -DENABLE_AGGRESSIVE_OPT=OFF

cmake --build "$cmake_build" -j"$jobs"
[ -f "$cmake_build/rtp2httpd" ] || die "rtp2httpd was not built"
"${cross_compile}strip" --strip-unneeded "$cmake_build/rtp2httpd"

DESTDIR="$pkg_root" cmake --install "$cmake_build"

[ -f "$pkg_root/usr/bin/rtp2httpd" ] || die "rtp2httpd was not installed to /usr/bin"
[ -f "$pkg_root/etc/rtp2httpd.conf" ] || die "default /etc/rtp2httpd.conf was not installed"

install -d "$pkg_root/etc/init.d" "$pkg_root/etc/config" "$pkg_root/lib/upgrade/keep.d"
install -m 0755 "$rtp2httpd_src/openwrt-support/rtp2httpd/files/rtp2httpd.init" \
    "$pkg_root/etc/init.d/rtp2httpd"
install -m 0644 "$rtp2httpd_src/openwrt-support/rtp2httpd/files/rtp2httpd.conf" \
    "$pkg_root/etc/config/rtp2httpd"
install -m 0644 "$repo_root/packaging/rtp2httpd/keep.d" \
    "$pkg_root/lib/upgrade/keep.d/rtp2httpd"

echo "rtp2httpd stage created at $pkg_root"
