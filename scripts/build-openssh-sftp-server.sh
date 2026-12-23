#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/openssh-sftp-server-rootfs}"
openssh_src="${OPENSSH_SRC:-$repo_root/src/openssh-10.6p2}"
openssh_version="${OPENSSH_VERSION:-10.6p2}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
cross_host="${CROSS_HOST:-arm-buildroot-linux-gnueabi}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-openssh-sftp-server.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${openssh_src}/configure" ] ||
    die "OpenSSH configure not found; use the official release tarball: ${openssh_src}"
[ -f "${openssh_src}/sftp-server.c" ] || die "OpenSSH sftp-server source not found: ${openssh_src}"
[ -f "${openssh_src}/sftp-server-main.c" ] || die "OpenSSH sftp-server-main.c not found"

work_src="$build_dir/openssh-src"
rm -rf "$work_src" "$pkg_root"
mkdir -p "$work_src" "$pkg_root"
cp -a "$openssh_src/." "$work_src/"

(
    cd "$work_src"
    export CC="${cross_compile}gcc"
    export AR="${cross_compile}ar"
    export RANLIB="${cross_compile}ranlib"
    export STRIP="${cross_compile}strip"
    export CFLAGS="-O2 --sysroot=$sysroot -ffile-prefix-map=$work_src=openssh -march=armv7-a -mfloat-abi=soft"
    export LDFLAGS="--sysroot=$sysroot"

    # Only sftp-server is needed. The SSH transport and compression are
    # provided by Dropbear; sftp-server uses neither OpenSSL nor zlib.
    ./configure \
        --host="$cross_host" \
        --prefix=/usr \
        --sysconfdir=/etc/ssh \
        --without-openssl \
        --without-zlib \
        --without-pam \
        --without-kerberos5 \
        --disable-lastlog \
        --disable-utmp \
        --disable-utmpx \
        --disable-wtmp \
        --disable-wtmpx \
        --disable-etc-default-login \
        --with-privsep-user=sshd \
        --with-privsep-path=/var/empty \
        --disable-strip

    make -j"$jobs" sftp-server
    [ -f sftp-server ] || die "sftp-server was not built"
    "${cross_compile}strip" --strip-unneeded sftp-server
)

install -d "$pkg_root/usr/lib" "$pkg_root/usr/libexec"
install -m 0755 "$work_src/sftp-server" "$pkg_root/usr/lib/sftp-server"
ln -s ../lib/sftp-server "$pkg_root/usr/libexec/sftp-server"

# Keep the staged tree free of runtime libraries.
if find "$pkg_root" \( -name 'libz.so*' -o -name 'libc.so*' -o -name 'libm.so*' \
    -o -name 'libpthread.so*' -o -name 'librt.so*' -o -name 'libdl.so*' \
    -o -name 'libutil.so*' -o -name 'libresolv.so*' -o -name 'libcrypto.so*' \
    -o -name 'libssl.so*' -o -name 'libpam.so*' -o -name 'ld-linux*' \) -print -quit | grep -q .; then
    die "runtime library unexpectedly present in staged package"
fi

echo "openssh-sftp-server stage created at $pkg_root"
