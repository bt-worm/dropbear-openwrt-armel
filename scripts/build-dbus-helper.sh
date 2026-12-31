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
link_mode="${DBUS_HELPER_LINK_MODE:-static}"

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
case "$link_mode" in
    static)
        expat_link_opts=(--disable-shared --enable-static)
        dbus_link_opts=(--disable-shared --enable-static)
        ;;
    dynamic)
        expat_link_opts=(--enable-shared --disable-static)
        dbus_link_opts=(--enable-shared --disable-static)
        ;;
    *)
        die "unsupported DBUS_HELPER_LINK_MODE: $link_mode"
        ;;
esac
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

# expat is required by dbus configure/link. In static mode it is linked
# into the helper; in dynamic mode it is a shared dependency resolved from
# the target's /lib/libexpat.so.1 at runtime.
echo "=== Building expat ${expat_version} staging dependency (${link_mode}) ==="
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
        "${expat_link_opts[@]}" \
        --without-docbook \
        --without-xmlwf \
        --without-examples \
        --without-tests
    make -j"$jobs"
    make install DESTDIR="$deps_stage"
)
[ -f "$deps_stage/usr/include/expat.h" ] || die "expat headers were not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/expat.pc" ] || die "expat.pc was not staged"
if [ "$link_mode" = static ]; then
    [ -f "$deps_stage/usr/lib/libexpat.a" ] || die "static libexpat was not staged"
else
    find "$deps_stage/usr/lib" -maxdepth 1 -name 'libexpat.so*' -print -quit |
        grep -q . || die "shared libexpat was not staged"
fi

# Official dbus-daemon-launch-helper from D-Bus 1.12.26. The helper
# compiles in the same system config path as the TY4 dbus-daemon:
# /etc/dbus-1/system.conf. Static mode links libdbus/expat in; dynamic
# mode leaves libdbus-1.so.3 and libexpat.so.1 as runtime dependencies.
echo "=== Building dbus-daemon-launch-helper ${dbus_version} (${link_mode}) ==="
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
        "${dbus_link_opts[@]}" \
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
if [ "$link_mode" = dynamic ]; then
    # Link the final executable directly with the cross compiler against the
    # freshly built shared libraries. gcc does not add an RPATH by itself, and
    # -rpath-link only helps the linker resolve indirect dependencies at link
    # time, so the result contains no build/staging paths.
    helper_objects=()
    for name in activation-helper-bin config-loader-expat \
        config-parser-common config-parser-trivial desktop-file utils \
        activation-helper; do
        obj=""
        for candidate in "$dbus_build/bus/.libs/${name}.o" \
            "$dbus_build/bus/${name}.o"; do
            if [ -f "$candidate" ]; then
                obj="$candidate"
                break
            fi
        done
        [ -n "$obj" ] || die "missing helper object: ${name}.o"
        helper_objects+=("$obj")
    done
    internal_lib="$(find "$dbus_build/dbus" -name 'libdbus-internal.a' -print -quit)"
    [ -n "$internal_lib" ] || die "libdbus-internal.a was not built"
    "${cross_compile}gcc" $cflags_common $ldflags_common \
        -o "$pkg_root/dbus-daemon-launch-helper" \
        "${helper_objects[@]}" "$internal_lib" \
        -L"$dbus_build/dbus/.libs" -ldbus-1 \
        -L"$deps_stage/usr/lib" -lexpat \
        -Wl,-rpath-link,"$dbus_build/dbus/.libs" \
        -Wl,-rpath-link,"$deps_stage/usr/lib" \
        -lpthread
else
    built_helper="$dbus_build/bus/dbus-daemon-launch-helper"
    if [ -f "$dbus_build/bus/.libs/dbus-daemon-launch-helper" ]; then
        built_helper="$dbus_build/bus/.libs/dbus-daemon-launch-helper"
    fi
    [ -f "$built_helper" ] ||
        die "dbus-daemon-launch-helper was not built"
    install -m 4755 "$built_helper" \
        "$pkg_root/dbus-daemon-launch-helper"
fi
"${cross_compile}strip" --strip-unneeded "$pkg_root/dbus-daemon-launch-helper"
chmod 4755 "$pkg_root/dbus-daemon-launch-helper"
echo "Staged $pkg_root/dbus-daemon-launch-helper"
