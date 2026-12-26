#!/bin/bash
# Offline kit regression. Set KIT and COD3_ISO to include a full retail image check.
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
scratch=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}
tmp=$(mktemp -d "${scratch%/}/cod3-kit.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export SIL_HOME="$tmp/test home"
if [ -z "${KIT:-}" ]; then
    KIT="$tmp/Contents/Resources/kit"
    mkdir -p "$KIT" "$tmp/Contents/Helpers"
    cp "$base"/kit/cod3*.sh "$KIT"
    cp "$base/kit/cod3-native.py" "$KIT"
    cp -R "$base/kit/cod3-patches" "$KIT/"
    swiftc -O "$base/app/Sources/Siliconium/COD3Files.swift" "$base/app/COD3Disc/main.swift" -o "$tmp/Contents/Helpers/COD3Disc"
fi
/usr/bin/python3 -I "$base/tests/cod3-metal.py" "$KIT/cod3-patches/03-metal-gs.patch"
LC_ALL=C awk '
    /^\+bool page_clear\(/ { capture = 1 }
    capture { print substr($0, 2) }
    capture && /^\+}$/ { exit }
' "$KIT/cod3-patches/03-metal-gs.patch" > "$tmp/page_clear.inc"
clang++ -std=c++17 -O2 -I "$tmp" "$base/tests/cod3-clear.cpp" -o "$tmp/check-clear"
"$tmp/check-clear"
metal_patch="$KIT/cod3-patches/03-metal-gs.patch"
for header in metal_gs.hpp metal_transfer.hpp; do
    LC_ALL=C awk -v path="b/runtime/src/gs/gpu/$header" '
        /^diff --git / { capture = 0 }
        /^\+\+\+ / && $2 == path { capture = 1; next }
        capture && /^\+/ { print substr($0, 2) }
    ' "$metal_patch" > "$tmp/$header"
done
sed -n '/^+bool independent_shadow_depth(/,/^+}/s/^+//p' "$metal_patch" > "$tmp/shadow.inc"
clang++ -std=c++17 -O2 -I "$tmp" "$base/tests/cod3-transfer.cpp" -o "$tmp/check-transfer"
"$tmp/check-transfer"
sed -n '/^+bool clean_indexed_read(/,/^+}/s/^+//p' "$metal_patch" > "$tmp/corner.inc"
clang++ -std=c++17 -O2 -I "$tmp" "$base/tests/cod3-indexed.cpp" -o "$tmp/check-indexed"
"$tmp/check-indexed"
if [ "$(uname -m)" = arm64 ]; then
    sed -n '/^+static bool unpack_masked_vu1(/,/^+}/s/^+//p' "$metal_patch" > "$tmp/special.inc"
    clang++ -std=c++20 -O2 -I "$tmp" "$base/tests/cod3-masked.cpp" -o "$tmp/check-masked"
    "$tmp/check-masked"
fi
hz=$("$KIT/../../Helpers/COD3Disc" --refresh-hz)
[[ "$hz" =~ ^[0-9]{1,4}$ ]]
. "$KIT/cod3.sh"
# Debug paths must be stripped on the staged executable before signing.
# The old source-only receipt must no longer match a packaged build.
LC_ALL=C awk '
    /\/usr\/bin\/strip -S "\$stage\/Contents\/MacOS\/COD3"/ { strip_at = NR }
    /codesign --force -s - "\$stage"/ { signed_at = NR }
    /publish_native_build "\$stage"/ { publish_at = NR }
    END { exit !(strip_at && signed_at > strip_at && publish_at > signed_at) }
' "$KIT/cod3-native.sh"
legacy=$(cat "$KIT/cod3-native.py" "$KIT/cod3-patches/"*.patch | /usr/bin/openssl dgst -sha256)
current=$(native_patch_digest)
[[ "$current" =~ ^[0-9a-f]{64}$ ]] && [ "$current" != "$legacy" ] || exit 1
mkdir -p "$root"/{inis,bios,memcards}
# Simulate a second Play with a separate file description while the first
# shell holds the lock, then immediately reacquire it after the shell exits.
(
    exec 9>> "$root/session.lock"
    "$KIT/../../Helpers/COD3Disc" --lock
    if "$KIT/../../Helpers/COD3Disc" --lock 9>> "$root/session.lock" 2>"$tmp/lock-error"; then exit 1; fi
    grep -q "already open" "$tmp/lock-error"
)
"$KIT/../../Helpers/COD3Disc" --lock 9>> "$root/session.lock"
work=$(mktemp -d "$root/setup.XXXXXX")
# Use the actual Darwin directory transaction with tiny offline mock bundles.
# The untrusted controller/receipt checks run before launch in the tests below.
(
    codesign() { [ "${REJECT_SIGNATURE:-0}" != 1 ]; }
    folder="$tmp/mock build"
    target="$folder/Call of Duty 3.app"
    stage="$work/Call of Duty 3.app"
    mkdir -p "$folder" "$work/source/scripts"
    echo formatter > "$work/source/scripts/mcformat.py"
    echo progress > "$folder/campaign.ps2"
    make_mock_build() {
        mkdir -p "$stage/Contents"/{MacOS,Resources}
        echo "$native_source" > "$stage/Contents/Resources/upstream"
        echo "$1" > "$stage/Contents/MacOS/COD3"
        chmod 0755 "$stage/Contents/MacOS/COD3"
    }
    make_mock_build old
    publish_native_build "$stage" "$target"
    [ ! -e "$stage" ] && [ ! -e "$folder/.pending-receipt" ]
    prior=$(sha "$target/Contents/MacOS/COD3")
    cp "$folder/build-receipt" "$work/old-receipt"
    make_mock_build new
    # A first-install attempt must never replace an existing signed bundle.
    if (publish_native_build "$stage" "$target") 2>"$tmp/collision"; then exit 1; fi
    grep -Fq 'Cannot publish' "$tmp/collision"
    recover_native_receipt "$target"
    cmp "$folder/build-receipt" "$work/old-receipt"
    grep -Fxq old "$target/Contents/MacOS/COD3"
    # A modified app cannot be swapped under a long-running build.
    if (publish_native_build "$stage" "$target" changed) 2>"$tmp/changed"; then exit 1; fi
    grep -Fq 'changed during setup' "$tmp/changed"
    publish_native_build "$stage" "$target" "$prior"
    grep -Fxq new "$target/Contents/MacOS/COD3"
    grep -Fxq old "$stage/Contents/MacOS/COD3"
    # Simulate interruption right before the receipt rename.
    mv "$folder/build-receipt" "$folder/.pending-receipt"
    cp "$work/old-receipt" "$folder/build-receipt"
    REJECT_SIGNATURE=1 recover_native_receipt "$target"
    cmp "$folder/build-receipt" "$work/old-receipt"
    recover_native_receipt "$target"
    [ ! -e "$folder/.pending-receipt" ]
    [ "$(native_receipt "$target")" = "$(cat "$folder/build-receipt")" ]
    grep -Fxq progress "$folder/campaign.ps2"
)
echo preserve > "$root/memcards/Mcd001.ps2"
echo invalid > "$tmp/wrong.iso"
if (check_disc "$tmp/wrong.iso") 2>/dev/null; then exit 1; fi
if (prepare_bios "$tmp/wrong.iso") 2>/dev/null; then exit 1; fi
if (install_runtime() { exit 99; }; main "$tmp/wrong.iso" '' 4 1 0) 2>"$tmp/errors"; then exit 1; fi
grep -q '^ERROR: ' "$tmp/errors"
[ ! -e "$app" ]
if [ -n "${COD3_ISO:-}" ]; then
    check_disc "$COD3_ISO"
    marker=$(cat "$root/disc-verified")
    check_disc "$COD3_ISO"
    if [ "$revision" = SLUS-21426_5E843024 ]; then
        "$KIT/../../Helpers/COD3Disc" "$COD3_ISO" --screen wide > "$tmp/wide"
        grep -q '^1 004C1AD4 4 1$' "$tmp/wide"
        "$KIT/../../Helpers/COD3Disc" "$COD3_ISO" --screen ultrawide > "$tmp/ultra"
        LC_ALL=C awk 'NR==1 {exit !($1 >= 1.77777 && $1 <= 3.55556)}' "$tmp/ultra"
        "$KIT/../../Helpers/COD3Disc" "$COD3_ISO" --screen 21:9 > "$tmp/w21"
        LC_ALL=C awk 'NR==1 {exit !($1 > 2.33 && $1 < 2.34)}' "$tmp/w21"
        "$KIT/../../Helpers/COD3Disc" "$COD3_ISO" --screen 32:9 > "$tmp/w32"
        LC_ALL=C awk 'NR==1 {exit !($1 > 3.55 && $1 < 3.56)}' "$tmp/w32"
    fi
    [ "$marker" = "$(cat "$root/disc-verified")" ]
    [ "$("$KIT/../../Helpers/COD3Disc" "$COD3_ISO" --extract-elf "$tmp/game.elf")" = "$revision" ]
    if "$KIT/../../Helpers/COD3Disc" "$COD3_ISO" --extract-elf "$tmp/game.elf" 2>/dev/null; then exit 1; fi
fi
ini="$root/inis/PCSX2.ini"
bios=OpenPS2BIOS-0.8.bin
revision=SLUS-21426_5E843024
configure 3 0 false
grep -q '^Renderer = 17$' "$ini"
grep -q '^upscale_multiplier = 3$' "$ini"
! grep -q '^Enable = ' "$ini" || exit 1
# Key order matters for SimpleIni multimap lookups on Apple libc++.
cod3_input | grep -Ev '^Pointer[XY](Speed|DeadZone) = ' > "$tmp/legacy"
[ "$(shasum -a 256 < "$tmp/legacy" | cut -d' ' -f1)" = a119144553adc0216f42ffe3e0c81c5b95e32862d4471c1ae168b7728b07d0cb ]
for preset in precision:14 balanced:22 fast:36; do
    cod3_input "${preset%:*}" > "$tmp/bindings"
    for axis in X Y; do
        grep -q "^Pointer${axis}Speed = ${preset#*:}$" "$tmp/bindings"
        grep -q "^Pointer${axis}DeadZone = 12$" "$tmp/bindings"
    done
    grep -q '^PointerInertia = 0$' "$tmp/bindings"
    cod3_mouse_profile "${preset%:*}" < "$tmp/legacy" | cmp - "$tmp/bindings"
    cod3_mouse_profile "${preset%:*}" < "$tmp/bindings" | cmp - "$tmp/bindings"
done
if cod3_mouse_profile unknown < "$tmp/legacy" 2>/dev/null; then exit 1; fi
cod3_mouse_profile 0.60 < "$tmp/legacy" | grep -q '^PointerXSpeed = 30$'
if cod3_mouse_profile 3.50 < "$tmp/legacy" 2>/dev/null; then exit 1; fi
grep -q '^PointerXSpeed = 22$' "$ini"
# Preserve custom bindings and options when changing presets on an existing INI.
printf '[Pad]\nMultitapPort1 = false\n[Pad1]\nRUp = Keyboard/U\nRUp = SDL-1/-RightY\n' > "$tmp/custom"
cod3_mouse_profile fast < "$tmp/custom" | cod3_mouse_profile precision > "$tmp/tuned"
cod3_mouse_profile precision < "$tmp/custom" | cmp - "$tmp/tuned"
grep -v '^Pointer' "$tmp/tuned" | cmp - "$tmp/custom"
grep -q '^R1 = Pointer-0/LeftButton$' "$ini"
grep -q '^L1 = Pointer-0/RightButton$' "$ini"
grep -q '^RLeft = SDL-0/-RightX$' "$ini"
sed -i '' 's/^LUp = Keyboard\/W$/LUp = Keyboard\/U/' "$ini"
configure 6 1 true 1 true precision wide
grep -q '^PointerXSpeed = 14$' "$ini"
grep -q '^AspectRatio = 16:9$' "$ini"
grep -q '^Enable = Siliconium 16x9$' "$ini"
grep -q '^patch=1,EE,004C1AD4,word,00000001$' "$root/patches/${revision}_Siliconium.pnach"
grep -q '^SaveStateOnShutdown = true$' "$ini"
grep -q '^CASMode = 1$' "$ini"
grep -q '^EnableFastBootFastForward = true$' "$ini"
grep -q '^Enable = 60 FPS$' "$ini"
grep -q '^OsdShowFPS = true$' "$ini"
revision=SLES-54167_247F025E
configure 4 1 false 0 false fast fill
grep -q '^PointerXSpeed = 36$' "$ini"
grep -q '^AspectRatio = Stretch$' "$ini"
grep -q '^SaveStateOnShutdown = false$' "$ini"
grep -q '^CASMode = 0$' "$ini"
grep -q '^Enable = 50 FPS$' "$ini"
[ "$(grep -c '^Enable = ' "$ini")" = 1 ]
for revision in SLUS-21426_12345678 SLES-54166_247F025E SLES-54168_00000000; do
    configure 2 1 false
    if grep -q '^Enable = ' "$ini"; then exit 1; fi
done
grep -q '^LUp = Keyboard/U$' "$ini"
[ "$(grep -c '^upscale_multiplier = ' "$ini")" = 1 ]
grep -q '^upscale_multiplier = 2$' "$ini"
grep -q '^preserve$' "$root/memcards/Mcd001.ps2"
# Each simulated Play has its own PID and exits through the launcher's exec.
mkdir -p "$app/Contents/MacOS" "$root/sstates"
cat > "$app/Contents/MacOS/PCSX2" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "$SIL_HOME/args"
printf 'SIL_COD3_UNLOCK=%s\nPS2_EE_SPEED=%s\nSIL_COD3_TARGET_HZ=%s\nSIL_COD3_DIRECT_MOUSE=%s\nSIL_COD3_MOUSE_DEG=%s\nSIL_COD3_MOUSE_INVERT=%s\n' \
    "${SIL_COD3_UNLOCK:-}" "${PS2_EE_SPEED:-}" "${SIL_COD3_TARGET_HZ:-}" \
    "${SIL_COD3_DIRECT_MOUSE:-}" "${SIL_COD3_MOUSE_DEG:-}" "${SIL_COD3_MOUSE_INVERT:-}" > "$SIL_HOME/env"
printf 'gs=%s:%s:%s\nquality=%s:%s:%s:%s\nstats=%s:%s:%s:%s\nskip=%s:%s:%s\n' \
    "${PS2_GS:-}" "${PS2_GS_METAL:-}" "${PS2_GPU_HW:-}" \
    "${SIL_COD3_SHARPEN:-}" "${SIL_COD3_AF:-}" "${PS2_METAL_ANISO:-}" "${SIL_COD3_METALFX:-}" \
    "${SIL_COD3_STATS:-}" "${SIL_COD3_DISPLAY_HZ:-}" "${SIL_COD3_REVISION:-}" "${MTL_HUD_ENABLED:-}" \
    "${PS2_METAL_SKIP:-}" "${PS2_GPU_SKIP:-}" "${SIL_COD3_VIRTUAL_HZ:-}" >> "$SIL_HOME/env"
printf 'present=%s\n' "${PS2_PRESENT_MODE:-}" >> "$SIL_HOME/env"
printf 'jump_ms=%s\n' "${SIL_COD3_MAX_JUMP_MS:-}" >> "$SIL_HOME/env"
printf 'fullscreen=%s\n' "${SIL_COD3_FULLSCREEN:-}" >> "$SIL_HOME/env"
STUB
chmod +x "$app/Contents/MacOS/PCSX2"
native_dir="$root/native/SLUS-21426_5E843024"
mkdir -p "$native_dir/Call of Duty 3.app/Contents/MacOS"
cp "$app/Contents/MacOS/PCSX2" "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
mkdir -p "$native_dir/Call of Duty 3.app/Contents/Resources" "$native_dir/sessions/1-original-default/states"
echo "$native_source" > "$native_dir/Call of Duty 3.app/Contents/Resources/upstream"
native_receipt "$native_dir/Call of Duty 3.app" > "$native_dir/build-receipt"
echo original > "$native_dir/campaign.ps2"
make_mock_state() {
    /usr/bin/python3 -I - "$1" <<'PY'
import struct, sys
with open(sys.argv[1], "wb") as f:
    f.write(b"PS2STATE" + struct.pack("<I", 13) + b"ee\x00\x00\x00\x00\x00\x00")
    f.seek(12 + 8 + (32 * 1024 * 1024))
    f.write(b"end\x00\x00\x00\x00\x00")
PY
}
make_mock_state "$native_dir/sessions/1-original-default/states/quick_2026-12-22_12-00-00_f009720.state"
rm -f "$root/session.pid"
mock_play() {
    SIL_COD3_LEGACY_NATIVE=1 bash -c '
        . "$1/cod3.sh"
        shift
        check_disc() { revision=SLUS-21426_5E843024; }
        install_runtime() { :; }
        prepare_bios() { bios=mock.bin; }
        codesign() { :; }
        main "$@"
    ' _ "$KIT" "$tmp/disc name.iso" "" 2 "$1" 0 1 1 balanced "$2" 0 "$3" "${4:-0}" >/dev/null
}
mock_play 1 wide pcsx2
grep -qx -- -fullscreen "$SIL_HOME/args"
state="$root/sstates/SLUS-21426 (5E843024).resume.p2s"
echo state > "$state"
touch -t 202501010000 "$root/resume-session"
mock_play 1 wide pcsx2
grep -qx -- -statefile "$SIL_HOME/args"
grep -Fxq "$state" "$SIL_HOME/args"
touch -t 202501010000 "$state"
mock_play 1 wide pcsx2
if grep -q -- -statefile "$SIL_HOME/args"; then exit 1; fi
touch -t 202401010000 "$root/resume-session"
mock_play 0 wide pcsx2
if grep -q -- -statefile "$SIL_HOME/args"; then exit 1; fi
mock_play 1 original native
grep -Fxq 'jump_ms=' "$SIL_HOME/env"
grep -Fxq 'fullscreen=1' "$SIL_HOME/env"
grep -Fxq 'gs=classic:tbdr:0' "$SIL_HOME/env"
grep -Fxq 'quality=1:0:1:0' "$SIL_HOME/env"
grep -Fxq "stats=0:$hz:SLUS-21426_5E843024:" "$SIL_HOME/env"
grep -qx -- --fullscreen "$SIL_HOME/args"
grep -qx -- --load-state "$SIL_HOME/args"
grep -Fxq "$native_dir/sessions/1-original-default/states/quick_2026-12-22_12-00-00_f009720.state" "$SIL_HOME/args"
mock_play 1 original native
if grep -qx -- --load-state "$SIL_HOME/args"; then exit 1; fi
# A corrupt newer F5 save must degrade safely to cold boot instead of crashing.
sleep 1
echo damaged > "$native_dir/sessions/1-original-default/states/quick_2026-12-22_12-00-01_f009800.state"
mock_play 1 original native 2>"$tmp/corrupt-quick.err"
if grep -qx -- --load-state "$SIL_HOME/args"; then exit 1; fi
grep -q "Skipping damaged quick save" "$tmp/corrupt-quick.err"
mock_play 1 original native 1
grep -Fxq "$native_dir/sessions/1-original-default-hw" "$SIL_HOME/args"
grep -Fxq 'gs=classic:0:1' "$SIL_HOME/env"
# Unlocked 160 FPS + Direct Raw Mouse env contract on US revision (verified under comma-decimal locale)
SIL_COD3_LEGACY_NATIVE=1 LC_ALL=es_ES.UTF-8 bash -c '
    . "$1/cod3.sh"
    shift
    check_disc() { revision=SLUS-21426_5E843024; }
    codesign() { :; }
    main "$@"
' _ "$KIT" "$tmp/disc name.iso" "" 1 0 0 0 0 0.50 original 0 native 0 0 1 1 0.08 1 160 1 >/dev/null
grep -Fxq "$native_dir/sessions/0-original-default-unlock" "$SIL_HOME/args"
grep -Fxq "SIL_COD3_UNLOCK=SLUS-21426_5E843024" "$SIL_HOME/env"
grep -Fxq "PS2_EE_SPEED=800" "$SIL_HOME/env"
grep -Fxq "SIL_COD3_TARGET_HZ=160" "$SIL_HOME/env"
grep -Fxq 'jump_ms=100' "$SIL_HOME/env"
grep -Fxq "SIL_COD3_DIRECT_MOUSE=SLUS-21426_5E843024" "$SIL_HOME/env"
grep -Fxq "SIL_COD3_MOUSE_DEG=0.0400" "$SIL_HOME/env"
grep -Fxq "SIL_COD3_MOUSE_INVERT=1" "$SIL_HOME/env"
grep -Fxq 'mouse_speed = 0.50' "$native_dir/keys.ini"
LC_ALL=es_ES.UTF-8 cod3_mouse_profile 0.60 < "$tmp/legacy" | grep -q '^PointerXSpeed = 30$'
grep -Fxq "$native_dir/campaign.ps2" "$SIL_HOME/args"
grep -q '^mouse_stick = right$' "$native_dir/keys.ini"

# Explicit renderer selection wins over inherited debug options. AF is
# available only on the cached hardware sampler, interpolation on wgpu.
native_options() {
    SIL_COD3_LEGACY_NATIVE=1 PS2_GS_METAL=0 PS2_GPU_SKIP=raster PS2_METAL_SKIP=upload SIL_COD3_VIRTUAL_HZ=999 \
        SIL_COD3_STATS=1 MTL_HUD_ENABLED=1 PS2_METAL_ANISO=16 LC_ALL=es_ES.UTF-8 bash -c '
        . "$1/cod3.sh"
        shift
        check_disc() { revision=SLUS-21426_5E843024; }
        codesign() { :; }
        frame_generation() { printf "%s\n" "$1" > "$SIL_HOME/fg"; }
        main "$@"
    ' _ "$KIT" "$tmp/disc name.iso" "" 3 0 1 1 0 balanced original 1 native 0 0 0 1 0.08 1 "$@" >/dev/null
}
PS2_PRESENT_MODE= native_options adaptive 0 tbdr 1 1
grep -Fxq 'jump_ms=100' "$SIL_HOME/env"
grep -Fxq 'gs=classic:tbdr:0' "$SIL_HOME/env"
grep -Fxq 'quality=1:1:8:1' "$SIL_HOME/env"
grep -Fxq "stats=1:$hz:SLUS-21426_5E843024:" "$SIL_HOME/env"
grep -Fxq 'skip=::' "$SIL_HOME/env"
grep -Fxq 'present=fifo' "$SIL_HOME/env"
grep -Fxq 'SIL_COD3_DIRECT_MOUSE=' "$SIL_HOME/env"
adaptive=$hz
if [ "$hz" -lt 30 ] || [ "$hz" -gt 480 ]; then adaptive=60; fi
grep -Fxq "SIL_COD3_TARGET_HZ=$adaptive" "$SIL_HOME/env"
grep -Fxq 0 "$SIL_HOME/fg"
native_options 160 1 tbdr 8 0
grep -Fxq 'quality=1:1:8:0' "$SIL_HOME/env"
native_options 160 1 tbdr 16 0
grep -Fxq 'quality=1:1:16:0' "$SIL_HOME/env"
native_options 160 1 tbdr 0 0
grep -Fxq 'quality=1:0:1:0' "$SIL_HOME/env"
grep -Fxq 'fullscreen=1' "$SIL_HOME/env"
# Windowed launch (arg 23 = 0) must omit --fullscreen and leave SIL_COD3_FULLSCREEN unset.
native_options 160 1 tbdr 0 0 0
grep -Fxq 'fullscreen=' "$SIL_HOME/env"
if grep -qx -- --fullscreen "$SIL_HOME/args"; then exit 1; fi
PS2_PRESENT_MODE=immediate native_options 165 1 compute 16 1
grep -Fxq 'SIL_COD3_TARGET_HZ=165' "$SIL_HOME/env"
grep -Fxq 'present=immediate' "$SIL_HOME/env"
grep -Fxq 'gs=classic:compute:0' "$SIL_HOME/env"
grep -Fxq 'quality=1:0:1:1' "$SIL_HOME/env"
grep -Fxq 0 "$SIL_HOME/fg"
native_options 0 1 0 16 1
grep -Fxq 'SIL_COD3_TARGET_HZ=0' "$SIL_HOME/env"
grep -Fxq 'gs=classic:0:0' "$SIL_HOME/env"
grep -Fxq 'quality=0:0:1:0' "$SIL_HOME/env"
grep -Fxq "stats=0:$hz:SLUS-21426_5E843024:1" "$SIL_HOME/env"
grep -Fxq 1 "$SIL_HOME/fg"
for invalid in "999 1 tbdr 0 0" "160 1 invalid 1 0" "160 1 tbdr 2 0" "160 1 tbdr 32 0" "160 1 compute 0 -1"; do
    if native_options $invalid 2>"$tmp/invalid"; then exit 1; fi
    grep -q '^ERROR: Invalid' "$tmp/invalid"
done
# Non-US revision must NOT receive US unlock or direct mouse env vars
pal_dir="$root/native/SLES-54167_247F025E"
mkdir -p "$pal_dir/Call of Duty 3.app/Contents/MacOS" "$pal_dir/Call of Duty 3.app/Contents/Resources"
cp "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3" "$pal_dir/Call of Duty 3.app/Contents/MacOS/COD3"
echo "$native_source" > "$pal_dir/Call of Duty 3.app/Contents/Resources/upstream"
native_receipt "$pal_dir/Call of Duty 3.app" > "$pal_dir/build-receipt"
echo pal > "$pal_dir/campaign.ps2"
SIL_COD3_LEGACY_NATIVE=1 bash -c '
    . "$1/cod3.sh"
    shift
    check_disc() { revision=SLES-54167_247F025E; }
    codesign() { :; }
    main "$@"
' _ "$KIT" "$tmp/disc name.iso" "" 1 0 0 0 0 balanced original 0 native 0 0 0 1 0.08 1 160 1 tbdr 16 1 >/dev/null
grep -Fxq "SIL_COD3_UNLOCK=" "$SIL_HOME/env"
grep -Fxq 'jump_ms=' "$SIL_HOME/env"
grep -Fxq "SIL_COD3_DIRECT_MOUSE=" "$SIL_HOME/env"
grep -Fxq 'gs=classic:0:0' "$SIL_HOME/env"
grep -Fxq 'quality=0:0:1:0' "$SIL_HOME/env"
grep -qx original "$native_dir/campaign.ps2"
echo '# modified' >> "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
if mock_play 1 original native 2>"$tmp/build-error"; then exit 1; fi
grep -q "ARM64 build is incomplete or changed" "$tmp/build-error"
grep -q '^preserve$' "$root/memcards/Mcd001.ps2"

# M4: Bundled zero-dependency SiliconiumCOD3 engine launch contract (4K 6x,
# 160 Hz / Uncapped, Ultrawide/Fill, Fullscreen/Windowed, mc0/cache isolation,
# locale-safe dot-decimal args, zero CLT/build_native, and symlink guards).
mock_engine="$tmp/SiliconiumCOD3-mock"
cat > "$mock_engine" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "$SIL_HOME/bundled-args"
pwd -P > "$SIL_HOME/bundled-cwd"
STUB
chmod +x "$mock_engine"
run_bundled() {
    SIL_TEST_MODE=1 SIL_COD3_ENGINE_BIN="$mock_engine" LC_ALL=es_ES.UTF-8 bash -c '
        . "$1/cod3.sh"
        shift
        check_disc() { revision=SLUS-21426_5E843024; }
        build_native() { echo "ERROR: unexpected build_native for bundled engine" >&2; exit 99; }
        main "$@"
    ' _ "$KIT" "$tmp/disc name.iso" "" "$@"
}
run_bundled 6 0 1 1 0 0.55 21:9 0 native 0 0 1 0 0.12 1 160 1 tbdr 8 0 1 > "$tmp/bundled-4k.out"
grep -q '^COD3_PROGRESS|launch|100|1|1|' "$tmp/bundled-4k.out"
grep -Fxq -- '--scale' "$SIL_HOME/bundled-args"
grep -Fxq '6' "$SIL_HOME/bundled-args"
grep -Fxq '21:9' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-fill-screen' "$SIL_HOME/bundled-args"
grep -Fxq '160' "$SIL_HOME/bundled-args"
grep -Fxq -- '--fps-unlock' "$SIL_HOME/bundled-args"
grep -Fxq '8' "$SIL_HOME/bundled-args"
grep -Fxq '1.250' "$SIL_HOME/bundled-args"
grep -Fxq '0.12' "$SIL_HOME/bundled-args"
grep -Fxq -- '--fullscreen' "$SIL_HOME/bundled-args"
grep -Fxq -- '--mouse-invert' "$SIL_HOME/bundled-args"
grep -Fxq -- '--direct-mouse' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-rumble' "$SIL_HOME/bundled-args"
grep -Fxq -- '--sharpen' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-metalfx' "$SIL_HOME/bundled-args"
grep -Fxq -- '--show-stats' "$SIL_HOME/bundled-args"
grep -Fxq "$root/engine-mc0/SLUS-21426_5E843024" "$SIL_HOME/bundled-args"
grep -Fxq "$root/metal-cache/SLUS-21426_5E843024" "$SIL_HOME/bundled-args"
awk -v want="$root/savestates/SLUS-21426_5E843024" '$0 == "--state-dir" { getline; exit !($0 == want) }' "$SIL_HOME/bundled-args"
awk -v want="$root/controls.conf" '$0 == "--controls-file" { getline; exit !($0 == want) }' "$SIL_HOME/bundled-args"
[ -d "$root/savestates/SLUS-21426_5E843024" ]
# Uncapped (--hz 0), Fill screen, Windowed (--windowed), AF 16x, MetalFX, and ultrawide float aspect.
run_bundled 4 0 0 0 0 precision fill 0 native 0 0 0 1 0.08 1 0 0 tbdr 16 1 0 > "$tmp/bundled-win.out"
grep -Fxq -- '--windowed' "$SIL_HOME/bundled-args"
grep -Fxq -- '--fill-screen' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-mouse-invert' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-direct-mouse' "$SIL_HOME/bundled-args"
grep -Fxq -- '--rumble' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-sharpen' "$SIL_HOME/bundled-args"
grep -Fxq -- '--metalfx' "$SIL_HOME/bundled-args"
grep -Fxq -- '--no-show-stats' "$SIL_HOME/bundled-args"
grep -Fxq '0.636' "$SIL_HOME/bundled-args"
grep -Fxq '16' "$SIL_HOME/bundled-args"
awk '$0 == "--hz" { getline; exit !($0 == "0") }' "$SIL_HOME/bundled-args"
# SIL_COD3_ENGINE_BIN must be ignored unless SIL_TEST_MODE=1, and symlinked engine-mc0 must fail closed.
if [ ! -x "$KIT/../../Helpers/SiliconiumCOD3" ]; then
    if (SIL_TEST_MODE=0 SIL_COD3_ENGINE_BIN="$mock_engine" bundled_native_engine >/dev/null 2>&1); then exit 1; fi
fi
ln -s "$mock_engine" "$tmp/engine-symlink"
if (SIL_TEST_MODE=1 SIL_COD3_ENGINE_BIN="$tmp/engine-symlink" bundled_native_engine >/dev/null 2>&1); then exit 1; fi
rm -rf "$root/engine-mc0"
ln -s "$tmp" "$root/engine-mc0"
if run_bundled 2 0 0 0 0 balanced wide 0 native 0 0 0 1 0.08 1 160 1 tbdr 8 0 1 >/dev/null 2>"$tmp/mc-sym.err"; then exit 1; fi
grep -q "symbolic link" "$tmp/mc-sym.err"
unlink "$root/engine-mc0"
# Symlinked savestates / controls.conf or non-regular controls.conf must fail closed.
rm -rf "$root/savestates"
ln -s "$tmp" "$root/savestates"
if run_bundled 2 0 0 0 0 balanced wide 0 native 0 0 0 1 0.08 1 160 1 tbdr 8 0 1 >/dev/null 2>"$tmp/st-sym.err"; then exit 1; fi
grep -q "symbolic link" "$tmp/st-sym.err"
unlink "$root/savestates"
ln -s "$tmp/disc name.iso" "$root/controls.conf"
if run_bundled 2 0 0 0 0 balanced wide 0 native 0 0 0 1 0.08 1 160 1 tbdr 8 0 1 >/dev/null 2>"$tmp/ctl-sym.err"; then exit 1; fi
grep -q "symbolic link" "$tmp/ctl-sym.err"
unlink "$root/controls.conf"
mkdir -p "$root/controls.conf"
if run_bundled 2 0 0 0 0 balanced wide 0 native 0 0 0 1 0.08 1 160 1 tbdr 8 0 1 >/dev/null 2>"$tmp/ctl-dir.err"; then exit 1; fi
grep -q "regular file" "$tmp/ctl-dir.err"
rmdir "$root/controls.conf"
rm -f "$SIL_HOME/bundled-args" "$SIL_HOME/env"
# PAL revision must route to launch_native even when bundled SiliconiumCOD3 is available (without SIL_COD3_LEGACY_NATIVE=1).
SIL_TEST_MODE=1 SIL_COD3_ENGINE_BIN="$mock_engine" bash -c '
    . "$1/cod3.sh"
    shift
    check_disc() { revision=SLES-54167_247F025E; }
    codesign() { :; }
    main "$@"
' _ "$KIT" "$tmp/disc name.iso" "" 2 1 0 0 0 balanced original 0 native 0 0 0 1 0.08 1 160 1 tbdr 16 1 >/dev/null
[ ! -e "$SIL_HOME/bundled-args" ]
grep -Fxq 'gs=classic:0:0' "$SIL_HOME/env"
if [ -x "$KIT/../../Helpers/SiliconiumCOD3" ]; then
    bad_deps=$(otool -L "$KIT/../../Helpers/SiliconiumCOD3" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/)' || true)
    [ -z "$bad_deps" ]
fi
echo "PASS bundled SiliconiumCOD3 M4 launch contract (4K, 160Hz, Ultrawide, Windowed, PAL gate, symlink guards)"
# Verify locale-independent ASCII double parsing in kit/cod3-native.py under es_ES.UTF-8.
LC_ALL=C awk '
    /^double cod3_ascii_double\(/ { capture = 1 }
    capture { print }
    capture && /^}$/ { exit }
' "$KIT/cod3-native.py" | sed 's/\\\\/\\/g' > "$tmp/ascii_double.inc"
cat > "$tmp/check_locale.cpp" <<'CPP'
#include <cassert>
#include <clocale>
#include <cmath>
#include <cstdio>
#include "ascii_double.inc"
int main() {
    std::setlocale(LC_ALL, "es_ES.UTF-8");
    assert(std::fabs(cod3_ascii_double("2.3333333") - 2.3333333) < 1e-6);
    assert(std::fabs(cod3_ascii_double("3.5555556") - 3.5555556) < 1e-6);
    assert(std::fabs(cod3_ascii_double("0.0400") - 0.04) < 1e-6);
    assert(std::fabs(cod3_ascii_double("160") - 160.0) < 1e-6);
    assert(std::fabs(cod3_ascii_double("1.5e-2") - 0.015) < 1e-6);
    assert(cod3_ascii_double("bad", -1.0) == -1.0);
    std::puts("COD3 locale-independent float parser passed");
}
CPP
clang++ -std=c++17 -O2 -I "$tmp" "$tmp/check_locale.cpp" -o "$tmp/check-locale"
LC_ALL=es_ES.UTF-8 "$tmp/check-locale"

# Verify SIGPIPE immunity across all three launcher exec sites (bundled SiliconiumCOD3,
# legacy COD3, PCSX2) and inside the packaged SiliconiumCOD3 binary itself when its
# parent stdout/stderr pipe closes mid-session, without leaking trap '' PIPE at source time.
[ -z "$(trap -p PIPE)" ]
cat > "$tmp/sigpipe-probe.c" <<'C'
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char** argv) {
    if (argc > 1 && strcmp(argv[1], "--raw-write") == 0) {
        ssize_t r = write(STDOUT_FILENO, "x\n", 2);
        (void)r;
        return 0;
    }
    struct sigaction sa;
    if (sigaction(SIGPIPE, NULL, &sa) != 0 || sa.sa_handler != SIG_IGN) {
        return 42;
    }
    const char ready[] = "SIGPIPE_PROBE_READY\n";
    if (write(STDOUT_FILENO, ready, sizeof(ready) - 1) != (ssize_t)(sizeof(ready) - 1)) {
        return 43;
    }
    char b = 0;
    ssize_t n = read(STDIN_FILENO, &b, 1);
    (void)n;
    const char payload[] = "post-close-log-line\n";
    errno = 0;
    ssize_t r1 = write(STDOUT_FILENO, payload, sizeof(payload) - 1);
    int e1 = errno;
    errno = 0;
    ssize_t r2 = write(STDERR_FILENO, payload, sizeof(payload) - 1);
    int e2 = errno;
    if (r1 != -1 || e1 != EPIPE || r2 != -1 || e2 != EPIPE) {
        return 44;
    }
    return 0;
}
C
clang -O2 -Wall -Wextra -Werror "$tmp/sigpipe-probe.c" -o "$tmp/sigpipe-probe"
cp "$tmp/sigpipe-probe" "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
chmod +x "$native_dir/Call of Duty 3.app/Contents/MacOS/COD3"
native_receipt "$native_dir/Call of Duty 3.app" > "$native_dir/build-receipt"
cp "$tmp/sigpipe-probe" "$app/Contents/MacOS/PCSX2"
chmod +x "$app/Contents/MacOS/PCSX2"
/usr/bin/python3 -I - "$KIT" "$tmp" "$tmp/sigpipe-probe" "$KIT/../../Helpers/SiliconiumCOD3" <<'PY'
import os, select, signal, subprocess, sys, time

