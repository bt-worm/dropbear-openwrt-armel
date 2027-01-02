#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/lxc-rootfs}"
lxc_version="${LXC_VERSION:-6.0.6}"
lxc_src="${LXC_SRC:-$repo_root/src/lxc-${lxc_version}}"
libcap_version="${LIBCAP_VERSION:-2.43}"
libcap_src="${LIBCAP_SRC:-$repo_root/src/libcap-${libcap_version}}"
dbus_version="${DBUS_VERSION:-1.12.26}"
dbus_src="${DBUS_SRC:-$repo_root/src/dbus-${dbus_version}}"
expat_version="${EXPAT_VERSION:-2.2.10}"
expat_src="${EXPAT_SRC:-$repo_root/src/expat-${expat_version}}"
openssl_version="${OPENSSL_VERSION:-1.1.1k}"
openssl_src="${OPENSSL_SRC:-$repo_root/src/openssl-${openssl_version}}"
seccomp_version="${LIBSECCOMP_VERSION:-2.5.5}"
seccomp_src="${LIBSECCOMP_SRC:-$repo_root/src/libseccomp-${seccomp_version}}"
prefix="${PREFIX:-/opt/upt/apps/lxc}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-lxc.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
for tool in meson ninja pkg-config patchelf make perl tar gzip bzip2 xz; do
    command -v "$tool" >/dev/null 2>&1 || die "missing host tool: $tool"
done
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${lxc_src}/meson.build" ] || die "LXC source not found: ${lxc_src}"
[ -f "${libcap_src}/libcap/Makefile" ] || die "libcap source not found: ${libcap_src}"
[ -f "${dbus_src}/configure" ] || die "dbus source not found: ${dbus_src}"
[ -f "${expat_src}/configure" ] || die "expat source not found: ${expat_src}"
[ -f "${openssl_src}/Configure" ] || die "OpenSSL source not found: ${openssl_src}"
[ -f "${seccomp_src}/configure" ] || die "libseccomp source not found: ${seccomp_src}"

work="$build_dir/lxc-work"
deps_stage="$work/deps"
lxc_build="$build_dir/lxc-build"
destdir="$work/destdir"
cross_file="$work/lxc-cross.ini"
pkg_config_wrapper="$work/pkg-config-lxc-deps"

rm -rf "$work" "$lxc_build" "$pkg_root"
mkdir -p "$work" "$deps_stage"
pkg_config_bin="$(command -v pkg-config)"
host="$("${cross_compile}gcc" -dumpmachine)"
build_triplet="$(gcc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)"
cflags_common="-O2 --sysroot=${sysroot} -march=armv7-a -mfloat-abi=soft"
ldflags_common="--sysroot=${sysroot}"

copy_src() {
    local src="$1" dst="$2"
    cp -a "$src" "$dst"
    rm -rf "$dst/.git"
}

# Build-time only: libcap 2.43 headers/static/shared link stubs.
echo "=== Building libcap ${libcap_version} staging dependency ==="
copy_src "$libcap_src" "$work/libcap"
(
    cd "$work/libcap"
    make -C libcap -j"$jobs" \
        CC="${cross_compile}gcc" \
        AR="${cross_compile}ar" \
        RANLIB="${cross_compile}ranlib" \
        BUILD_CC="$(command -v gcc)" \
        CFLAGS="${cflags_common} -ffile-prefix-map=${work}/libcap=libcap" \
        LDFLAGS="$ldflags_common" \
        prefix=/usr lib=lib PAM_CAP=no GOLANG=no \
        all
    make -C libcap \
        CC="${cross_compile}gcc" \
        AR="${cross_compile}ar" \
        RANLIB="${cross_compile}ranlib" \
        BUILD_CC="$(command -v gcc)" \
        prefix=/usr lib=lib PAM_CAP=no GOLANG=no \
        DESTDIR="$deps_stage" \
        install
)
[ -f "$deps_stage/usr/include/sys/capability.h" ] || die "libcap headers were not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/libcap.pc" ] || die "libcap.pc was not staged"

# Build-time only: expat 2.2.10 is required by dbus configure/link.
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
        --disable-static \
        --without-docbook \
        --without-xmlwf \
        --without-examples \
        --without-tests
    make -j"$jobs"
    make install DESTDIR="$deps_stage"
)
[ -f "$deps_stage/usr/include/expat.h" ] || die "expat headers were not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/expat.pc" ] || die "expat.pc was not staged"

