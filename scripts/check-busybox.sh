#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_dir="${BUILD_DIR:-$repo_root/build}"
pkg_root="${PKG_ROOT:-$build_dir/busybox-rootfs}"
bin="$pkg_root/bin/busybox"
applet_list="${BUSYBOX_APPLETS_FILE:-$repo_root/scripts/busybox-applets.txt}"
config_file="${BUSYBOX_BUILD_CONFIG:-$build_dir/busybox-src/.config}"

fail() {
    echo "check-busybox.sh: $*" >&2
    exit 1
}

[ -f "$bin" ] && [ -x "$bin" ] || fail "missing executable: $bin"
[ -f "$applet_list" ] || fail "missing applet list: $applet_list"
[ -f "$config_file" ] || fail "missing BusyBox build config: $config_file"
[ ! -e "$pkg_root/etc/busybox.conf" ] || fail "package must not install /etc/busybox.conf"

for symbol in CONFIG_BUSYBOX CONFIG_LONG_OPTS CONFIG_FEATURE_TAR_LONG_OPTIONS \
    CONFIG_FEATURE_CP_LONG_OPTIONS CONFIG_FEATURE_CHOWN_LONG_OPTIONS \
    CONFIG_FEATURE_GETOPT_LONG CONFIG_FEATURE_GUNZIP_LONG_OPTIONS \
    CONFIG_FEATURE_GZIP_LONG_OPTIONS CONFIG_FEATURE_NSLOOKUP_LONG_OPTIONS \
    CONFIG_FEATURE_WGET_LONG_OPTIONS CONFIG_FEATURE_PS_LONG \
    CONFIG_FEATURE_PS_WIDE CONFIG_ASH CONFIG_SH_IS_ASH \
    CONFIG_ASH_BASH_COMPAT CONFIG_ASH_TEST CONFIG_TEST CONFIG_TEST1 \
    CONFIG_TEST2 CONFIG_INSTALL_APPLET_SYMLINKS CONFIG_LOCK CONFIG_NETMSG \
    CONFIG_INSMOD CONFIG_KLOGD CONFIG_LSMOD CONFIG_MODPROBE CONFIG_PASSWD \
    CONFIG_PIVOT_ROOT CONFIG_REBOOT CONFIG_RMMOD CONFIG_RUN_PARTS \
    CONFIG_SETLOGCONS CONFIG_START_STOP_DAEMON CONFIG_BB_SYSCTL \
    CONFIG_SWITCH_ROOT CONFIG_SYSLOGD CONFIG_UBIATTACH CONFIG_UBIDETACH \
    CONFIG_VCONFIG CONFIG_WATCHDOG CONFIG_MDEV CONFIG_PRINTENV \
    CONFIG_FEATURE_RUN_PARTS_LONG_OPTIONS \
    CONFIG_FEATURE_START_STOP_DAEMON_LONG_OPTIONS; do
    grep -qx "${symbol}=y" "$config_file" || fail "required config symbol is not enabled: $symbol"
done
for symbol in CONFIG_STATIC CONFIG_FEATURE_SUID CONFIG_FEATURE_SUID_CONFIG CONFIG_TIME64; do
    grep -qx "# ${symbol} is not set" "$config_file" || fail "unexpected config symbol: $symbol"
done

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

for path in "$build_dir" "${SYSROOT:-}" "/home/runner/work"; do
    [ -n "$path" ] || continue
    if strings "$bin" | grep -Fq "$path"; then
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

applet_count=0
while IFS= read -r applet; do
    [ -n "$applet" ] || continue
    applet_count=$((applet_count + 1))
    found=""
    for dir in bin sbin usr/bin usr/sbin; do
        path="$pkg_root/$dir/$applet"
        if [ -e "$path" ] || [ -L "$path" ]; then
            [ -z "$found" ] || fail "duplicate applet path: $applet"
            found="$path"
        fi
    done
    [ -n "$found" ] || fail "missing requested applet: $applet"
    [ -L "$found" ] || fail "applet is not a symlink: $found"
    target="$(readlink "$found")"
    case "$found" in
        "$pkg_root/bin/"*) expected="busybox" ;;
        "$pkg_root/sbin/"*) expected="../bin/busybox" ;;
        "$pkg_root/usr/bin/"*) expected="../../bin/busybox" ;;
        "$pkg_root/usr/sbin/"*) expected="../../bin/busybox" ;;
        *) fail "unexpected applet path: $found" ;;
    esac
    [ "$target" = "$expected" ] ||
        fail "applet symlink $found points to '$target', expected '$expected'"
done < "$applet_list"

echo "BusyBox checks passed: ARMv7-A EABI5 soft-float, glibc <= 2.30, ${applet_count} applets, OpenWrt lock/netmsg patches, all applicable long options enabled"
