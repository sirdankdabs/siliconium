#!/bin/bash
# Siliconium: remove a game's setup so it can be set up again from scratch.
# Everything removed goes to the Trash (nothing is deleted for good), and the
# games themselves are never touched.
#
#   uninstall.sh waw    forget the World at War folder
#   uninstall.sh bo1    forget the Black Ops folder; its shader caches go
#   uninstall.sh bo2    forget the Black Ops II folder
#   uninstall.sh iw5    forget the Modern Warfare 3 folder
#   uninstall.sh iw4    forget the Modern Warfare 2 (IW4X) folder
#   uninstall.sh cod4x  forget the Call of Duty 4 (CoD4X) folder; CoD4X's copy of
#                       a Steam download goes to the Trash
#   uninstall.sh iw6x   forget the Ghosts (IW6X) folder and its switches
#                       (the chosen folder and its players2/ stay untouched)
#   uninstall.sh s1x    forget the Advanced Warfare (S1X Client) folder and
#                       its switches (the chosen folder and players2/ stay untouched)
#   uninstall.sh iw7mod forget the Infinite Warfare (IW7-Mod) folder and its
#                       switches; IW7-Mod's copy of a Steam download goes to
#                       the Trash (its profile and saves are kept)
#   uninstall.sh horizonmw forget the Horizon MW folder and its switches; its
#                       copy of a Steam download goes to the Trash (its profile
#                       is kept)
#   uninstall.sh iw8mod forget the IW8-Mod (Modern Warfare 2019) folder and its
#                       switches, and trash its private runtimes and caches
#   uninstall.sh iw8x   forget IW8x settings and trash its private prefix,
#                       engine, logs, and Metal shader caches
#   uninstall.sh mw19   reset both runtimes and caches, keep the chosen folder
#   uninstall.sh coldwar reset Cold War's runtime, T9 Mod Manager and caches,
#                       keep the chosen folder
#   uninstall.sh bo6    reset Black Ops 6's runtimes and caches, keep chosen folders
#   uninstall.sh mwii   reset Modern Warfare II's runtimes and caches, keep chosen folder
#   uninstall.sh mwiii  reset Modern Warfare III's runtimes and caches, keep chosen folder
#   uninstall.sh vanguard reset Vanguard's runtimes and caches, keep chosen folder
#   uninstall.sh mw4    reset Modern Warfare 4's runtime and caches, keep the chosen folder
#   uninstall.sh iw6    forget the Ghosts folder and trash its campaign prefix
#   uninstall.sh boiii  forget the Black Ops III (Windows) folder
#   uninstall.sh bo2s   Black Ops II campaign through Steam: Steam's prefix
#                       (Steam, its sign-in, the game it downloaded) to the Trash
#   uninstall.sh bo2c   the offline Black Ops II campaign of Siliconium 1.0-1.2.0:
#                       puts the original t6sp.exe back and removes its Wine
#                       prefixes; the game itself stays
#   uninstall.sh all    the engine, the Wine prefix (Plutonium and its login),
#                       caches, logs and settings: Black Ops and Black Ops II
#                       both start from the beginning (Black Ops III untouched)
#   uninstall.sh bo3    BO3 Mac Client: Steam's launcher goes back into the
#                       game, BO3MacFix and the server browser go; the identity
#                       key is kept for the next install
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/tools/migrate.sh"   # an install of the previous name
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Move to the Trash under a unique name.
trash() {
  local p=$1 name dest n=1
  [ -L "$p" ] || [ -e "$p" ] || return 0
  name="$(basename "$p") (Siliconium $(date '+%Y-%m-%d %H.%M.%S'))"
  mkdir -p "$HOME/.Trash"
  # A cache and its log folder can have the same name (iw8-gptk4).
  dest="$HOME/.Trash/$name"
  while [ -L "$dest" ] || [ -e "$dest" ]; do
    n=$((n + 1))
    dest="$HOME/.Trash/$name $n"
  done
  mv "$p" "$dest" || die "cannot move $p to the Trash"
}
forget() {  # remove settings.conf lines
  local k
  [ -f "$home/settings.conf" ] || return 0
  for k in "$@"; do sed -i '' "/^$k=/d" "$home/settings.conf"; done
}
stop_games() { [ -x "$kit/launch.sh" ] && bash "$kit/launch.sh" stop >/dev/null 2>&1; true; }

# Only stop servers belonging to the selected runtime. Native Wine normally
# links bin to the shared engine, which is passed explicitly as a fallback.
is_default_home() {
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID") return 0 ;;
    *) return 1 ;;
  esac
}

stop_iw8_server() {  # <prefix> <engine> [fallback engine]
  local prefix=$1 engine
  shift
  [ ! -L "$prefix" ] && [ -d "$prefix" ] || return 0
  for engine in "$@"; do
    [ ! -L "$engine" ] && [ ! -L "$engine/bin" ] &&
      [ ! -L "$engine/bin/wineserver" ] && [ -x "$engine/bin/wineserver" ] || continue
    WINEPREFIX="$prefix" "$engine/bin/wineserver" -k 2>/dev/null || true
    return 0
  done
}

