#!/bin/bash
# Sourced by cod3-native.sh. Manages local Saint-Lô practice checkpoints and
# validates PS2STATE snapshots before launch so corrupt states never block play.

# Check the upstream ps2-native-recomp PS2STATE header, version (4..13),
# minimum RAM payload size, and trailing "end" tag without following symlinks.
validate_ps2state() {
    local file=${1:-}
    [ -n "$file" ] && [ -f "$file" ] && [ ! -L "$file" ] || return 1
    /usr/bin/python3 -I - "$file" "${2:-quick}" <<'PY'
import os, stat, struct, sys

path = sys.argv[1]
min_size = 12 + 8 + (32 * 1024 * 1024)  # PS2STATE + version + ee tag + 32 MiB RAM
try:
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode) or st.st_size < min_size:
        sys.exit(1)
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as f:
        head = f.read(20)
        if len(head) != 20 or head[:8] != b"PS2STATE" or head[12:20] != b"ee\x00\x00\x00\x00\x00\x00":
            sys.exit(1)
        (version,) = struct.unpack("<I", head[8:12])
        if version < 4 or version > 13:
            sys.exit(1)
        if sys.argv[2] == "training":
            # Pinned ARM64 v13 machine_state layout: 20-byte header, Cpu,
            # EE RAM, scratchpad, then g_base, g_given and g_frames.
            # Reject a validly saved menu/movie if the input schedule missed.
            ram = 20 + 1456
            def word(address):
                f.seek(ram + address)
                return struct.unpack("<I", f.read(4))[0]
            f.seek(ram + (32 << 20) + (16 << 10) + 16)
            if (version != 13 or struct.unpack("<Q", f.read(8))[0] != 9720
                    or word(0x35B7F4) != 0x8CC3CF04 or word(0x495068) != 2
                    or word(0x4A5CD0) != 0 or word(0x4C1AD4) != 1):
                sys.exit(1)
        f.seek(-8, os.SEEK_END)
        if f.read(8) != b"end\x00\x00\x00\x00\x00":
            sys.exit(1)
except (OSError, struct.error):
    sys.exit(1)
PY
}

require_native_checkpoint() {
    local fps=${1:-0} display=${2:-original}
    # A neutral 16:9 snapshot loads first. The runtime reapplies projection
    # and unlock patches immediately after deserializing the state.
    case "${revision:-}:$fps:${PS2_GPU_HW:-0}:$display" in
        SLUS-21426_5E843024:0:0:wide|SLUS-21426_5E843024:0:0:ultrawide|\
        SLUS-21426_5E843024:0:0:21:9|SLUS-21426_5E843024:0:0:32:9) ;;
        *) fail "Saint-Lô practice needs the US disc, widescreen or ultrawide, and the legacy FPS and hardware drawing patches off." ;;
    esac
}

native_checkpoint_valid() {
    local native_dir=$1 dir=$2
    local state="$dir/training.state" stamp="$dir/training.sha256" card="$dir/campaign.ps2"
    local receipt="$native_dir/build-receipt"
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    [ -f "$receipt" ] && [ ! -L "$receipt" ] || return 1
    [ -f "$state" ] && [ ! -L "$state" ] || return 1
    [ -f "$stamp" ] && [ ! -L "$stamp" ] || return 1
    [ -f "$card" ] && [ ! -L "$card" ] && [ -s "$card" ] || return 1
    validate_ps2state "$state" training || return 1
    [ "$(cat "$stamp" 2>/dev/null || :)" = "$(sha "$receipt") $(sha "$state")" ]
}

