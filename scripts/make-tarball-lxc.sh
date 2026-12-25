#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_root="${PKG_ROOT:?PKG_ROOT must point to the staged LXC root}"
dist_dir="${DIST_DIR:-$repo_root/dist}"
lxc_version="${LXC_VERSION:-6.0.6}"
pkg_release="${PKG_RELEASE:-1}"

fail() {
    echo "make-tarball-lxc.sh: $*" >&2
    exit 1
}

case "$lxc_version" in
    ''|*[!A-Za-z0-9._-]*) fail "invalid LXC_VERSION: $lxc_version" ;;
esac
case "$pkg_release" in
    ''|*[!0-9]*) fail "invalid PKG_RELEASE: $pkg_release" ;;
esac

[ -d "$pkg_root" ] || fail "missing staged LXC root: $pkg_root"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"

source_date_epoch="${SOURCE_DATE_EPOCH:-}"
if [ -z "$source_date_epoch" ]; then
    source_date_epoch="$(git -C "$repo_root" log -1 --format=%ct 2>/dev/null || date +%s)"
fi
case "$source_date_epoch" in
    ''|*[!0-9]*) fail "invalid SOURCE_DATE_EPOCH: $source_date_epoch" ;;
esac

mkdir -p "$dist_dir"
tar_name="lxc-${lxc_version}-${pkg_release}-armv7a-softfloat.tar.gz"
tar_path="$dist_dir/$tar_name"

PKG_ROOT="$pkg_root" TAR_PATH="$tar_path" SOURCE_DATE_EPOCH="$source_date_epoch" \
    python3 -I - <<'PY'
import gzip
import os
import sys
import tarfile

pkg_root = os.environ["PKG_ROOT"]
tar_path = os.environ["TAR_PATH"]
epoch = int(os.environ["SOURCE_DATE_EPOCH"])

required = {"bin", "sbin", "lib", "libexec", "etc", "share", "var"}
allowed = required
entries = sorted(os.listdir(pkg_root))
if set(entries) != required:
    missing = sorted(required - set(entries))
    extra = sorted(set(entries) - allowed)
    if missing:
        raise SystemExit(f"missing top-level directories: {missing}")
    if extra:
        raise SystemExit(f"unexpected top-level entries: {extra}")

def normalize(info):
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = epoch
    return info

def add_tree(tf, root, rel_dir=""):
    base = os.path.join(root, rel_dir) if rel_dir else root
    for name in sorted(os.listdir(base)):
        rel = os.path.join(rel_dir, name) if rel_dir else name
        full = os.path.join(root, rel)
        if os.path.islink(full) or not os.path.isdir(full):
            tf.add(full, arcname=rel, recursive=False, filter=normalize)
        else:
            tf.add(full, arcname=rel, recursive=False, filter=normalize)
            add_tree(tf, root, rel)

with open(tar_path, "wb") as raw:
    with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0, compresslevel=9) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tf:
            for top in entries:
                full = os.path.join(pkg_root, top)
                tf.add(full, arcname=top, recursive=False, filter=normalize)
                add_tree(tf, pkg_root, top)

# Verify the archive can be read back and has the expected layout.
with tarfile.open(tar_path, mode="r:gz") as tf:
    names = tf.getnames()
    for top in required:
        if not any(n == top or n.startswith(top + "/") for n in names):
            raise SystemExit(f"archive missing top-level directory: {top}")
    for name in names:
        first = name.split("/", 1)[0]
        if first not in allowed:
            raise SystemExit(f"archive has unexpected top-level entry: {name}")

print(f"Created {tar_path} ({os.path.getsize(tar_path)} bytes, {len(names)} entries)")
PY

python3 -I - "$dist_dir" "$tar_name" <<'PY'
import hashlib
import os
import sys

dist_dir, tar_name = sys.argv[1], sys.argv[2]
tar_path = os.path.join(dist_dir, tar_name)
digest = hashlib.sha256()
with open(tar_path, "rb") as handle:
    for chunk in iter(lambda: handle.read(1024 * 1024), b""):
        digest.update(chunk)
line = f"{digest.hexdigest()}  {tar_name}\n"
with open(os.path.join(dist_dir, "SHA256SUMS"), "w", encoding="utf-8") as handle:
    handle.write(line)
print(f"SHA256: {digest.hexdigest()}")
PY
