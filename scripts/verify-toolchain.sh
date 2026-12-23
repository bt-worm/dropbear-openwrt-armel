#!/usr/bin/env bash
set -euo pipefail

cross_compile="${1:?usage: verify-toolchain.sh <cross-prefix> <sysroot>}"
sysroot="${2:?usage: verify-toolchain.sh <cross-prefix> <sysroot>}"

fail() {
    echo "verify-toolchain.sh: $*" >&2
    exit 1
}

[ -x "${cross_compile}gcc" ] || fail "missing ${cross_compile}gcc"
[ -d "$sysroot" ] || fail "missing sysroot: $sysroot"
[ -f "$sysroot/usr/include/stdio.h" ] || fail "sysroot has no C headers"

if [ -x "${cross_compile}readelf" ]; then
    readelf="${cross_compile}readelf"
else
    readelf="$(command -v readelf || true)"
fi
[ -n "$readelf" ] || fail "readelf is not available"

work="$(mktemp -d "${TMPDIR:-/tmp}/dropbear-toolchain-check.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/probe.c" <<'EOF'
extern char *crypt(const char *, const char *);

int main(void)
{
    return crypt("probe", "$6$dropbear$") == 0;
}
EOF

check_probe() {
    local probe="$1"
    local label="$2"
    local header program_headers dynamic needed attrs

    header="$("$readelf" -h "$probe")"
    grep -Eq 'Class:[[:space:]]+ELF32' <<< "$header" ||
        fail "$label does not produce ELF32"
    grep -Eq 'Data:[[:space:]]+2.s complement, little endian' <<< "$header" ||
        fail "$label does not produce little-endian ELF"
    grep -Eq 'Machine:[[:space:]]+ARM' <<< "$header" ||
        fail "$label does not target ARM"
    grep -q 'Version5 EABI' <<< "$header" ||
        fail "$label is not ARM EABI5"
    grep -q 'soft-float ABI' <<< "$header" ||
        fail "$label is not soft-float"
    if grep -q 'hard-float ABI' <<< "$header"; then
        fail "$label is hard-float"
    fi

    program_headers="$("$readelf" -l "$probe")"
    grep -q '/lib/ld-linux.so.3' <<< "$program_headers" ||
        fail "$label does not use /lib/ld-linux.so.3"

    dynamic="$("$readelf" -d "$probe")"
    needed="$(printf '%s\n' "$dynamic" |
        sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' |
        LC_ALL=C sort -u)"
    grep -Fxq 'libc.so.6' <<< "$needed" ||
        fail "$label does not link libc.so.6"
    grep -Fxq 'libcrypt.so.1' <<< "$needed" ||
        fail "$label does not link libcrypt.so.1"

    attrs="$("$readelf" -A "$probe")"
    grep -Eq 'Tag_CPU_arch:[[:space:]]+v7([[:space:]]|$)' <<< "$attrs" ||
        fail "$label does not default to ARMv7 (Tag_CPU_arch v7)"
    grep -Eq 'Tag_CPU_arch_profile:[[:space:]]+Application' <<< "$attrs" ||
        fail "$label does not target the ARMv7-A Application profile"
    if grep -Eq 'Tag_ABI_VFP_args:[[:space:]]+VFP registers' <<< "$attrs"; then
        fail "$label uses VFP argument registers instead of soft-float"
    fi
}

"${cross_compile}gcc" \
    --sysroot="$sysroot" \
    -O2 \
    -o "$work/probe-default" \
    "$work/probe.c" \
    -Wl,--no-as-needed -lcrypt
check_probe "$work/probe-default" "default toolchain target"

"${cross_compile}gcc" \
    --sysroot="$sysroot" \
    -O2 -march=armv7-a -mfloat-abi=soft \
    -o "$work/probe-armv7" \
    "$work/probe.c" \
    -Wl,--no-as-needed -lcrypt
check_probe "$work/probe-armv7" "explicit -march=armv7-a -mfloat-abi=soft target"

libc_path="$(find -L "$sysroot" -name 'libc.so.6' -type f -print -quit 2>/dev/null || true)"
if [ -z "$libc_path" ]; then
    libc_path="$(find -L "$sysroot" -name 'libc-*.so' -type f -print -quit 2>/dev/null || true)"
fi
[ -n "$libc_path" ] || fail "libc.so.6 was not found in the sysroot"

version_line="$(strings "$libc_path" | grep -m1 'GNU C Library' || true)"
glibc_version="$(printf '%s\n' "$version_line" |
    sed -n 's/.*release version \([0-9][0-9.]*\).*/\1/p')"
if [ -z "$glibc_version" ]; then
    glibc_version="$(strings "$libc_path" |
        grep -oE 'release version [0-9][0-9.]*' |
        head -n 1 |
        awk '{print $3}' || true)"
fi
glibc_version="$(printf '%s' "$glibc_version" | sed 's/\.*$//')"
[ "$glibc_version" = "2.30" ] ||
    fail "toolchain glibc is '${glibc_version:-unknown}', required 2.30"

# Do not use kernel headers newer than the target kernel (4.19.183).
kernel_header="$sysroot/usr/include/linux/version.h"
if [ -f "$kernel_header" ]; then
    kernel_code="$(awk '/^#define[ \t]+LINUX_VERSION_CODE[ \t]+/ {print $3; exit}' "$kernel_header")"
    case "$kernel_code" in
        ''|*[!0-9]*)
            ;;
        *)
            target_kernel_code=$((4 * 65536 + 19 * 256 + 183))
            if [ "$kernel_code" -gt "$target_kernel_code" ]; then
                fail "toolchain kernel headers are newer than target Linux 4.19.183"
            fi
            ;;
    esac
fi

host="$("${cross_compile}gcc" -dumpmachine)"
echo "Toolchain verified: host=$host, sysroot=$sysroot, ARMv7-A, glibc=$glibc_version, EABI5 soft-float"
