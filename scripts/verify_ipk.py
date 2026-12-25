#!/usr/bin/env python3
"""Validate the generated legacy ipk container without external ar/tar tools."""

import io
import os
import sys
import tarfile


def fail(message):
    print(f"verify_ipk.py: {message}", file=sys.stderr)
    raise SystemExit(1)


def read_ar(path):
    with open(path, "rb") as handle:
        data = handle.read()
    if not data.startswith(b"!<arch>\n"):
        fail("missing ar magic")
    members = []
    offset = 8
    while offset < len(data):
        if offset + 60 > len(data):
            fail("truncated ar header")
        header = data[offset:offset + 60]
        if header[58:60] != b"`\n":
            fail("invalid ar header terminator")
        name = header[:16].decode("ascii").rstrip()
        if name.endswith("/"):
            name = name[:-1]
        try:
            size = int(header[48:58].decode("ascii").strip())
        except ValueError:
            fail("invalid ar member size")
        offset += 60
        if offset + size > len(data):
            fail(f"truncated ar member: {name}")
        payload = data[offset:offset + size]
        offset += size + (size % 2)
        if offset > len(data):
            fail("truncated ar padding")
        members.append((name, payload))
    return members


def normalize_member_name(name):
    if name.startswith("/") or name.startswith("../"):
        fail(f"unsafe archive path: {name}")
    normalized = name
    while normalized.startswith("./"):
        normalized = normalized[2:]
    normalized = normalized.rstrip("/")
    if not normalized or ".." in normalized.split("/"):
        fail(f"unsafe archive path: {name}")
    return normalized


def read_tar_gz(payload, label):
    try:
        archive = tarfile.open(fileobj=io.BytesIO(payload), mode="r:gz")
    except (tarfile.TarError, OSError) as exc:
        fail(f"{label} is not a valid gzip tar: {exc}")
    with archive:
        result = {}
        for info in archive.getmembers():
            name = normalize_member_name(info.name)
            if name in result:
                fail(f"duplicate {label} entry: {name}")
            payload_bytes = None
            if info.isfile():
                handle = archive.extractfile(info)
                payload_bytes = handle.read() if handle is not None else None
            result[name] = (info, payload_bytes)
        return result


def read_text(members, name, label):
    if name not in members:
        fail(f"missing {label} file: {name}")
    info, data = members[name]
    if not info.isfile() or data is None:
        fail(f"{label} entry is not a regular file: {name}")
    return data.decode("utf-8", errors="replace")


def check_common_fields(fields, expected_arch, expected_version, expected_section="net"):
    if fields.get("Architecture") != expected_arch:
        fail(f"control Architecture is not {expected_arch}")
    if fields.get("Version") != expected_version:
        fail(f"control Version is not {expected_version}")
    if fields.get("Section") != expected_section:
        fail(f"control Section is not {expected_section}")


def check_required_data(data, executables, files):
    for name in executables:
        if name not in data:
            fail(f"missing data file: {name}")
        info, _ = data[name]
        if not info.isfile() or not (info.mode & 0o111):
            fail(f"data file is not executable: {name}")

    for name in files:
        if name not in data or not data[name][0].isfile():
            fail(f"missing data file: {name}")


def check_no_runtime_libs(data):
    for name in data:
        base = os.path.basename(name)
        if base.startswith(("libz.so", "libc.so", "libm.so", "libpthread.so",
                            "librt.so", "libdl.so", "libutil.so", "libresolv.so",
                            "libcrypto.so", "libssl.so", "libpam.so", "ld-linux")):
            fail(f"runtime library unexpectedly bundled: {name}")