kit, tmp, probe, engine_bin = sys.argv[1:]
iso = os.path.join(tmp, "disc name.iso")

# Negative control 1: child starts with SIGPIPE=SIG_DFL (probe rejects non-SIG_IGN with rc=42).
rc = subprocess.run(
    [probe],
    stdin=subprocess.DEVNULL,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    restore_signals=True,
    timeout=10,
).returncode
assert rc == 42, f"expected SIGPIPE=SIG_DFL negative control rc=42, got {rc}"

# Negative control 2: writing to a closed pipe with SIGPIPE=SIG_DFL dies to SIGPIPE (-13).
r_fd, w_fd = os.pipe()
os.close(r_fd)
try:
    rc = subprocess.run(
        [probe, "--raw-write"],
        stdin=subprocess.DEVNULL,
        stdout=w_fd,
        stderr=w_fd,
        restore_signals=True,
        timeout=10,
    ).returncode
    assert rc == -signal.SIGPIPE, f"expected broken-pipe negative control rc={-signal.SIGPIPE}, got {rc}"
finally:
    os.close(w_fd)

def check_exec_sigpipe(label, bash_snippet, extra_env, main_args):
    env = os.environ.copy()
    env.pop("SIL_COD3_LEGACY_NATIVE", None)
    env.pop("SIL_COD3_ENGINE_BIN", None)
    env.pop("SIL_TEST_MODE", None)
    env.update(extra_env)
    out_r, out_w = os.pipe()
    ctl_r, ctl_w = os.pipe()
    proc = None
    try:
        proc = subprocess.Popen(
            ["bash", "-c", bash_snippet, "_", kit, iso, ""] + main_args,
            stdin=ctl_r,
            stdout=out_w,
            stderr=out_w,
            env=env,
            restore_signals=True,
        )
        os.close(out_w)
        out_w = -1
        os.close(ctl_r)
        ctl_r = -1
        buf = bytearray()
        deadline = time.monotonic() + 10.0
        while b"SIGPIPE_PROBE_READY\n" not in buf:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise AssertionError(f"{label}: timed out waiting for probe ready; output={bytes(buf)!r}")
            ready, _, _ = select.select([out_r], [], [], rem)
            if not ready:
                continue
            chunk = os.read(out_r, 4096)
            if not chunk:
                break
            buf.extend(chunk)
        assert b"COD3_PROGRESS|launch|100|1|1|" in buf, f"{label}: missing launch progress in {bytes(buf)!r}"
        assert b"SIGPIPE_PROBE_READY\n" in buf, f"{label}: probe exited before ready; output={bytes(buf)!r}"
        # Break the stdout/stderr pipe (simulating Siliconium.app exiting), then unblock probe writes.
        os.close(out_r)
        out_r = -1
        os.close(ctl_w)
        ctl_w = -1
        rc = proc.wait(timeout=10)
        assert rc == 0, f"{label}: expected rc=0 after broken pipe, got {rc}"
    finally:
        for fd in (out_r, out_w, ctl_r, ctl_w):
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass
        if proc is not None and proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)

