#!/bin/bash
# Dedicated PS2 runtime. Runs in place from the app's kit, outside every Wine
# prefix. Never install over a standalone emulator or share its memory cards.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
kit=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cod3_start_time=$SECONDS
cod3_bg_pids=()
. "$kit/cod3-input.sh"
. "$kit/cod3-native.sh"
root=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}/cod3
app="$root/PCSX2.app"
patch=SLUS-21426_5E843024.pnach
pal_patch=SLES-54167_247F025E.pnach
pal_sha=99a6ca59bf6a7c15a25b26143122e1437e03b165f563c73dfcba08e556f3a614
patch_sha=8753aaecf060e5a31cfd719d5751aff83758074a90bbdc24ace8e6eaf602a1de
open_sha=6d3237c86daf6572d020c26e61d9e4802283b051efee181ba74889b1d83436e4

fail() { echo "ERROR: $*" >&2; exit 1; }
sha() { /usr/bin/openssl dgst -sha256 < "$1"; }

# Emit structured stage-by-stage progress for the Siliconium UI alongside
# backwards-compatible "==> " status lines.
cod3_progress() {
    local stage=$1 pct=$2 cur=${3:-0} total=${4:-0} eta=${5:--1} msg=$6 emit_step=${7:-1}
    local elapsed=$((SECONDS - cod3_start_time))
    printf 'COD3_PROGRESS|%s|%s|%s|%s|%s|%s|%s\n' \
        "$stage" "$pct" "$cur" "$total" "$elapsed" "$eta" "$msg"
    if [ "$emit_step" = 1 ]; then
        printf '==> %s\n' "$msg"
    fi
}

fetch() {
    curl -q -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 300 -o "$2" "$1" ||
        fail "Couldn’t download $4. Check your connection and try again."
    [ "$(sha "$2")" = "$3" ] || fail "$4 failed verification. Nothing was installed."
}

