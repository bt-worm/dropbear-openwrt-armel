#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/opkg-rootfs}"
bin="$pkg_root/bin/opkg"
key_helper="$pkg_root/usr/sbin/opkg-key"
config_file="$pkg_root/etc/opkg.conf"

fail() {
    echo "check-opkg.sh: $*" >&2
    exit 1
}

[ -f "$bin" ] && [ -x "$bin" ] || fail "missing executable: $bin"
[ -f "$key_helper" ] && [ -x "$key_helper" ] || fail "missing executable: $key_helper"
[ -x "$pkg_root/etc/uci-defaults/20_migrate-feeds" ] ||
    fail "missing executable: $pkg_root/etc/uci-defaults/20_migrate-feeds"
[ -f "$config_file" ] || fail "missing config: $config_file"
[ -f "$pkg_root/etc/opkg/customfeeds.conf" ] || fail "missing customfeeds.conf"
[ -f "$pkg_root/etc/opkg/distfeeds.conf" ] || fail "missing distfeeds.conf"
[ -d "$pkg_root/etc/opkg/keys" ] || fail "missing /etc/opkg/keys directory"
[ -f "$pkg_root/lib/upgrade/keep.d/opkg" ] || fail "missing keep.d entry"
grep -qx 'option check_signature 1' "$config_file" ||
    fail "opkg.conf does not enable signature checking"
grep -qx 'arch armel 100' "$config_file" ||
    fail "opkg.conf does not declare the armel architecture"
grep -q '^src/gz ' "$pkg_root/etc/opkg/distfeeds.conf" ||
    fail "distfeeds.conf has no feeds"
grep -qx '/etc/opkg/keys/' "$pkg_root/lib/upgrade/keep.d/opkg" ||
    fail "keep.d entry does not preserve /etc/opkg/keys/"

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
grep -Fxq 'libc.so.6' <<< "$needed" || fail "missing required shared library: libc.so.6"
while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    case "$lib" in
        ld-linux.so.3|libc.so.6|libcrypt.so.1|libm.so.6|libpthread.so.0|librt.so.1|libdl.so.2|libutil.so.1|libresolv.so.2)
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

binary_strings="$(strings "$bin")"
grep -Fq 'opkg version %s' <<< "$binary_strings" || fail "missing opkg version string"
grep -Fq '/usr/sbin/opkg-key' <<< "$binary_strings" || fail "usign support is not enabled"
grep -Fq 'force-signature' <<< "$binary_strings" || fail "force-signature support is not enabled"
grep -Fq -- '--force-checksum' <<< "$binary_strings" || fail "force-checksum support is not enabled"
grep -Fq 'find <regexp>' <<< "$binary_strings" || fail "find command is not enabled"
grep -Fq -- '--size' <<< "$binary_strings" || fail "package size option is not enabled"

for path in "$build_dir" "${SYSROOT:-}" "/home/runner/work"; do
    [ -n "$path" ] || continue
    if grep -Fq "$path" <<< "$binary_strings"; then
        fail "binary embeds build path: $path"
    fi
done

if find "$pkg_root" \( -name 'libz.so*' -o -name 'libc.so*' -o -name 'libm.so*' \
    -o -name 'libpthread.so*' -o -name 'librt.so*' -o -name 'libdl.so*' \
    -o -name 'libutil.so*' -o -name 'libresolv.so*' -o -name 'libcrypto.so*' \
    -o -name 'libssl.so*' -o -name 'libpam.so*' -o -name 'ld-linux*' \) -print -quit |
    grep -q .; then
    fail "package root unexpectedly contains runtime libraries"
fi

echo "opkg checks passed: ARMv7-A EABI5 soft-float, glibc <= 2.30, OpenWrt 0.1.8 features, usign enabled"