prepare_native_checkpoint() {
    local iso=$1 native_dir=$2 dir=$3
    local state="$dir/training.state" stamp="$dir/training.sha256" card="$dir/campaign.ps2"
    require_private_native_paths "$root/checkpoints" "$root/checkpoints/native" "$dir" "$state" "$stamp" "$card"
    check_native_card "$card"
    local p
    for p in "$state" "$stamp"; do
        [ ! -e "$p" ] || [ -f "$p" ] || fail "Check the files in the Saint-Lô checkpoint folder."
    done
    if native_checkpoint_valid "$native_dir" "$dir"; then
        return 0
    fi
    if [ -e "$state" ] || [ -e "$stamp" ]; then
        cod3_progress checkpoint 98 0 1 -1 "Rebuilding the Saint-Lô practice checkpoint for this build…"
    else
        cod3_progress checkpoint 98 0 1 -1 "Preparing the Saint-Lô practice checkpoint (one-time setup)…"
    fi
    local stage="$work/checkpoint"
    mkdir -p "$stage"
    create_native_card "$stage" "$native_dir/mcformat.py"
    "$kit/../../Helpers/COD3Disc" "$iso" --screen wide | tail -n +2 > "$stage/wide.txt"
    [ -s "$stage/wide.txt" ] || fail "Couldn’t generate the US widescreen patch for the Saint-Lô checkpoint."

    # Deterministically advance from boot through intro/menu/card creation into
    # Saint-Lô training (frame 9720) on an isolated practice memory card.
    local args=(
        --disc "$iso"
        --game-dir "$stage"
        --memcard "$stage/campaign.ps2"
        --no-record
        --widescreen
        --widescreen-patches "$stage/wide.txt"
        --frames 9725
        --save-state "9720:$stage/training.state"
    )
    local f
    for f in 300 510 720 930 1140; do
        args+=(--press "$f:start:8")
    done
    for ((f = 400; f <= 3208; f += 108)); do
        args+=(--press "$f:cross:8")
    done
    for ((f = 3276; f <= 4464; f += 108)); do
        args+=(--press "$f:cross:8")
    done

    local native_bin="$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
    if ! (
        # Ignore inherited overrides, including timing, input, display and
        # diagnostic skip switches. Always generate via the reference path.
        for p in "${!PS2_@}" "${!SIL_COD3_@}"; do unset "$p"; done
        unset DYLD_INSERT_LIBRARIES MTL_HUD_ENABLED
        export PS2_NO_LIMIT=1 PS2_GS=classic PS2_GS_METAL=0 PS2_SCALE=1 PS2_LOOK=crisp PS2_SHARP_2D=1 PS2_GPU_HW=0
        export PS2_WINDOW_HIDDEN=1
        export PS2_EE_LIVE="$native_dir/ee-live" PS2_VU_LIVE="$native_dir/vu1-live"
        local ckpt_live_jobs
        ckpt_live_jobs=$(native_live_jit_jobs)
        export PS2_VU_LIVE_PRIORITY=normal PS2_VU_LIVE_JOBS="$ckpt_live_jobs" PS2_EE_LIVE_BGJOBS="$ckpt_live_jobs"
        export PS2_VU_LIVE_FIRST_CHUNK=16 PS2_VU_LIVE_CHUNK=48 PS2_VU_LIVE_DELAY_MS=50
        cd "$stage" || exit 1
        "$native_bin" "${args[@]}"
    ) > "$work/checkpoint.log" 2>&1; then
        mkdir -p "${root%/*}/logs"
        tail -100 "$work/checkpoint.log" > "$work/cod3-checkpoint.log"
        mv "$work/cod3-checkpoint.log" "${root%/*}/logs/cod3-checkpoint.log"
        fail "Couldn’t prepare the Saint-Lô practice checkpoint. See logs/cod3-checkpoint.log or turn off Start at Saint-Lô to start normally."
    fi

    if ! validate_ps2state "$stage/training.state" training; then
        mkdir -p "${root%/*}/logs"
        tail -100 "$work/checkpoint.log" > "$work/cod3-checkpoint.log"
        mv "$work/cod3-checkpoint.log" "${root%/*}/logs/cod3-checkpoint.log"
        fail "The generated Saint-Lô practice checkpoint failed validation. Turn off Start at Saint-Lô to start normally."
    fi

    printf '%s %s\n' "$(sha "$native_dir/build-receipt")" "$(sha "$stage/training.state")" > "$stage/training.sha256"
    chmod 0400 "$stage/training.state" "$stage/training.sha256"
    mkdir -p "$dir"
    # A save state does not contain a memory card. Keep all practice saves
    # through a reset or upgrade, and never replace the campaign's card.
    if [ ! -e "$card" ]; then
        ln "$stage/campaign.ps2" "$card"
        unlink "$stage/campaign.ps2"
    fi
    mv -f "$stage/training.state" "$state"
    mv -f "$stage/training.sha256" "$stamp"
}

# Pick the newest F5 quick save by modification time (matching quick_keys.inc's
# last_write_time ordering) using lstat so symlinks are never followed.
# Corrupt, truncated, or symlinked quick saves are skipped safely so normal
# cold boot always succeeds.
newest_valid_native_quick_state() {
    local session=$1 states_dir="$1/states" attempt="$1/resume-attempt"
    local newest=""
    [ ! -L "$session" ] && [ ! -L "$attempt" ] && [ -d "$states_dir" ] && [ ! -L "$states_dir" ] || return 1
    newest=$(/usr/bin/python3 -I - "$states_dir" "$attempt" <<'PY'
import glob, os, stat, sys

states_dir, attempt = sys.argv[1], sys.argv[2]
attempt_ns = None
try:
    st = os.lstat(attempt)
    if stat.S_ISREG(st.st_mode):
        attempt_ns = st.st_mtime_ns
except OSError:
    pass

best_key = None
best_path = None
for path in glob.glob(os.path.join(glob.escape(states_dir), "quick_*.state")):
    try:
        st = os.lstat(path)
    except OSError:
        continue
    key = (st.st_mtime_ns, os.path.basename(path))
    if best_key is None or key > best_key:
        best_key = key
        best_path = path

if best_path is None:
    sys.exit(1)
if attempt_ns is not None and best_key[0] <= attempt_ns:
    sys.exit(1)
print(best_path)
PY
) || return 1
    local marker
    marker=$(mktemp "$session/.attempt.XXXXXXXX") || return 1
    mv -f "$marker" "$attempt" || return 1
    if [ -L "$newest" ] || ! validate_ps2state "$newest"; then
        echo "Skipping damaged quick save $(basename "$newest"); starting normally." >&2
        return 1
    fi
    printf '%s\n' "$newest"
}
