#!/bin/bash
# Synthetic CoD1 installs. No Wine, network, UI or existing player folders.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kit="$tmp/kit" home="$tmp/home" dir="$tmp/Call of Duty" s_id=cod1
mkdir -p "$kit/tools" "$dir/Main" "$home/mods/iwpad/files/classic"
ln -s "$sourceKit/payload" "$kit/payload"
cp "$sourceKit/tools/"{cod1plus,steam-copy}.sh "$kit/tools/"
# Exercise the real clone, replacing only the download.
echo 'sil_cod1plus_fetch() { :; }' >> "$kit/tools/cod1plus.sh"
mkdir -p "$home/mods/cod1plus/files"
echo 'client' > "$home/mods/cod1plus/files/mss32.dll"
echo 'client UI' > "$home/mods/cod1plus/files/zz_cod1x_ui.pk3"
. "$sourceKit/tools/steam-games.sh"
(
  # A stale config.cfg in the MP copy must not override Campaign's new settings.
  mp="$tmp/MP copy"
  mkdir -p "$mp/Main"
  s_part=sp
  [ "$(steam_cod1_mapper_layout "$dir" "$mp")" = 'keys q3' ]
  s_part=mp
  defaults='keys q3 cod1-mp 0.2 2363.63636 818.181818 818.181818 500'
  [ "$(steam_cod1_mapper_layout "$dir" "$mp")" = "$defaults" ]
  printf 'seta gpad_deadzone "0.7"\n' > "$mp/Main/config.cfg"
  printf 'seta gpad_deadzone "0.1"\r\nseta gpad_sensitivity "2"\r\nseta gpad_invert "1"\r\nseta aim_turnrate_yaw "300"\r\nseta sensitivity "5"\n' > "$dir/Main/config.cfg"
  printf 'seta sensitivity "10"\nseta m_yaw "0.02"\nseta m_pitch "0.025"\nseta gpad_deadzone "0.8"\n' > "$mp/Main/config_mp.cfg"
  [ "$(steam_cod1_mapper_layout "$dir" "$mp")" = "keys q3 cod1-mp 0.1 3000 -720 900 -440" ]
  printf 'seta gpad_sensitivity "nan"\nseta gpad_deadzone "2"\n' > "$dir/Main/config.cfg"
  printf 'seta m_yaw "0"\nseta sensitivity "0"\n' > "$mp/Main/config_mp.cfg"
  [ "$(steam_cod1_mapper_layout "$dir" "$mp")" = "$defaults" ]
  rm "$dir/Main/config.cfg"
)
for file in iw-pad.exe iw-pad32.dll iw-pad.dll classic/z_iwpad.pk3; do
  echo upstream > "$home/mods/iwpad/files/$file"
