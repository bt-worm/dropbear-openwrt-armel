#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/lxc-rootfs}"
prefix="${PREFIX:-/opt/upt/apps/lxc}"
config_h="${LXC_CONFIG_H:-$build_dir/lxc-build/config.h}"

fail() {
    echo "check-lxc.sh: $*" >&2
    exit 1
}

[ -d "$pkg_root" ] || fail "missing staged LXC root: $pkg_root"
[ -f "$config_h" ] || fail "missing LXC build config: $config_h"

if [ -x "${CROSS_COMPILE:-}readelf" ]; then
    readelf="${CROSS_COMPILE}readelf"
else
    readelf="$(command -v readelf || true)"
fi
[ -n "$readelf" ] && [ -x "$readelf" ] || fail "readelf is not available"

# Build-time feature verification.
grep -qE '^#define HAVE_LIBCAP 1$' "$config_h" ||
    fail "libcap was not detected by the LXC build"
grep -qE '^#define HAVE_DBUS 1$' "$config_h" ||
    fail "dbus was not detected by the LXC build"
grep -qE '^#define HAVE_OPENSSL 1$' "$config_h" ||
    fail "openssl was not detected by the LXC build"
grep -qE '^#define HAVE_SECCOMP 1$' "$config_h" ||
    fail "libseccomp was not detected by the LXC build"
for macro in HAVE_SELINUX HAVE_APPARMOR; do
    if grep -qE "^#define ${macro} 1$" "$config_h"; then
        fail "${macro} must be disabled"
    fi
done

# Runtime layout verification.
required_executables="
bin/lxc
bin/lxc-start
bin/lxc-stop
bin/lxc-create
bin/lxc-destroy
bin/lxc-execute
bin/lxc-attach
bin/lxc-console
bin/lxc-info
bin/lxc-ls
bin/lxc-monitor
bin/lxc-wait
bin/lxc-freeze
bin/lxc-unfreeze
bin/lxc-snapshot
bin/lxc-copy
bin/lxc-autostart
bin/lxc-cgroup
bin/lxc-config
bin/lxc-device
bin/lxc-top
bin/lxc-unshare
bin/lxc-checkpoint
bin/lxc-checkconfig
bin/lxc-update-config
bin/lxc-usernsexec
sbin/init.lxc
libexec/lxc/lxc-monitord
libexec/lxc/lxc-user-nic
libexec/lxc/hooks/unmount-namespace
"
while IFS= read -r path; do
    [ -n "$path" ] || continue
    [ -f "$pkg_root/$path" ] && [ -x "$pkg_root/$path" ] ||
        fail "missing executable: $path"
done <<< "$required_executables"

required_files="
etc/lxc/default.conf
share/lxc/config/common.conf
share/lxc/config/nesting.conf
share/lxc/config/oci.common.conf
share/lxc/config/userns.conf
share/lxc/config/common.seccomp
share/lxc/templates/lxc-busybox
share/lxc/templates/lxc-download
share/lxc/templates/lxc-local
share/lxc/templates/lxc-oci
share/lxc/hooks/dhclient
share/lxc/hooks/clonehostname
"
while IFS= read -r path; do
    [ -n "$path" ] || continue
    [ -f "$pkg_root/$path" ] || fail "missing runtime file: $path"
done <<< "$required_files"

[ -f "$pkg_root/lib/liblxc.so.1" ] || [ -L "$pkg_root/lib/liblxc.so.1" ] ||
    fail "missing liblxc.so.1"
liblxc_real="$(find "$pkg_root/lib" -maxdepth 1 -type f -name 'liblxc.so.*' -print -quit)"
[ -n "$liblxc_real" ] || fail "missing liblxc shared library"
[ -f "$pkg_root/lib/libseccomp.so.2" ] || [ -L "$pkg_root/lib/libseccomp.so.2" ] ||
    fail "missing bundled libseccomp.so.2"
libseccomp_real="$(find "$pkg_root/lib" -maxdepth 1 -type f -name 'libseccomp.so.2.*' -print -quit)"
[ -n "$libseccomp_real" ] || fail "missing bundled libseccomp shared library"
[ -d "$pkg_root/var/lib/lxc" ] || fail "missing var/lib/lxc"
[ -d "$pkg_root/var/cache/lxc" ] || fail "missing var/cache/lxc"

