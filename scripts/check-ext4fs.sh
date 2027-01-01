#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/ext4fs-rootfs}"
prefix="${PREFIX:-/opt/upt/apps/ext4fs}"
e2fsprogs_version="${E2FSPROGS_VERSION:-1.47.4}"
libfuse_version="${LIBFUSE_VERSION:-3.18.3}"
staged_prefix="$pkg_root${prefix}"

fail() {
    echo "check-ext4fs.sh: $*" >&2
    exit 1
}

[ -d "$staged_prefix" ] || fail "missing staged prefix: $staged_prefix"

if [ -x "${CROSS_COMPILE:-}readelf" ]; then
    readelf="${CROSS_COMPILE}readelf"
else
    readelf="$(command -v readelf || true)"
fi
[ -n "$readelf" ] && [ -x "$readelf" ] || fail "readelf is not available"

for tool in fuse2fs mke2fs e2fsck resize2fs tune2fs dumpe2fs debugfs blkid fusermount3; do
    [ -x "$staged_prefix/bin/$tool" ] || fail "missing executable: bin/$tool"
done
for link in mkfs.ext2 mkfs.ext3 mkfs.ext4 fsck.ext2 fsck.ext3 fsck.ext4; do
    [ -e "$staged_prefix/bin/$link" ] || fail "missing tool link: bin/$link"
done
[ -f "$staged_prefix/etc/mke2fs.conf" ] || fail "missing etc/mke2fs.conf"
[ -f "$staged_prefix/lib/pkgconfig/fuse3.pc" ] && fail "pkgconfig files should not be packaged"
[ -d "$staged_prefix/include" ] && fail "headers should not be packaged"

custom_lib_pattern='^(libfuse3\.so\.[0-9]+|libext2fs\.so\.[0-9]+|libe2p\.so\.[0-9]+|libcom_err\.so\.[0-9]+|libss\.so\.[0-9]+|libuuid\.so\.[0-9]+|libblkid\.so\.[0-9]+)$'
host_lib_pattern='^(libc\.so\.6|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1|libm\.so\.6|libgcc_s\.so\.1|ld-linux\.so\.3)$'

if ! find "$staged_prefix/lib" -maxdepth 1 -name 'libfuse3.so.*' -print -quit | grep -q .; then
    fail "missing dynamic libfuse3 runtime library"
fi
if ! find "$staged_prefix/lib" -maxdepth 1 -name 'libext2fs.so.*' -print -quit | grep -q .; then
    fail "missing dynamic libext2fs runtime library"
fi

