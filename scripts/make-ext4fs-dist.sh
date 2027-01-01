#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_root="${PKG_ROOT:?PKG_ROOT must point to the staged ext4fs root}"
prefix="${PREFIX:-/opt/upt/apps/ext4fs}"
dist_dir="${DIST_DIR:-$repo_root/dist}"
e2fsprogs_version="${E2FSPROGS_VERSION:-1.47.4}"
pkg_release="${PKG_RELEASE:-1}"

fail() {
    echo "make-ext4fs-dist.sh: $*" >&2
    exit 1
}

case "$prefix" in
    /*) ;;
    *) fail "invalid PREFIX: $prefix" ;;
esac
case "$e2fsprogs_version" in
    ''|*[!A-Za-z0-9._-]*) fail "invalid E2FSPROGS_VERSION: $e2fsprogs_version" ;;
esac
case "$pkg_release" in
    ''|*[!0-9]*) fail "invalid PKG_RELEASE: $pkg_release" ;;
esac
[ -d "$pkg_root" ] || fail "missing staged ext4fs root: $pkg_root"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"

source_date_epoch="${SOURCE_DATE_EPOCH:-}"
if [ -z "$source_date_epoch" ]; then
    source_date_epoch="$(git -C "$repo_root" log -1 --format=%ct 2>/dev/null || date +%s)"
fi
case "$source_date_epoch" in
    ''|*[!0-9]*) fail "invalid SOURCE_DATE_EPOCH: $source_date_epoch" ;;
esac

mkdir -p "$dist_dir"
tar_name="ext4fs-${e2fsprogs_version}-${pkg_release}-armv7a-softfloat.tar.gz"
tar_path="$dist_dir/$tar_name"

PKG_ROOT="$pkg_root" PREFIX="$prefix" TAR_PATH="$tar_path" \
    SOURCE_DATE_EPOCH="$source_date_epoch" \
    python3 -I - <<'PY'
import gzip
import os
import sys
import tarfile

pkg_root = os.environ["PKG_ROOT"]
prefix = os.environ["PREFIX"].lstrip("/")
tar_path = os.environ["TAR_PATH"]
epoch = int(os.environ["SOURCE_DATE_EPOCH"])
top = os.path.join(pkg_root, prefix)

if not os.path.isdir(top):
    raise SystemExit(f"missing staged prefix: {top}")

# Only the configured prefix may be packaged.
for root, dirs, files in os.walk(pkg_root):
    rel = os.path.relpath(root, pkg_root)
    if rel == ".":
        continue
    if not (rel == "opt" or rel == "opt/upt" or rel == "opt/upt/apps" or
            rel == prefix or rel.startswith(prefix + os.sep)):
        entries = []
        for root2, dirs2, files2 in os.walk(pkg_root):
            entries.extend(os.path.join(os.path.relpath(root2, pkg_root), n) for n in dirs2 + files2)
        raise SystemExit(f"unexpected staged path: {rel} (prefix={prefix!r}, pkg_root entries={entries[:50]})")

def normalize(info):
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = epoch
    return info

entries = [(top, prefix)]
for root, dirs, files in os.walk(top):
    dirs.sort()
    files.sort()
    for name in dirs + files:
        full = os.path.join(root, name)
        rel = os.path.join(prefix, os.path.relpath(full, top))
        entries.append((full, rel))

# Include parent directories leading to the prefix.
parent = ""
for part in prefix.split("/"):
    parent = os.path.join(parent, part) if parent else part
    if parent == prefix:
        break
    full = os.path.join(pkg_root, parent)
    if os.path.isdir(full):
        entries.append((full, parent))
entries.sort(key=lambda item: item[1].count("/"))

with open(tar_path, "wb") as raw:
    with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0, compresslevel=9) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tf:
            for full, rel in entries:
                tf.add(full, arcname=rel, recursive=False, filter=normalize)

parents = set()
parent = ""
for part in prefix.split("/"):
    parent = os.path.join(parent, part) if parent else part
    parents.add(parent)
parents.discard(prefix)

with tarfile.open(tar_path, mode="r:gz") as tf:
    names = tf.getnames()
    for name in names:
        if name in parents:
            continue
        if name != prefix and not name.startswith(prefix + "/"):
            raise SystemExit(f"archive has entry outside prefix: {name}")
    if not any(name == prefix + "/bin/fuse2fs" for name in names):
        raise SystemExit("archive missing bin/fuse2fs")
    if not any(name.startswith(prefix + "/lib/libfuse3.so.") for name in names):
        raise SystemExit("archive missing dynamic libfuse3")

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

echo "Staged $tar_path and $dist_dir/SHA256SUMS"
