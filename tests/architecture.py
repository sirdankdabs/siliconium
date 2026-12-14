"""Report actual container architectures, without executing or following installed files."""
import argparse
import struct
from pathlib import Path

MAC = {7: "i386", 12: "arm", 0x01000007: "x86_64", 0x0100000c: "arm64"}
PE = {0x14c: "i386", 0x8664: "x86_64", 0xaa64: "arm64", 0xa641: "arm64ec", 0xa64e: "arm64x"}


def identify(path):
    with path.open("rb") as f:
        header = f.read(64)
        if len(header) < 8:
            return None
        magic = header[:4]
        if magic in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
            cpu, = struct.unpack_from("<I", header, 4)
            return ("Mach-O", MAC.get(cpu, hex(cpu)))
        if magic in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
            count, = struct.unpack_from(">I", header, 4)
            if not 1 <= count <= 16:
                return None
            size = 20 if magic[-1] == 190 else 32
            f.seek(8)
            cpus = [struct.unpack_from(">I", f.read(size))[0] for _ in range(count)]
            return ("Mach-O", "+".join(MAC.get(c, hex(c)) for c in cpus))
        if header.startswith(b"MZ") and len(header) == 64:
            offset, = struct.unpack_from("<I", header, 60)
            f.seek(offset)
            pe = f.read(264)
            if pe[:4] == b"PE\0\0" and len(pe) >= 26:
                machine, = struct.unpack_from("<H", pe, 4)
                directory = 24 + (112 if pe[24:26] == b"\x0b\x02" else 96) + 14 * 8
                clr = len(pe) >= directory + 8 and any(pe[directory:directory+8])
                return ("PE+CLR" if clr else "PE", PE.get(machine, hex(machine)))
        if header.startswith(b"#!"):
            return ("Script", header.splitlines()[0][2:].decode("ascii", errors="replace").strip())
        if magic == b"\x7fELF":
            return ("ELF", {62: "x86_64", 183: "arm64"}.get(int.from_bytes(header[18:20], "little"), "unknown"))
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("roots", type=Path, nargs="+")
    args = parser.parse_args()
    print("Root\tFormat\tArchitecture or interpreter\tPath")
    for root in args.roots:
        if not root.is_dir():
            parser.error(f"Missing root {root.name}")
        for p in sorted(root.rglob("*")):
            if p.is_symlink() or not p.is_file():
                continue
            result = identify(p)
            if result:
                print(root.name, *result, p.relative_to(root), sep="\t")


if __name__ == "__main__":
    main()
