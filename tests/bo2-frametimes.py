#!/usr/bin/env python3
"""Summarize a contiguous in-map selection of Metal HUD log lines."""
import argparse
import math
import statistics


def frames(lines):
    last = None
    drift = 0
    for number, line in enumerate(lines, 1):
        if "metal-HUD:" not in line:
            continue
        payload = line.partition("metal-HUD:")[2].strip().rstrip(",")
        try:
            fields = payload.split(",")
            index = int(fields[0])
            pairs = list(map(float, fields[3:]))
        except ValueError:
            raise ValueError(f"Line {number} has unreadable or redacted HUD data") from None
        if not pairs or len(pairs) % 2:
            raise ValueError(f"Line {number} has incomplete HUD data")
        # Metal can move one pair across a batch boundary. Accept only
        # balanced shifts, never a missing batch, duplicate or final gap.
        if last is not None:
            drift += index - last - len(pairs) // 2
            if index <= last or abs(drift) > 1:
                raise ValueError(f"Frame gap or duplicate at line {number}. Use one continuous run.")
        last = index
        for interval, gpu in zip(pairs[::2], pairs[1::2]):
            if not (math.isfinite(interval) and interval > 0 and math.isfinite(gpu) and gpu >= 0):
                raise ValueError(f"Invalid interval or GPU time at line {number}")
            yield interval, gpu
    if drift:
        raise ValueError("Unbalanced HUD frame count. Check the first and last batches.")


def summarize(samples, hz):
    if not samples:
        raise ValueError("No Metal HUD frames found")
    intervals, gpu = map(sorted, zip(*samples))
    count = len(samples)

    def percentile(values, fraction):
        return values[math.ceil(count * fraction) - 1]

    def low(fraction):
        return 1000 / statistics.mean(intervals[-math.ceil(count * fraction):])

    mean = statistics.mean(intervals)
    print(f"{count} frames over {sum(intervals)/1000:.3f} s at {hz:g} Hz")
    print(f"FPS mean {1000/mean:.2f}   1% low {low(.01):.2f}   0.1% low {low(.001):.2f}")
    print(f"Interval ms mean {mean:.3f}   max {intervals[-1]:.3f}")
    for name, values in (("Interval", intervals), ("GPU", gpu)):
        print(name, "ms", "   ".join(f"p{p:g} {percentile(values, p/100):.3f}"
                                      for p in (50, 95, 99, 99.9)))
    slow = sum(x > 1500 / hz for x in intervals)
    print(f"Intervals over 1.5 refresh periods {slow} ({slow/count:.2%})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=argparse.FileType("r", encoding="utf-8", errors="replace"))
    parser.add_argument("--hz", type=float, required=True, help="Active display refresh rate")
    args = parser.parse_args()
    if not math.isfinite(args.hz) or args.hz <= 0:
        parser.error("Provide a positive refresh rate")
    try:
        summarize(list(frames(args.log)), args.hz)
    except ValueError as error:
        parser.error(str(error))