done
printf 'original\n' > "$dir/mss32.dll"
touch "$dir/CoDMP.exe" "$dir/CoDUOSP.exe"
fake_pe() {
  /usr/bin/python3 -IB - "$dir/CoDSP.exe" "$1" "$2" <<'PY'
from pathlib import Path
import struct,sys
b=bytearray(256)
b[0:2]=b'MZ'
struct.pack_into('<I', b, 60, 128)
struct.pack_into('<IHHI', b, 128, 0x4550, 332, 1, int(sys.argv[2],16))
struct.pack_into('<H',b,152,267)
struct.pack_into('<I',b,208,int(sys.argv[3],16))
Path(sys.argv[1]).write_bytes(b)
PY
}
for s_client in '' own; do
  . "$sourceKit/tools/steam-mods.sh"
  steam_mod_fetch() { [ "$1" = iwpad ]; }
  reg() { printf '%s\n' "$*" >> "$tmp/registry"; }
  check() {
    STEAM_MOD_COD1=none OWN_MOD_COD1=none steam_x87_programs= s_part=$2
    if [ "$s_client" = own ]; then OWN_MOD_COD1=$1; else STEAM_MOD_COD1=$1; fi
    steam_title cod1 "$s_part"
    if [ "$3" = blocked ]; then
      if steam_mod_prepare "$dir"; then exit 1; fi
      [ -n "$m_error" ] && [ "$m_mod" = none ] || exit 1
      return
    fi
    steam_mod_prepare "$dir"
    [ "$m_mod" = "$3" ]
    : > "$tmp/registry"
    s_argv=()
    steam_mod_args "${m_dir:-$dir}"
    case "$3" in
      iwpad)
        [ "$s_exe:$m_start:$s_pad:$m_iwpad_auto:$m_dir" = "CoDSP.exe:iw-pad.exe:native:1:" ]
        cmp "$dir/iw-pad32.dll" "$kit/payload/steam/iw-pad32-auto.dll"
        cmp "$dir/iw-pad.dll" "$kit/payload/steam/iw-pad64-auto.dll"
        cmp "$dir/iw-pad.exe" "$kit/payload/steam/iw-pad-auto.exe"
        cmp "$dir/Main/z_iwpad.pk3" "$m_store/iwpad/files/classic/z_iwpad.pk3"
        if grep -q '^add .*mss32' "$tmp/registry"; then exit 1; fi ;;
      cod1plus)
        [ "$s_exe:$m_start:$s_pad:$m_dir" = "CoDMP.exe::map:$home/cod1plus/Call of Duty" ]
        grep -qx 'client' "$m_dir/mss32.dll"
        grep -qx 'original' "$m_dir/mss32_original.dll"
        grep -qx 'client UI' "$m_dir/Main/zz_cod1x_ui.pk3"
        [ ! -e "$m_dir/iw-pad32.dll" ] && [ ! -e "$m_dir/Main/z_iwpad.pk3" ] || exit 1
        grep -q '^add .*CoDMP.exe.*mss32' "$tmp/registry"
        [ ! -e "$dir/iw-pad.exe" ] ;;
      none) [ -z "$m_dir$m_start" ] && [ "$s_pad" = map ] || exit 1 ;;
    esac
    grep -qx 'original' "$dir/mss32.dll"
    [ ! -e "$dir/Main/zz_cod1x_ui.pk3" ]
    local workdir="${m_dir:-$dir}" other=config_mp.cfg
    [ "$s_part" != mp ] || other=config.cfg
    echo 'inactive' > "$workdir/Main/$other"
    steam_config "$workdir" 1920 1080 144 "$home/markers"
    grep -qx 'inactive' "$workdir/Main/$other"
    grep -q r_displayRefresh "$(steam_cod1_profile "$workdir")"
  }
  fake_pe 40443fda 1467000
  check none mp none
  check none sp none
  check cod1plus sp blocked
  check iwpad mp blocked
  check iwpad sp iwpad
  check cod1plus mp cod1plus
  for build in '3f80eabf 146289e' '40443fda 1467000' '40443fda 146b000' '40443fda 146389e'; do
    fake_pe $build
    check cod1plus_iwpad sp iwpad
    check cod1plus_iwpad mp cod1plus
    [ ! -e "$dir/Main/z_iwpad.pk3" ]
  done
  # Unknown third-party iw-pad.dll must be refused and left untouched.
  cp "$m_store/iwpad/files/iw-pad.dll" "$dir/"
  STEAM_MOD_COD1=iwpad OWN_MOD_COD1=iwpad s_part=sp
  steam_title cod1 sp
  if steam_mod_prepare "$dir"; then exit 1; fi
  [[ "$m_error" = *'iw-pad.dll'* ]]
  cmp "$dir/iw-pad.dll" "$m_store/iwpad/files/iw-pad.dll"
  rm "$dir/iw-pad.dll"
  # Allowlisted prior-SHA Siliconium IW-Pad binaries must self-heal atomically and clean up on exit.
  if command -v git >/dev/null 2>&1 && git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$root" show 51423ff:kit/payload/steam/iw-pad32-auto.dll > "$dir/iw-pad32.dll"
    git -C "$root" show abb92f1:kit/payload/steam/iw-pad64-auto.dll > "$dir/iw-pad.dll"
    check iwpad sp iwpad
    steam_mod_remove "$dir"
    [ ! -e "$dir/iw-pad.dll" ] && [ ! -e "$dir/iw-pad32.dll" ] && [ ! -e "$dir/iw-pad.exe" ] || exit 1
  fi
  cp "$m_store/iwpad/files/classic/z_iwpad.pk3" "$dir/Main/"
  check cod1plus_iwpad mp cod1plus
  cmp "$dir/Main/z_iwpad.pk3" "$m_store/iwpad/files/classic/z_iwpad.pk3"
  rm "$dir/Main/z_iwpad.pk3"
  fake_pe 40443fda 7000
  check cod1plus_iwpad sp none
  [ -n "$m_iwpad_warn" ]
done
LC_ALL=C grep -aFq 'CoD1: controller menu' "$kit/payload/steam/iw-pad32-auto.dll"
LC_ALL=C grep -aFq 'cod1-mp' "$kit/payload/steam/pad-mapper.exe"
for module in pad-mapper.exe cod1-wmgl/winemetalgl.dll; do
  LC_ALL=C grep -aFq 'SIL_COD1_MP_STICK' "$kit/payload/steam/$module"
done
clang++ -std=c++17 -Wall -Wextra -Werror "$root/tests/cod1-input.cpp" -o "$tmp/input"
"$tmp/input"
echo 'CoD1 game modes, installation, cleanup, menu direction and camera timing passed'
