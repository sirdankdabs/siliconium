"""Offline watchdog regression for the bounded loops in the packaged GS shader."""
import re
import sys
from pathlib import Path


def check(patch):
    file = "runtime/src/gs/gpu/metal_gs.metal"
    diff = patch.split("+++ b/" + file + "\n", 1)[1].split("\ndiff --git ", 1)[0]
    source = "\n".join(line[1:] for line in diff.splitlines() if line.startswith("+"))
    source = re.sub(r"//[^\n]*|/\*.*?\*/", "", source, flags=re.S)
    if "constant uint CLUT_CHUNK = 16u;" not in source or "kernel void load_clut(" not in source:
        raise ValueError("Missing palette kernel or changed palette loop cap")
    # The parallel palette kernel has no loop or inter-group dependency.
    # Its upper half must come from the input slot, never the preceding group.
    palette = source.split("kernel void palettes32(", 1)
    if len(palette) != 2 or "constant uint CLUT_ENTRIES = 512u;" not in source:
        raise ValueError("Missing parallel palette path or changed slot width")
    body = palette[1].split("}", 1)[0]
    if (re.search(r"\b(?:for|while|do)\b", body) or
            "clut[dst + k + 256u] = clut[data[start] * CLUT_ENTRIES + k + 256u];" not in body):
        raise ValueError("Review parallel palette synchronization")
    upload = source.split("kernel void upload(", 1)[1].split("kernel void copy_read(", 1)[0]
    # Whole-word writes must never run on a partial GS block. The scalar
    # fallback still preserves the other bits in a shared destination.
    for guard in ("format == PSMT4 || format == PSMT8",
                  "((rrw | data[r + 3u]) & (width - 1u)) == 0u",
                  "(data[r + 4u] & 15u) == 0u", "data[r + 6u] == 0u",
                  "data[r + 7u] % (rrw * 16u) == 0u", "data[r + 9u] == 0u",
                  "(info & 255u) == bits", "write_pixel(vram, tables, psm"):
        if guard not in upload:
            raise ValueError("Missing packed upload guard or fallback " + guard)
    # Require explicit review if new loops are introduced. A launch on a
    # real GPU is never the first line of defence against an infinite loop.
    bounds = {
        "uint lane = 0u; lane < 8u && lane < lanes; ++lane",
        "uint k = 0u; k < min(SCALE * SCALE, 16u); ++k",
        "uint k = 0; k < min(SCALE * SCALE, 16u); ++k",
        "uint step = 0; step < 32u && hi - lo > 1u; ++step",
        "uint back = 0; back < 512u && m > 0u && (m0 == CLUT_NONE || m1 == CLUT_NONE); ++back",
        "uint i = 0u; i < 4u; ++i",
        "uint n = c; n < end && n - c < CLUT_CHUNK; ++n",
        "int j = max(-3, 1 - n); j <= min(4, n); ++j",
        "int i = max(-3, 1 - n); i <= min(4, n); ++i",
        "uint i = 0u; i < min(levels, 2u); ++i",
        "int offset = -1; offset <= 1; ++offset",
        "uint idx = 0; idx < min(count, 65536u); ++idx",
        "uint i = 0u; i < min(count, 65536u); ++i",
        "int j = 0; j < min(6, n.y); ++j",
        "int i = 0; i < min(6, n.x); ++i",
    }
    for loop in re.finditer(r"\b(?:for|while|do)\b", source):
        line = source[loop.start():].splitlines()[0]
        if not any(line.startswith("for (" + limit + ")") for limit in bounds):
            raise ValueError("Review the Metal loop bound before running the GPU: " + line)


if __name__ == "__main__":
    check(Path(sys.argv[1]).read_text())
