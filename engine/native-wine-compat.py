#!/usr/bin/env python3
"""Build or verify the pre-macOS-27 variant of the pinned native Wine module.

The equivalent source fix is kit/patches/wine-ntdll-pipe2.patch. This Wine
build includes game-specific changes not present in the base engine's source.
Reuse its own pipe + fcntl(FD_CLOEXEC) branches without replacing that engine.
Only run at development/build time. Never modify an installed binary in place.
"""
import argparse
import hashlib
from pathlib import Path
import struct
import subprocess
import tempfile

SOURCE_SHA = "f3e5dfa10a5f212f2db6d7c1f3e64aa95bb95203c9bfaa886f9d5d7d3e3be8c4"
# Offsets in this thin x86_64 Mach-O, where __TEXT starts at 0. Each target
# is the start of the original fallback (including reload of the fd array).
FALLBACKS = ((0x2464C, 0x24656), (0x2526F, 0x25279), (0x327BA, 0x327DE))


def verify(module):
    subprocess.run(["codesign", "--verify", "--strict", str(module)], check=True)
    asm = subprocess.check_output(["otool", "-arch", "x86_64", "-tvV", str(module)], text=True)
    if "stub for: _pipe2" in asm or "stub for: _dup3" in asm:
        raise SystemExit("Unexpected macOS 27 call in legacy Wine")
    if asm.count("stub for: _pipe\n") < 3:
        raise SystemExit("Missing Wine pipe fallbacks")


def variant(source):
    data = bytearray(source.read_bytes())
    if hashlib.sha256(data).hexdigest() != SOURCE_SHA:
        raise SystemExit("Native Wine changed. Review the pipe2 source guard before shipping.")
    for offset, fallback in FALLBACKS:
        if data[offset:offset+5] != struct.pack("<Bi", 0xE8, 0x6E804 - offset - 5):
            raise SystemExit("Unexpected pipe2 call")
        data[offset:offset+5] = struct.pack("<Bi", 0xE9, fallback - offset - 5)
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kit", type=Path)
    parser.add_argument("--generate", action="store_true")
    args = parser.parse_args()
    root = args.kit / "payload/bo7/native-wine"
    source = root / "x86_64-unix/ntdll.so"
    target = root / "pre27/ntdll.so"
    expected = variant(source)
    if args.generate:
        target.parent.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
            staged = Path(tmp) / "ntdll.so"
            staged.write_bytes(expected)
            staged.chmod(0o755)
            subprocess.run(["codesign", "-fs", "-", str(staged)], check=True)
            verify(staged)
            staged.replace(target)
    verify(target)
    # Codesign may update load commands and the signature in __LINKEDIT.
    # Require every byte in the executable section to match this variant.
    info = subprocess.check_output(["otool", "-l", str(source)], text=True)
    section = info.split("sectname __text\n", 1)[1].split("sectname", 1)[0]
    fields = dict(line.split()[:2] for line in section.splitlines() if len(line.split()) >= 2)
    start, size = int(fields["offset"]), int(fields["size"], 0)
    if size < FALLBACKS[-1][1] or target.read_bytes()[start:start+size] != expected[start:start+size]:
        raise SystemExit("Legacy Wine code does not match the expected fallback variant")
    print("Verified native Wine and the three pre-27 fallback paths")


if __name__ == "__main__":
    main()