# Unlink Steam bridge symlinks inside MW2019 Steam prefixes before trashing
# so prefix-steam's installation and sign-in data are never referenced in Trash.
unlink_mw19_steam_links() {  # <prefix>
  local pfx=$1 udir
  [ ! -L "$pfx" ] && [ -d "$pfx" ] || return 0
  if [ ! -L "$pfx/drive_c" ] && [ ! -L "$pfx/drive_c/Program Files (x86)" ]; then
    [ -L "$pfx/drive_c/Program Files (x86)/Steam" ] && rm -f "$pfx/drive_c/Program Files (x86)/Steam"
    if [ ! -L "$pfx/drive_c/Program Files (x86)/Common Files" ] &&
       [ -L "$pfx/drive_c/Program Files (x86)/Common Files/Steam" ]; then
      rm -f "$pfx/drive_c/Program Files (x86)/Common Files/Steam"
    fi
  fi
  if [ ! -L "$pfx/drive_c" ] && [ ! -L "$pfx/drive_c/users" ] && [ -d "$pfx/drive_c/users" ]; then
    for udir in "$pfx"/drive_c/users/*; do
      [ ! -L "$udir" ] && [ -d "$udir" ] || continue
      if [ ! -L "$udir/AppData" ] && [ ! -L "$udir/AppData/Local" ] && [ -L "$udir/AppData/Local/Steam" ]; then
        rm -f "$udir/AppData/Local/Steam"
      fi
    done
  fi
  return 0
}

auto_clean_shaders_enabled() {
  local val="${STORAGE_AUTO_CLEAN_UNINSTALL:-}"
  if [ -z "$val" ] && [ -f "$home/settings.conf" ] && [ ! -L "$home/settings.conf" ]; then
    val=$(sed -n 's/^[[:space:]]*STORAGE_AUTO_CLEAN_UNINSTALL=//p' "$home/settings.conf" 2>/dev/null | tail -n 1 | tr -d '[:space:]')
  fi
  [ "$val" != "0" ]
}

sweep_game_shaders() {
  [ -n "${1:-}" ] && [ -x "$kit/storage-cleanup.sh" ] || return 0
  auto_clean_shaders_enabled || return 0
  /bin/bash "$kit/storage-cleanup.sh" --clean --scope shaders --game "$1" --from-uninstall >/dev/null 2>&1 || true
}

allow_darwin_cache_root() {  # <root>
  local root=$1
  [ "${SIL_TEST_MODE:-0}" = "1" ] && [[ "$root" != "$home"/* ]] && return 1
  case "$home" in
    /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*)
      [[ "$root" = "$home"/* || "$home" = "$root/Siliconium" ]] && return 0
      return 1 ;;
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium")
      return 0 ;;
    *)
      [[ "$root" = "$home"/* ]] && return 0
      return 1 ;;
  esac
}

trash_iw8_metal() {  # <mw19|iw8mod|iw8mod.144|iw8mod.138>
  auto_clean_shaders_enabled || return 0
  local root id p
  [ -n "${1:-}" ] || return 0
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  allow_darwin_cache_root "$root" || return 0
  # Glob all Metal shader cache variants (legacy .mtl*, .bc*.nan*.opt1.os*, etc.).
  local ids=("$1")
  [ "$1" = iw8mod ] && ids+=(iw8)
  for id in "${ids[@]}"; do
    for p in "$root"/io.siliconium."$id".*; do
      [ -L "$p" ] || [ -e "$p" ] || continue
      trash "$p"
    done
  done
}

trash_coldwar_metal() {
  auto_clean_shaders_enabled || return 0
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  allow_darwin_cache_root "$root" || return 0
  for p in "$root"/io.siliconium.coldwar.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_bo6_metal() {
  auto_clean_shaders_enabled || return 0
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  allow_darwin_cache_root "$root" || return 0
  for p in "$root"/io.siliconium.bo6.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_bo7_metal() {
  auto_clean_shaders_enabled || return 0
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  allow_darwin_cache_root "$root" || return 0
  for p in "$root"/io.siliconium.bo7.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_mw4_metal() {
  auto_clean_shaders_enabled || return 0
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  allow_darwin_cache_root "$root" || return 0
  for p in "$root"/io.siliconium.mw4.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_iw8x_metal() {
  auto_clean_shaders_enabled || return 0
  local root p
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  allow_darwin_cache_root "$root" || return 0
  for p in "$root"/io.siliconium.iw8x.*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

restore_mw4_hd_state() {
  local mw4_proxy_pid mw4_own_dir="" mw4_own_canon="" mw4_tsv mw4_track
  # Stop any lingering MW4Textures proxy before tearing down runtime state.
  if [ -f "$home/cache/mw4-crossarch/hd-proxy.pid" ] && [ ! -L "$home/cache/mw4-crossarch/hd-proxy.pid" ]; then
    mw4_proxy_pid=$(tr -dc '0-9' < "$home/cache/mw4-crossarch/hd-proxy.pid" 2>/dev/null || true)
    if [ -n "$mw4_proxy_pid" ] && kill -0 "$mw4_proxy_pid" 2>/dev/null; then
      case "$(/bin/ps -p "$mw4_proxy_pid" -o command= 2>/dev/null || true)" in
        *MW4Textures*) kill -TERM "$mw4_proxy_pid" 2>/dev/null || true ;;
      esac
    fi
  fi
  if [ -f "$home/settings.conf" ] && [ ! -L "$home/settings.conf" ]; then
    mw4_own_dir=$(sed -n 's/^OWN_MW4_DIR=//p' "$home/settings.conf" 2>/dev/null | tail -n 1 | tr -d '\r')
    if [ -n "$mw4_own_dir" ] && [ -d "$mw4_own_dir" ] && [ ! -L "$mw4_own_dir" ]; then
      mw4_own_canon=$(cd -P -- "$mw4_own_dir" 2>/dev/null && pwd -P) || mw4_own_canon="$mw4_own_dir"
    else
      mw4_own_dir=""
    fi
  fi
  # Clean up ONLY Siliconium-created xpak_cache symlinks inside the configured MW4 folder.
  for mw4_tsv in "$home/cache/mw4-hd-state/hd-xpak-links.tsv" "$home/cache/mw4-crossarch/hd-xpak-links.tsv"; do
    local tsv_dir
    tsv_dir=$(dirname -- "$mw4_tsv")
    [ ! -L "$tsv_dir" ] && [ -f "$mw4_tsv" ] && [ ! -L "$mw4_tsv" ] || continue
    while IFS=$'\t' read -r mw4_lp mw4_exp; do
      [ -n "$mw4_lp" ] && [ -n "$mw4_exp" ] && [ -L "$mw4_lp" ] || continue
      if [ -n "$mw4_own_dir" ]; then
        case "$mw4_lp" in
          "$mw4_own_dir/xpak_cache"|"$mw4_own_dir/sp26/xpak_cache"|"$mw4_own_canon/xpak_cache"|"$mw4_own_canon/sp26/xpak_cache") ;;
          *) continue ;;
        esac
        local lp_parent
        lp_parent=$(dirname -- "$mw4_lp")
        [ ! -L "$lp_parent" ] || continue
      else
        continue
      fi
      if [ "$(/usr/bin/readlink "$mw4_lp" 2>/dev/null || true)" = "$mw4_exp" ]; then
        rm -f -- "$mw4_lp" 2>/dev/null || true
      fi
    done < "$mw4_tsv"
    rm -f -- "$mw4_tsv" 2>/dev/null || true
  done
  # Restore Goldberg configs.main.ini backup strictly inside the configured MW4 folder.
  local mw4_tracked_path="" mw4_tracked_sha=""
  for mw4_track in "$home/cache/mw4-hd-state/hd-goldberg-ini.path" "$home/cache/mw4-crossarch/hd-goldberg-ini.path"; do
    local tr_dir
    tr_dir=$(dirname -- "$mw4_track")
    if [ ! -L "$tr_dir" ] && [ -f "$mw4_track" ] && [ ! -L "$mw4_track" ]; then
      mw4_tracked_path=$(sed -n '1p' "$mw4_track" 2>/dev/null | tr -d '\r\n')
      mw4_tracked_sha=$(sed -n 's/^sha256=//p' "$mw4_track" 2>/dev/null | head -n 1 | tr -d '\r\n')
      rm -f -- "$mw4_track" 2>/dev/null || true
      break
    fi
  done
  if [ -n "$mw4_own_dir" ]; then
    local mw4_gb_ini="" mw4_gb_bak="" mw4_gb_dir="" mw4_cur_sha=""
    for mw4_gb_ini in \
      "$mw4_own_dir/sp26/steam_settings/configs.main.ini" \
      "$mw4_own_dir/steam_settings/configs.main.ini"; do
      mw4_gb_dir=$(dirname -- "$mw4_gb_ini")
      mw4_gb_bak="${mw4_gb_ini}.siliconium-bak"
      local sp_parent
      sp_parent=$(dirname -- "$mw4_gb_dir")
      [ ! -L "$sp_parent" ] && [ ! -L "$mw4_gb_dir" ] && [ ! -L "$mw4_gb_ini" ] && [ -f "$mw4_gb_bak" ] && [ ! -L "$mw4_gb_bak" ] || continue
      if [ -n "$mw4_tracked_path" ]; then
        local gb_canon="$mw4_gb_ini"
        if [ -d "$mw4_gb_dir" ]; then
          gb_canon="$(cd -P -- "$mw4_gb_dir" 2>/dev/null && pwd -P)/configs.main.ini"
        fi
        [ "$mw4_tracked_path" = "$mw4_gb_ini" ] || [ "$mw4_tracked_path" = "$gb_canon" ] || continue
      fi
      if [ -f "$mw4_gb_ini" ] && [ -n "$mw4_tracked_sha" ]; then
        mw4_cur_sha=$(/usr/bin/shasum -a 256 "$mw4_gb_ini" 2>/dev/null | awk '{print $1}') || mw4_cur_sha=""
      fi
      if [ -z "$mw4_tracked_sha" ] || [ "$mw4_cur_sha" = "$mw4_tracked_sha" ] || [ ! -f "$mw4_gb_ini" ]; then
        mv -f "$mw4_gb_bak" "$mw4_gb_ini" 2>/dev/null || true
      else
        if /usr/bin/perl - "$mw4_gb_ini" "$mw4_gb_bak" <<'MW4_UN_REVERT' 2>/dev/null
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Temp qw(tempfile);
my ($ini, $bak) = @ARGV;
exit 1 if -l $ini || !-f $ini || -l $bak || !-f $bak;
sub rraw { open(my $f, '<:raw', $_[0]) or die $!; local $/; my $d = <$f>; close $f; $d }
my ($br, $cr) = (rraw($bak), rraw($ini));
my $eol = ($cr =~ /\r\n/) ? "\r\n" : "\n";
my $nl = ($cr =~ /\r?\n\z/) ? 1 : 0;
my ($bo, $bl, $in) = (undef, undef, 0);
for my $l (split /\r?\n/, $br) {
  if ($l =~ /^\s*\[([^\]]+)\]\s*$/) { my $s = lc($1); $s =~ s/^\s+|\s+$//g; $in = ($s eq 'main::connectivity') ? 1 : 0; next; }
  if ($in) { $bo = $1 if !defined($bo) && $l =~ /^\s*offline\s*=\s*(.*)$/i; $bl = $1 if !defined($bl) && $l =~ /^\s*disable_lan_only\s*=\s*(.*)$/i; }
}
my @ls = split /\r?\n/, $cr, -1; pop @ls if $nl;
my @out; $in = 0;
for my $l (@ls) {
  if ($l =~ /^\s*\[([^\]]+)\]\s*$/) { my $s = lc($1); $s =~ s/^\s+|\s+$//g; $in = ($s eq 'main::connectivity') ? 1 : 0; push @out, $l; next; }
  if ($in) {
    if ($l =~ /^(\s*)offline(\s*=\s*).*$/i) { push @out, "${1}offline${2}${bo}" if defined $bo; next; }
    if ($l =~ /^(\s*)disable_lan_only(\s*=\s*).*$/i) { push @out, "${1}disable_lan_only${2}${bl}" if defined $bl; next; }
  }
  push @out, $l;
}
my $out_d = join($eol, @out) . ($nl ? $eol : '');
my @st = stat($ini); my $mode = @st ? ($st[2] & 07777) : 0644;
my ($tfh, $tmp) = tempfile('.sil-mw4-gb-un-XXXXXX', DIR => dirname($ini), UNLINK => 0);
binmode($tfh, ':raw'); chmod($mode, $tfh); print {$tfh} $out_d or die $!; close($tfh) or die $!;
rename($tmp, $ini) or die $!;
MW4_UN_REVERT
        then
          rm -f -- "$mw4_gb_bak" 2>/dev/null || true
        fi
      fi
    done
  fi
  rmdir "$home/cache/mw4-hd-state" 2>/dev/null || true
}

trash_iw_dx12_metal() {  # <mwii|mwiii|vanguard>
  auto_clean_shaders_enabled || return 0
  local id=${1:-} root p
  [ -n "$id" ] || return 0
  root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium."$id".*; do
    [ -L "$p" ] || [ -e "$p" ] || continue
    trash "$p"
  done
}

trash_iw8_engine() {
  local p
  for p in "$1" "$1.old" "$1.old".* "$1.new" "$1".tmp.?????? "$1.pid" "$1.lock"; do trash "$p"; done
}

# Trash $home/cache/crossarch-base ONLY when zero CrossArchitecture engines or
# CrossArchitecture prefixes remain under $home. Preserves the shared base while
# any other DX12 CrossArch title still uses it.
cleanup_unused_crossarch_base() {
  local base="$home/cache/crossarch-base" p=""
  [ -e "$base" ] || [ -L "$base" ] || return 0
  [ ! -L "$home" ] && [ ! -L "$home/cache" ] || return 0
  for p in "$home/cache"/*-crossarch-engine "$home"/prefix-*-crossarch "$home"/prefix-*-crossarch-*; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    return 0
  done
  trash "$base"
}

case "${1:-}" in
waw)
  stop_games
  step "Removing the World at War setup"
  forget WAW_DIR
  trash "$home/cache/t4"
  sweep_game_shaders waw
  step "World at War can be set up again"
  ;;
bo1)
  stop_games
  step "Removing the Black Ops setup"
  forget BO1_DIR
  trash "$home/cache/bo1"
  trash "$home/cache/bo1-mp"
  trash "$home/cache/plutonium-bootstrapper-win32.dxvk-cache"
  for f in "$home"/engine/lib64/mvkcache.bin.*; do trash "$f"; done
  sweep_game_shaders bo1
  step "Black Ops can be set up again"
  ;;
boiii)
  stop_games
  step "Removing the Black Ops III (Windows) setup"
  forget BOIII_DIR
  sweep_game_shaders boiii
  step "Black Ops III (Windows) can be set up again"
  ;;
bo2s)
  WINEPREFIX="$home/prefix-steam" "$home/engine/bin/wineserver" -k 2>/dev/null
  step "Removing Steam for Windows and its campaign"
  [ -d "$home/prefix-steam" ] && trash "$home/prefix-steam"
  step "Steam's prefix is in the Trash"
  ;;
bo2c)
  WINEPREFIX="$home/prefix-bo2c" "$home/engine/bin/wineserver" -k 2>/dev/null
  step "Removing the Black Ops II campaign setup"
  g=$(sed -n 's/^BO2C_DIR=//p' "$home/settings.conf" 2>/dev/null | tail -1)
  if [ -n "$g" ] && [ -d "$g" ]; then
    if [ -f "$g/t6sp.exe.steam" ]; then
      step "Putting the original t6sp.exe back"
      mv -f "$g/t6sp.exe.steam" "$g/t6sp.exe"
    fi
    rm -f "$g/steam_appid.txt"
    if [ -d "$g/Plugins.campaign-off" ] && [ ! -d "$g/Plugins" ]; then
      mv "$g/Plugins.campaign-off" "$g/Plugins"
    fi
    if [ -f "$g/players/.sil-defaults-hardware" ]; then
      trash "$g/players/hardware.chp"; rm -f "$g/players/.sil-defaults-hardware"
    fi
  fi
  forget BO2C_DIR
  trash "$home/prefix-bo2c"
  trash "$home/prefix-steamless"
  # Keep $home/campaign and $home/campaign/wineserver: Steam, Battle.net,
  # BO3 Mod Tools and Own Files share that wineserver symlink.
  for _f in "$home/campaign"/*; do
    [ -L "$_f" ] || [ -e "$_f" ] || continue
    [ "${_f##*/}" = wineserver ] && continue
    trash "$_f"
  done
  sweep_game_shaders bo2c
  step "The campaign can be set up again"
  ;;