[ ! -e "$pkg_root/lib/liblxc.so" ] || fail "development symlink lib/liblxc.so must not be shipped"
for excluded in include lib/pkgconfig share/man share/doc share/info; do
    [ ! -e "$pkg_root/$excluded" ] || fail "development/documentation path must not be shipped: $excluded"
done
if find "$pkg_root" -type f -name '*.a' -print -quit | grep -q .; then
    fail "static libraries must not be shipped"
fi
if find "$pkg_root" -type f \( -name '*.ipk' -o -name 'control' -o -name 'Packages' \) -print -quit |
    grep -q .; then
    fail "OpenWrt ipk metadata must not be shipped"
fi
[ ! -e "$pkg_root/lib/libseccomp.so" ] || fail "development symlink lib/libseccomp.so must not be shipped"
if find "$pkg_root" -type f \( -name 'pam_cgfs.so' \
    -o -name 'libselinux.so*' -o -name 'libapparmor.so*' -o -name 'libpam.so*' \
    -o -name 'liblua.so*' -o -name '*python*.so*' -o -name 'libcap.so*' \
    -o -name 'libdbus-1.so*' -o -name 'libexpat.so*' -o -name 'libcrypto.so*' \
    -o -name 'libssl.so*' -o -name 'libc.so*' -o -name 'libm.so*' \
    -o -name 'libpthread.so*' -o -name 'librt.so*' -o -name 'libdl.so*' \
    -o -name 'libutil.so*' -o -name 'libresolv.so*' -o -name 'ld-linux*' \) -print -quit |
    grep -q .; then
    fail "unexpected bundled library or disabled component found"
fi

# Runtime capability checks.
lib_lxc_strings="$(strings "$liblxc_real")"
for needle in "6.0.6" "lxc.cgroup." "lxc.cgroup2." "$prefix/var/lib/lxc" "veth" "macvlan" "bridge"; do
    grep -Fq "$needle" <<< "$lib_lxc_strings" ||
        fail "liblxc is missing expected runtime feature/path: $needle"
done
grep -Fq "$prefix/etc" <<< "$lib_lxc_strings" ||
    fail "liblxc does not use the expected sysconfdir"

[ "$(stat -c '%a' "$pkg_root/libexec/lxc/lxc-user-nic")" = "4755" ] ||
    fail "lxc-user-nic is not installed setuid (mode 4755)"