def verify_dropbear(control, fields, data):
    if fields.get("Package") != "dropbear":
        fail("control Package is not dropbear")
    if fields.get("Depends") != "zlib":
        fail("control Depends is not zlib")

    conffiles = read_text(control, "conffiles", "control")
    if conffiles.splitlines() != ["/etc/config/dropbear"]:
        fail("unexpected conffiles content")
    postinst_info, _ = control["postinst"]
    if not (postinst_info.mode & 0o111):
        fail("control postinst is not executable")

    check_required_data(
        data,
        ["usr/sbin/dropbear", "etc/init.d/dropbear"],
        ["etc/config/dropbear", "lib/upgrade/keep.d/dropbear"],
    )

    expected_links = {
        "usr/bin/dbclient": "../sbin/dropbear",
        "usr/bin/dropbearkey": "../sbin/dropbear",
    }
    for name, target in expected_links.items():
        if name not in data:
            fail(f"missing symlink: {name}")
        info, _ = data[name]
        if not info.issym() or info.linkname != target:
            fail(f"wrong symlink target for {name}")

    if "etc/dropbear" not in data:
        fail("missing etc/dropbear directory")
    key_dir_info, _ = data["etc/dropbear"]
    if not key_dir_info.isdir() or (key_dir_info.mode & 0o777) != 0o700:
        fail("etc/dropbear must be a 0700 directory")


def verify_rtp2httpd(control, fields, data):
    if fields.get("Package") != "rtp2httpd":
        fail("control Package is not rtp2httpd")
    if fields.get("Depends"):
        fail("control Depends must be empty")
    if fields.get("License") != "GPL-2.0-or-later":
        fail("control License is not GPL-2.0-or-later")

    conffiles = read_text(control, "conffiles", "control")
    if conffiles.splitlines() != ["/etc/config/rtp2httpd", "/etc/rtp2httpd.conf"]:
        fail("unexpected conffiles content")
    if "postinst" in control:
        info, _ = control["postinst"]
        if not info.isfile() or not (info.mode & 0o111):
            fail("control postinst is not executable")

    check_required_data(
        data,
        ["usr/bin/rtp2httpd", "etc/init.d/rtp2httpd"],
        [
            "etc/config/rtp2httpd",
            "etc/rtp2httpd.conf",
            "lib/upgrade/keep.d/rtp2httpd",
        ],
    )


def verify_openssh_sftp_server(control, fields, data):
    if fields.get("Package") != "openssh-sftp-server":
        fail("control Package is not openssh-sftp-server")
    if fields.get("Depends"):
        fail("control Depends must be empty")
    if fields.get("License") != "BSD-2-Clause BSD-3-Clause ISC":
        fail("control License is not BSD-2-Clause BSD-3-Clause ISC")
    if "conffiles" in control:
        fail("openssh-sftp-server must not contain conffiles")
    if "postinst" in control:
        fail("openssh-sftp-server must not contain postinst")

    check_required_data(data, ["usr/lib/sftp-server"], [])

    link = "usr/libexec/sftp-server"
    if link not in data:
        fail(f"missing symlink: {link}")
    info, _ = data[link]
    if not info.issym() or info.linkname != "../lib/sftp-server":
        fail("wrong symlink target for usr/libexec/sftp-server")


def verify_busybox(control, fields, data):
    if fields.get("Package") != "busybox":
        fail("control Package is not busybox")
    if fields.get("Depends"):
        fail("control Depends must be empty")
    if fields.get("Essential") != "yes":
        fail("control Essential is not yes")
    if fields.get("License") != "GPL-2.0-only":
        fail("control License is not GPL-2.0-only")
    if "conffiles" in control:
        fail("busybox must not contain conffiles")
    if "postinst" in control:
        fail("busybox must not contain postinst")
    if "etc/busybox.conf" in data:
        fail("busybox must not install /etc/busybox.conf")

    check_required_data(data, ["bin/busybox"], [])

    applets_file = os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "busybox-applets.txt"
    )
    if not os.path.isfile(applets_file):
        fail(f"missing applet manifest: {applets_file}")
    with open(applets_file, encoding="utf-8") as handle:
        applets = [
            line.strip() for line in handle if line.strip() and not line.startswith("#")
        ]

    expected_targets = {
        "bin": "busybox",
        "sbin": "../bin/busybox",
        "usr/bin": "../../bin/busybox",
        "usr/sbin": "../../bin/busybox",
    }
    for applet in applets:
        found = None
        for directory in expected_targets:
            name = f"{directory}/{applet}"
            if name in data:
                if found is not None:
                    fail(f"duplicate applet entry: {applet}")
                found = (name, directory)
        if found is None:
            fail(f"missing requested applet: {applet}")
        name, directory = found
        info, _ = data[name]
        if not info.issym() or info.linkname != expected_targets[directory]:
            fail(f"wrong applet symlink target for {name}")