check_disc() {
    [[ "$1" = /* && -f "$1" && -r "$1" ]] || fail "Select the Call of Duty 3 PS2 ISO again."
    local identity cached="" cached_rev="" cached_id="" cached_fp=""
    local verify_out="" fast_fp="" crc_ok=0 size checksum
    # Stable file identity (device, inode, size, mtime). Omitting volatile ctime
    # avoids spurious re-verification when Finder tags or xattrs change.
    identity=$(stat -Lf '%d-%i-%z-%.9Fm' "$1")
    if [ "${SIL_COD3_FULL_VERIFY:-0}" != 1 ] && [ -f "$root/disc-verified" ] && [ ! -L "$root/disc-verified" ]; then
        cached=$(cat "$root/disc-verified" 2>/dev/null || :)
        read -r cached_rev cached_id cached_fp <<< "$cached" || true
        if [[ "$cached_rev" =~ ^(SLUS-21426|SLES-5416[678])_[0-9A-F]{8}$ ]] && [ "$cached_id" = "$identity" ]; then
            revision=$cached_rev
            cod3_progress verify 25 1 1 -1 "Detected Call of Duty 3 ($revision)" 0
            echo "==> Detected Call of Duty 3 ($revision)"
            return 0
        fi
    fi
    cod3_progress verify 5 0 1 -1 "Verifying the PS2 disc image…"
    verify_out=$("$kit/../../Helpers/COD3Disc" --verify "$1") || exit 1
    read -r revision fast_fp crc_ok <<< "$verify_out"
    # Redump v1.01 data from PCSX2's RedumpDatabase.yaml. Full-disc MD5 runs
    # only when SIL_COD3_FULL_VERIFY=1 or when a revision's ELF CRC isn't pinned.
    case "$revision" in
        SLUS-21426_*) size=3730374656; checksum=723cc1164f46836d487cbf95ceee70c4 ;;
        SLES-54166_*) size=3647340544; checksum=5eaab6265ace42ad3ba3cb01459ecd67 ;;
        SLES-54167_*) size=4530536448; checksum=56dd3affc5f736fc0af7944bdf385a11 ;;
        SLES-54168_*) size=3387686912; checksum=2b7af7675c402e05a83a943ae047f3aa ;;
        *) fail "Select a Call of Duty 3 PS2 ISO." ;;
    esac
    if [ "${SIL_COD3_FULL_VERIFY:-0}" = 1 ] || [ "$crc_ok" != 1 ]; then
        cod3_progress verify 6 0 1 -1 "Running full disc checksum verification…"
        [ "$(stat -Lf %z "$1")" = "$size" ] &&
            [ "$(md5 -q "$1")" = "$checksum" ] ||
            fail "The disc doesn’t match the complete ${revision%_*} v1.01 image. Check your dump."
    fi
    [ "$(stat -Lf '%d-%i-%z-%.9Fm' "$1")" = "$identity" ] ||
        fail "The disc image changed during verification. Finish copying it and try again."
    printf '%s %s %s\n' "$revision" "$identity" "$fast_fp" > "$work/verified"
    mv "$work/verified" "$root/disc-verified"
    cod3_progress verify 8 1 1 -1 "Detected Call of Duty 3 ($revision)"
}

cleanup() {
    local status=$? pid
    if [ "${#cod3_bg_pids[@]}" -gt 0 ]; then
        for pid in "${cod3_bg_pids[@]}"; do
            kill "$pid" 2>/dev/null || true
        done
        for pid in "${cod3_bg_pids[@]}"; do
            wait "$pid" 2>/dev/null || true
        done
        cod3_bg_pids=()
    fi
    if [ "$status" != 0 ] && [ "$status" != 130 ] && [ -n "${work:-}" ] && [ -s "$work/compiler.log" ]; then
        mkdir -p "${root%/*}/logs"
        tail -100 "$work/compiler.log" > "$work/cod3-compiler.log"
        mv "$work/cod3-compiler.log" "${root%/*}/logs/cod3-compiler.log"
        echo "ERROR: ARM64 compilation failed. See logs/cod3-compiler.log or select PCSX2 in game settings." >&2
    fi
    if [ -n "${work:-}" ] && [ -d "$work/mount" ] && /sbin/mount | grep -Fq " on $work/mount ("; then
        hdiutil detach "$work/mount" -quiet || return
    fi
    if [ -n "${work:-}" ]; then
        rm -rf "$work"
    fi
}

install_runtime() {
    local stage="$work/PCSX2.app"
    if [ ! -e "$app" ]; then
        cod3_progress tools 20 0 3 -1 "Downloading PCSX2 for Apple silicon (63 MB)…"
        fetch "https://github.com/bazley82/PCSX2ARM64/releases/download/v2.7.73.1-macOS-arm64/PCSX2-macOS-arm64-v2.7.73.1.dmg" \
            "$work/pcsx2.dmg" c181055a0a70b61cb14f2356860d6cbf4767621e2f563319a6c8333d77a60018 PCSX2
        local upstream=https://raw.githubusercontent.com/PCSX2/pcsx2_patches/1b2f9080d45ea626df84b818bcedf23c6edd635b/patches
        fetch "$upstream/$patch" "$work/$patch" "$patch_sha" "the NTSC game patch"
        fetch "$upstream/$pal_patch" "$work/$pal_patch" "$pal_sha" "the PAL game patch"
        cod3_progress package 70 2 3 -1 "Preparing Metal graphics and game fixes…"
        mkdir "$work/mount"
        hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$work/pcsx2.dmg" ||
            fail "macOS couldn’t mount the verified PCSX2 disk image."
        ditto "$work/mount/PCSX2.app" "$stage"
        hdiutil detach -quiet "$work/mount"
        codesign --verify --strict --deep "$stage" || fail "PCSX2 failed its signature check."
        # This release omits Resources/patches.zip. Supply both revision-specific
        # upstream entries, then reseal only the new, already ad-hoc bundle.
        zip -qjX "$stage/Contents/Resources/patches.zip" "$work/$patch" "$work/$pal_patch"
        codesign --force -s - --preserve-metadata=entitlements "$stage"
        codesign --verify --strict --deep "$stage"
        sha "$stage/Contents/MacOS/PCSX2" > "$work/binary-sha256"
        mv "$work/binary-sha256" "$root/binary-sha256"
        mv "$stage" "$app"
    fi
    [ -x "$app/Contents/MacOS/PCSX2" ] &&
        [ "$(sha "$app/Contents/MacOS/PCSX2")" = "$(cat "$root/binary-sha256")" ] &&
        codesign --verify --strict --deep "$app" ||
        fail "The private PCSX2 installation is incomplete or changed. Check Siliconium’s cod3 folder."
}

prepare_bios() {
    local source=$1
    if [ -z "$source" ]; then
        bios=OpenPS2BIOS-0.8.bin
        if [ ! -f "$root/bios/$bios" ] || [ "$(sha "$root/bios/$bios")" != "$open_sha" ]; then
            cod3_progress tools 15 0 1 -1 "Preparing OpenPS2BIOS…"
            fetch "https://github.com/TamaribaEmu/OpenPS2BIOS/releases/download/v0.8/$bios" \
                "$work/$bios" "$open_sha" OpenPS2BIOS
            mv "$work/$bios" "$root/bios/$bios"
        fi
    else
        # The app checks ROMDIR/ROMVER before passing a custom dump. Keep
        # PCSX2's NVRAM and MEC writes away from its original directory.
        [[ "$source" = /* && -f "$source" && -r "$source" ]] &&
            [ "$(stat -Lf %z "$source")" = 4194304 ] || fail "Choose your 4 MB PS2 BIOS again or use OpenPS2BIOS."
        bios="custom-$(sha "$source").bin"
        if ! cmp -s "$source" "$root/bios/$bios"; then
            cp "$source" "$work/$bios"
            mv "$work/$bios" "$root/bios/$bios"
        fi
    fi
}

configure() {
    local scale=$1 fps=$2 hud=$3 sharpen=${4:-0} resume=${5:-false} ini="$root/inis/PCSX2.ini"
    local mouse=${6:-balanced} display=${7:-original} aspect wide=0
    case "$display" in
        original) aspect=4:3 ;;
        wide) aspect=16:9 ;;
        fill) aspect=Stretch ;;
        *) fail "Invalid PS2 screen shape." ;;
    esac
    # This revision tests the live cg_widescreen flag before widening the
    # camera frustum. Keep its separate saved preference and zoom FOV alone.
    if [ "$revision" = SLUS-21426_5E843024 ] && [ "$display" != original ]; then
        wide=1
        local widefile="$root/patches/${revision}_Siliconium.pnach"
        mkdir -p "$root/patches"
        cat > "$work/wide" <<'PNACH'
[Siliconium 16x9]
author=Siliconium
description=Use the game's widescreen camera and HUD during play.
patch=1,EE,004C1AD4,word,00000001
PNACH
        if [ ! -e "$widefile" ]; then mv "$work/wide" "$widefile"
        elif ! cmp -s "$work/wide" "$widefile"; then fail "The US widescreen patch changed. Choose Original 4:3 to continue."
        fi
    fi
    if [ "$fps" = 1 ]; then
        case "$revision" in
            SLUS-21426_5E843024) fps=60 ;;
            SLES-54167_247F025E) fps=50 ;;
            *) fps=0 ;;
        esac
    fi
    # Seed only the private profile. On relaunch retain user bindings, sound,
    # hotkeys and other settings, including repeated keys in SimpleIni.
    if [ ! -e "$ini" ]; then
        cat > "$work/base" <<'INI'
[UI]
SettingsVersion = 1
PauseOnFocusLoss = true
DoubleClickTogglesFullscreen = false
ConfirmShutdown = false
InhibitScreensaver = true

[Filenames]
[EmuCore]
EnableGameFixes = true
EnablePatches = true

[EmuCore/Speedhacks]
vuThread = true

[EmuCore/GS]
Renderer = 17
MaxAnisotropy = 16

[Patches]

[MemoryCards]
Slot2_Enable = false

INI
        cod3_input "$mouse" >> "$work/base"
    else
        cod3_mouse_profile "$mouse" < "$ini" > "$work/base"
    fi
    LC_ALL=C awk -v wide="$wide" -v aspect="$aspect" -v sharpen="$sharpen" -v resume="$resume" -v bios="$bios" -v scale="$scale" -v fps="$fps" -v hud="$hud" '
        function enable_patches() {
            if (fps) print "Enable = " fps " FPS"
            if (wide) print "Enable = Siliconium 16x9"
        }
        /^\[/ { section=$0 }
        section=="[Filenames]" && /^BIOS *=/ {next}
        section=="[EmuCore]" && /^(SaveStateOnShutdown|EnableFastBootFastForward) *=/ {next}
        section=="[EmuCore/GS]" && /^(AspectRatio|CASMode|upscale_multiplier|OsdShowFPS|OsdShowSpeed) *=/ {next}
        section=="[Patches]" && /^Enable *= *((50|60) FPS|Siliconium 16x9) *$/ {next}
        {print}
        /^\[Filenames\]$/ {print "BIOS = " bios}
        /^\[EmuCore\]$/ {
            print "SaveStateOnShutdown = " resume
            print "EnableFastBootFastForward = true"
        }
        /^\[EmuCore\/GS\]$/ {
            print "AspectRatio = " aspect
            print "CASMode = " sharpen
            print "upscale_multiplier = " scale
            print "OsdShowFPS = " hud
            print "OsdShowSpeed = " hud
        }
        /^\[Patches\]$/ {seen=1; enable_patches()}
        END {if (!seen && (fps || wide)) {print "\n[Patches]"; enable_patches()}}
    ' "$work/base" > "$work/config"
    mv "$work/config" "$ini"
}

frame_generation() {
    # Use Siliconium's ARM64 Metal interpolation only for this child. Leave
    # Command-Q with the game so normal shutdown can flush saves and the resume state.
    if [ "$1" = 1 ]; then
        local fg="$kit/payload/bo7/libbo7-framegen-arm64.dylib"
        if [[ "$fg" != *:* ]] && [ -f "$fg" ] && codesign --verify --strict "$fg"; then
            echo "==> Enabling adaptive Metal frame generation…"
            unset NOTPROTON_FRAMEGEN_REFRESH_HZ
            export NOTPROTON_FRAMEGEN=adaptive NOTPROTON_FRAMEGEN_ENGINE=own NOTPROTON_FRAMEGEN_EXE="$2"
            export NOTPROTON_FRAMEGEN_QUALITY=performance NOTPROTON_FRAMEGEN_UI=1 NOTPROTON_FRAMEGEN_FALLBACK=1
            export BRIDGEPLAY_COMMAND_Q=0 DYLD_INSERT_LIBRARIES="$fg"
        else
            echo "Adaptive frame generation is unavailable. Using the original frame rate."
        fi
    fi
}

main() {
    local iso=${1:-} scale=${3:-} fps=${4:-0} hud=false
    local runtime=${11:-native} mouse=${8:-balanced} display=${9:-original}
    local checkpoint=${13:-0} invert_y=${14:-0} rumble=${15:-1} deadzone=${16:-0.08}
    local unlock_fps=${17:-0} target_hz=${18:-adaptive} direct_mouse=${19:-1}
    local renderer=${20:-${PS2_GS_METAL:-tbdr}} af=${21:-0} metalfx=${22:-0}
    local fullscreen=${23:-1}
    cod3_start_time=$SECONDS
    case "$checkpoint:$runtime" in
        0:*|1:native) ;;
        *) fail "Saint-Lô practice requires the Native ARM64 runtime." ;;
    esac
    case "$invert_y" in 0|1) ;; *) fail "Invalid PS2 mouse invert setting." ;; esac
    case "$rumble" in 0|1) ;; *) fail "Invalid PS2 controller vibration setting." ;; esac
    case "$unlock_fps" in 0|1) ;; *) fail "Invalid PS2 unlock FPS setting." ;; esac
    case "$target_hz" in adaptive|0|60|90|120|144|160|165|240) ;; *) fail "Invalid PS2 target frame rate." ;; esac
    case "$direct_mouse" in 0|1) ;; *) fail "Invalid PS2 direct mouse setting." ;; esac
    case "$fullscreen" in 0|1) ;; *) fail "Invalid PS2 fullscreen setting." ;; esac
    case "$display" in
        original|wide|fill) ;;
        ultrawide|21:9|32:9) [ "$runtime" = native ] || fail "Ultrawide requires the Native ARM64 runtime." ;;
        *) fail "Invalid PS2 screen shape." ;;
    esac
    if [ "$runtime" = native ]; then
        case "$renderer" in tbdr|compute|0) ;; *) fail "Invalid native PS2 renderer." ;; esac
        case "$af:$metalfx" in [01]:[01]|8:[01]|16:[01]) ;; *) fail "Invalid MetalGS quality setting." ;; esac
    fi
    local flag
    for flag in "${5:-0}" "${6:-0}" "${7:-0}" "${10:-0}" "${12:-0}"; do
        case "$flag" in 0|1) ;; *) fail "Invalid PS2 option." ;; esac
    done
    if ! [[ "$deadzone" =~ ^0(\.[0-9]+)?$ ]] || ! LC_ALL=C awk -v d="$deadzone" 'BEGIN { exit !(d >= 0 && d <= 0.30) }'; then
        fail "Invalid PS2 controller deadzone."
    fi
    if [ -z "$scale" ]; then
        if [ "$runtime" = native ]; then scale=2; else scale=3; fi
    fi
    case "$runtime:$scale" in
        native:[12346]|pcsx2:[2346]) ;;
        *) fail "Choose a supported PS2 runtime and resolution." ;;
    esac
    case "$fps" in 0|1) ;; *) fail "Invalid PS2 frame rate setting." ;; esac
    if [ "${5:-0}" = 1 ]; then hud=true; fi
    local sharpen=0 resume=false
    if [ "${6:-0}" = 1 ]; then sharpen=1; fi
    if [ "${7:-0}" = 1 ]; then resume=true; fi
    [ ! -L "$root" ] && [ ! -L "$root/session.lock" ] || fail "Check the Call of Duty 3 folder for symbolic links."
    mkdir -p "$root"
    exec 9>> "$root/session.lock"
    "$kit/../../Helpers/COD3Disc" --lock || exit 1
    work=$(mktemp -d "$root/.setup.XXXXXXXX")
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP
    # Safely reap any orphaned temp setup dirs from an interrupted prior run
    # while holding the exclusive session lock.
    local stale
    for stale in "$root"/.setup.*; do
        if [ -d "$stale" ] && [ ! -L "$stale" ] && [ "$stale" != "$work" ]; then
            rm -rf "$stale" 2>/dev/null || true
        fi
    done
    echo "$$" > "$work/pid"
    mv "$work/pid" "$root/session.pid"
    check_disc "$iso"
    if [ "$runtime" = native ]; then
        export PS2_GPU_HW=0
        if [ "${12:-0}" = 1 ]; then export PS2_GPU_HW=1; fi
        case "$display" in
            ultrawide|21:9|32:9)
                [ "$revision" = SLUS-21426_5E843024 ] || fail "Ultrawide requires the US v1.01 disc." ;;
        esac
        if [ "$revision" = SLUS-21426_5E843024 ] &&
           [ "${SIL_COD3_LEGACY_NATIVE:-0}" != 1 ] && [ "${checkpoint:-0}" != 1 ] &&
           bundled_native_engine >/dev/null; then
            launch_bundled_native "$iso" "$scale" "$fps" "$hud" "$sharpen" "$resume" "$mouse" "$display" "${10:-0}" \
                "$invert_y" "$rumble" "$deadzone" "$unlock_fps" "$target_hz" "$direct_mouse" "$renderer" "$af" "$metalfx" "$fullscreen"
            return
        fi
        launch_native "$iso" "$scale" "$fps" "$hud" "$sharpen" "$resume" "$mouse" "$display" "${10:-0}" \
            "$invert_y" "$rumble" "$deadzone" "$unlock_fps" "$target_hz" "$direct_mouse" "$renderer" "$af" "$metalfx" "$fullscreen"
        return
    fi
    for _p in "$root/bios" "$root/inis" "$root/patches" "$root/memcards" "$root/sstates" "$root/inis/PCSX2.ini" "$root/resume-session"; do
        [ ! -L "$_p" ] || fail "Check the Call of Duty 3 PCSX2 folder for symbolic links."
    done
    mkdir -p "$root"/{bios,inis}
    [ ! -L "$root/bios" ] && [ ! -L "$root/inis" ] && [ ! -L "$root/inis/PCSX2.ini" ] || fail "Check the Call of Duty 3 PCSX2 folder for symbolic links."
    [ ! -s "$root/portable.txt" ] || fail "Remove the custom PCSX2 portable directory override before playing."
    prepare_bios "${2:-}"
    install_runtime
    configure "$scale" "$fps" "$hud" "$sharpen" "$resume" "$mouse" "$display"
    # Only resume a state created on the immediately preceding clean exit
    # with the same firmware, revision and timing. A failed load cold boots
    # on retry. Toggling this off leaves the virtual memory card intact.
    local state="$root/sstates/${revision%_*} (${revision#*_}).resume.p2s"
    local stamp="$root/resume-session" identity="$revision $bios $fps $display $resume"
    local args=(-portable -nogui -fastboot)
    if [ "$fullscreen" = 1 ]; then
        args+=(-fullscreen)
    fi
    if [ "$resume" = true ] && [ -s "$state" ] && [ "$state" -nt "$stamp" ] &&
       [ "$(cat "$stamp" 2>/dev/null || :)" = "$identity" ]; then
        args+=(-statefile "$state")
    fi
    printf '%s\n' "$identity" > "$work/stamp"
    mv "$work/stamp" "$stamp"
    cleanup
    trap - EXIT INT TERM HUP
    trap '' PIPE
    if [ "$fullscreen" = 1 ]; then
        cod3_progress launch 100 1 1 0 "Starting Call of Duty 3 in fullscreen…"
    else
        cod3_progress launch 100 1 1 0 "Starting Call of Duty 3…"
    fi
    cd "$root"
    if [ -f "$kit/tools/gamecontrollerdb.sh" ]; then
        . "$kit/tools/gamecontrollerdb.sh"
        sil_configure_sdl_gamecontrollerdb
    fi
    frame_generation "${10:-0}" PCSX2
    exec "$app/Contents/MacOS/PCSX2" "${args[@]}" -- "$iso"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