bo2)
  stop_games
  step "Removing the Black Ops II setup"
  forget BO2_DIR BO2_MODS
  sweep_game_shaders bo2
  step "Black Ops II can be set up again"
  ;;
iw5)
  stop_games
  step "Removing the Modern Warfare 3 setup"
  forget IW5_DIR
  trash "$home/cache/iw5"
  sweep_game_shaders iw5
  step "Modern Warfare 3 can be set up again"
  ;;
iw4)
  stop_games
  step "Removing the Modern Warfare 2 setup"
  forget IW4_DIR
  trash "$home/cache/iw4"
  sweep_game_shaders iw4
  step "Modern Warfare 2 can be set up again"
  ;;
cod4x)
  stop_games
  step "Removing the CoD4X setup"
  forget COD4X_DIR
  # CoD4X's copy of Steam's Call of Duty 4 (APFS clones, made again by Play);
  # CoD4X's profiles and identity stay in Steam's prefix (AppData\Local\CallofDuty4MW).
  # Steam's files leave it first, so the Trash never holds the game itself
  bash "$kit/tools/steam-copy.sh" release-all cod4x > /dev/null 2>&1
  trash "$home/cod4x"
  sweep_game_shaders cod4x
  step "CoD4X can be set up again"
  ;;
iw6x)
  stop_games
  step "Removing the IW6X setup"
  forget IW6X_DIR IW6X_TUNE IW6X_GPU_ID IW6X_SCREEN IW6X_DISPLAY_MODE IW6X_ASYNC IW6X_FRAME_PACING IW6X_MAXFPS IW6X_HWBP64
  sweep_game_shaders iw6x
  step "IW6X can be set up again"
  ;;