def verify_opkg(control, fields, data):
    if fields.get("Package") != "opkg":
        fail("control Package is not opkg")
    if fields.get("Depends"):
        fail("control Depends must be empty")
    if fields.get("Essential") != "yes":
        fail("control Essential is not yes")
    if fields.get("License") != "GPL-2.0":
        fail("control License is not GPL-2.0")
    for script in ("preinst", "postinst", "prerm", "postrm"):
        if script in control:
            fail(f"opkg must not contain {script}")

    conffiles = read_text(control, "conffiles", "control")
    if conffiles.splitlines() != ["/etc/opkg.conf", "/etc/opkg/customfeeds.conf"]:
        fail("unexpected conffiles content")

    check_required_data(
        data,
        ["bin/opkg", "usr/sbin/opkg-key", "etc/uci-defaults/20_migrate-feeds"],
        [
            "etc/opkg.conf",
            "etc/opkg/customfeeds.conf",
            "etc/opkg/distfeeds.conf",
            "lib/upgrade/keep.d/opkg",
        ],
    )

    keys_dir = "etc/opkg/keys"
    if keys_dir not in data or not data[keys_dir][0].isdir():
        fail("missing etc/opkg/keys directory")

    config = read_text(data, "etc/opkg.conf", "data").splitlines()
    if "option check_signature 1" not in config:
        fail("opkg.conf does not enable signature checking")
    if "arch armel 100" not in config:
        fail("opkg.conf does not declare arch armel")

    distfeeds = read_text(data, "etc/opkg/distfeeds.conf", "data")
    if not any(line.startswith("src/gz ") for line in distfeeds.splitlines()):
        fail("distfeeds.conf has no feeds")

    keep = read_text(data, "lib/upgrade/keep.d/opkg", "data")
    if keep.splitlines() != ["/etc/opkg/keys/"]:
        fail("unexpected keep.d content")

    key_helper = read_text(data, "usr/sbin/opkg-key", "data")
    if "/etc/opkg/keys" not in key_helper or "usign -V" not in key_helper:
        fail("opkg-key does not implement usign verification")

    migrate = read_text(data, "etc/uci-defaults/20_migrate-feeds", "data")
    if "customfeeds.conf" not in migrate:
        fail("20_migrate-feeds does not migrate feeds")


def main():
    if len(sys.argv) not in (4, 5):
        fail("usage: verify_ipk.py <ipk> <expected-arch> <expected-version> [profile]")
    ipk_path, expected_arch, expected_version = sys.argv[1:4]
    profile = sys.argv[4] if len(sys.argv) == 5 else "dropbear"

    members = read_ar(ipk_path)
    names = [name for name, _ in members]
    expected_names = ["debian-binary", "control.tar.gz", "data.tar.gz"]
    if names != expected_names:
        fail(f"unexpected ar members: {names}")

    member_map = dict(members)
    if member_map["debian-binary"] != b"2.0\n":
        fail("debian-binary does not contain '2.0\\n'")

    control = read_tar_gz(member_map["control.tar.gz"], "control.tar.gz")
    control_text = read_text(control, "control", "control")
    fields = {}
    for line in control_text.splitlines():
        if not line or line[0] in " \t":
            continue
        if ":" not in line:
            fail(f"malformed control line: {line}")
        key, value = line.split(":", 1)
        fields[key] = value.strip()

    section = "base" if profile in ("busybox", "opkg") else "net"
    check_common_fields(fields, expected_arch, expected_version, section)
    data = read_tar_gz(member_map["data.tar.gz"], "data.tar.gz")

    if profile == "dropbear":
        verify_dropbear(control, fields, data)
    elif profile == "rtp2httpd":
        verify_rtp2httpd(control, fields, data)
    elif profile == "openssh-sftp-server":
        verify_openssh_sftp_server(control, fields, data)
    elif profile == "busybox":
        verify_busybox(control, fields, data)
    elif profile == "opkg":
        verify_opkg(control, fields, data)
    else:
        fail(f"unknown package profile: {profile}")

    check_no_runtime_libs(data)

    print(f"IPK verified: {os.path.basename(ipk_path)} ({expected_arch}, {expected_version})")


if __name__ == "__main__":
    main()
