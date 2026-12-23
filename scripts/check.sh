#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/rootfs}"
dropbear_version="${DROPBEAR_VERSION:-2026.95}"
bin="$pkg_root/usr/sbin/dropbear"

fail() {
    echo "check.sh: $*" >&2
    exit 1
}

[ -f "$bin" ] && [ -x "$bin" ] || fail "missing executable: $bin"
[ -f "$pkg_root/usr/sbin/dropbear" ] || fail "dropbear is not a regular file"

for helper in dbclient dropbearkey; do
    path="$pkg_root/usr/bin/$helper"
    [ -L "$path" ] || fail "missing symlink: $path"
    [ "$(readlink "$path")" = "../sbin/dropbear" ] ||
        fail "$path must point to ../sbin/dropbear"
done

[ -x "$pkg_root/etc/init.d/dropbear" ] || fail "init script is missing or not executable"
[ -f "$pkg_root/etc/config/dropbear" ] || fail "UCI config is missing"
[ -f "$pkg_root/lib/upgrade/keep.d/dropbear" ] || fail "keep.d entry is missing"
[ -d "$pkg_root/etc/dropbear" ] || fail "host key directory is missing"

if [ -x "${CROSS_COMPILE:-}readelf" ]; then
    readelf="${CROSS_COMPILE}readelf"
else
    readelf="$(command -v readelf || true)"
fi
[ -n "$readelf" ] && [ -x "$readelf" ] || fail "readelf is not available"

header="$("$readelf" -h "$bin")"
grep -Eq 'Class:[[:space:]]+ELF32' <<< "$header" || fail "not ELF32"
grep -Eq 'Data:[[:space:]]+2.s complement, little endian' <<< "$header" ||
    fail "not little-endian"
grep -Eq 'Machine:[[:space:]]+ARM' <<< "$header" || fail "not ARM"
grep -q 'Version5 EABI' <<< "$header" || fail "not ARM EABI5"
grep -q 'soft-float ABI' <<< "$header" || fail "not soft-float ABI"
if grep -q 'hard-float ABI' <<< "$header"; then
    fail "binary is hard-float"
fi

attributes="$("$readelf" -A "$bin")"
grep -Eq 'Tag_CPU_arch:[[:space:]]+v7([[:space:]]|$)' <<< "$attributes" ||
    fail "binary is not ARMv7"
grep -Eq 'Tag_CPU_arch_profile:[[:space:]]+Application' <<< "$attributes" ||
    fail "binary is not ARMv7-A"
if grep -Eq 'Tag_ABI_VFP_args:[[:space:]]+VFP registers' <<< "$attributes"; then
    fail "binary uses VFP argument registers"
fi

program_headers="$("$readelf" -l "$bin")"
grep -q '/lib/ld-linux.so.3' <<< "$program_headers" ||
    fail "program interpreter is not /lib/ld-linux.so.3"

dynamic="$("$readelf" -d "$bin")"
if grep -Eq '\((RPATH|RUNPATH)\)' <<< "$dynamic"; then
    fail "binary contains RPATH/RUNPATH"
fi

needed="$(printf '%s\n' "$dynamic" |
    sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' |
    LC_ALL=C sort -u)"
for required in libc.so.6 libcrypt.so.1 libz.so.1; do
    grep -Fxq "$required" <<< "$needed" ||
        fail "missing required shared library: $required"
done
while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    case "$lib" in
        ld-linux.so.3|libc.so.6|libcrypt.so.1|libz.so.1)
            ;;
        *)
            fail "unexpected shared library dependency: $lib"
            ;;
    esac
done <<< "$needed"

version_info="$("$readelf" --version-info "$bin")"
if grep -q 'GLIBC_PRIVATE' <<< "$version_info"; then
    fail "binary references GLIBC_PRIVATE"
fi

versions="$(grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' <<< "$version_info" | sort -u || true)"
while IFS= read -r version; do
    [ -n "$version" ] || continue
    number="${version#GLIBC_}"
    major="${number%%.*}"
    rest="${number#*.}"
    minor="${rest%%.*}"
    if (( major > 2 || (major == 2 && minor > 30) )); then
        fail "binary requires $version, newer than glibc 2.30"
    fi
done <<< "$versions"

for path in "$build_dir" "${SYSROOT:-}" "${ZLIB_STAGE:-}" "/home/runner/work"; do
    [ -n "$path" ] || continue
    if strings "$bin" | grep -Fq "$path"; then
        fail "binary embeds build path: $path"
    fi
done

if find "$pkg_root" \( -name 'libz.so*' -o -name 'libc.so*' -o -name 'ld-linux*' \) -print -quit |
    grep -q .; then
    fail "package root unexpectedly contains runtime libraries"
fi

if command -v sh >/dev/null 2>&1; then
    sh -n "$pkg_root/etc/init.d/dropbear" || fail "init script has shell syntax errors"
fi

mode="$(stat -c '%a' "$pkg_root/etc/dropbear" 2>/dev/null ||
    stat -f '%Lp' "$pkg_root/etc/dropbear" 2>/dev/null || true)"
[ "$mode" = "700" ] || fail "/etc/dropbear must have mode 0700, got '${mode:-unknown}'"

echo "Binary checks passed: ARMv7-A EABI5 soft-float, glibc <= 2.30, libc/libcrypt/libz, no RPATH"