s1x)
  stop_games
  step "Removing the S1X Client setup"
  forget S1X_DIR S1X_DXMT_FIX S1X_NETSTATE S1X_SCREEN S1X_DISPLAY_MODE S1X_ASYNC S1X_FRAME_PACING S1X_PRELOAD S1X_MP_MAXFPS S1X_HWBP64
  sweep_game_shaders s1x
  step "S1X Client can be set up again"
  ;;
iw7mod)
  stop_games
  step "Removing the IW7-Mod setup"
  forget IW7MOD_DIR IW7MOD_DXMT_FIX IW7MOD_SCREEN IW7MOD_DISPLAY_MODE IW7MOD_ASYNC IW7MOD_FRAME_PACING STEAM_MOD_IW
  # its download, and its APFS copies of Steam's Infinite Warfare (made again
  # by Play); each copy's iw7-mod folder (profile, saves) is kept and comes
  # back with the next copy. A folder the player chose keeps iw7-mod.exe;
  # IW7-Mod's identity and data stay in Steam's prefix. Steam's files leave
  # the copies first, so the Trash never holds the game itself
  bash "$kit/tools/steam-copy.sh" release-all iw7mod > /dev/null 2>&1
  trash "$home/mods/iw7mod"
  for c in "$home/iw7mod"/*; do
    [ -d "$c/iw7-mod" ] || continue
    mkdir -p "$home/iw7mod/kept/${c##*/}" && trash "$home/iw7mod/kept/${c##*/}/iw7-mod" &&
      mv "$c/iw7-mod" "$home/iw7mod/kept/${c##*/}/iw7-mod"
  done
  for c in "$home/iw7mod"/*; do [ "${c##*/}" = kept ] || trash "$c"; done
  sweep_game_shaders iw7mod
  step "IW7-Mod can be set up again"
  ;;
