#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/dbus-helper-rootfs}"
dbus_version="${DBUS_VERSION:-1.12.26}"
dbus_src="${DBUS_SRC:-$repo_root/src/dbus-${dbus_version}}"
expat_version="${EXPAT_VERSION:-2.2.10}"
expat_src="${EXPAT_SRC:-$repo_root/src/expat-${expat_version}}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-dbus-helper.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
for tool in make perl tar gzip bzip2 xz; do
    command -v "$tool" >/dev/null 2>&1 || die "missing host tool: $tool"
done
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${dbus_src}/configure" ] || die "dbus source not found: ${dbus_src}"
[ -f "${expat_src}/configure" ] || die "expat source not found: ${expat_src}"

work="$build_dir/dbus-helper-work"
deps_stage="$work/deps"
dbus_build="$work/dbus"
rm -rf "$work" "$pkg_root"
mkdir -p "$work" "$deps_stage" "$pkg_root"

host="$("${cross_compile}gcc" -dumpmachine)"
build_triplet="$(gcc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)"
cflags_common="-O2 --sysroot=${sysroot} -march=armv7-a -mfloat-abi=soft"
ldflags_common="--sysroot=${sysroot}"

copy_src() {
    local src="$1" dst="$2"
    cp -a "$src" "$dst"
    rm -rf "$dst/.git"
}

# Build-time only: expat is required by dbus configure/link. Link it
# statically into the helper so the target needs no libexpat dependency.
echo "=== Building expat ${expat_version} staging dependency ==="
copy_src "$expat_src" "$work/expat"
(
    cd "$work/expat"
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    STRIP="${cross_compile}strip" \
    CFLAGS="${cflags_common} -ffile-prefix-map=${work}/expat=expat" \
    LDFLAGS="$ldflags_common" \
    ./configure \
        --host="$host" \
        --build="$build_triplet" \
        --prefix=/usr \
        --libdir=/usr/lib \
        --includedir=/usr/include \
        --disable-shared \
        --enable-static \
        --without-docbook \
        --without-xmlwf \
        --without-examples \
        --without-tests
    make -j"$jobs"
    make install DESTDIR="$deps_stage"
)
[ -f "$deps_stage/usr/include/expat.h" ] || die "expat headers were not staged"
[ -f "$deps_stage/usr/lib/libexpat.a" ] || die "static libexpat was not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/expat.pc" ] || die "expat.pc was not staged"

# Official dbus-daemon-launch-helper from D-Bus 1.12.26. The helper
# compiles in the same system config path as the TY4 dbus-daemon:
# /etc/dbus-1/system.conf. libdbus and expat are linked statically so
# the helper only depends on the target glibc runtime.
echo "=== Building dbus-daemon-launch-helper ${dbus_version} ==="
copy_src "$dbus_src" "$work/dbus"
(
    cd "$dbus_build"
    export PKG_CONFIG_SYSROOT_DIR="$deps_stage"
    export PKG_CONFIG_LIBDIR="$deps_stage/usr/lib/pkgconfig:$deps_stage/usr/share/pkgconfig"
    export PKG_CONFIG_PATH=""
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    STRIP="${cross_compile}strip" \
    CFLAGS="${cflags_common} -ffile-prefix-map=${work}/dbus=dbus" \
    LDFLAGS="$ldflags_common" \
    EXPAT_CFLAGS="-I${deps_stage}/usr/include" \
    EXPAT_LIBS="-L${deps_stage}/usr/lib -lexpat" \
    ./configure \
        --host="$host" \
        --build="$build_triplet" \
        --prefix=/usr \
        --exec-prefix=/usr \
        --libdir=/usr/lib \
        --includedir=/usr/include \
        --sysconfdir=/etc \
        --localstatedir=/var \
        --datadir=/etc \
        --libexecdir=/opt/upt/apps/bin \
        --disable-shared \
        --enable-static \
        --disable-selinux \
        --disable-apparmor \
        --disable-libaudit \
        --disable-systemd \
        --disable-tests \
        --disable-installed-tests \
        --disable-modular-tests \
        --disable-embedded-tests \
        --disable-xml-docs \
        --disable-doxygen-docs \
        --disable-ducktype-docs \
        --disable-user-session \
        --disable-x11-autolaunch \
        --disable-stats \
        --disable-console-owner-file \
        --disable-Werror \
        --without-x
    make -C dbus -j"$jobs"
    make -C bus -j"$jobs" dbus-daemon-launch-helper
)
[ -f "$dbus_build/bus/dbus-daemon-launch-helper" ] ||
    die "dbus-daemon-launch-helper was not built"
install -m 4755 "$dbus_build/bus/dbus-daemon-launch-helper" \
    "$pkg_root/dbus-daemon-launch-helper"
"${cross_compile}strip" --strip-unneeded "$pkg_root/dbus-daemon-launch-helper"
chmod 4755 "$pkg_root/dbus-daemon-launch-helper"
echo "Staged $pkg_root/dbus-daemon-launch-helper"
