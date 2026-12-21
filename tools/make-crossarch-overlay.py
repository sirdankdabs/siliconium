#!/usr/bin/env python3
"""Build the CrossArchitecture overlay on a Mac with the command line tools.

Install bsdiff4==1.4.4 in a temporary Python environment, then run
    python3 tools/make-crossarch-overlay.py BASE.tar.xz FULL.tar.xz OUTPUT.tar.xz
BASE is the unmodified Wine download shared by all four launchers. FULL is
the optimized Wine overlay before conversion, with no Apple components.
"""

import argparse
import hashlib
import io
from pathlib import Path
import subprocess
import tarfile
from tempfile import TemporaryDirectory

import bsdiff4


BASE_SHA256 = "8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
UNIX = Path("lib/wine/aarch64-unix")
PATCHED = {UNIX / (name + ".so") for name in (
    "dnsapi", "mountmgr", "nsiproxy", "ntdll", "opengl32", "winebus",
    "winecoreaudio", "winevulkan", "ws2_32",
)}
STRIPPED = {UNIX / "win32u.so", UNIX / "winemac.so", Path("bin/wineserver")}


def strip_debug(file):
    def text():
        dump = subprocess.check_output(["/usr/bin/otool", "-s", "__TEXT", "__text", file])
        return dump.split(b"\n", 1)[1]

    before = text()
    subprocess.run(["/usr/bin/strip", "-S", file], check=True)
    subprocess.run(["/usr/bin/codesign", "-fs", "-", file], check=True)
    if not before or before != text():
        raise ValueError(f"Changed instructions in {file.name}")


def build(base, full, output, temp):
    if hashlib.sha256(base.read_bytes()).hexdigest() != BASE_SHA256:
        raise ValueError("Unexpected Wine base archive")
    subprocess.run(["/usr/bin/tar", "-xJf", base, "-C", temp], check=True)
    stock, = temp.glob("*/lib/wine/aarch64-unix")
    files = temp / "optimized"
    files.mkdir()
    checks = {"base": [], "deltas": [], "output": []}

    def checksum(group, name, data):
        checks[group].append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")

    with tarfile.open(full, "r|xz") as source, tarfile.open(output, "x:xz", format=tarfile.USTAR_FORMAT) as dest:
        def add(name, mode, data=None):
            # Drop builder uid, account, provenance xattrs and timestamps.
            entry = tarfile.TarInfo("./" + str(name) if name != Path(".") else ".")
            entry.mode = mode
            if data is None:
                entry.type = tarfile.DIRTYPE
                dest.addfile(entry)
            else:
                if b"/Users/" in data or b"-Users-" in data:
                    raise ValueError(f"Builder path in {name}")
                entry.size = len(data)
                dest.addfile(entry, io.BytesIO(data))

        seen = set()
        for member in source:
            name = Path(member.name)
            if name.is_absolute() or ".." in name.parts or name in seen:
                raise ValueError(f"Invalid member {name}")
            seen.add(name)
            if member.isdir():
                add(name, member.mode)
                continue
            if not member.isfile():
                raise ValueError(f"Expected a regular file for {name}")
            data = source.extractfile(member).read()
            if name in PATCHED | STRIPPED:
                file = files / name.name
                file.write_bytes(data)
                file.chmod(member.mode)
                if name in STRIPPED:
                    strip_debug(file)
                    data = file.read_bytes()
                subprocess.run(["/usr/bin/codesign", "--verify", "--strict", file], check=True)
            checksum("output", name, data)
            if name in PATCHED:
                old = (stock / name.name).read_bytes()
                delta = bsdiff4.diff(old, data)
                if member.mode != 0o700 or not delta.startswith(b"BSDIFF40") or bsdiff4.patch(old, delta) != data:
                    raise ValueError(f"Unexpected patch or permissions for {name}")
                patch = Path("patches") / (name.name + ".bsdiff")
                checksum("base", name, old)
                checksum("deltas", patch, delta)
                add(patch, 0o644, delta)
            else:
                add(name, member.mode, data)
        if (PATCHED | STRIPPED) - seen:
            raise ValueError("Incomplete Wine overlay")
        for group, lines in checks.items():
            add(f"patches/{group}.sha256", 0o644, "".join(sorted(lines)).encode())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("base", "full", "output"):
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(dir=args.output.parent) as work:
        candidate = Path(work) / "overlay.tar.xz"
        build(args.base, args.full, candidate, Path(work))
        if args.output.resolve() in {args.full.resolve(), args.base.resolve()}:
            raise ValueError("Use a separate output filename")
        candidate.replace(args.output)