horizonmw)
  stop_games
  step "Removing the Horizon MW setup"
  forget HMW_DIR HMW_DXMT_FIX HMW_SCREEN HMW_DISPLAY_MODE HMW_ASYNC HMW_FRAME_PACING
  bash "$kit/tools/steam-copy.sh" release-all horizonmw > /dev/null 2>&1
  trash "$home/mods/horizonmw"
  for c in "$home/horizonmw"/*; do
    [ -d "$c/players2" ] || continue
    mkdir -p "$home/horizonmw/kept/${c##*/}" && trash "$home/horizonmw/kept/${c##*/}/players2" &&
      mv "$c/players2" "$home/horizonmw/kept/${c##*/}/players2"
  done
  for c in "$home/horizonmw"/*; do [ "${c##*/}" = kept ] || trash "$c"; done
  sweep_game_shaders horizonmw
  step "Horizon MW can be set up again"
  ;;
iw8mod|mw19)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset an IW8 runtime through a symbolic link ($d)."
  done
  if [ "$1" = mw19 ]; then
    id=mw19
    title="Modern Warfare (2019)"
    native=prefix-mw19-native
    cache=mw19-native
  else
    id=iw8
    title=IW8-Mod
    native=prefix-iw8
    cache=iw8-gptk4
  fi
  step "Removing the $title runtime setup"
  stop_iw8_server "$home/$native" "$home/cache/$cache-engine" "$home/engine"
  stop_iw8_server "$home/prefix-$id-crossarch" "$home/cache/$id-crossarch-engine"
  if [ "$1" = mw19 ]; then
    stop_iw8_server "$home/prefix-mw19-steam-native" "$home/cache/mw19-native-engine" "$home/engine"
    stop_iw8_server "$home/prefix-mw19-steam-crossarch" "$home/cache/mw19-crossarch-engine"
    unlink_mw19_steam_links "$home/prefix-mw19-steam-native"
    unlink_mw19_steam_links "$home/prefix-mw19-steam-crossarch"
    # This is the runtime reset action. Users can launch again from OWN_MW19_DIR or Steam Library.
    forget '[[:space:]]*MW19_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_MW19_[A-Z0-9_]*[[:space:]]*'
    trash "$home/prefix-mw19-steam-native"
    trash "$home/prefix-mw19-steam-crossarch"
  else
    # Stop 1.44 and 1.38 with the same engines before moving any shared runtime.
    stop_iw8_server "$home/prefix-iw8-144" "$home/cache/iw8-gptk4-engine" "$home/engine"
    stop_iw8_server "$home/prefix-iw8-138" "$home/cache/iw8-gptk4-engine" "$home/engine"
    stop_iw8_server "$home/prefix-iw8-crossarch-144" "$home/cache/iw8-crossarch-engine"
    stop_iw8_server "$home/prefix-iw8-crossarch-138" "$home/cache/iw8-crossarch-engine"
    if is_default_home; then
      pkill -TERM -f 'metalsharp-apps/IW8-Mod' 2>/dev/null || true
      pkill -TERM -f 'iw8-fex-engine/MetalSharp-Wine\.app' 2>/dev/null || true
    fi
    forget '[[:space:]]*IW8MOD_[A-Z0-9_]*[[:space:]]*'
    trash "$home/prefix-iw8-144"
    trash "$home/prefix-iw8-138"
    trash "$home/prefix-iw8-crossarch-144"
    trash "$home/prefix-iw8-crossarch-138"
    for fex_prefix in "$home/prefix-iw8-fex" "$home/prefix-iw8-fex-144" "$home/prefix-iw8-fex-138"; do
      trash "$fex_prefix"
      trash "$fex_prefix.linuxhost-home"
    done
    trash_iw8_metal iw8mod.144
    trash_iw8_metal iw8mod.138
    trash_iw8_engine "$home/cache/iw8-engine"
    trash_iw8_engine "$home/cache/iw8-fex-engine"
    trash "$home/logs/iw8-linuxhost"
    trash "$home/logs/iw8-gptk4"
  fi
  trash "$home/$native"
  trash "$home/prefix-$id-crossarch"
  trash_iw8_engine "$home/cache/$cache-engine"
  trash_iw8_engine "$home/cache/$id-crossarch-engine"
  trash "$home/cache/$cache"
  trash "$home/cache/$id-crossarch"
  trash_iw8_metal "$1"
  [ "$1" != mw19 ] || trash "$home/logs/mw19"
  for log in "$home/logs/$1.log" "$home/logs/$1-wineboot.log" "$home/logs/$1"-*-wineboot.log "$home/logs/$1-steam"*.log; do
    trash "$log"
  done
  sweep_game_shaders "$1"
  cleanup_unused_crossarch_base
  step "$title runtime can be set up again (game files were kept)"
  ;;
iw8x)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the IW8x runtime through a symbolic link ($d)."
  done
  step "Removing the IW8x runtime setup"
  if [ -x "$kit/iw8x.sh" ]; then
    SIL_DISPLAYMODE_BIN=/nonexistent /bin/bash "$kit/iw8x.sh" stop >/dev/null 2>&1 || true
  fi
  stop_iw8_server "$home/prefix-iw8x-crossarch" "$home/cache/iw8x-crossarch-engine"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])(C:\\Program Files\\IW8x\\IW8x|C:\\iw8x-game\\(ModernWarfare|game_dx12_ship_replay))\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  forget '[[:space:]]*IW8X_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-iw8x-crossarch"
  trash_iw8_engine "$home/cache/iw8x-crossarch-engine"
  trash "$home/cache/iw8x-crossarch"
  trash "$home/iw8x"
  trash_iw8x_metal
  trash "$home/logs/iw8x"
  for log in "$home/logs/iw8x.log" "$home/logs/iw8x-install.log" "$home/logs/iw8x-wineboot.log" "$home/logs/iw8x"-*-wineboot.log; do
    trash "$log"
  done
  sweep_game_shaders iw8x
  cleanup_unused_crossarch_base
  step "IW8x runtime can be set up again (game files were kept)"
  ;;
