#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/ext4fs-rootfs}"
prefix="${PREFIX:-/opt/upt/apps/ext4fs}"
e2fsprogs_version="${E2FSPROGS_VERSION:-1.47.4}"
e2fsprogs_src="${E2FSPROGS_SRC:-$repo_root/src/e2fsprogs-${e2fsprogs_version}}"
libfuse_version="${LIBFUSE_VERSION:-3.18.3}"
libfuse_src="${LIBFUSE_SRC:-$repo_root/src/fuse-${libfuse_version}}"
cross_compile="${CROSS_COMPILE:?CROSS_COMPILE must point to the cross-toolchain prefix}"
sysroot="${SYSROOT:?SYSROOT must point to the target sysroot}"
jobs="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

die() {
    echo "build-ext4fs.sh: $*" >&2
    exit 1
}

for tool in gcc ar ranlib strip; do
    [ -x "${cross_compile}${tool}" ] || die "missing cross tool: ${cross_compile}${tool}"
done
for tool in meson ninja pkg-config patchelf make perl file tar gzip bzip2 xz; do
    command -v "$tool" >/dev/null 2>&1 || die "missing host tool: $tool"
done
case "$prefix" in
    /*) ;;
    *) die "PREFIX must be an absolute path: $prefix" ;;
esac
[ -f "${sysroot}/usr/include/stdio.h" ] || die "invalid sysroot: ${sysroot}"
[ -f "${e2fsprogs_src}/configure" ] || die "e2fsprogs source not found: ${e2fsprogs_src}"
[ -f "${libfuse_src}/meson.build" ] || die "libfuse source not found: ${libfuse_src}"

work="$build_dir/ext4fs-work"
libfuse_build="$work/libfuse-build"
cross_file="$work/libfuse-cross.ini"
staged_prefix="$pkg_root${prefix}"
rm -rf "$work" "$pkg_root"
mkdir -p "$work" "$pkg_root"

host="$("${cross_compile}gcc" -dumpmachine)"
build_triplet="$(gcc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)"
cflags_common="-O2 --sysroot=${sysroot} -march=armv7-a -mfloat-abi=soft"
ldflags_common="--sysroot=${sysroot}"
pkg_config_bin="$(command -v pkg-config)"

copy_src() {
    local src="$1" dst="$2"
    cp -a "$src" "$dst"
    rm -rf "$dst/.git"
}

# Dynamic libfuse3 is required by e2fsprogs fuse2fs. Install it into the
# final staging tree so e2fsprogs configure/link can use the same headers and
# pkg-config metadata that will also be present at the final prefix.
echo "=== Building libfuse ${libfuse_version} (dynamic) ==="
copy_src "$libfuse_src" "$work/libfuse"

cat > "$cross_file" <<EOF
[binaries]
c = '${cross_compile}gcc'
ar = '${cross_compile}ar'
strip = '${cross_compile}strip'
pkgconfig = '${pkg_config_bin}'

[host_machine]
system = 'linux'
cpu_family = 'arm'
cpu = 'armv7'
endian = 'little'

[built-in options]
c_args = ['-O2', '--sysroot=${sysroot}', '-march=armv7-a', '-mfloat-abi=soft', '-ffile-prefix-map=${work}=ext4fs-work']
c_link_args = ['--sysroot=${sysroot}', '-Wl,-rpath,\$ORIGIN:\$ORIGIN/../lib', '-Wl,--enable-new-dtags']
EOF

meson setup "$libfuse_build" "$work/libfuse" \
    --cross-file "$cross_file" \
    --prefix="$prefix" \
    --bindir=bin \
    --sbindir=bin \
    --libdir=lib \
    --includedir=include \
    --datadir=share \
    --sysconfdir=etc \
    --localstatedir="$prefix/var" \
    --mandir=share/man \
    --buildtype=release \
    -Db_lto=false \
    -Ddefault_library=shared \
    -Dutils=true \
    -Dexamples=false \
    -Dtests=false \
    -Duseroot=false \
    -Ddisable-mtab=true \
    -Dinitscriptdir="$prefix/etc/init.d" \
    -Dudevrulesdir="$prefix/etc/udev/rules.d" \
    -Denable-io-uring=false
meson compile -C "$libfuse_build" -j "$jobs"
DESTDIR="$pkg_root" meson install -C "$libfuse_build"

[ -f "$staged_prefix/include/fuse3/fuse.h" ] || die "libfuse headers were not staged"
[ -f "$staged_prefix/lib/pkgconfig/fuse3.pc" ] || die "fuse3.pc was not staged"
find "$staged_prefix/lib" -maxdepth 1 -name 'libfuse3.so*' -print -quit |
    grep -q . || die "dynamic libfuse3 was not staged"

# Build e2fsprogs dynamically. Private libuuid/libblkid are enabled because
# TY4 has neither system libuuid nor system libblkid. Runtime RUNPATH is
# relative ($ORIGIN:$ORIGIN/../lib), so the whole ext4fs directory can be moved
# while preserving bin/lib/etc layout.
echo "=== Building e2fsprogs ${e2fsprogs_version} (dynamic) ==="
copy_src "$e2fsprogs_src" "$work/e2fsprogs"
(
    cd "$work/e2fsprogs"
    export PKG_CONFIG_SYSROOT_DIR="$pkg_root"
    export PKG_CONFIG_LIBDIR="$staged_prefix/lib/pkgconfig"
    export PKG_CONFIG_PATH=""
    CC="${cross_compile}gcc" \
    AR="${cross_compile}ar" \
    RANLIB="${cross_compile}ranlib" \
    STRIP="${cross_compile}strip" \
    BUILD_CC="$(command -v gcc)" \
    CFLAGS="${cflags_common} -ffile-prefix-map=${work}=ext4fs-work" \
    LDFLAGS="${ldflags_common}" \
    ./configure \
        --host="$host" \
        --build="$build_triplet" \
        --prefix="$prefix" \
        --exec-prefix="$prefix" \
        --bindir="$prefix/bin" \
        --sbindir="$prefix/bin" \
        --libdir="$prefix/lib" \
        --includedir="$prefix/include" \
        --sysconfdir="$prefix/etc" \
        --datadir="$prefix/share" \
        --localstatedir="$prefix/var" \
        --mandir="$prefix/share/man" \
        --with-root-prefix="$prefix" \
        --enable-elf-shlibs \
        --enable-libuuid \
        --enable-libblkid \
        --enable-fuse2fs \
        --enable-symlink-install \
        --enable-relative-symlinks \
        --disable-nls \
        --disable-uuidd \
        --disable-defrag \
        --disable-imager \
        --disable-fsck \
        --disable-e2initrd-helper \
        --without-libarchive \
        --with-crond-dir="$prefix/etc/cron.d" \
        --with-systemd-unit-dir="$prefix/etc/systemd/system" \
        --with-udev-rules-dir="$prefix/etc/udev/rules.d" \
        ac_cv_path_LDCONFIG=:
    # Use a relocatable RUNPATH for binaries and shared libraries. The doubled
    # dollars and single quotes survive make expansion and reach the linker
    # as literal $ORIGIN entries.
    cat >> MCONFIG <<'EOF'
LDFLAGS += '-Wl,-rpath,$$ORIGIN:$$ORIGIN/../lib' -Wl,--enable-new-dtags
LDFLAGS_SHLIB += '-Wl,-rpath,$$ORIGIN:$$ORIGIN/../lib' -Wl,--enable-new-dtags
EOF
    make -j"$jobs"
    make install DESTDIR="$pkg_root"
)

# Remove build-time-only headers, manuals, pkg-config files, static
# archives, and generated service/cron/udev metadata; keep only runtime
# binaries, shared libraries, and mke2fs/fuse configuration.
rm -rf "$staged_prefix/include" "$staged_prefix/share" \
    "$staged_prefix/lib/pkgconfig" "$staged_prefix/lib"/*.a \
    "$staged_prefix/libexec" "$staged_prefix/etc/udev" \
    "$staged_prefix/etc/init.d" "$staged_prefix/etc/cron.d" \
    "$staged_prefix/etc/systemd"
rm -f "$staged_prefix"/etc/mke2fs.conf.e2fsprogs-new

# The bundle must contain only the configured prefix under PKG_ROOT.
while IFS= read -r entry; do
    [ "$entry" = "$pkg_root/opt" ] && continue
    rm -rf "$entry"
done < <(find "$pkg_root" -mindepth 1 -maxdepth 1 -print)
find "$staged_prefix/bin" "$staged_prefix/lib" -type f -print0 |
    while IFS= read -r -d '' file; do
        if file -b "$file" | grep -q '^ELF'; then
            # Meson's own rpath handling can drop entries for targets that link
            # in-tree libraries (mount.fuse3 ended up with only $ORIGIN).
            # Normalize every packaged ELF to the relocatable layout.
            patchelf --set-rpath '$ORIGIN:$ORIGIN/../lib' "$file"
            "${cross_compile}strip" --strip-unneeded "$file"
        fi
    done

echo "Staged ext4fs bundle at $staged_prefix"
