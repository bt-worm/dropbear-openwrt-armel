#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/rootfs}"
dropbear_src="${DROPBEAR_SRC:-$repo_root/src/dropbear}"
zlib_src="${ZLIB_SRC:-$repo_root/src/zlib}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
cross_host="${CROSS_HOST:-arm-buildroot-linux-gnueabi}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${dropbear_src}/configure" ] || die "Dropbear source not found: ${dropbear_src}"
[ -f "${zlib_src}/configure" ] || die "zlib source not found: ${zlib_src}"

# Build zlib 1.2.13 into a private staging sysroot. The target already provides
# /usr/lib/libz.so.1 (1.2.13), so zlib is linked but never shipped in the ipk.
zlib_stage="$build_dir/zlib-root"
zlib_work="$build_dir/zlib-src"
rm -rf "$zlib_stage" "$zlib_work"
mkdir -p "$zlib_stage" "$zlib_work"
cp -a "$zlib_src/." "$zlib_work/"
rm -rf "$zlib_work/.git"

(
    cd "$zlib_work"
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    CFLAGS="-O2 -fPIC -march=armv7-a -mfloat-abi=soft" \
    ./configure --prefix=/usr --shared
    make -j"$jobs"
    make DESTDIR="$zlib_stage" install
)

[ -f "$zlib_stage/usr/include/zlib.h" ] || die "zlib headers were not staged"
[ -e "$zlib_stage/usr/lib/libz.so.1" ] || die "libz.so.1 was not staged"

# Build Dropbear in a copy of the checkout. Dropbear's build system is happier
# in-tree, and this keeps the pinned upstream checkout untouched.
db_work="$build_dir/dropbear-src"
rm -rf "$db_work"
mkdir -p "$db_work"
cp -a "$dropbear_src/." "$db_work/"
rm -rf "$db_work/.git"

(
    cd "$db_work"
    export CC="${cross_compile}gcc"
    export AR="${cross_compile}ar"
    export RANLIB="${cross_compile}ranlib"
    export STRIP="${cross_compile}strip"
    export CFLAGS="-O2 -march=armv7-a -mfloat-abi=soft"
    export CPPFLAGS="-I${zlib_stage}/usr/include"
    export LDFLAGS="-L${zlib_stage}/usr/lib"

    ./configure \
        --host="$cross_host" \
        --prefix=/usr \
        --disable-pam \
        --disable-openpty \
        --enable-bundled-libtom \
        --enable-syslog \
        --disable-lastlog \
        --disable-utmp \
        --disable-utmpx \
        --disable-wtmp \
        --disable-wtmpx \
        --disable-loginfunc \
        --disable-pututline \
        --disable-pututxline

    make -j"$jobs" MULTI=1 PROGRAMS="dropbear dbclient dropbearkey"
    [ -f dropbearmulti ] || die "dropbearmulti was not built"
    "$STRIP" --strip-unneeded dropbearmulti
)

# Install the multicall binary at the standard OpenWrt path. The helpers are
# symlinks to ../sbin/dropbear, matching the standard OpenWrt package layout.
rm -rf "$pkg_root"
install -d "$pkg_root/usr/sbin" "$pkg_root/usr/bin"
install -d "$pkg_root/etc/init.d" "$pkg_root/etc/config"
install -d "$pkg_root/lib/upgrade/keep.d"
install -d -m 0700 "$pkg_root/etc/dropbear"

install -m 0755 "$db_work/dropbearmulti" "$pkg_root/usr/sbin/dropbear"
ln -s ../sbin/dropbear "$pkg_root/usr/bin/dbclient"
ln -s ../sbin/dropbear "$pkg_root/usr/bin/dropbearkey"

install -m 0755 "$repo_root/packaging/dropbear.init" "$pkg_root/etc/init.d/dropbear"
install -m 0644 "$repo_root/packaging/dropbear.config" "$pkg_root/etc/config/dropbear"
install -m 0644 "$repo_root/packaging/keep.d" "$pkg_root/lib/upgrade/keep.d/dropbear"
chmod 0700 "$pkg_root/etc/dropbear"

echo "Dropbear stage created at $pkg_root"
