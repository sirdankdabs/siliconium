#!/bin/bash
# Offline regression suite for Call of Duty 3 Saint-Lô checkpoints, PS2STATE
# validation, isolated practice memory card, and corrupt-state recovery.
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
scratch=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}
tmp=$(mktemp -d "${scratch%/}/cod3-checkpoint.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export SIL_HOME="$tmp/checkpoint home"

if [ -z "${KIT:-}" ]; then
    KIT="$tmp/Contents/Resources/kit"
    mkdir -p "$KIT" "$tmp/Contents/Helpers"
    cp "$base"/kit/cod3*.sh "$KIT"
    cp "$base/kit/cod3-native.py" "$KIT"
    cp -R "$base/kit/cod3-patches" "$KIT/"
    swiftc -O "$base/app/Sources/Siliconium/COD3Files.swift" "$base/app/COD3Disc/main.swift" \
        -o "$tmp/Contents/Helpers/COD3Disc"
fi

. "$KIT/cod3.sh"

make_state() {
    local out=$1 version=${2:-13} bad_tail=${3:-0} short=${4:-0}
    /usr/bin/python3 -I - "$out" "$version" "$bad_tail" "$short" <<'PY'
import struct, sys
path, ver, bad_tail, short = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
with open(path, "wb") as f:
    f.write(b"PS2STATE" + struct.pack("<I", ver) + b"ee\x00\x00\x00\x00\x00\x00")
    if not short:
        f.seek(12 + 8 + (32 * 1024 * 1024))
    f.write(b"bad\x00\x00\x00\x00\x00" if bad_tail else b"end\x00\x00\x00\x00\x00")
PY
}

# Build a minimal synthetic ISO whose ELF XOR CRC is exactly 0x5E843024 so the
# real COD3Disc helper accepts --screen wide offline.
make_us_iso() {
    /usr/bin/python3 -I - "$1" <<'PY'
import struct, sys
b = bytearray(20 * 2048)
pvd, root, boot, elf = 16 * 2048, 17 * 2048, 18 * 2048, 19 * 2048
def put(off, data): b[off:off + len(data)] = data
def entry(pos, name, sector, size):
    fn = (name + ";1").encode()
    b[pos] = 46
    b[pos + 2] = sector
    b[pos + 10] = size & 0xFF
    b[pos + 11] = (size >> 8) & 0xFF
    b[pos + 32] = len(fn)
    put(pos + 33, fn)
put(pvd, bytes([1]) + b"CD001" + bytes([1]))
b[pvd + 80] = 20
b[pvd + 129] = 8
b[pvd + 158] = 17
b[pvd + 166] = 92
cmd = b"BOOT2 = cdrom0:\\SLUS_214.26;1"
entry(root, "SYSTEM.CNF", 18, len(cmd))
entry(root + 46, "SLUS_214.26", 19, 256)
put(boot, cmd)
put(elf, bytes([0x7f, 69, 76, 70, 1, 1, 1]))
put(elf + 16, bytes([2, 0, 8, 0, 1, 0, 0, 0, 8, 0, 16, 0, 52]))
put(elf + 40, bytes([52, 0, 32, 0, 1]))
put(elf + 52, bytes([1, 0, 0, 0, 128, 0, 0, 0, 0, 0, 16]))
put(elf + 68, bytes([64, 0, 0, 0, 64, 0, 0, 0, 5]))
# Adjust the last 4-byte word in the ELF payload so XOR CRC == 0x5E843024.
crc = 0
for off in range(0, 252, 4):
    (w,) = struct.unpack_from("<I", b, elf + off)
    crc ^= w
struct.pack_into("<I", b, elf + 252, crc ^ 0x5E843024)
open(sys.argv[1], "wb").write(b)
PY
}

# 1. PS2STATE structural validation
make_state "$tmp/valid-v13.state" 13 0 0
validate_ps2state "$tmp/valid-v13.state"
make_state "$tmp/valid-v4.state" 4 0 0
validate_ps2state "$tmp/valid-v4.state"
make_state "$tmp/bad-ver-low.state" 3 0 0
if validate_ps2state "$tmp/bad-ver-low.state"; then exit 1; fi
make_state "$tmp/bad-ver-high.state" 14 0 0
if validate_ps2state "$tmp/bad-ver-high.state"; then exit 1; fi
make_state "$tmp/bad-tail.state" 13 1 0
if validate_ps2state "$tmp/bad-tail.state"; then exit 1; fi
make_state "$tmp/truncated.state" 13 0 1
if validate_ps2state "$tmp/truncated.state"; then exit 1; fi
ln -s "$tmp/valid-v13.state" "$tmp/symlink.state"
if validate_ps2state "$tmp/symlink.state"; then exit 1; fi
echo "PASS PS2STATE structural validation"

# 2. Compatibility gate checks (revision, display, fps, hwdraw)
revision=SLUS-21426_5E843024
PS2_GPU_HW=0
require_native_checkpoint 0 wide
require_native_checkpoint 0 ultrawide
require_native_checkpoint 0 21:9
require_native_checkpoint 0 32:9
for combo in "SLUS-21426_5E843024:1:wide:0" "SLUS-21426_5E843024:0:original:0" \
             "SLUS-21426_5E843024:0:fill:0" "SLUS-21426_5E843024:0:wide:1" \
             "SLES-54167_247F025E:0:wide:0"; do
    IFS=: read -r r f d hw <<< "$combo"
    if (revision=$r PS2_GPU_HW=$hw require_native_checkpoint "$f" "$d") 2>/dev/null; then exit 1; fi
done
echo "PASS compatibility gates"

# 3. End-to-end checkpoint generation, warm reuse, receipt invalidation,
#    corrupt checkpoint auto-recovery, symlink rejection, and campaign isolation.
iso="$tmp/Call of Duty 3 (USA).iso"
make_us_iso "$iso"
native_dir="$root/native/SLUS-21426_5E843024"
ckpt_dir="$root/checkpoints/native/SLUS-21426_5E843024"
mkdir -p "$native_dir/Call of Duty 3.app/Contents/MacOS" "$native_dir/Call of Duty 3.app/Contents/Resources"
echo "$native_source" > "$native_dir/Call of Duty 3.app/Contents/Resources/upstream"
echo "user-campaign-save" > "$native_dir/campaign.ps2"
cat > "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3" <<'STUB'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$@" > "$SIL_HOME/last-cod3-args"
save_path=""
while [ "$#" -gt 0 ]; do
    if [ "$1" = "--save-state" ]; then
        save_path="${2#*:}"
        shift 2
        continue
    fi
    shift
done
if [ -n "$save_path" ]; then
    [ "$PS2_GS_METAL:$PS2_SCALE:$PS2_GPU_HW:$PS2_GS:$PS2_NO_LIMIT" = "0:1:0:classic:1" ]
    [ -z "${SIL_COD3_UNLOCK:-}${SIL_COD3_DIRECT_MOUSE:-}${SIL_COD3_STATS:-}${SIL_COD3_AF:-}${SIL_COD3_METALFX:-}${PS2_METAL_SKIP:-}" ]
    echo "gen" >> "$SIL_HOME/gen-count"
    if [ "${MOCK_CORRUPT_GEN:-0}" = 1 ]; then
        echo "broken" > "$save_path"
        exit 0
    fi
    /usr/bin/python3 -I - "$save_path" <<'PY'
import os, struct, sys
with open(sys.argv[1], "wb") as f:
    f.write(b"PS2STATE" + struct.pack("<I", 13) + b"ee\x00\x00\x00\x00\x00\x00")
    ram = 20 + 1456
    for addr, value in ((0x35B7F4, 0x8CC3CF04), (0x495068, 0 if os.getenv("MOCK_MENU") else 2), (0x4C1AD4, 1)):
        f.seek(ram + addr)
        f.write(struct.pack("<I", value))
    f.seek(ram + (32 << 20) + (16 << 10) + 16)
    f.write(struct.pack("<Q", 9720))
    f.write(b"end\x00\x00\x00\x00\x00")
PY
else
    printf '%s\n' "renderer=$PS2_GS_METAL" "unlock=${SIL_COD3_UNLOCK:-}" "hz=${SIL_COD3_TARGET_HZ:-}" \
        "aspect=$SIL_COD3_ASPECT" "fill=${SIL_COD3_FILL:-}" > "$SIL_HOME/last-cod3-env"
fi
STUB
chmod +x "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
native_receipt "$native_dir/Call of Duty 3.app" > "$native_dir/build-receipt"

run_checkpoint() {
    bash -c '
        . "$1/cod3.sh"
        shift
        check_disc() { revision=SLUS-21426_5E843024; }
        build_native() { echo "ERROR: unexpected network build_native" >&2; exit 99; }
        create_native_card() { echo "fresh-practice-card" > "$1/campaign.ps2"; }
        codesign() { :; }
        main "$@"
    ' _ "$KIT" "$iso" "" 1 0 0 0 0 balanced "${1:-wide}" 0 native 0 1 0 1 0.08 "${2:-0}" 160 1 tbdr 0 0
}

# Cold generation
PS2_GS_METAL=tbdr PS2_METAL_SKIP=upload SIL_COD3_AF=1 SIL_COD3_METALFX=1 SIL_COD3_STATS=1 \
    SIL_COD3_DIRECT_MOUSE="$revision" SIL_COD3_UNLOCK="$revision" run_checkpoint > "$tmp/cold.out"
grep -q "Preparing the Saint-Lô practice checkpoint" "$tmp/cold.out"
wide_out=$("$KIT/../../Helpers/COD3Disc" "$iso" --screen wide)
grep -qx '1 004C1AD4 4 1' <<< "$wide_out"
if grep -q '0058106C' <<< "$wide_out"; then exit 1; fi
[ "$(wc -l < "$SIL_HOME/gen-count" | tr -d ' ')" = 1 ]
[ -f "$ckpt_dir/training.state" ] && [ -f "$ckpt_dir/training.sha256" ]
grep -Fxq "fresh-practice-card" "$ckpt_dir/campaign.ps2"
grep -Fxq "user-campaign-save" "$native_dir/campaign.ps2"
grep -Fxq -- "--load-state" "$SIL_HOME/last-cod3-args"
grep -Fxq "$ckpt_dir/training.state" "$SIL_HOME/last-cod3-args"
grep -Fxq "$ckpt_dir/campaign.ps2" "$SIL_HOME/last-cod3-args"
grep -Fxq "renderer=tbdr" "$SIL_HOME/last-cod3-env"
grep -Fxq "unlock=" "$SIL_HOME/last-cod3-env"

# Warm reuse must NOT regenerate
run_checkpoint > "$tmp/warm.out"
[ "$(wc -l < "$SIL_HOME/gen-count" | tr -d ' ')" = 1 ]
if grep -Eq "Preparing|Rebuilding" "$tmp/warm.out"; then exit 1; fi

# The neutral checkpoint is shared by all widescreen layouts. F5/F8 state
# directories are specific to the requested aspect and timing.
for aspect in 21:9 32:9; do
    run_checkpoint "$aspect" 1 > "$tmp/ultra.out"
    grep -Fxq "$ckpt_dir/training.state" "$SIL_HOME/last-cod3-args"
    grep -Fq "$ckpt_dir/sessions/0-${aspect/:/x}-" "$SIL_HOME/last-cod3-args"
    grep -Fxq "unlock=SLUS-21426_5E843024" "$SIL_HOME/last-cod3-env"
    grep -Fxq "hz=160" "$SIL_HOME/last-cod3-env"
    grep -Fxq "fill=" "$SIL_HOME/last-cod3-env"
    LC_ALL=C awk -F= -v w="${aspect%:*}" '$1=="aspect" { d=$2-w/9; ok=(d<0.00001 && d > -0.00001) } END { exit !ok }' "$SIL_HOME/last-cod3-env"
    for addr in 0058106C 00581140 00581144; do
        grep -q "^1 $addr 4 " "$ckpt_dir/screen.txt"
    done
done
[ "$(wc -l < "$SIL_HOME/gen-count" | tr -d ' ')" = 1 ]
echo "practice-progress" > "$ckpt_dir/campaign.ps2"

# Corrupt training.state must trigger automatic rebuild
chmod u+w "$ckpt_dir/training.state"
echo "corrupted" > "$ckpt_dir/training.state"
run_checkpoint > "$tmp/corrupt.out"
grep -q "Rebuilding the Saint-Lô practice checkpoint" "$tmp/corrupt.out"
[ "$(wc -l < "$SIL_HOME/gen-count" | tr -d ' ')" = 2 ]
validate_ps2state "$ckpt_dir/training.state"
grep -Fxq "practice-progress" "$ckpt_dir/campaign.ps2"
grep -Fxq "user-campaign-save" "$native_dir/campaign.ps2"

# Updated native build (new COD3 binary + updated build-receipt) must invalidate
# and rebuild the checkpoint while leaving user campaign saves untouched.
echo "# upgraded build" >> "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
native_receipt "$native_dir/Call of Duty 3.app" > "$native_dir/build-receipt"
run_checkpoint > "$tmp/rebuild.out"
grep -q "Rebuilding the Saint-Lô practice checkpoint" "$tmp/rebuild.out"
[ "$(wc -l < "$SIL_HOME/gen-count" | tr -d ' ')" = 3 ]
grep -Fxq "practice-progress" "$ckpt_dir/campaign.ps2"
grep -Fxq "user-campaign-save" "$native_dir/campaign.ps2"

# Updated cod3-native.py hash (with valid, untampered COD3 binary matching
# field 3 of build-receipt) triggers automatic in-place build_native upgrade.
printf '%s %s %s\n' "$native_source" "old-patch-hash" "$(sha "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3")" > "$native_dir/build-receipt"
bash -c '
    . "$1/cod3.sh"
    shift
    check_disc() { revision=SLUS-21426_5E843024; }
    build_native() {
        echo "upgraded" > "$SIL_HOME/upgraded-native"
        native_receipt "$native_app" > "$dir/build-receipt"
    }
    create_native_card() { echo "fresh-practice-card" > "$1/campaign.ps2"; }
    codesign() { :; }
    main "$@"
' _ "$KIT" "$iso" "" 1 0 0 0 0 balanced wide 0 native 0 1 > "$tmp/upgrade.out"
grep -q "Updating the local ARM64 build" "$tmp/upgrade.out"
grep -Fxq "upgraded" "$SIL_HOME/upgraded-native"
grep -Fxq "user-campaign-save" "$native_dir/campaign.ps2"

# Generation validation failure leaves campaign saves untouched
chmod u+w "$ckpt_dir/training.state"
echo "stale" > "$ckpt_dir/training.state"
if MOCK_CORRUPT_GEN=1 run_checkpoint > "$tmp/fail.out" 2>"$tmp/fail.err"; then exit 1; fi
grep -q "failed validation" "$tmp/fail.err"
if MOCK_MENU=1 run_checkpoint > "$tmp/menu.out" 2>"$tmp/menu.err"; then exit 1; fi
grep -q "failed validation" "$tmp/menu.err"
grep -Fxq "practice-progress" "$ckpt_dir/campaign.ps2"
grep -Fxq "user-campaign-save" "$native_dir/campaign.ps2"

# Symlink inside checkpoint folder must fail closed
rm -f "$ckpt_dir/training.state"

# No alias to the campaign card, including via an intermediate directory.
mv "$root/checkpoints/native" "$tmp/real-checkpoints"
ln -s "$root/native" "$root/checkpoints/native"
if run_checkpoint > "$tmp/parent.out" 2>"$tmp/parent.err"; then exit 1; fi
grep -q "symbolic link" "$tmp/parent.err"
unlink "$root/checkpoints/native"
mv "$tmp/real-checkpoints" "$root/checkpoints/native"
mv "$ckpt_dir/campaign.ps2" "$tmp/real-practice"
ln "$native_dir/campaign.ps2" "$ckpt_dir/campaign.ps2"
if run_checkpoint > "$tmp/alias.out" 2>"$tmp/alias.err"; then exit 1; fi
grep -q "memory card" "$tmp/alias.err"
unlink "$ckpt_dir/campaign.ps2"
mv "$tmp/real-practice" "$ckpt_dir/campaign.ps2"
grep -Fxq "user-campaign-save" "$native_dir/campaign.ps2"
ln -s "$tmp/valid-v13.state" "$ckpt_dir/training.state"
if run_checkpoint 2>"$tmp/symlink.err"; then exit 1; fi
grep -q "symbolic link" "$tmp/symlink.err"
rm -f "$ckpt_dir/training.state"

# PCSX2 runtime must reject Saint-Lô checkpoint flag
if (
    . "$KIT/cod3.sh"
    main "$iso" "" 3 0 0 0 0 balanced wide 0 pcsx2 0 1
) 2>"$tmp/pcsx2.err"; then exit 1; fi
grep -q "requires the Native ARM64 runtime" "$tmp/pcsx2.err"

# 4. Corrupt quick-save preflight, mtime ordering (DST-safe), and symlink guard
session="$tmp/quick-session"
mkdir -p "$session/states"
echo "corrupt" > "$session/states/quick_2026-12-22_12-00-00_f000100.state"
if newest_valid_native_quick_state "$session" >/dev/null 2>"$tmp/quick-bad.err"; then exit 1; fi
grep -q "Skipping damaged quick save" "$tmp/quick-bad.err"
sleep 1
make_state "$session/states/quick_2026-12-22_12-00-02_f000200.state" 13 0 0
picked=$(newest_valid_native_quick_state "$session")
[ "$picked" = "$session/states/quick_2026-12-22_12-00-02_f000200.state" ]
# Trying again without a newer save returns non-zero (try each snapshot once)
if newest_valid_native_quick_state "$session" >/dev/null; then exit 1; fi
# Earlier lexicographical filename with newer mtime must win (survives DST fall-back)
sleep 1
make_state "$session/states/quick_2026-11-01_01-05-00_f000300.state" 13 0 0
picked=$(newest_valid_native_quick_state "$session")
[ "$picked" = "$session/states/quick_2026-11-01_01-05-00_f000300.state" ]
# Symlinked quick save with newest mtime must be rejected without following target
sleep 1
ln -s "$tmp/valid-v13.state" "$session/states/quick_2026-12-22_12-00-09_f000400.state"
if newest_valid_native_quick_state "$session" >/dev/null 2>"$tmp/quick-link.err"; then exit 1; fi
grep -q "Skipping damaged quick save" "$tmp/quick-link.err"

# 5. Native build parallelism, content-aware incremental cache sync, Ninja progress
#    streaming, fullscreen/windowed arg 23, SIL_COD3_OFFSCREEN cleanup, and stale
#    .setup.* recovery.
jobs=$(native_build_jobs)
[[ "$jobs" =~ ^[0-9]+$ ]] && [ "$jobs" -ge 1 ] && [ "$jobs" -le 64 ]
[ "$(SIL_COD3_JOBS=7 native_build_jobs)" = 7 ]
[ "$(SIL_COD3_JOBS=bogus native_build_jobs)" = "$jobs" ]
live_jobs=$(native_live_jit_jobs)
[[ "$live_jobs" =~ ^[0-9]+$ ]] && [ "$live_jobs" -ge 1 ] && [ "$live_jobs" -le 6 ]

sync_src="$tmp/sync-src"
sync_dst="$tmp/sync-dst"
mkdir -p "$sync_src/sub"
echo "keep" > "$sync_src/same.txt"
echo "v1" > "$sync_src/sub/change.txt"
echo "remove-me" > "$sync_src/obsolete.txt"
sync_tree_preserve_mtime "$sync_src" "$sync_dst"
touch -t 202401010000 "$sync_dst/same.txt"
mtime_before=$(stat -f '%m' "$sync_dst/same.txt")
echo "v2" > "$sync_src/sub/change.txt"
rm -f "$sync_src/obsolete.txt"
sync_tree_preserve_mtime "$sync_src" "$sync_dst"
[ "$(stat -f '%m' "$sync_dst/same.txt")" = "$mtime_before" ]
grep -Fxq "v2" "$sync_dst/sub/change.txt"
[ ! -e "$sync_dst/obsolete.txt" ]
# Symlink inside build cache destination must fail closed.
ln -s "$tmp/sync-src/same.txt" "$sync_dst/evil-link"
if sync_tree_preserve_mtime "$sync_src" "$sync_dst" 2>/dev/null; then exit 1; fi
unlink "$sync_dst/evil-link"

# Mock Ninja progress streaming (real-time COD3_PROGRESS + log capture + cached no-op)
mock_ninja="$tmp/mock-ninja"
cat > "$mock_ninja" <<'SH'
#!/bin/bash
if [ "${MOCK_NINJA_MODE:-}" = cached ]; then
    echo "ninja: no work to do."
    exit 0
fi
if [ "${MOCK_NINJA_MODE:-}" = fail ]; then
    echo "clang++: error: simulated compile error" >&2
    exit 1
fi
if [ "${MOCK_NINJA_MODE:-}" = sigterm ]; then
    kill -TERM "$$"
fi
for i in 1 2 3 4 5 6; do
    echo "[$i/6] Building CXX object unit_$i.o"
done
SH
chmod +x "$mock_ninja"
ninja_log="$tmp/ninja.log"
: > "$ninja_log"
ninja_out=$(run_ninja_with_progress "$mock_ninja" "$tmp" 4 ps2run compile 40 92 "Compiling native Metal binary" "$ninja_log")
grep -q '^COD3_PROGRESS|compile|48|1|6|' <<< "$ninja_out"
grep -q '^COD3_PROGRESS|compile|92|6|6|' <<< "$ninja_out"
grep -q '^==> Compiling native Metal binary (6/6 · 100%)$' <<< "$ninja_out"
grep -q '\[6/6\] Building CXX object unit_6.o' "$ninja_log"
cached_out=$(MOCK_NINJA_MODE=cached run_ninja_with_progress "$mock_ninja" "$tmp" 4 ps2run compile 40 92 "Compiling native Metal binary" "$ninja_log")
grep -q '^COD3_PROGRESS|compile|92|1|1|.*|Compiling native Metal binary (cached)$' <<< "$cached_out"
if MOCK_NINJA_MODE=fail run_ninja_with_progress "$mock_ninja" "$tmp" 4 ps2run compile 40 92 "Compiling native Metal binary" "$ninja_log" >/dev/null 2>&1; then
    exit 1
fi
grep -q 'simulated compile error' "$ninja_log"
sig_rc=0
MOCK_NINJA_MODE=sigterm run_ninja_with_progress "$mock_ninja" "$tmp" 4 ps2run compile 40 92 "Compiling native Metal binary" "$ninja_log" >/dev/null 2>&1 || sig_rc=$?
[ "$sig_rc" = 143 ]

# Fullscreen arg 23 (0 = windowed omits --fullscreen and unsets SIL_COD3_FULLSCREEN),
# SIL_COD3_OFFSCREEN unset, stale .setup.* auto-cleanup, and COD3Disc --display-info.
disp_info=$("$KIT/../../Helpers/COD3Disc" --display-info)
[[ "$disp_info" =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+\.[0-9]+$ ]]
mkdir -p "$root/.setup.stale1234"
echo "leftover" > "$root/.setup.stale1234/junk"
cat > "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "$SIL_HOME/last-cod3-args"
printf 'fullscreen=%s\noffscreen=%s\nlive=%s:%s:%s:%s:%s:%s\n' \
    "${SIL_COD3_FULLSCREEN-UNSET}" "${SIL_COD3_OFFSCREEN-UNSET}" \
    "${PS2_VU_LIVE_PRIORITY:-}" "${PS2_VU_LIVE_JOBS:-}" "${PS2_EE_LIVE_BGJOBS:-}" \
    "${PS2_VU_LIVE_FIRST_CHUNK:-}" "${PS2_VU_LIVE_CHUNK:-}" "${PS2_VU_LIVE_DELAY_MS:-}" > "$SIL_HOME/last-cod3-env"
STUB
chmod +x "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
native_receipt "$native_dir/Call of Duty 3.app" > "$native_dir/build-receipt"
SIL_COD3_LEGACY_NATIVE=1 SIL_COD3_OFFSCREEN=1 SIL_COD3_FULLSCREEN=1 bash -c '
    . "$1/cod3.sh"
    shift
    check_disc() { revision=SLUS-21426_5E843024; }
    create_native_card() { :; }
    codesign() { :; }
    main "$@"
' _ "$KIT" "$iso" "" 1 0 0 0 0 balanced wide 0 native 0 0 0 1 0.08 1 160 1 tbdr 0 0 0 > "$tmp/win.out"
[ ! -e "$root/.setup.stale1234" ]
if grep -qx -- "--fullscreen" "$SIL_HOME/last-cod3-args"; then exit 1; fi
grep -Fxq "fullscreen=UNSET" "$SIL_HOME/last-cod3-env"
grep -Fxq "offscreen=UNSET" "$SIL_HOME/last-cod3-env"
grep -Fxq "live=normal:$live_jobs:$live_jobs:16:48:50" "$SIL_HOME/last-cod3-env"
grep -q '^COD3_PROGRESS|launch|100|1|1|' "$tmp/win.out"
if bash -c '. "$1/cod3.sh"; shift; main "$@"' _ "$KIT" "$iso" "" 1 0 0 0 0 balanced wide 0 native 0 0 0 1 0.08 1 160 1 tbdr 0 0 2 2>/dev/null; then
    exit 1
fi
echo "PASS build caching, Ninja progress streaming, fullscreen/offscreen hygiene and recovery"

echo "Call of Duty 3 checkpoint checks passed."