check_elf() {
    local file="$1" kind="$2"
    local header attrs phdr dynamic needed version_info lib
    local saw_origin=0 saw_parent_lib=0 has_custom_needed=0

    header="$("$readelf" -h "$file")"
    grep -Eq 'Class:[[:space:]]+ELF32' <<< "$header" || fail "$file is not ELF32"
    grep -Eq 'Data:[[:space:]]+2.s complement, little endian' <<< "$header" ||
        fail "$file is not little-endian"
    grep -Eq 'Machine:[[:space:]]+ARM' <<< "$header" || fail "$file is not ARM"
    grep -q 'Version5 EABI' <<< "$header" || fail "$file is not ARM EABI5"
    grep -q 'soft-float ABI' <<< "$header" || fail "$file is not soft-float"
    if grep -q 'hard-float ABI' <<< "$header"; then
        fail "$file is hard-float"
    fi

    attrs="$("$readelf" -A "$file")"
    grep -Eq 'Tag_CPU_arch:[[:space:]]+v7([[:space:]]|$)' <<< "$attrs" ||
        fail "$file is not ARMv7"
    grep -Eq 'Tag_CPU_arch_profile:[[:space:]]+Application' <<< "$attrs" ||
        fail "$file is not ARMv7-A"
    if grep -Eq 'Tag_ABI_VFP_args:[[:space:]]+VFP registers' <<< "$attrs"; then
        fail "$file uses VFP argument registers"
    fi

    if [ "$kind" = executable ]; then
        phdr="$("$readelf" -l "$file")"
        grep -q '/lib/ld-linux.so.3' <<< "$phdr" ||
            fail "$file interpreter is not /lib/ld-linux.so.3"
    fi

    dynamic="$("$readelf" -d "$file")"
    while IFS= read -r rpath; do
        [ -n "$rpath" ] || continue
        IFS=':' read -r -a parts <<< "$rpath"
        for part in "${parts[@]}"; do
            case "$part" in
                '$ORIGIN') saw_origin=1 ;;
                '$ORIGIN/../lib') saw_parent_lib=1 ;;
                *) fail "$file has unexpected RPATH/RUNPATH entry: $part" ;;
            esac
        done
    done < <(sed -n 's/.*(\(RPATH\|RUNPATH\)).*\[\(.*\)\]/\2/p' <<< "$dynamic")

    needed="$(printf '%s\n' "$dynamic" |
        sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' |
        LC_ALL=C sort -u)"
    [ -n "$needed" ] || fail "$file is not dynamically linked"
    while IFS= read -r lib; do
        [ -n "$lib" ] || continue
        if grep -Eq "$host_lib_pattern" <<< "$lib"; then
            :
        elif grep -Eq "$custom_lib_pattern" <<< "$lib"; then
            has_custom_needed=1
            [ -e "$staged_prefix/lib/$lib" ] ||
                fail "$file needs $lib but it is not staged in lib/"
        else
            fail "$file has unexpected shared library dependency: $lib"
        fi
    done <<< "$needed"

    if [ "$saw_origin" != 1 ] || [ "$saw_parent_lib" != 1 ]; then
        fail "$file must have RUNPATH \$ORIGIN:\$ORIGIN/../lib"
    fi
    if [ "$has_custom_needed" = 1 ] && [ "$saw_parent_lib" != 1 ]; then
        fail "$file needs bundled libraries but has no \$ORIGIN/../lib RUNPATH"
    fi

    version_info="$("$readelf" --version-info "$file")"
    if grep -q 'GLIBC_PRIVATE' <<< "$version_info"; then
        fail "$file references GLIBC_PRIVATE"
    fi
    local versions version number major rest minor
    versions="$(grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' <<< "$version_info" |
        sort -u || true)"
    while IFS= read -r version; do
        [ -n "$version" ] || continue
        number="${version#GLIBC_}"
        major="${number%%.*}"
        rest="${number#*.}"
        minor="${rest%%.*}"
        if (( major > 2 || (major == 2 && minor > 30) )); then
            fail "$file requires $version, newer than glibc 2.30"
        fi
    done <<< "$versions"

    local strings_out
    strings_out="$(strings "$file")"
    if grep -Fq 'dbus-daemon-launch-helper' <<< "$strings_out"; then
        fail "$file unexpectedly references the D-Bus helper"
    fi
    for path in "$build_dir" "${SYSROOT:-}" "$pkg_root" "/home/runner/work"; do
        [ -n "$path" ] || continue
        if grep -Fq "$path" <<< "$strings_out"; then
            local matches
            matches="$(grep -F "$path" <<< "$strings_out" | head -5 | tr '\n' ' ')"
            fail "$file embeds build/staging path '$path': $matches"
        fi
    done
}

for file in "$staged_prefix/bin"/*; do
    [ -L "$file" ] && continue
    [ -f "$file" ] || continue
    if file -b "$file" | grep -q '^ELF'; then
        check_elf "$file" executable
    fi
done
for file in "$staged_prefix/lib"/*.so*; do
    [ -L "$file" ] && continue
    [ -f "$file" ] || continue
    check_elf "$file" library
done

# Core dynamic linking expectations.
for lib in libfuse3.so libext2fs.so; do
    fuse_needed="$("$readelf" -d "$staged_prefix/bin/fuse2fs" |
        sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p')"
    grep -Eq "^${lib}\.[0-9]+$" <<< "$fuse_needed" ||
        fail "fuse2fs is not dynamically linked against ${lib}"
done
e2fsck_needed="$("$readelf" -d "$staged_prefix/bin/e2fsck" |
    sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p')"
grep -Eq '^libext2fs\.so\.[0-9]+$' <<< "$e2fsck_needed" ||
    fail "e2fsck is not dynamically linked against libext2fs"

for link in mkfs.ext2 mkfs.ext3 mkfs.ext4; do
    target="$(readlink "$staged_prefix/bin/$link" || true)"
    [ "$target" = "mke2fs" ] || fail "bin/$link does not point to mke2fs"
done
for link in fsck.ext2 fsck.ext3 fsck.ext4; do
    target="$(readlink "$staged_prefix/bin/$link" || true)"
    [ "$target" = "e2fsck" ] || fail "bin/$link does not point to e2fsck"
done

echo "ext4fs checks passed: libfuse ${libfuse_version}, e2fsprogs ${e2fsprogs_version}, dynamic ARMv7-A EABI5 soft-float, glibc <= 2.30, prefix ${prefix}"
