#!/usr/bin/env python3
"""Create a deterministic legacy ipk archive (ar + two gzip tarballs)."""

import gzip
import io
import os
import stat
import sys
import tarfile


def fail(message):
    print(f"ipk_archive.py: {message}", file=sys.stderr)
    raise SystemExit(1)


def add_tree(tar, source_dir, relative=""):
    directory = os.path.join(source_dir, relative) if relative else source_dir
    for name in sorted(os.listdir(directory)):
        child_relative = os.path.join(relative, name) if relative else name
        child = os.path.join(source_dir, child_relative)
        st = os.lstat(child)
        arcname = "./" + child_relative.replace(os.sep, "/")

        info = tarfile.TarInfo(arcname)
        info.mtime = TAR_MTIME
        info.uid = 0
        info.gid = 0
        info.uname = "root"
        info.gname = "root"

        if stat.S_ISLNK(st.st_mode):
            info.type = tarfile.SYMTYPE
            info.linkname = os.readlink(child)
            info.mode = 0o777
            info.size = 0
            tar.addfile(info)
        elif stat.S_ISDIR(st.st_mode):
            info.type = tarfile.DIRTYPE
            info.mode = stat.S_IMODE(st.st_mode)
            info.size = 0
            info.name = arcname + "/"
            tar.addfile(info)
            add_tree(tar, source_dir, child_relative)
        elif stat.S_ISREG(st.st_mode):
            info.type = tarfile.REGTYPE
            info.mode = stat.S_IMODE(st.st_mode)
            info.size = st.st_size
            with open(child, "rb") as source:
                tar.addfile(info, source)
        else:
            fail(f"unsupported file type in package tree: {child}")


def tar_gz_bytes(source_dir, epoch):
    output = io.BytesIO()
    with gzip.GzipFile(
        filename="",
        mode="wb",
        fileobj=output,
        compresslevel=9,
        mtime=0,
    ) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tar:
            add_tree(tar, source_dir)
    return output.getvalue()


def ar_member(name, data):
    encoded_name = (name + "/").encode("ascii")
    if len(encoded_name) > 16:
        fail(f"ar member name is too long: {name}")
    header = (
        encoded_name.ljust(16, b" ")
        + b"0".ljust(12)
        + b"0".ljust(6)
        + b"0".ljust(6)
        + b"100644".ljust(8)
        + str(len(data)).encode("ascii").ljust(10)
        + b"`\n"
    )
    if len(header) != 60:
        fail("internal ar header size error")
    padding = b"\n" if len(data) % 2 else b""
    return header + data + padding


def main():
    global TAR_MTIME

    if len(sys.argv) != 5:
        fail("usage: ipk_archive.py <control-dir> <data-dir> <debian-binary> <output-ipk>")
    control_dir, data_dir, debian_binary, output_ipk = sys.argv[1:]
    try:
        TAR_MTIME = int(os.environ.get("SOURCE_DATE_EPOCH", "0"))
    except ValueError:
        fail("SOURCE_DATE_EPOCH must be an integer")
    if TAR_MTIME < 0:
        fail("SOURCE_DATE_EPOCH must not be negative")

    with open(debian_binary, "rb") as handle:
        debian_binary_data = handle.read()
    if debian_binary_data != b"2.0\n":
        fail("debian-binary must contain '2.0\\n'")

    members = [
        ("debian-binary", debian_binary_data),
        ("control.tar.gz", tar_gz_bytes(control_dir, TAR_MTIME)),
        ("data.tar.gz", tar_gz_bytes(data_dir, TAR_MTIME)),
    ]

    with open(output_ipk, "wb") as output:
        output.write(b"!<arch>\n")
        for name, data in members:
            output.write(ar_member(name, data))


if __name__ == "__main__":
    main()
