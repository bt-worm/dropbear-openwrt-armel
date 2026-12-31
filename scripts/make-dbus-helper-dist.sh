#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_root="${PKG_ROOT:?PKG_ROOT must point to the staged D-Bus helper root}"
dist_dir="${DIST_DIR:-$repo_root/dist}"
dbus_version="${DBUS_VERSION:-1.12.26}"
pkg_release="${PKG_RELEASE:-1}"

fail() {
    echo "make-dbus-helper-dist.sh: $*" >&2
    exit 1
}

case "$dbus_version" in
    ''|*[!A-Za-z0-9._-]*) fail "invalid DBUS_VERSION: $dbus_version" ;;
esac
case "$pkg_release" in
    ''|*[!0-9]*) fail "invalid PKG_RELEASE: $pkg_release" ;;
esac

src="$pkg_root/dbus-daemon-launch-helper"
[ -f "$src" ] && [ -x "$src" ] || fail "missing helper: $src"

mkdir -p "$dist_dir"
rm -f "$dist_dir/dbus-daemon-launch-helper" "$dist_dir/SHA256SUMS"
install -m 4755 "$src" "$dist_dir/dbus-daemon-launch-helper"

python3 -I - "$dist_dir" <<'PY'
import hashlib
import os
import sys

dist_dir = sys.argv[1]
name = "dbus-daemon-launch-helper"
path = os.path.join(dist_dir, name)
digest = hashlib.sha256()
with open(path, "rb") as handle:
    for chunk in iter(lambda: handle.read(1024 * 1024), b""):
        digest.update(chunk)
line = f"{digest.hexdigest()}  {name}\n"
with open(os.path.join(dist_dir, "SHA256SUMS"), "w", encoding="utf-8") as handle:
    handle.write(line)
print(f"SHA256: {digest.hexdigest()}")
PY

echo "Staged $dist_dir/dbus-daemon-launch-helper and $dist_dir/SHA256SUMS"