# Check every ELF file.
declare -A seen_needed=()
elf_count=0
while IFS= read -r -d '' file; do
    magic="$(od -An -tx1 -N4 "$file" | tr -d ' \n')"
    [ "$magic" = "7f454c46" ] || continue
    elf_count=$((elf_count + 1))

    header="$("$readelf" -h "$file")"
    grep -Eq 'Class:[[:space:]]+ELF32' <<< "$header" || fail "not ELF32: $file"
    grep -Eq 'Data:[[:space:]]+2.s complement, little endian' <<< "$header" ||
        fail "not little-endian: $file"
    grep -Eq 'Machine:[[:space:]]+ARM' <<< "$header" || fail "not ARM: $file"
    grep -q 'Version5 EABI' <<< "$header" || fail "not ARM EABI5: $file"
    grep -q 'soft-float ABI' <<< "$header" || fail "not soft-float ABI: $file"
    if grep -q 'hard-float ABI' <<< "$header"; then
        fail "binary is hard-float: $file"
    fi

    attributes="$("$readelf" -A "$file")"
    grep -Eq 'Tag_CPU_arch:[[:space:]]+v7([[:space:]]|$)' <<< "$attributes" ||
        fail "binary is not ARMv7: $file"
    grep -Eq 'Tag_CPU_arch_profile:[[:space:]]+Application' <<< "$attributes" ||
        fail "binary is not ARMv7-A: $file"
    if grep -Eq 'Tag_ABI_VFP_args:[[:space:]]+VFP registers' <<< "$attributes"; then
        fail "binary uses VFP argument registers: $file"
    fi

    program_headers="$("$readelf" -l "$file")"
    if grep -q 'INTERP' <<< "$program_headers"; then
        grep -q '/lib/ld-linux.so.3' <<< "$program_headers" ||
            fail "program interpreter is not /lib/ld-linux.so.3: $file"
    else
        case "$file" in
            "$pkg_root/sbin/init.lxc.static") ;;
            "$pkg_root"/lib/*.so|"$pkg_root"/lib/*.so.*) ;;
            *) fail "dynamic executable/library has no program interpreter: $file" ;;
        esac
    fi

    dynamic="$("$readelf" -d "$file")"
    if grep -Eq '\((RPATH|RUNPATH)\)' <<< "$dynamic"; then
        if grep -Eq '\(RPATH\)' <<< "$dynamic"; then
            fail "binary contains RPATH: $file"
        fi
        grep -Fq 'Library runpath: [$ORIGIN:$ORIGIN/../lib:$ORIGIN/../../lib]' <<< "$dynamic" ||
            fail "unexpected RUNPATH: $file"
    else
        case "$file" in
            "$pkg_root/sbin/init.lxc.static") ;;
            *) fail "missing RUNPATH: $file" ;;
        esac
    fi

    needed="$(printf '%s\n' "$dynamic" |
        sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' |
        LC_ALL=C sort -u)"
    while IFS= read -r lib; do
        [ -n "$lib" ] || continue
        seen_needed["$lib"]=1
        case "$lib" in
            ld-linux.so.3|libc.so.6|libm.so.6|libpthread.so.0|librt.so.1|libdl.so.2|libutil.so.1|libresolv.so.2|libcrypt.so.1|libgcc_s.so.1|libcap.so.2|libdbus-1.so.3|libcrypto.so.1.1|libssl.so.1.1|libseccomp.so.2|liblxc.so.1)
                ;;
            *)
                fail "unexpected shared library dependency '$lib' in $file"
                ;;
        esac
    done <<< "$needed"

    version_info="$("$readelf" --version-info "$file")"
    if grep -q 'GLIBC_PRIVATE' <<< "$version_info"; then
        fail "binary references GLIBC_PRIVATE: $file"
    fi
    versions="$(grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' <<< "$version_info" | sort -u || true)"
    while IFS= read -r version; do
        [ -n "$version" ] || continue
        number="${version#GLIBC_}"
        major="${number%%.*}"
        rest="${number#*.}"
        minor="${rest%%.*}"
        if (( major > 2 || (major == 2 && minor > 30) )); then
            fail "binary requires $version, newer than glibc 2.30: $file"
        fi
    done <<< "$versions"

    binary_strings="$(strings "$file")"
    for path in "$build_dir" "${SYSROOT:-}" "/home/runner/work"; do
        [ -n "$path" ] || continue
        if grep -Fq "$path" <<< "$binary_strings"; then
            matches="$(grep -F "$path" <<< "$binary_strings" | head -5 | tr '\n' ' ')"
            {
                echo "check-lxc.sh: binary embeds build path '$path' in $file: $matches"
                strings -t x "$file" | grep -F "$path" | head -3 || true
                readelf -dW "$file" >&2 || true
                "$readelf" -VW "$file" >&2 || true
                if command -v ninja >/dev/null 2>&1; then
                    ninja -C "$build_dir/lxc-build" -t commands src/lxc/cmd/lxc-monitord 2>&1 | tail -5 >&2 || true
                fi
                for dep_lib in "$build_dir"/lxc-work/deps/usr/lib/*.so*; do
                    [ -f "$dep_lib" ] || continue
                    echo "--- $dep_lib" >&2
                    "$readelf" -dW "$dep_lib" | grep -E 'SONAME' >&2 || true
                done
                readelf -SW "$file" | grep -E '\.(rodata|dynstr|strtab|comment|debug|data|text|note|interp|dynamic)' || true
            } >&2
            exit 1
        fi
    done
done < <(find "$pkg_root" -type f -print0)

[ "$elf_count" -gt 0 ] || fail "no ELF files found in $pkg_root"
for lib in libcap.so.2 libdbus-1.so.3 libcrypto.so.1.1 libseccomp.so.2; do
    [ -n "${seen_needed[$lib]:-}" ] || fail "expected runtime dependency not linked: $lib"
done

echo "LXC checks passed: ARMv7-A EABI5 soft-float, glibc <= 2.30, ${elf_count} ELF files, cgroup v1, libcap, dbus, openssl, libseccomp, multicall tools"