check_exec_sigpipe(
    "bundled SiliconiumCOD3 exec",
    '. "$1/cod3.sh"; shift; check_disc() { revision=SLUS-21426_5E843024; }; main "$@"',
    {"SIL_TEST_MODE": "1", "SIL_COD3_ENGINE_BIN": probe},
    ["2", "0", "0", "0", "0", "balanced", "wide", "0", "native", "0", "0", "0", "1", "0.08", "1", "160", "1", "tbdr", "8", "0", "1"],
)
check_exec_sigpipe(
    "legacy COD3 exec",
    '. "$1/cod3.sh"; shift; check_disc() { revision=SLUS-21426_5E843024; }; codesign() { :; }; main "$@"',
    {"SIL_COD3_LEGACY_NATIVE": "1"},
    ["2", "1", "0", "1", "0", "balanced", "original", "0", "native", "0"],
)
check_exec_sigpipe(
    "PCSX2 exec",
    '. "$1/cod3.sh"; shift; check_disc() { revision=SLUS-21426_5E843024; }; install_runtime() { :; }; prepare_bios() { bios=mock.bin; }; main "$@"',
    {},
    ["2", "1", "0", "1", "0", "balanced", "wide", "0", "pcsx2", "0"],
)
print("PASS kit/cod3-native.sh & kit/cod3.sh SIGPIPE=SIG_IGN across exec (bundled, legacy, PCSX2)")