# Build-time only: dbus 1.12.26 libdbus/header link stubs, matching target runtime.
echo "=== Building dbus ${dbus_version} staging dependency ==="
copy_src "$dbus_src" "$work/dbus"
(
    cd "$work/dbus"
    export PKG_CONFIG_SYSROOT_DIR="$deps_stage"
    export PKG_CONFIG_LIBDIR="$deps_stage/usr/lib/pkgconfig:$deps_stage/usr/share/pkgconfig"
    export PKG_CONFIG_PATH=""
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    STRIP="${cross_compile}strip" \
    CFLAGS="${cflags_common} -ffile-prefix-map=${work}/dbus=dbus" \
    LDFLAGS="$ldflags_common" \
    ./configure \
        --host="$host" \
        --build="$build_triplet" \
        --prefix=/usr \
        --libdir=/usr/lib \
        --includedir=/usr/include \
        --sysconfdir=/etc \
        --localstatedir=/var \
        --disable-static \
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
    make -C dbus install DESTDIR="$deps_stage"
    if [ ! -f "$deps_stage/usr/lib/pkgconfig/dbus-1.pc" ]; then
        pc_file=""
        for candidate in dbus/dbus-1.pc dbus-1.pc; do
            if [ -f "$candidate" ]; then
                pc_file="$candidate"
                break
            fi
        done
        [ -n "$pc_file" ] || die "dbus-1.pc was not generated"
        mkdir -p "$deps_stage/usr/lib/pkgconfig"
        install -m 0644 "$pc_file" "$deps_stage/usr/lib/pkgconfig/dbus-1.pc"
    fi
)
[ -f "$deps_stage/usr/include/dbus-1.0/dbus/dbus.h" ] || die "dbus headers were not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/dbus-1.pc" ] || die "dbus-1.pc was not staged"

# Build-time only: OpenSSL 1.1.1k headers/libssl/libcrypto link stubs, matching target runtime.
echo "=== Building OpenSSL ${openssl_version} staging dependency ==="
copy_src "$openssl_src" "$work/openssl"
(
    cd "$work/openssl"
    unset CROSS_COMPILE
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    CFLAGS="${cflags_common} -ffile-prefix-map=${work}/openssl=openssl" \
    LDFLAGS="$ldflags_common" \
    ./Configure \
        linux-generic32 \
        shared \
        --prefix=/usr \
        --libdir=lib \
        --openssldir=/etc/ssl
    make -j"$jobs" build_libs
    make install_dev DESTDIR="$deps_stage"
)
[ -f "$deps_stage/usr/include/openssl/evp.h" ] || die "OpenSSL headers were not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/openssl.pc" ] || die "openssl.pc was not staged"

# Build libseccomp 2.5.5 and bundle its runtime library with LXC, because the
# target system does not provide libseccomp. Only include/ and src/ are built;
# tools, tests, and documentation are not needed.
echo "=== Building libseccomp ${seccomp_version} staging dependency ==="
copy_src "$seccomp_src" "$work/libseccomp"
(
    cd "$work/libseccomp"
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    STRIP="${cross_compile}strip" \
    CFLAGS="${cflags_common} -ffile-prefix-map=${work}/libseccomp=libseccomp" \
    LDFLAGS="$ldflags_common" \
    ./configure \
        --host="$host" \
        --build="$build_triplet" \
        --prefix=/usr \
        --libdir=/usr/lib \
        --includedir=/usr/include \
        --enable-shared \
        --disable-static \
        --disable-python
    make -C include -j"$jobs"
    make -C src -j"$jobs"
    make -C include install DESTDIR="$deps_stage"
    make -C src install DESTDIR="$deps_stage"
    install -d "$deps_stage/usr/lib/pkgconfig"
    install -m 0644 libseccomp.pc "$deps_stage/usr/lib/pkgconfig/libseccomp.pc"
)
[ -f "$deps_stage/usr/include/seccomp.h" ] || die "libseccomp headers were not staged"
[ -f "$deps_stage/usr/lib/pkgconfig/libseccomp.pc" ] || die "libseccomp.pc was not staged"
libseccomp_real="$(find "$deps_stage/usr/lib" -maxdepth 1 -type f -name 'libseccomp.so.2.*' -print -quit)"
[ -n "$libseccomp_real" ] || die "libseccomp shared library was not staged"

cat > "$pkg_config_wrapper" <<EOF
#!/bin/sh
export PKG_CONFIG_SYSROOT_DIR="$deps_stage"
export PKG_CONFIG_LIBDIR="$deps_stage/usr/lib/pkgconfig:$deps_stage/usr/share/pkgconfig"
export PKG_CONFIG_PATH=""
case " \$* " in
    *" --libs"*|*" --ldflags"*)
        "$pkg_config_bin" "\$@" | sed -E 's/(^| )-L[^ ]+//g; s/  +/ /g; s/^ //; s/ \$//'
        ;;
    *)
        exec "$pkg_config_bin" "\$@"
        ;;