coldwar)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Cold War runtime through a symbolic link ($d)."
  done
  step "Removing the Black Ops: Cold War runtime setup"
  stop_iw8_server "$home/prefix-coldwar-crossarch" "$home/cache/coldwar-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-steam-crossarch" "$home/cache/coldwar-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-native" "$home/engine"
  unlink_mw19_steam_links "$home/prefix-coldwar-steam-crossarch"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])C:\\(coldwar\\BlackOpsColdWar|T9Mod\\T9ModManager)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  # This is the runtime reset action. Users can launch again from OWN_COLDWAR_DIR or Steam Library.
  forget '[[:space:]]*COLDWAR_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_COLDWAR_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-coldwar-crossarch"
  trash "$home/prefix-coldwar-steam-crossarch"
  trash "$home/prefix-coldwar-native"
  trash_iw8_engine "$home/cache/coldwar-crossarch-engine"
  trash "$home/cache/coldwar-crossarch"
  trash "$home/t9mod"
  trash "$home/cache/t9mod"
  trash "$home/.t9-previous"
  for _t9 in "$home"/.t9-recovered-*; do
    [ -L "$_t9" ] || [ -e "$_t9" ] || continue
    trash "$_t9"
  done
  trash_coldwar_metal
  trash "$home/logs/coldwar"
  for log in "$home/logs/coldwar.log" "$home/logs/coldwar-wineboot.log" "$home/logs/coldwar"-*-wineboot.log "$home/logs/coldwar-steam"*.log; do
    trash "$log"
  done
  sweep_game_shaders coldwar
  cleanup_unused_crossarch_base
  step "Black Ops: Cold War runtime can be set up again (game files were kept)"
  ;;
bo6)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Black Ops 6 runtime through a symbolic link ($d)."
  done
  step "Removing the Black Ops 6 runtime setup"
  stop_iw8_server "$home/prefix-bo6-crossarch" "$home/cache/bo6-crossarch-engine"
  stop_iw8_server "$home/prefix-bo6-steam-crossarch" "$home/cache/bo6-crossarch-engine"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])C:\\bo6\\((sp24\\)?sp24-cod|t10-mod|cod-cod24|(cod24\\)?cod24-cod|(mp24\\)?mp24-cod|cod)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  # This is the runtime reset action. Preserve both OWN_BO6_DIR and BO6_STEAM_DIR
  # so users can launch again immediately after resetting prefixes/caches.
  bo6_keep_steam_dir=""
  if [ -f "$home/settings.conf" ]; then
    bo6_keep_steam_dir=$(grep -E '^[[:space:]]*BO6_STEAM_DIR=' "$home/settings.conf" 2>/dev/null | tail -n 1 || true)
  fi
  forget '[[:space:]]*BO6_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_BO6_[A-Z0-9_]*[[:space:]]*'
  if [ -n "$bo6_keep_steam_dir" ] && [ -f "$home/settings.conf" ]; then
    printf '%s\n' "$bo6_keep_steam_dir" >> "$home/settings.conf"
  fi
  trash "$home/prefix-bo6-crossarch"
  trash "$home/prefix-bo6-steam-crossarch"
  trash_iw8_engine "$home/cache/bo6-crossarch-engine"
  trash "$home/cache/bo6-crossarch"
  trash_bo6_metal
  trash "$home/logs/bo6"
  for log in "$home/logs/bo6.log" "$home/logs/bo6-wineboot.log" "$home/logs/bo6"-*-wineboot.log; do
    trash "$log"
  done
  sweep_game_shaders bo6
  cleanup_unused_crossarch_base
  step "Black Ops 6 runtime can be set up again (game files were kept)"
  ;;
mwii|mwiii|vanguard)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the $1 runtime through a symbolic link ($d)."
  done
  iw_id=$1
  case "$iw_id" in
    mwii)     iw_P=MWII;     iw_title="Modern Warfare II";  iw_pat='(^|[[:space:]"])C:\\mwii\\([^"]*\\)?(sp22-cod|cod22-cod|cod)\.exe([[:space:]"]|$)' ;;
    mwiii)    iw_P=MWIII;    iw_title="Modern Warfare III"; iw_pat='(^|[[:space:]"])C:\\mwiii\\([^"]*\\)?(sp23-cod|cod23-cod|cod)\.exe([[:space:]"]|$)' ;;
    vanguard) iw_P=VANGUARD; iw_title="Vanguard";           iw_pat='(^|[[:space:]"])C:\\vanguard\\([^"]*\\)?Vanguard\.exe([[:space:]"]|$)' ;;
  esac
  step "Removing the $iw_title runtime setup"
  stop_iw8_server "$home/prefix-$iw_id-crossarch" "$home/cache/$iw_id-crossarch-engine"
  stop_iw8_server "$home/prefix-$iw_id-native" "$home/cache/$iw_id-native-engine" "$home/engine"
  if is_default_home; then
    pkill -TERM -if "$iw_pat" 2>/dev/null || true
  fi
  # Runtime reset: clears <P>_* and STEAM_<P>_* while keeping OWN_<P>_DIR intact.
  forget "[[:space:]]*${iw_P}_[A-Z0-9_]*[[:space:]]*" "[[:space:]]*STEAM_${iw_P}_[A-Z0-9_]*[[:space:]]*"
  trash "$home/prefix-$iw_id-crossarch"
  trash "$home/prefix-$iw_id-native"
  trash_iw8_engine "$home/cache/$iw_id-crossarch-engine"
  trash_iw8_engine "$home/cache/$iw_id-native-engine"
  trash "$home/cache/$iw_id-crossarch"
  trash "$home/cache/$iw_id-native"
  trash_iw_dx12_metal "$iw_id"
  trash "$home/logs/$iw_id"
  for log in "$home/logs/$iw_id.log" "$home/logs/$iw_id-wineboot.log" "$home/logs/$iw_id"-*-wineboot.log; do
    trash "$log"
  done
  sweep_game_shaders "$iw_id"
  cleanup_unused_crossarch_base
  step "$iw_title runtime can be set up again (game files were kept)"
  ;;
