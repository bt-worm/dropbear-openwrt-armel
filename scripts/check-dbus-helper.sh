#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/dbus-helper-rootfs}"
binary="$pkg_root/dbus-daemon-launch-helper"
link_mode="${DBUS_HELPER_LINK_MODE:-static}"

fail() {
    echo "check-dbus-helper.sh: $*" >&2
    exit 1
}

[ -f "$binary" ] && [ -x "$binary" ] || fail "missing executable: $binary"
case "$link_mode" in
    static|dynamic) ;;
    *) fail "unsupported DBUS_HELPER_LINK_MODE: $link_mode" ;;
esac

if [ -x "${CROSS_COMPILE:-}readelf" ]; then
    readelf="${CROSS_COMPILE}readelf"
else
    readelf="$(command -v readelf || true)"
fi
[ -n "$readelf" ] && [ -x "$readelf" ] || fail "readelf is not available"

header="$("$readelf" -h "$binary")"
grep -Eq 'Class:[[:space:]]+ELF32' <<< "$header" || fail "not ELF32"
grep -Eq 'Data:[[:space:]]+2.s complement, little endian' <<< "$header" ||
    fail "not little-endian"
grep -Eq 'Machine:[[:space:]]+ARM' <<< "$header" || fail "not ARM"
grep -q 'Version5 EABI' <<< "$header" || fail "not ARM EABI5"
grep -q 'soft-float ABI' <<< "$header" || fail "not soft-float ABI"
if grep -q 'hard-float ABI' <<< "$header"; then
    fail "binary is hard-float"
fi

attributes="$("$readelf" -A "$binary")"
grep -Eq 'Tag_CPU_arch:[[:space:]]+v7([[:space:]]|$)' <<< "$attributes" ||
    fail "binary is not ARMv7"
grep -Eq 'Tag_CPU_arch_profile:[[:space:]]+Application' <<< "$attributes" ||
    fail "binary is not ARMv7-A"
if grep -Eq 'Tag_ABI_VFP_args:[[:space:]]+VFP registers' <<< "$attributes"; then
    fail "binary uses VFP argument registers"
fi

program_headers="$("$readelf" -l "$binary")"
grep -q '/lib/ld-linux.so.3' <<< "$program_headers" ||
    fail "program interpreter is not /lib/ld-linux.so.3"

dynamic="$("$readelf" -d "$binary")"
if grep -Eq '\((RPATH|RUNPATH)\)' <<< "$dynamic"; then
    fail "binary contains RPATH/RUNPATH"
fi

needed="$(printf '%s\n' "$dynamic" |
    sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' |
    LC_ALL=C sort -u)"
while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    case "$lib" in
        libc.so.6|libpthread.so.0|libdl.so.2|librt.so.1|libgcc_s.so.1)
            ;;
        libdbus-1.so.3|libexpat.so.1)
            if [ "$link_mode" != dynamic ]; then
                fail "static helper unexpectedly depends on: $lib"
            fi
            ;;
        *)
            fail "unexpected shared library dependency: $lib"
            ;;
    esac
done <<< "$needed"
if [ "$link_mode" = dynamic ]; then
    grep -qx 'libdbus-1.so.3' <<< "$needed" ||
        fail "dynamic helper does not depend on libdbus-1.so.3"
fi

version_info="$("$readelf" --version-info "$binary")"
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

binary_strings="$(strings "$binary")"
grep -Fq '/etc/dbus-1/system.conf' <<< "$binary_strings" ||
    fail "helper does not use the TY4 system config path /etc/dbus-1/system.conf"
grep -Fq 'service.to.activate' <<< "$binary_strings" ||
    fail "helper does not contain the official activation-helper entry message"
if grep -Fq 'dbus-daemon-launch-helper-test' <<< "$binary_strings"; then
    fail "binary is the non-setuid test helper, not the production helper"
fi

for path in "$build_dir" "${SYSROOT:-}" "/home/runner/work"; do
    [ -n "$path" ] || continue
    if grep -Fq "$path" <<< "$binary_strings"; then
        matches="$(grep -F "$path" <<< "$binary_strings" | head -5 | tr '\n' ' ')"
        fail "binary embeds build path '$path': $matches"
    fi
done

mode="$(stat -c '%a' "$binary" 2>/dev/null ||
    stat -f '%Lp' "$binary" 2>/dev/null || true)"
[ "$mode" = "4755" ] || fail "helper must have mode 4755, got '${mode:-unknown}'"

echo "D-Bus helper checks passed (${link_mode}): ARMv7-A EABI5 soft-float, glibc <= 2.30, system config /etc/dbus-1/system.conf, mode 4755"