esac
EOF
chmod 0755 "$pkg_config_wrapper"

echo "=== Building LXC ${lxc_version} ==="
copy_src "$lxc_src" "$work/lxc"

cpp_line=""
if [ -x "${cross_compile}g++" ]; then
    cpp_line="cpp = '${cross_compile}g++'"
fi

cat > "$cross_file" <<EOF
[binaries]
c = '${cross_compile}gcc'
${cpp_line}
ar = '${cross_compile}ar'
strip = '${cross_compile}strip'
pkgconfig = '$pkg_config_wrapper'

[host_machine]
system = 'linux'
cpu_family = 'arm'
cpu = 'armv7'
endian = 'little'

[built-in options]
c_args = ['--sysroot=${sysroot}', '-march=armv7-a', '-mfloat-abi=soft', '-ffile-prefix-map=${work}/lxc=lxc', '-I${deps_stage}/usr/include']
c_link_args = ['--sysroot=${sysroot}', '-L${deps_stage}/usr/lib', '-Wl,-rpath,\$ORIGIN:\$ORIGIN/../lib:\$ORIGIN/../../lib', '-Wl,--enable-new-dtags', '-Wl,-rpath-link=${deps_stage}/usr/lib:${sysroot}/lib:${sysroot}/usr/lib', '-Wl,--as-needed']
EOF

meson setup "$lxc_build" "$work/lxc" \
    --cross-file "$cross_file" \
    --prefix="$prefix" \
    --bindir=bin \
    --sbindir=sbin \
    --libdir=lib \
    --libexecdir=libexec \
    --datadir=share \
    --sysconfdir=etc \
    --localstatedir="$prefix/var" \
    --includedir=include \
    --mandir=share/man \
    --buildtype=release \
    -Db_lto=false \
    -Dtools=true \
    -Dtools-multicall=true \
    -Dcommands=true \
    -Dcapabilities=true \
    -Dseccomp=true \
    -Dselinux=false \
    -Dapparmor=false \
    -Dpam-cgroup=false \
    -Ddbus=true \
    -Dopenssl=true \
    -Dman=false \
    -Dapi-docs=false \
    -Dexamples=false \
    -Dtests=false \
    -Dspecfile=false \
    -Dinstall-init-files=false \
    -Dcoverity-build=false \
    -Doss-fuzz=false \
    -Dio-uring-event-loop=false \
    -Dinstall-state-dirs=true

ninja -C "$lxc_build" -j"$jobs"
DESTDIR="$destdir" meson install -C "$lxc_build"

installed="$destdir$prefix"
[ -d "$installed" ] || die "LXC install directory not found: $installed"
mkdir -p "$pkg_root"
cp -a "$installed/." "$pkg_root/"

# Keep only runtime files under bin/sbin/lib/libexec/etc/share/var.
rm -rf "$pkg_root/include" "$pkg_root/lib/pkgconfig" \
    "$pkg_root/share/man" "$pkg_root/share/doc" "$pkg_root/share/info"
find "$pkg_root" -type f -name '*.a' -delete
rm -f "$pkg_root/lib/liblxc.so"

# Bundle only the runtime libseccomp shared library and its SONAME symlink.
libseccomp_base="$(basename "$libseccomp_real")"
cp -a "$libseccomp_real" "$pkg_root/lib/$libseccomp_base"
ln -sf "$libseccomp_base" "$pkg_root/lib/libseccomp.so.2"
patchelf --set-rpath '$ORIGIN:$ORIGIN/../lib:$ORIGIN/../../lib' \
    "$pkg_root/lib/$libseccomp_base"

# Strip ELF files while preserving scripts and setuid helper mode.
while IFS= read -r -d '' file; do
    magic="$(od -An -tx1 -N4 "$file" | tr -d ' \n')"
    [ "$magic" = "7f454c46" ] || continue
    "${cross_compile}strip" --strip-unneeded "$file"
done < <(find "$pkg_root" -type f -print0)

if [ -f "$pkg_root/libexec/lxc/lxc-user-nic" ]; then
    chmod 4755 "$pkg_root/libexec/lxc/lxc-user-nic"
fi

mkdir -p "$pkg_root/var/lib/lxc" "$pkg_root/var/cache/lxc" "$pkg_root/var/log/lxc"

[ -x "$pkg_root/bin/lxc" ] || die "multicall lxc binary was not installed"
[ -x "$pkg_root/bin/lxc-start" ] || die "lxc-start was not installed"
[ -f "$pkg_root/lib/liblxc.so.1" ] || [ -L "$pkg_root/lib/liblxc.so.1" ] ||
    die "liblxc.so.1 was not installed"

echo "LXC stage created at $pkg_root"