bo7)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Black Ops 7 runtime through a symbolic link ($d)."
  done
  step "Removing the Black Ops 7 runtime setup"
  stop_iw8_server "$home/prefix-bo7-native" "$home/cache/bo7-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-bo7-crossarch" "$home/cache/bo7-crossarch-engine"
  if is_default_home; then
    pkill -TERM -f 'metalsharp-apps/Kronos-BO7' 2>/dev/null || true
    pkill -TERM -f 'bo7-kronos-wine' 2>/dev/null || true
    pkill -TERM -if '(^|[[:space:]"])([A-Z]:\\.*\\)?(KronosLauncher|cod25-cod)\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  forget '[[:space:]]*BO7_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_BO7_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-bo7-native"
  trash_iw8_engine "$home/cache/bo7-native-engine"
  trash "$home/cache/bo7-native"
  trash "$home/prefix-bo7-crossarch"
  trash_iw8_engine "$home/cache/bo7-crossarch-engine"
  trash "$home/cache/bo7-crossarch"
  # Keep $home/cache/bo7-crossarch-downloads on single-game BO7 reset: it is
  # the shared CrossArch Wine 12 archive cache used by BO7/MW19/CW/BO6/MW4.
  trash "$home/prefix-bo7-fex"
  trash "$home/prefix-bo7-fex.linuxhost-home"
  trash_iw8_engine "$home/cache/bo7-kronos-wine"
  trash_bo7_metal
  trash "$home/logs/bo7-kronos"
  for log in "$home/logs/bo7-kronos.log" "$home/logs/bo7-kronos-wineboot.log" "$home/logs/bo7-kronos"-*-wineboot.log \
             "$home/logs/bo7-wineboot.log" "$home/logs/bo7"-*-wineboot.log; do
    trash "$log"
  done
  sweep_game_shaders bo7
  cleanup_unused_crossarch_base
  step "Black Ops 7 runtime can be set up again (game files were kept)"
  ;;
mw4)
  # Never traverse a redirected cache or logs directory during a reset.
  for d in "$home" "$home/cache" "$home/logs" "$home/settings.conf" "$HOME/.Trash"; do
    [ ! -L "$d" ] || die "Cannot reset the Modern Warfare 4 runtime through a symbolic link ($d)."
  done
  step "Removing the Modern Warfare 4 runtime setup"
  restore_mw4_hd_state

  stop_iw8_server "$home/prefix-mw4-crossarch" "$home/cache/mw4-crossarch-engine"
  if is_default_home; then
    pkill -TERM -if '(^|[[:space:]"])C:\\mw4\\(sp26\\)?sp26-cod\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  # This is the runtime reset action. Users can launch again from OWN_MW4_DIR,
  # and any cached High-Res Textures in cache/mw4-hd-textures or external drives stay preserved.
  forget '[[:space:]]*MW4_[A-Z0-9_]*[[:space:]]*' '[[:space:]]*STEAM_MW4_[A-Z0-9_]*[[:space:]]*'
  trash "$home/prefix-mw4-crossarch"
  trash_iw8_engine "$home/cache/mw4-crossarch-engine"
  trash "$home/cache/mw4-crossarch"
  trash_mw4_metal
  trash "$home/logs/mw4"
  for log in "$home/logs/mw4.log" "$home/logs/mw4-wineboot.log" "$home/logs/mw4"-*-wineboot.log; do
    trash "$log"
  done
  sweep_game_shaders mw4
  cleanup_unused_crossarch_base
  step "Modern Warfare 4 runtime can be set up again (game files were kept)"
  ;;
iw6)
  if [ -d "$home/prefix-iw6" ] && [ -x "$home/engine/bin/wineserver" ]; then
    WINEPREFIX="$home/prefix-iw6" "$home/engine/bin/wineserver" -k 2>/dev/null || true
    WINEPREFIX="$home/prefix-iw6" "$home/engine/bin/wineserver" -w 2>/dev/null || true
  fi
  step "Removing the Ghosts campaign setup"
  forget IW6_DIR IW6_ASYNC IW6_FRAME_PACING IW6_MAXFPS IW6_TUNE IW6_GPU_ID
  trash "$home/prefix-iw6"
  sweep_game_shaders iw6
  step "Ghosts can be set up again"
  ;;
