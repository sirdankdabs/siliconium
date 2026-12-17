#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kit=${KIT:-$PWD/kit}
sed -n '/^import glob, os, re, sys$/,/^PY$/p' "$kit/mw4.sh" | sed '$d' > "$tmp/preset.py"
p="$tmp/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
mkdir -p "$p"
cfg="$p/s.1.0.cod26.txt"
cat > "$cfg" <<'CFG'
ReflectionProbeRelighting@0;42543;9045 = 1 // 1 to 4
ReflectionProbeHalfResolution@0;57752;48403 = true
TextureQuality@0;61129;7764 = 0 // user preference
DLSSPerfModeMP@0;27441;8284 = Balanced
CFG
cp "$cfg" "$tmp/original"
cp "$cfg" "$cfg.bak"
tune() {
    MW4_REFLECTION_STAGES="$1" /usr/bin/python3 -I "$tmp/preset.py" "$tmp" 1920 1080 16 16 8 "${3:-1}" "${4:-1}" 1 1 0 "$2"
}
tune "" 0
cmp "$cfg" "$tmp/original"
tune 4 0
cmp "$cfg" "$tmp/original"
echo 'mw4-v2:M1:16g:16g:t1:8p' > "$tmp/.sil-mw4-preset-v2"
tune 2 1
sed 's/ = 1 / = 2 /' "$tmp/original" > "$tmp/expected"
cmp "$cfg" "$tmp/expected"
cmp "$cfg.bak" "$tmp/original"
tune "" 1
cmp "$cfg" "$tmp/expected"
tune 1 1
cmp "$cfg" "$tmp/original"
echo 'PASS MW4 reflection stages, preserved graphics and backup, preset stamp, opt-out and restore'

mkdir -p "$p/player"
audio="$p/player/g.cod26.1.0.l.txt"
echo 'Volume@0;123;456 = 0.400000' > "$audio"
tune "" 1
grep -qx 'Volume@0;123;456 = 1.000000' "$audio"
echo 'Volume@0;123;456 = 0.250000' > "$audio"
cp "$audio" "$tmp/custom-audio"
tune "" 1 2 4
grep -qx 'mw4-v2:M4:16g:16g:t2:8p' "$tmp/.sil-mw4-preset-v2"
grep -qx 'ReflectionProbeHalfResolution@0;57752;48403 = false' "$cfg"
cmp "$audio" "$tmp/custom-audio"
echo 'PASS MW4 initial audio preset and custom volume across hardware changes'
