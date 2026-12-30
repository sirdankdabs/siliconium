#!/bin/bash
# Sourced by cod3.sh after disc verification and acquisition of the session lock.
# Build the user's own ARM64 executable locally. Distribute no translated game
# code or assets. This is a separate GPL runtime built in a private directory.
. "$kit/cod3-native-input.sh"
. "$kit/cod3-checkpoint.sh"
native_source=265be956a342a7da756eff627d2e4d972e4cf1ad

native_patch_digest() {
    local files=("$kit/cod3-native.py") p
    if [ -d "$kit/cod3-patches" ]; then
        local LC_ALL=C
        for p in "$kit/cod3-patches"/*.patch; do
            [ -f "$p" ] && files+=("$p")
        done
    fi
    # The receipt also tracks changes to how we package a local executable.
    # A pre-strip bundle must be rebuilt even if the source patches match.
    { printf '%s\n' 'cod3-native-v2-strip-S'; cat "${files[@]}"; } | /usr/bin/openssl dgst -sha256
}

native_receipt() {
    local patches binary
    patches=$(native_patch_digest) || return 1
    binary=$(sha "$1/Contents/MacOS/COD3") || return 1
    printf '%s %s %s\n' "$native_source" "$patches" "$binary"
}

require_private_native_paths() {
    local path
    for path in "$@"; do
        [ ! -L "$path" ] || fail "The Call of Duty 3 folder contains a symbolic link. Check the folder before playing."
    done
}

check_native_card() {
    require_private_native_paths "$1"
    if [ -e "$1" ]; then
        [ -f "$1" ] && [ -s "$1" ] && [ "$(stat -f '%l' "$1")" = 1 ] ||
            fail "Check the existing Call of Duty 3 memory card. It must be a separate, nonempty file."
    fi
}

create_native_card() {
    local card="$1/campaign.ps2" tool=${2:-"$1/mcformat.py"} tmp
    check_native_card "$card"
    if [ -e "$card" ]; then return; fi
    [ "$(sha "$tool")" = ac37486c1c9dd7c21ca63f19c96c5209cce5d136bc99e48f03e611ab04bbcd40 ] ||
        fail "The local memory card tool is missing or changed. Restore the card from a backup."
    # Stage on the card's own volume and link exclusively. Never replace a save.
    tmp=$(mktemp -d "$1/.card.XXXXXXXX")
    /usr/bin/python3 -I "$tool" "$tmp/new.ps2" >/dev/null
    ln "$tmp/new.ps2" "$card"
    unlink "$tmp/new.ps2"
    rmdir "$tmp"
}

# Memory-aware parallel job count utilizing all Apple Silicon performance cores
# (matching COD3Files.recommendedBuildJobs()). Override with SIL_COD3_JOBS.
native_build_jobs() {
    if [ -n "${SIL_COD3_JOBS:-}" ] && [[ "$SIL_COD3_JOBS" =~ ^[0-9]+$ ]] &&
       [ "$SIL_COD3_JOBS" -ge 1 ] && [ "$SIL_COD3_JOBS" -le 64 ]; then
        printf '%s\n' "$SIL_COD3_JOBS"
        return 0
    fi
    local p_cores total_cores mem_bytes mem_gb jobs mem_cap
    p_cores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo 0)
    total_cores=$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)
    mem_bytes=$(sysctl -n hw.memsize 2>/dev/null || echo 8589934592)
    mem_gb=$((mem_bytes / 1073741824))
    if ! [[ "$p_cores" =~ ^[0-9]+$ ]] || [ "$p_cores" -le 0 ]; then p_cores=$total_cores; fi
    if [ "$mem_gb" -ge 24 ]; then
        jobs=$total_cores
        mem_cap=$((mem_gb / 2))
        if [ "$mem_cap" -gt 24 ]; then mem_cap=24; fi
        if [ "$mem_cap" -lt "$p_cores" ]; then mem_cap=$p_cores; fi
        if [ "$jobs" -gt "$mem_cap" ]; then jobs=$mem_cap; fi
    elif [ "$mem_gb" -ge 14 ]; then
        jobs=$p_cores
    else
        jobs=$p_cores
        if [ "$jobs" -gt 4 ]; then jobs=4; fi
    fi
    if [ "$jobs" -lt 1 ]; then jobs=1; fi
    printf '%s\n' "$jobs"
}

# Memory- and core-aware parallelism for runtime ee-live / vu1-live JIT
# compilers so new maps warm up rapidly on Performance cores without starving
# the game's EE and Metal threads.
native_live_jit_jobs() {
    local p_cores mem_bytes mem_gb live_jobs
    p_cores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo 0)
    mem_bytes=$(sysctl -n hw.memsize 2>/dev/null || echo 8589934592)
    mem_gb=$((mem_bytes / 1073741824))
    if ! [[ "$p_cores" =~ ^[0-9]+$ ]] || [ "$p_cores" -le 0 ]; then
        p_cores=$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)
    fi
    if [ "$mem_gb" -ge 24 ] && [ "$p_cores" -ge 10 ]; then
        live_jobs=$((p_cores - 4))
        if [ "$live_jobs" -gt 6 ]; then live_jobs=6; fi
    elif [ "$mem_gb" -ge 14 ] && [ "$p_cores" -ge 6 ]; then
        live_jobs=$((p_cores / 2))
        if [ "$live_jobs" -gt 4 ]; then live_jobs=4; fi
    else
        live_jobs=2
    fi
    if [ "$live_jobs" -lt 1 ]; then live_jobs=1; fi
    printf '%s\n' "$live_jobs"
}

# Fast upfront preflight before downloading or compiling anything.
preflight_native_build() {
    local cache_work=$1 required_mb=2500
    cod3_progress preflight 2 0 1 -1 "Checking Apple Command Line Tools and disk space…"
    [ "$(uname -m)" = arm64 ] ||
        fail "Native ARM64 requires an Apple silicon Mac. Choose PCSX2 in Call of Duty 3 settings."
    if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find clang++ >/dev/null 2>&1; then
        fail "Native ARM64 needs Apple’s Command Line Tools. Install them with xcode-select --install or choose PCSX2 in game settings."
    fi
    local sdk_path
    sdk_path=$(xcrun --show-sdk-path 2>/dev/null || true)
    if [ -z "$sdk_path" ] || [ ! -d "$sdk_path" ]; then
        fail "Apple’s macOS SDK is unavailable or needs its license accepted. Run xcode-select --install (or sudo xcodebuild -license accept), or choose PCSX2 in game settings."
    fi
    [ -w "$root" ] || fail "Siliconium cannot write to the Call of Duty 3 folder. Check permissions and try again."
    if [ -f "$cache_work/build/build.ninja" ]; then required_mb=600; fi
    local avail_kb avail_mb req_gb avail_gb
    avail_kb=$(df -Pk "$root" 2>/dev/null | LC_ALL=C awk 'NR==2 { print $4 }')
    if [[ "$avail_kb" =~ ^[0-9]+$ ]]; then
        avail_mb=$((avail_kb / 1024))
        if [ "$avail_mb" -lt "$required_mb" ]; then
            req_gb=$(LC_ALL=C awk -v m="$required_mb" 'BEGIN { printf "%.1f", m / 1024 }')
            avail_gb=$(LC_ALL=C awk -v m="$avail_mb" 'BEGIN { printf "%.1f", m / 1024 }')
            fail "Call of Duty 3 needs at least ${req_gb} GB of free disk space to build (${avail_gb} GB available). Free up space and try again."
        fi
    fi
}

# Content-aware directory sync: only writes files whose bytes actually changed,
# preserving mtimes on unchanged files so Ninja skips recompiling them.
sync_tree_preserve_mtime() {
    local src=$1 dst=$2
    /usr/bin/python3 -I - "$src" "$dst" <<'PY'
import os, shutil, stat, sys

src, dst = sys.argv[1], sys.argv[2]

def ensure_real_dir(path):
    if os.path.lexists(path):
        st = os.lstat(path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            raise RuntimeError(f"Unexpected non-directory or symlink at {path}")
    else:
        os.makedirs(path, exist_ok=True)

def files_equal(a, b):
    try:
        sa, sb = os.lstat(a), os.lstat(b)
    except OSError:
        return False
    if not stat.S_ISREG(sb.st_mode) or sa.st_size != sb.st_size:
        return False
    with open(a, "rb") as fa, open(b, "rb") as fb:
        while True:
            ba = fa.read(131072)
            bb = fb.read(131072)
            if ba != bb:
                return False
            if not ba:
                return True

ensure_real_dir(dst)
seen_dirs = {dst}
seen_files = set()

for root_dir, dirs, files in os.walk(src):
    rel_root = os.path.relpath(root_dir, src)
    dst_root = dst if rel_root == "." else os.path.join(dst, rel_root)
    ensure_real_dir(dst_root)
    seen_dirs.add(dst_root)
    for name in files:
        sp = os.path.join(root_dir, name)
        dp = os.path.join(dst_root, name)
        seen_files.add(dp)
        if os.path.islink(sp):
            continue
        if os.path.lexists(dp) and os.path.islink(dp):
            raise RuntimeError(f"Symlink in build cache: {dp}")
        if not files_equal(sp, dp):
            tmp = dp + ".sil-tmp"
            shutil.copyfile(sp, tmp)
            mode = stat.S_IMODE(os.lstat(sp).st_mode)
            os.chmod(tmp, mode)
            os.replace(tmp, dp)

for root_dir, dirs, files in os.walk(dst, topdown=False):
    for name in files:
        dp = os.path.join(root_dir, name)
        if dp not in seen_files:
            if os.path.islink(dp):
                raise RuntimeError(f"Symlink in build cache: {dp}")
            os.unlink(dp)
    if root_dir not in seen_dirs:
        if os.path.islink(root_dir):
            raise RuntimeError(f"Symlink in build cache: {root_dir}")
        try:
            os.rmdir(root_dir)
        except OSError:
            pass
PY
}

# Run Ninja with real-time COD3_PROGRESS + ETA emission, logging full output
# to $work/compiler.log and forwarding SIGTERM/SIGINT cleanly on Cancel/Stop.
run_ninja_with_progress() {
    local ninja_bin=$1 build_dir=$2 jobs=$3 target=$4 stage=$5 pct_start=$6 pct_end=$7 label=$8 log_file=$9
    /usr/bin/python3 -I - "$ninja_bin" "$build_dir" "$jobs" "$target" "$stage" "$pct_start" "$pct_end" "$label" "$log_file" "$cod3_start_time" "$SECONDS" <<'PY'
import os, re, signal, subprocess, sys, time

(ninja_bin, build_dir, jobs, target, stage,
 pct_start_s, pct_end_s, label, log_file,
 script_start_s, now_shell_s) = sys.argv[1:]

pct_start = int(pct_start_s)
pct_end = int(pct_end_s)
base_elapsed = max(0, int(now_shell_s) - int(script_start_s))
t0 = time.monotonic()

cmd = [ninja_bin, "-C", build_dir, "-j", jobs, target]
proc = subprocess.Popen(
    cmd,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
    errors="replace",
    bufsize=1,
)

def forward(signum, _frame):
    try:
        proc.terminate()
    except OSError:
        pass

signal.signal(signal.SIGTERM, forward)
signal.signal(signal.SIGINT, forward)

pat = re.compile(r"^\[(\d+)/(\d+)\]")
last_emit = 0.0
last_cur = -1
total_seen = 0
last_pct = pct_start

def fmt_eta(sec):
    sec = max(1, int(sec))
    if sec < 60:
        return f"~{sec}s left"
    m, s = divmod(sec, 60)
    return f"~{m}m left" if s == 0 else f"~{m}m {s}s left"

def emit(pct, cur, total, eta, msg):
    elapsed = base_elapsed + int(time.monotonic() - t0)
    sys.stdout.write(f"COD3_PROGRESS|{stage}|{pct}|{cur}|{total}|{elapsed}|{eta}|{msg}\n")
    sys.stdout.write(f"==> {msg}\n")
    sys.stdout.flush()

with open(log_file, "a", encoding="utf-8", errors="replace") as logf:
    for line in proc.stdout:
        logf.write(line)
        logf.flush()
        m = pat.match(line)
        if m:
            cur = int(m.group(1))
            total = max(1, int(m.group(2)))
            total_seen = total
            now = time.monotonic()
            stage_elapsed = now - t0
            pct = pct_start + int(((pct_end - pct_start) * cur) / total)
            pct = max(last_pct, min(pct_end, pct))
            should_emit = (
                cur == 1
                or cur >= total
                or (now - last_emit) >= 0.6
                or (cur - last_cur) >= 4
            )
            if should_emit:
                eta = -1
                if cur >= 3 and cur < total and stage_elapsed >= 2.0:
                    eta = int(stage_elapsed * (total - cur) / cur)
                stage_pct = int((cur * 100) / total)
                if eta > 0:
                    msg = f"{label} ({cur}/{total} · {stage_pct}% · {fmt_eta(eta)})"
                else:
                    msg = f"{label} ({cur}/{total} · {stage_pct}%)"
                emit(pct, cur, total, eta, msg)
                last_emit = now
                last_cur = cur
                last_pct = pct
        elif "no work to do" in line:
            emit(pct_end, 1, 1, 0, f"{label} (cached)")
            last_pct = pct_end

rc = proc.wait()
if rc == 0 and total_seen > 0 and last_cur < total_seen:
    emit(pct_end, total_seen, total_seen, 0, f"{label} ({total_seen}/{total_seen} · 100%)")
sys.exit(128 - rc if rc < 0 else rc)
PY
}

# Fetch and verify all pinned ARM64 build tools in parallel into a persistent
# SHA-256-verified cache under $root/build-cache/ so retries and patch updates
# skip re-downloading ~100 MB and re-extracting CMake/SDL2.
prepare_native_tools() {
    local cache_root="$root/build-cache"
    local dl_dir="$cache_root/downloads"
    local tools_dir="$cache_root/tools"
    require_private_native_paths "$cache_root" "$dl_dir" "$tools_dir"
    mkdir -p "$dl_dir" "$tools_dir"

    local layouts=https://raw.githubusercontent.com/mdqinc/SDL_GameControllerDB/3fcd764d7663159540146fc2840e044938581c1e
    local urls=(
        "https://codeload.github.com/exoteric33/ps2-native-recomp/tar.gz/$native_source"
        "https://github.com/gfx-rs/wgpu-native/releases/download/v29.0.1.1/wgpu-macos-aarch64-release.zip"
        "https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.dmg"
        "https://github.com/Kitware/CMake/releases/download/v4.1.3/cmake-4.1.3-macos-universal.tar.gz"
        "https://github.com/ninja-build/ninja/releases/download/v1.13.2/ninja-mac.zip"
        "$layouts/gamecontrollerdb.txt"
        "$layouts/LICENSE"
    )
    local names=(
        "ps2-native-recomp-${native_source:0:12}.tgz"
        "wgpu-native-29.0.1.1.zip"
        "SDL2-2.32.10.dmg"
        "cmake-4.1.3.tgz"
        "ninja-1.13.2.zip"
        "gamecontrollerdb-3fcd764d7663.txt"
        "ControllerDB-license-3fcd764d7663.txt"
    )
    local shas=(
        "035f907af5e19e8e01ca970dd100d75cdb1e24606a89c4e52cee6989a7c496e1"
        "a5797a37b1adf720bcd5dcffb291edbbd5b7b14be0a3874c28e6393a655a7a3e"
        "4a7ac31640d70214e848f994be8a12849c0f97918a7e6c2e27a40036166d1a7f"
        "c49928ef376f563214902d0a9b5de619febc7d3cef9a42b8ce8e208911d3e50b"
        "c99048673aa765960a99cf10c6ddb9f1fad506099ff0a0e137ad8960a88f321b"
        "701c4f7ecb5d00a5cb40129aeb225601a1028868e94fa69c6d06d58b5ead322a"
        "97f35b302b361680ec1e891e95d2d52097bb95abff361434916d99dc1305f127"
    )
    local labels=(
        "ps2-native-recomp"
        "wgpu-native"
        "SDL2"
        "CMake"
        "Ninja"
        "SDL controller layouts"
        "SDL controller license"
    )

    local total=${#urls[@]} i cached cached_hits=0 missing_indices=()
    for ((i = 0; i < total; i++)); do
        cached="$dl_dir/${names[$i]}"
        require_private_native_paths "$cached"
        if [ -e "$cached" ] && [ ! -f "$cached" ]; then
            rm -rf "$cached"
        fi
        if [ -f "$cached" ] && [ "$(sha "$cached")" = "${shas[$i]}" ]; then
            cached_hits=$((cached_hits + 1))
        else
            missing_indices+=("$i")
        fi
    done

    if [ "${#missing_indices[@]}" -gt 0 ]; then
        cod3_progress tools 10 "$cached_hits" "$total" -1 \
            "Downloading ARM64 build tools ($cached_hits/$total cached)…"
        local dl_pids=() dl_idxs=() idx tmp_file
        cod3_bg_pids=()
        for idx in "${missing_indices[@]}"; do
            tmp_file="$work/dl-${idx}"
            (
                cpid=""
                trap 'if [ -n "$cpid" ]; then kill "$cpid" 2>/dev/null || true; fi; exit 130' TERM INT
                curl -q -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 300 \
                    -o "$tmp_file" "${urls[$idx]}" &
                cpid=$!
                if ! wait "$cpid"; then
                    printf 'Couldn’t download %s. Check your connection and try again.\n' "${labels[$idx]}" > "$work/dl-${idx}.err"
                    exit 1
                fi
                cpid=""
                if [ "$(sha "$tmp_file")" != "${shas[$idx]}" ]; then
                    printf '%s failed verification. Nothing was installed.\n' "${labels[$idx]}" > "$work/dl-${idx}.err"
                    exit 1
                fi
                mv -f "$tmp_file" "$dl_dir/${names[$idx]}"
            ) &
            dl_pids+=("$!")
            dl_idxs+=("$idx")
            cod3_bg_pids+=("$!")
        done
        local done_count=$cached_hits failed_msg="" k pid pct rem
        for ((k = 0; k < ${#dl_pids[@]}; k++)); do
            pid=${dl_pids[$k]}
            idx=${dl_idxs[$k]}
            if wait "$pid"; then
                done_count=$((done_count + 1))
                pct=$((10 + (10 * done_count) / total))
                cod3_progress tools "$pct" "$done_count" "$total" -1 \
                    "Preparing ARM64 build tools ($done_count/$total)…"
            else
                if [ -z "$failed_msg" ] && [ -s "$work/dl-${idx}.err" ]; then
                    failed_msg=$(cat "$work/dl-${idx}.err")
                elif [ -z "$failed_msg" ]; then
                    failed_msg="Couldn’t download ${labels[$idx]}. Check your connection and try again."
                fi
                for rem in "${dl_pids[@]}"; do
                    kill "$rem" 2>/dev/null || true
                done
                for rem in "${dl_pids[@]}"; do
                    wait "$rem" 2>/dev/null || true
                done
                break
            fi
        done
        cod3_bg_pids=()
        if [ -n "$failed_msg" ]; then
            fail "$failed_msg"
        fi
    else
        cod3_progress tools 18 "$total" "$total" -1 "Using cached ARM64 build tools ($total/$total)…"
    fi

    # Unpack immutable tools once into $tools_dir, stamped by verified archive SHA-256.
    cached_source_tgz="$dl_dir/${names[0]}"
    cached_wgpu_dir="$tools_dir/wgpu-native-29.0.1.1"
    cached_sdl_dir="$tools_dir/SDL2-2.32.10"
    cached_cmake_dir="$tools_dir/cmake-4.1.3"
    cached_ninja_dir="$tools_dir/ninja-1.13.2"
    cached_controller_db="$dl_dir/${names[5]}"
    cached_controller_lic="$dl_dir/${names[6]}"
    cached_controller_db_sha="${shas[5]}"
    cached_controller_lic_sha="${shas[6]}"

    require_private_native_paths "$cached_wgpu_dir" "$cached_sdl_dir" "$cached_cmake_dir" "$cached_ninja_dir"

    if [ ! -d "$cached_wgpu_dir" ] || [ "$(cat "$cached_wgpu_dir/.stamp" 2>/dev/null || :)" != "${shas[1]}" ]; then
        mkdir -p "$work/stage-wgpu"
        unzip -q "$dl_dir/${names[1]}" -d "$work/stage-wgpu"
        printf '%s\n' "${shas[1]}" > "$work/stage-wgpu/.stamp"
        rm -rf "$cached_wgpu_dir"
        mv "$work/stage-wgpu" "$cached_wgpu_dir"
    fi

    if [ ! -d "$cached_sdl_dir/SDL2.framework" ] ||
       [ "$(cat "$cached_sdl_dir/.stamp" 2>/dev/null || :)" != "${shas[2]}" ] ||
       ! codesign --verify --strict --deep "$cached_sdl_dir/SDL2.framework" 2>/dev/null; then
        mkdir -p "$work/mount" "$work/stage-sdl"
        hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$dl_dir/${names[2]}" ||
            fail "macOS couldn’t mount the verified SDL2 disk image."
        ditto "$work/mount/SDL2.framework" "$work/stage-sdl/SDL2.framework"
        cp "$work/mount/License.txt" "$work/stage-sdl/SDL2.txt"
        hdiutil detach -quiet "$work/mount"
        codesign --verify --strict --deep "$work/stage-sdl/SDL2.framework"
        cat > "$work/stage-sdl/SDL2Config.cmake" <<'CMAKE'
add_library(SDL2::SDL2 INTERFACE IMPORTED)
set_target_properties(SDL2::SDL2 PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES "${CMAKE_CURRENT_LIST_DIR}/SDL2.framework/Headers"
  INTERFACE_LINK_LIBRARIES "${CMAKE_CURRENT_LIST_DIR}/SDL2.framework")
set(SDL2_FOUND TRUE)
CMAKE
        printf '%s\n' "${shas[2]}" > "$work/stage-sdl/.stamp"
        rm -rf "$cached_sdl_dir"
        mv "$work/stage-sdl" "$cached_sdl_dir"
    fi

    if [ ! -x "$cached_cmake_dir/CMake.app/Contents/bin/cmake" ] ||
       [ "$(cat "$cached_cmake_dir/.stamp" 2>/dev/null || :)" != "${shas[3]}" ]; then
        mkdir -p "$work/stage-cmake"
        tar -xzf "$dl_dir/${names[3]}" --strip-components 1 -C "$work/stage-cmake"
        printf '%s\n' "${shas[3]}" > "$work/stage-cmake/.stamp"
        rm -rf "$cached_cmake_dir"
        mv "$work/stage-cmake" "$cached_cmake_dir"
    fi

    if [ ! -x "$cached_ninja_dir/ninja" ] ||
       [ "$(cat "$cached_ninja_dir/.stamp" 2>/dev/null || :)" != "${shas[4]}" ]; then
        mkdir -p "$work/stage-ninja"
        unzip -q "$dl_dir/${names[4]}" -d "$work/stage-ninja"
        printf '%s\n' "${shas[4]}" > "$work/stage-ninja/.stamp"
        rm -rf "$cached_ninja_dir"
        mv "$work/stage-ninja" "$cached_ninja_dir"
    fi

    cod3_progress tools 22 "$total" "$total" -1 "ARM64 build tools ready"
}

# The session lock spans publication and recovery. Publish a pending receipt
# first, then swap the signed bundle atomically. A failed swap leaves the old
# app and receipt in place. On success only the old app enters the setup tree.
publish_native_build() {
    local stage=$1 target=$2 previous=${3:-} folder=${2%/*}
    local receipt="$folder/build-receipt" pending="$folder/.pending-receipt"
    require_private_native_paths "$folder" "$target" "$receipt" "$pending" "$folder/mcformat.py"
    if [ -n "$previous" ]; then
        [ -f "$target/Contents/MacOS/COD3" ] &&
            [ "$(sha "$target/Contents/MacOS/COD3")" = "$previous" ] &&
            codesign --verify --strict --deep "$target" ||
            fail "The previous ARM64 build changed during setup. Launch again to check it."
    fi
    if [ ! -e "$folder/mcformat.py" ]; then
        ln "$work/source/scripts/mcformat.py" "$folder/mcformat.py"
    fi
    native_receipt "$stage" > "$work/build-receipt"
    /usr/bin/python3 -I - "$stage" "$target" "$work/build-receipt" "$pending" "$receipt" "$previous" <<'PY'
import ctypes, os, sys

stage, target, fresh, pending, receipt, previous = sys.argv[1:]
rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
rename.restype = ctypes.c_int
RENAME_SWAP, RENAME_EXCL = 2, 4  # Darwin sys/stdio.h
try:
    os.replace(fresh, pending)
    if rename(os.fsencode(stage), os.fsencode(target), RENAME_SWAP if previous else RENAME_EXCL):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    os.replace(pending, receipt)
except OSError as e:
    sys.exit("ERROR: Cannot publish the local ARM64 build. " + e.strerror)
PY
}

recover_native_receipt() {
    local target=$1 folder=${1%/*} source="" patch="" binary=""
    local pending="$folder/.pending-receipt"
    [ -f "$pending" ] && [ -x "$target/Contents/MacOS/COD3" ] || return 0
    # An interruption after the swap but before the last rename leaves the
    # new signature and hash paired only with the pending receipt.
    read -r source patch binary < "$pending" || return 0
    if [[ "$source" =~ ^[a-f0-9]{40}$ && "$patch" =~ ^[a-f0-9]{64}$ && "$binary" =~ ^[a-f0-9]{64}$ ]] &&
        [ "$(cat "$target/Contents/Resources/upstream")" = "$source" ] &&
        [ "$(sha "$target/Contents/MacOS/COD3")" = "$binary" ] &&
        codesign --verify --strict --deep "$target"; then
        mv -f "$pending" "$folder/build-receipt"
    fi
}

build_native() {
    local iso=$1 stage="$work/Call of Duty 3.app" cmake ninja jobs
    local cache_work="$root/build-cache/work/$revision"
    require_private_native_paths "$root/build-cache" "$root/build-cache/work" "$cache_work" \
        "$cache_work/source" "$cache_work/generated" "$cache_work/build"
    preflight_native_build "$cache_work"
    mkdir -p "$cache_work"

    local cached_source_tgz="" cached_wgpu_dir="" cached_sdl_dir="" cached_cmake_dir="" cached_ninja_dir=""
    local cached_controller_db="" cached_controller_lic="" cached_controller_db_sha="" cached_controller_lic_sha=""
    prepare_native_tools
    cmake="$cached_cmake_dir/CMake.app/Contents/bin/cmake"
    ninja="$cached_ninja_dir/ninja"

    cod3_progress extract 24 0 2 -1 "Extracting PS2 boot executable and applying patches…"
    mkdir -p "$work/source" "$work/generated"
    tar -xzf "$cached_source_tgz" --strip-components 1 -C "$work/source"
    mkdir -p "$work/source/third_party"
    cp -cRp "$cached_wgpu_dir" "$work/source/third_party/wgpu-native" 2>/dev/null ||
        cp -Rp "$cached_wgpu_dir" "$work/source/third_party/wgpu-native"
    rm -f "$work/source/third_party/wgpu-native/.stamp"
    # Always apply patches fresh onto verified upstream sources with --fuzz=0,
    # then sync into the persistent cache preserving mtimes of unchanged files.
    (cd "$work/source" && /usr/bin/python3 -I "$kit/cod3-native.py")
    sync_tree_preserve_mtime "$work/source" "$cache_work/source"
    "$kit/../../Helpers/COD3Disc" "$iso" --extract-elf "$work/boot.elf" >/dev/null
    local elf_sha
    elf_sha=$(sha "$work/boot.elf")
    cod3_progress extract 26 2 2 -1 "Extracted PS2 boot executable ($revision)"

    jobs=$(native_build_jobs)
    local clang_ver sdk_ver build_env_digest
    clang_ver=$(/usr/bin/clang++ --version 2>/dev/null | head -n 1 || true)
    sdk_ver=$(xcrun --show-sdk-version 2>/dev/null || true)
    build_env_digest=$(printf '%s\n' \
        "cod3-build-env-v2" "$native_source" "$clang_ver" "$sdk_ver" \
        "$(cat "$cached_wgpu_dir/.stamp")" "$(cat "$cached_sdl_dir/.stamp")" \
        "$(cat "$cached_cmake_dir/.stamp")" "$(cat "$cached_ninja_dir/.stamp")" \
        | /usr/bin/openssl dgst -sha256)

    local used_warm_cache=0
    if [ -d "$cache_work/build" ] && [ "$(cat "$cache_work/build-env" 2>/dev/null || :)" = "$build_env_digest" ]; then
        used_warm_cache=1
    else
        rm -rf "$cache_work/build" "$cache_work/generated" "$cache_work/gen-digest"
        printf '%s\n' "$build_env_digest" > "$work/build-env"
        mv "$work/build-env" "$cache_work/build-env"
    fi

    local options=(-G Ninja "-DCMAKE_MAKE_PROGRAM=$ninja" -DCMAKE_CXX_COMPILER=/usr/bin/clang++
        -DCMAKE_OBJCXX_COMPILER=/usr/bin/clang++
        "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local" -DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_BUILD_TYPE=Release "-DCMAKE_CXX_FLAGS_RELEASE=-O2 -g0 -DNDEBUG -pipe"
        -DPS2_GS_PCSX2=OFF -DPS2_REQUIRE_SDL2=ON "-DSDL2_DIR=$cached_sdl_dir"
        -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON "-DCMAKE_INSTALL_RPATH=@executable_path/../Frameworks")

    local attempt=0 build_ok=0
    while [ "$attempt" -lt 2 ]; do
        attempt=$((attempt + 1))
        : > "$work/compiler.log"
        if [ "$attempt" -eq 2 ]; then
            cod3_progress compile 40 0 0 -1 "Recovering build cache and retrying cleanly…"
            rm -rf "$cache_work/build" "$cache_work/generated" "$cache_work/gen-digest"
        fi
        cod3_progress recompile 28 0 2 -1 "Preparing EE/VU recompiler ($jobs parallel jobs)…"
        if ! "$cmake" -S "$cache_work/source" -B "$cache_work/build" "${options[@]}" >> "$work/compiler.log" 2>&1; then
            [ "$attempt" -eq 1 ] && [ "$used_warm_cache" = 1 ] && continue
            return 1
        fi
        if ! run_ninja_with_progress "$ninja" "$cache_work/build" "$jobs" eerecomp recompile 28 33 "Building EE recompiler" "$work/compiler.log"; then
            [ "$attempt" -eq 1 ] && [ "$used_warm_cache" = 1 ] && continue
            return 1
        fi
        local eerecomp_sha gen_key
        eerecomp_sha=$(sha "$cache_work/build/eerecomp")
        gen_key="$elf_sha $eerecomp_sha"
        if [ -d "$cache_work/generated" ] && [ "$(cat "$cache_work/gen-digest" 2>/dev/null || :)" = "$gen_key" ]; then
            cod3_progress recompile 38 2 2 -1 "Reusing cached EE/VU translation for $revision"
        else
            cod3_progress recompile 34 1 2 -1 "Recompiling PS2 EE/VU code for Apple silicon…"
            rm -rf "$work/generated"
            mkdir -p "$work/generated"
            if ! "$cache_work/build/eerecomp" "$work/boot.elf" --out "$work/generated" >> "$work/compiler.log" 2>&1; then
                [ "$attempt" -eq 1 ] && [ "$used_warm_cache" = 1 ] && continue
                return 1
            fi
            sync_tree_preserve_mtime "$work/generated" "$cache_work/generated"
            printf '%s\n' "$gen_key" > "$work/gen-digest"
            mv "$work/gen-digest" "$cache_work/gen-digest"
            cod3_progress recompile 38 2 2 -1 "Finished EE/VU recompilation for Apple silicon"
        fi
        if ! "$cmake" -S "$cache_work/source" -B "$cache_work/build" "${options[@]}" "-DPS2_GENERATED=$cache_work/generated" >> "$work/compiler.log" 2>&1; then
            [ "$attempt" -eq 1 ] && [ "$used_warm_cache" = 1 ] && continue
            return 1
        fi
        cod3_progress compile 40 0 0 -1 "Compiling native Metal binary ($jobs parallel jobs)…"
        if run_ninja_with_progress "$ninja" "$cache_work/build" "$jobs" ps2run compile 40 92 "Compiling native Metal binary" "$work/compiler.log"; then
            build_ok=1
            break
        fi
        [ "$attempt" -eq 1 ] && [ "$used_warm_cache" = 1 ] && continue
        return 1
    done
    [ "$build_ok" = 1 ] || return 1

    mv "$work/compiler.log" "$work/compiled.log"
    cod3_progress package 94 1 3 -1 "Packaging and signing native ARM64 app…"
    mkdir -p "$stage/Contents"/{MacOS,Frameworks,Resources}
    cp -c "$cache_work/build/ps2run" "$stage/Contents/MacOS/COD3" 2>/dev/null ||
        cp "$cache_work/build/ps2run" "$stage/Contents/MacOS/COD3"
    chmod 0755 "$stage/Contents/MacOS/COD3"
    ditto "$cached_sdl_dir/SDL2.framework" "$stage/Contents/Frameworks/SDL2.framework"
    cp "$work/source"/{LICENSE,LICENSE-MIT.txt,NOTICE.txt} "$cached_sdl_dir/SDL2.txt" "$stage/Contents/Resources/"
    [ "$(sha "$cached_controller_db")" = "$cached_controller_db_sha" ] ||
        fail "SDL controller layouts failed verification. Nothing was installed."
    [ "$(sha "$cached_controller_lic")" = "$cached_controller_lic_sha" ] ||
        fail "SDL controller license failed verification. Nothing was installed."
    cp "$cached_controller_db" "$stage/Contents/Resources/gamecontrollerdb.txt"
    cp "$cached_controller_lic" "$stage/Contents/Resources/ControllerDB-license.txt"
    cat > "$stage/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.siliconium.cod3</string>
<key>CFBundleName</key><string>Call of Duty 3</string>
<key>CFBundleExecutable</key><string>COD3</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.games</string>
</dict></plist>
PLIST
    echo "$native_source" > "$stage/Contents/Resources/upstream"
    # Drop linker debug paths, preserving the exports used by live EE/VU code.
    /usr/bin/strip -S "$stage/Contents/MacOS/COD3"
    codesign --force -s - "$stage"
    codesign --verify --strict --deep "$stage"
    cod3_progress package 97 3 3 -1 "Publishing verified native ARM64 build…"
    publish_native_build "$stage" "$native_app" "${2:-}"
}

# Locate Siliconium's bundled zero-dependency ARM64 PS2 engine helper without
# following symlinks. Test override requires explicit SIL_TEST_MODE=1.
bundled_native_engine() {
    local candidate
    if [ "${SIL_TEST_MODE:-0}" = 1 ] && [ -n "${SIL_COD3_ENGINE_BIN:-}" ]; then
        candidate="$SIL_COD3_ENGINE_BIN"
    else
        candidate="$kit/../../Helpers/SiliconiumCOD3"
    fi
    [ -f "$candidate" ] && [ ! -L "$candidate" ] && [ -x "$candidate" ] || return 1
    printf '%s\n' "$candidate"
}

# Instant zero-CLT launch via Siliconium's bundled SiliconiumCOD3 engine
# (direct ARM64/NEON MAP_JIT + Hardware-First 4K/160Hz MetalGS + MTLBinaryArchive).
launch_bundled_native() {
    local iso=$1 scale=$2 fps=$3 hud=$4 sharpen=$5 resume=$6 mouse=$7 display=$8 fg=$9
    local invert_y=${10:-0} rumble=${11:-1} deadzone=${12:-0.08}
    local unlock_fps=${13:-0} target_hz=${14:-adaptive} direct_mouse=${15:-1}
    local renderer=${16:-tbdr} af=${17:-0} metalfx=${18:-0} fullscreen=${19:-1}
    : "$resume" "$fg" "$renderer"
    local engine
    engine=$(bundled_native_engine) || fail "The built-in SiliconiumCOD3 engine helper is unavailable."
    local mc_root="$root/engine-mc0" cache_root="$root/metal-cache"
    local state_root="$root/savestates" controls_file="$root/controls.conf"
    local mc_dir="$mc_root/$revision" cache_dir="$cache_root/$revision"
    local state_dir="$state_root/$revision"
    require_private_native_paths "$mc_root" "$mc_dir" "$cache_root" "$cache_dir" \
        "$state_root" "$state_dir" "$controls_file"
    [ ! -e "$controls_file" ] || [ -f "$controls_file" ] ||
        fail "Check the Call of Duty 3 controls configuration file. It must be a regular file."
    mkdir -p "$mc_dir" "$cache_dir" "$state_dir"

    local disp_info="" detected_hz=0 disp_w=0 disp_h=0 detected_aspect=1.777778
    disp_info=$("$kit/../../Helpers/COD3Disc" --display-info 2>/dev/null || true)
    if [ -n "$disp_info" ]; then
        read -r detected_hz disp_w disp_h detected_aspect <<< "$disp_info" || true
    fi
    if ! [[ "$detected_hz" =~ ^[0-9]{1,4}$ ]]; then detected_hz=0; fi
    if ! [[ "$detected_aspect" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then detected_aspect=1.777778; fi

    local aspect_arg="16:9" fill_flag="--no-fill-screen"
    case "$display" in
        original) aspect_arg="4:3" ;;
        wide) aspect_arg="16:9" ;;
        fill) aspect_arg="16:9"; fill_flag="--fill-screen" ;;
        21:9) aspect_arg="21:9" ;;
        32:9) aspect_arg="32:9" ;;
        ultrawide)
            aspect_arg=$(LC_ALL=C awk -v a="$detected_aspect" 'BEGIN {
                lo = 16.0 / 9.0; hi = 32.0 / 9.0;
                if (a < lo) a = lo;
                if (a > hi) a = hi;
                printf "%.6f", a
            }') ;;
        *) fail "Invalid PS2 screen shape." ;;
    esac

    local unlock_flag="--no-fps-unlock" resolved_hz=60
    if [ "$unlock_fps" = 1 ] && [ "$revision" = SLUS-21426_5E843024 ]; then
        unlock_flag="--fps-unlock"
        if [ "$target_hz" = adaptive ]; then
            resolved_hz=$detected_hz
            if [ "$resolved_hz" -lt 30 ]; then resolved_hz=60
            elif [ "$resolved_hz" -gt 240 ]; then resolved_hz=240; fi
        elif [ "$target_hz" = 0 ]; then
            resolved_hz=0
        else
            resolved_hz=$target_hz
        fi
    elif [ "$fps" = 1 ] && [ "$revision" = SLUS-21426_5E843024 ]; then
        unlock_flag="--fps-unlock"
        resolved_hz=60
    fi

    local aniso_arg=1
    case "$af" in
        1|8) aniso_arg=8 ;;
        16) aniso_arg=16 ;;
        *) aniso_arg=1 ;;
    esac

    local speed_num mouse_sens
    case "$mouse" in
        precision) speed_num=0.28 ;;
        balanced)  speed_num=0.44 ;;
        fast)      speed_num=0.72 ;;
        *)         speed_num=$mouse ;;
    esac
    mouse_sens=$(LC_ALL=C awk -v s="$speed_num" 'BEGIN {
        v = s / 0.44;
        if (v < 0.10) v = 0.10;
        if (v > 5.00) v = 5.00;
        printf "%.3f", v
    }')

    local args=(
        --iso "$iso"
        --scale "$scale"
        --aspect "$aspect_arg"
        "$fill_flag"
        --hz "$resolved_hz"
        "$unlock_flag"
        --aniso "$aniso_arg"
        --mouse-sens "$mouse_sens"
        --deadzone "$deadzone"
        --mc-dir "$mc_dir"
        --cache-dir "$cache_dir"
        --state-dir "$state_dir"
        --controls-file "$controls_file"
    )
    if [ "$fullscreen" = 1 ]; then args+=(--fullscreen); else args+=(--windowed); fi
    if [ "$invert_y" = 1 ]; then args+=(--mouse-invert); else args+=(--no-mouse-invert); fi
    if [ "$direct_mouse" = 1 ]; then args+=(--direct-mouse); else args+=(--no-direct-mouse); fi
    if [ "$rumble" = 1 ]; then args+=(--rumble); else args+=(--no-rumble); fi
    if [ "$sharpen" = 1 ]; then args+=(--sharpen); else args+=(--no-sharpen); fi
    if [ "$metalfx" = 1 ]; then args+=(--metalfx); else args+=(--no-metalfx); fi
    if [ "$hud" = true ]; then args+=(--show-stats); else args+=(--no-show-stats); fi

    cleanup
    trap - EXIT INT TERM HUP
    trap '' PIPE
    cd "$mc_dir"
    cod3_progress launch 100 1 1 0 "Starting Call of Duty 3 on Siliconium ARM64…"
    exec "$engine" "${args[@]}"
}

launch_native() {
    local iso=$1 scale=$2 fps=$3 hud=$4 sharpen=$5 resume=$6 mouse=$7 display=$8 fg=$9
    local invert_y=${10:-0} rumble=${11:-1} deadzone=${12:-0.08}
    local unlock_fps=${13:-0} target_hz=${14:-adaptive} direct_mouse=${15:-1}
    local renderer=${16:-tbdr} af=${17:-0} metalfx=${18:-0} fullscreen=${19:-1}
    if [ "$scale" -gt 4 ]; then scale=4; fi
    local dir="$root/native/$revision" input=/dev/null
    local native_app="$dir/Call of Duty 3.app"
    require_private_native_paths "$root/native" "$dir" "$native_app" "$dir/build-receipt" "$dir/.pending-receipt" \
        "$dir/mcformat.py" "$dir/ee-live" "$dir/vu1-live" "$dir/keys.ini"
    local file
    for file in "$dir/build-receipt" "$dir/.pending-receipt" "$dir/mcformat.py"; do
        [ ! -e "$file" ] || [ -f "$file" ] || fail "Check the files in the local ARM64 build folder."
    done
    if [ "${checkpoint:-0}" = 1 ]; then
        require_native_checkpoint "$fps" "$display"
    fi
    mkdir -p "$dir"
    recover_native_receipt "$native_app"

    # Verify the existing signed build and patch digest once per launch.
    local expected_patches current_bin_sha="" built_now=0 verified_sig=0
    expected_patches=$(native_patch_digest)
    if [ ! -e "$native_app" ]; then
        build_native "$iso"
        built_now=1
    elif [ -x "$native_app/Contents/MacOS/COD3" ] && [ -f "$dir/build-receipt" ]; then
        local saved_src="" saved_patch="" saved_bin=""
        read -r saved_src saved_patch saved_bin < "$dir/build-receipt" || true
        # If Siliconium updated the pinned upstream or cod3-native patches while the
        # existing local binary still matches its receipt and signature, rebuild
        # cleanly in place (keeping campaign.ps2 and live caches intact).
        if [ -n "$saved_bin" ]; then
            current_bin_sha=$(sha "$native_app/Contents/MacOS/COD3")
            if [ "$current_bin_sha" = "$saved_bin" ] &&
               codesign --verify --strict --deep "$native_app" 2>/dev/null; then
                verified_sig=1
                if [ "$saved_src $saved_patch" != "$native_source $expected_patches" ]; then
                    cod3_progress preflight 3 0 1 -1 "Updating the local ARM64 build for new Siliconium improvements…"
                    build_native "$iso" "$saved_bin"
                    built_now=1
                    verified_sig=0
                    current_bin_sha=""
                fi
            fi
        fi
    fi
    if [ "$built_now" = 1 ]; then
        current_bin_sha=$(sha "$native_app/Contents/MacOS/COD3")
        verified_sig=0
    elif [ -z "$current_bin_sha" ] && [ -x "$native_app/Contents/MacOS/COD3" ]; then
        current_bin_sha=$(sha "$native_app/Contents/MacOS/COD3")
    fi
    [ -x "$native_app/Contents/MacOS/COD3" ] &&
        [ "$(cat "$native_app/Contents/Resources/upstream" 2>/dev/null || :)" = "$native_source" ] &&
        [ "$native_source $expected_patches $current_bin_sha" = "$(cat "$dir/build-receipt" 2>/dev/null || :)" ] &&
        { [ "$verified_sig" = 1 ] || codesign --verify --strict --deep "$native_app"; } ||
        fail "The local ARM64 build is incomplete or changed. Check the Call of Duty 3 game folder."
    if [ "${checkpoint:-0}" = 1 ]; then
        local native_dir="$dir"
        dir="$root/checkpoints/native/$revision"
        prepare_native_checkpoint "$iso" "$native_dir" "$dir"
        # Reuse just the translated code. All runtime files, including
        # quick saves and memory card data, belong to the training profile.
        export PS2_EE_LIVE="$native_dir/ee-live" PS2_VU_LIVE="$native_dir/vu1-live"
        if [ -f "$native_dir/keys.ini" ]; then input="$native_dir/keys.ini"; fi
    else
        create_native_card "$dir"
    fi
    require_private_native_paths "$dir/keys.ini" "$dir/screen.txt"
    if [ -f "$dir/keys.ini" ]; then input="$dir/keys.ini"; fi
    cod3_native_input "$mouse" "$invert_y" < "$input" > "$work/keys.ini"
    mv "$work/keys.ini" "$dir/keys.ini"
    local args=(--disc "$iso" --game-dir "$dir" --memcard "$dir/campaign.ps2" --no-record)
    if [ "$fullscreen" = 1 ]; then
        args+=(--fullscreen)
        export SIL_COD3_FULLSCREEN=1
    else
        unset SIL_COD3_FULLSCREEN
    fi
    export PS2_KEYS="$dir/keys.ini" PS2_WINDOW_TITLE="Call of Duty 3" PS2_SCALE="$scale"
    # Keep live EE/VU1 JIT compilation on Apple Silicon Performance cores with
    # larger batches and short delays so entering new maps warms up in seconds
    # instead of crawling on Efficiency cores (upstream defaults: nice +10,
    # vu jobs=2, first_chunk=2, chunk=24, delay=300ms).
    local live_jobs
    live_jobs=$(native_live_jit_jobs)
    export PS2_VU_LIVE_PRIORITY="${PS2_VU_LIVE_PRIORITY:-normal}"
    export PS2_VU_LIVE_JOBS="${PS2_VU_LIVE_JOBS:-$live_jobs}"
    export PS2_EE_LIVE_BGJOBS="${PS2_EE_LIVE_BGJOBS:-$live_jobs}"
    export PS2_VU_LIVE_FIRST_CHUNK="${PS2_VU_LIVE_FIRST_CHUNK:-16}"
    export PS2_VU_LIVE_CHUNK="${PS2_VU_LIVE_CHUNK:-48}"
    export PS2_VU_LIVE_DELAY_MS="${PS2_VU_LIVE_DELAY_MS:-50}"
    # MetalGS replaces the GPU backend inside the upstream classic GS.
    # Keep PAL and the legacy hardware-drawing experiment on wgpu.
    if [ "$revision" != SLUS-21426_5E843024 ] || [ "${PS2_GPU_HW:-0}" = 1 ]; then renderer=0; fi
    export PS2_GS=classic PS2_GS_METAL="$renderer" PS2_SHARP_2D=1 PS2_LOOK=crisp
    export SDL_VIDEO_MINIMIZE_ON_FOCUS_LOSS=0
    export SDL_MOUSE_RELATIVE_SCALING=0 SDL_MOUSE_RELATIVE_SYSTEM_SCALE=0
    if [ -f "$kit/tools/gamecontrollerdb.sh" ]; then
        . "$kit/tools/gamecontrollerdb.sh"
        sil_configure_sdl_gamecontrollerdb
    fi
    export SIL_COD3_SCREEN="$display" SIL_COD3_REVISION="$revision"
    export SIL_COD3_RUMBLE="$rumble" SIL_COD3_STICK_DEADZONE="$deadzone"
    # Borderless desktop fullscreen avoids the focus loss caused by a
    # separate macOS Space appearing after the game has already started.
    export SDL_VIDEO_MAC_FULLSCREEN_SPACES=0
    unset SDL_VIDEO_HIGHDPI_DISABLED
    if [ "$scale" = 1 ]; then export SDL_VIDEO_HIGHDPI_DISABLED=1; fi
    unset SIL_COD3_FILL SIL_COD3_TIMING SIL_COD3_ASPECT PS2_NO_LIMIT
    unset SIL_COD3_UNLOCK SIL_COD3_TARGET_HZ SIL_COD3_MAX_JUMP_MS PS2_EE_SPEED
    unset SIL_COD3_DIRECT_MOUSE SIL_COD3_MOUSE_DEG SIL_COD3_MOUSE_INVERT
    unset SIL_COD3_VIRTUAL_HZ SIL_COD3_PACE_HEADLESS SIL_COD3_OFFSCREEN SIL_COD3_PMOVE_FIXED PS2_METAL_SKIP PS2_GPU_SKIP
    local detected_hz
    detected_hz=$("$kit/../../Helpers/COD3Disc" --refresh-hz 2>/dev/null || echo 0)
    if ! [[ "$detected_hz" =~ ^[0-9]{1,4}$ ]]; then detected_hz=0; fi
    export SIL_COD3_DISPLAY_HZ="$detected_hz"
    if [ "$unlock_fps" = 1 ] && [ "$revision" = SLUS-21426_5E843024 ]; then
        local resolved_hz=$target_hz
        if [ "$resolved_hz" = adaptive ]; then
            resolved_hz=$detected_hz
            if [ "$resolved_hz" -lt 30 ] || [ "$resolved_hz" -gt 480 ]; then resolved_hz=60; fi
        fi
        export SIL_COD3_UNLOCK="$revision" PS2_EE_SPEED=800
        # A 3× frame can take over 50 ms. Advance only elapsed guest time,
        # bounded at 100 ms so longer stalls cannot skip ahead indefinitely.
        export SIL_COD3_TARGET_HZ="$resolved_hz" SIL_COD3_MAX_JUMP_MS=100
    else
        case "$revision-$fps" in
            SLUS-21426_5E843024-1|SLES-54167_247F025E-1) export SIL_COD3_TIMING="$revision" ;;
        esac
    fi
    if [ "$direct_mouse" = 1 ] && [ "$revision" = SLUS-21426_5E843024 ]; then
        local speed_num
        case "$mouse" in
            precision) speed_num=0.28 ;;
            balanced)  speed_num=0.44 ;;
            fast)      speed_num=0.72 ;;
            *)         speed_num=$mouse ;;
        esac
        export SIL_COD3_DIRECT_MOUSE="$revision"
        export SIL_COD3_MOUSE_DEG=$(LC_ALL=C awk -v s="$speed_num" 'BEGIN { d = s * 0.08; if (d < 0.001) d = 0.001; if (d > 1.0) d = 1.0; printf "%.4f", d }')
        if [ "$invert_y" = 1 ]; then export SIL_COD3_MOUSE_INVERT=1; fi
    fi
    unset MTL_HUD_ENABLED
    export SIL_COD3_STATS=0 SIL_COD3_AF=0 PS2_METAL_ANISO=1 SIL_COD3_METALFX=0 SIL_COD3_SHARPEN=0
    if [ "$renderer" = 0 ]; then
        if [ "$sharpen" = 1 ]; then export PS2_SHARP_2D=2 PS2_LOOK=sharp_edges; fi
        if [ "$hud" = true ]; then export MTL_HUD_ENABLED=1; fi
    else
        # The interpolation shim counts its own generated presents. It must
        # never be injected into MetalGS, whose HUD counts real frames.
        fg=0
        export PS2_PRESENT_MODE="${PS2_PRESENT_MODE:-fifo}"
        export SIL_COD3_METALFX="$metalfx" SIL_COD3_SHARPEN="$sharpen"
        if [ "$hud" = true ]; then export SIL_COD3_STATS=1; fi
        if [ "$renderer" = tbdr ]; then
            case "$af" in
                1|8) export SIL_COD3_AF=1 PS2_METAL_ANISO=8 ;; # 1 is the legacy toggle
                16) export SIL_COD3_AF=1 PS2_METAL_ANISO=16 ;;
            esac
        fi
    fi
    case "$display" in
        original) ;;
        wide|fill|ultrawide|21:9|32:9)
            args+=(--widescreen)
            if [ "$display" = fill ]; then export SIL_COD3_FILL=1; fi
            if [ "$revision" = SLUS-21426_5E843024 ]; then
                "$kit/../../Helpers/COD3Disc" "$iso" --screen "$display" > "$work/wide"
                read -r SIL_COD3_ASPECT < "$work/wide"
                export SIL_COD3_ASPECT
                tail -n +2 "$work/wide" > "$work/screen.txt"
                mv "$work/screen.txt" "$dir/screen.txt"
                args+=(--widescreen-patches "$dir/screen.txt")
            fi ;;
        *) fail "Invalid PS2 screen shape." ;;
    esac
    local session="$dir/sessions/$fps-${display/:/x}-${SIL_COD3_ASPECT:-default}" state
    if [ "${PS2_GPU_HW:-0}" = 1 ]; then session="$session-hw"; fi
    if [ -n "${SIL_COD3_UNLOCK:-}" ]; then session="$session-unlock"; fi
    require_private_native_paths "$dir/sessions" "$session" "$session/states" "$session/resume-attempt"
    args+=(--quick-dir "$session")
    # Automatically try each valid F5 snapshot just once. A corrupt or truncated
    # state is skipped before launch so it never blocks a cold start.
    if [ "${checkpoint:-0}" = 1 ]; then
        args+=(--load-state "$dir/training.state")
    elif [ "$resume" = true ]; then
        if state=$(newest_valid_native_quick_state "$session"); then
            args+=(--load-state "$state")
        fi
    fi
    cleanup
    trap - EXIT INT TERM HUP
    trap '' PIPE
    cd "$dir"
    cod3_progress launch 100 1 1 0 "Starting Call of Duty 3 on ARM64…"
    frame_generation "$fg" COD3
    exec "$native_app/Contents/MacOS/COD3" "${args[@]}"
}