if os.path.isfile(engine_bin) and os.access(engine_bin, os.X_OK):
    sp_dir = os.path.join(tmp, "sigpipe-engine")
    r_fd, w_fd = os.pipe()
    os.close(r_fd)
    try:
        cases = [
            ("--help (stdout)", [engine_bin, "--help"], 0),
            ("unknown flag (stderr)", [engine_bin, "--unknown-sigpipe-check"], 2),
            (
                "missing iso (log_msg stderr)",
                [
                    engine_bin,
                    "--headless",
                    "--no-audio",
                    "--no-mtgs",
                    "--mc-dir", os.path.join(sp_dir, "mc"),
                    "--cache-dir", os.path.join(sp_dir, "cache"),
                    "--state-dir", os.path.join(sp_dir, "states"),
                    "--controls-file", os.path.join(sp_dir, "controls.conf"),
                ],
                2,
            ),
        ]
        for label, cmd, want_rc in cases:
            rc = subprocess.run(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=w_fd,
                stderr=w_fd,
                restore_signals=True,
                timeout=15,
            ).returncode
            assert rc != -signal.SIGPIPE and rc != 141, f"SiliconiumCOD3 {label} died to SIGPIPE (rc={rc})"
            assert rc == want_rc, f"SiliconiumCOD3 {label}: expected rc={want_rc}, got {rc}"
    finally:
        os.close(w_fd)
    print("PASS packaged SiliconiumCOD3 SIGPIPE broken-pipe survival (stdout, stderr, log_msg)")
PY

echo "Call of Duty 3 kit checks passed."