all)
  stop_games
  stop_iw8_server "$home/prefix-iw6" "$home/engine"
  stop_iw8_server "$home/prefix-battlenet" "$home/engine"
  stop_iw8_server "$home/prefix-mw19-native" "$home/cache/mw19-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-mw19-crossarch" "$home/cache/mw19-crossarch-engine"
  stop_iw8_server "$home/prefix-mw19-steam-native" "$home/cache/mw19-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-mw19-steam-crossarch" "$home/cache/mw19-crossarch-engine"
  unlink_mw19_steam_links "$home/prefix-mw19-steam-native"
  unlink_mw19_steam_links "$home/prefix-mw19-steam-crossarch"
  stop_iw8_server "$home/prefix-iw8" "$home/cache/iw8-gptk4-engine" "$home/engine"
  stop_iw8_server "$home/prefix-iw8-144" "$home/cache/iw8-gptk4-engine" "$home/engine"
  stop_iw8_server "$home/prefix-iw8-138" "$home/cache/iw8-gptk4-engine" "$home/engine"
  stop_iw8_server "$home/prefix-iw8-crossarch" "$home/cache/iw8-crossarch-engine"
  stop_iw8_server "$home/prefix-iw8-crossarch-144" "$home/cache/iw8-crossarch-engine"
  stop_iw8_server "$home/prefix-iw8-crossarch-138" "$home/cache/iw8-crossarch-engine"
  stop_iw8_server "$home/prefix-iw8x-crossarch" "$home/cache/iw8x-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-crossarch" "$home/cache/coldwar-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-steam-crossarch" "$home/cache/coldwar-crossarch-engine"
  stop_iw8_server "$home/prefix-coldwar-native" "$home/engine"
  unlink_mw19_steam_links "$home/prefix-coldwar-steam-crossarch"
  stop_iw8_server "$home/prefix-bo6-crossarch" "$home/cache/bo6-crossarch-engine"
  stop_iw8_server "$home/prefix-bo6-steam-crossarch" "$home/cache/bo6-crossarch-engine"
  stop_iw8_server "$home/prefix-bo7-native" "$home/cache/bo7-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-bo7-crossarch" "$home/cache/bo7-crossarch-engine"
  stop_iw8_server "$home/prefix-mwii-crossarch" "$home/cache/mwii-crossarch-engine"
  stop_iw8_server "$home/prefix-mwii-native" "$home/cache/mwii-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-mwiii-crossarch" "$home/cache/mwiii-crossarch-engine"
  stop_iw8_server "$home/prefix-mwiii-native" "$home/cache/mwiii-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-vanguard-crossarch" "$home/cache/vanguard-crossarch-engine"
  stop_iw8_server "$home/prefix-vanguard-native" "$home/cache/vanguard-native-engine" "$home/engine"
  stop_iw8_server "$home/prefix-mw4-crossarch" "$home/cache/mw4-crossarch-engine"
  restore_mw4_hd_state
  step "Removing the engine, Plutonium, Direct3D 12 runtimes and settings"
  for d in engine prefix prefix-iw6 battlenet \
           prefix-mw19-native prefix-mw19-crossarch \
           prefix-mw19-steam-native prefix-mw19-steam-crossarch \
           prefix-mwii-native prefix-mwii-crossarch \
           prefix-mwiii-native prefix-mwiii-crossarch \
           prefix-vanguard-native prefix-vanguard-crossarch \
           prefix-iw8 prefix-iw8-144 prefix-iw8-138 prefix-iw8-crossarch prefix-iw8-crossarch-144 prefix-iw8-crossarch-138 \
           prefix-iw8-fex prefix-iw8-fex.linuxhost-home prefix-iw8-fex-144 prefix-iw8-fex-144.linuxhost-home prefix-iw8-fex-138 prefix-iw8-fex-138.linuxhost-home \
           prefix-iw8x-crossarch iw8x \
           prefix-coldwar-crossarch prefix-coldwar-steam-crossarch prefix-coldwar-native \
           prefix-bo6-crossarch prefix-bo6-steam-crossarch \
           prefix-bo7-native prefix-bo7-crossarch prefix-bo7-fex prefix-bo7-fex.linuxhost-home \
           prefix-mw4-crossarch \
           t9mod logs downloads; do
    trash "$home/$d"
  done
  # Preserve user-imported Apple GPTK 4 ($home/cache/gptk4) across full resets.
  if [ -d "$home/cache" ] && [ ! -L "$home/cache" ]; then
    for _c in "$home/cache"/* "$home/cache"/.*; do
      case "${_c##*/}" in .|..|gptk4) continue ;; esac
      [ -L "$_c" ] || [ -e "$_c" ] || continue
      trash "$_c"
    done
    rmdir "$home/cache" 2>/dev/null || true
  fi
  trash_iw8_metal mw19
  trash_iw8_metal iw8mod
  trash_iw8_metal iw8mod.144
  trash_iw8_metal iw8mod.138
  trash_iw8x_metal
  trash_coldwar_metal
  trash_bo6_metal
  trash_bo7_metal
  trash_iw_dx12_metal mwii
  trash_iw_dx12_metal mwiii
  trash_iw_dx12_metal vanguard
  trash_mw4_metal
  # Sweep remaining tracked game shader caches before trashing settings.conf so
  # STORAGE_AUTO_CLEAN_UNINSTALL is still readable.
  sweep_game_shaders all
  # Keep preferences for the separate installations that remain on disk.
  if [ -f "$home/settings.conf" ]; then
    grep -E '^(BO3_|COD3_|OWN_COD3_ISO=)' "$home/settings.conf" > "$home/settings.keep" || true
    trash "$home/settings.conf"
    if [ -s "$home/settings.keep" ]; then mv "$home/settings.keep" "$home/settings.conf"; else rm -f "$home/settings.keep"; fi
  fi
  step "Black Ops, Black Ops II, Modern Warfare 2 and Modern Warfare 3 can be set up again"
  ;;
bo3)
  pgrep -f CoDBlkOps3_Exe >/dev/null && die "quit Black Ops III first"
  osascript -e 'quit app id "io.github.bo3macclient"' >/dev/null 2>&1
  g=$(bash "$kit/bo3.sh" status 2>/dev/null | sed -n 's/^game=//p')
  step "Removing BO3 Mac Client"
  if [ -n "$g" ] && [ -d "$g/BO3MacFix" ]; then
    # keep the identity key (rank and VIP on community servers): the
    # installer restores identity-key-*.dat from bo3/Personal
    if [ -f "$g/BO3MacFix/boiii_key.dat" ]; then
      mkdir -p "$home/bo3/Personal"
      cp -p "$g/BO3MacFix/boiii_key.dat" "$home/bo3/Personal/identity-key-saved.dat"
      step "Identity key kept in Siliconium/bo3/Personal"
    fi
    m="$g/CoDBlkOps3.app/Contents/MacOS"
    if [ -f "$m/AppBundleExe_backup" ]; then
      mv -f "$m/AppBundleExe_backup" "$m/AppBundleExe" || die "cannot restore Steam's launcher"
      step "Steam's launcher is back in the game"
    fi
    trash "$g/BO3MacFix"
  fi
  trash "$home/bo3/T7 Server Browser.app"
  rm -f "$home/bo3/version"
  sweep_game_shaders bo3
  step "BO3 Mac Client removed"
  ;;
*)
  die "usage: uninstall.sh waw | bo1 | bo2 | iw5 | iw4 | cod4x | iw6x | s1x | iw7mod | horizonmw | iw8mod | iw8x | bo7 | mw19 | mwii | mwiii | vanguard | coldwar | bo6 | mw4 | iw6 | bo2s | bo2c | boiii | all | bo3"
  ;;
esac
