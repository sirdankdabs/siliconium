# Siliconium: Call of Duty 4: Modern Warfare Remastered Multiplayer through
# Horizon MW (hmw-mod.exe, horizonmw.org), sourced by launch.sh. Horizon MW
# runs with Siliconium's setup for Modern Warfare Remastered (steam-games.sh
# mwr:mp, s_kind h1: Advanced Warfare's tessellation DXMT fix aw-d3d11.dll,
# 1x display mode, borderless fullscreen for clean Cmd+Tab/recording, primary
# monitor / resolution / refresh rate in players2/config_mp.cfg), in Steam's
# prefix, without starting Steam. Its switches are its own (HMW_*).
#
# Steam's own Modern Warfare Remastered folder is never changed: for a Steam
# download Horizon MW plays from an APFS copy in Siliconium's folder
# (tools/steam-copy.sh). A standalone MWR MP folder chosen by the player plays
# in place.
#
# sil_hmw_use <game folder>: sets s_* variables, HMW_* switches and calls
# sil_hmw_prepare (sets hmw_dir; hmw_error says why it failed).
# sil_hmw_launcher_prepare <game folder> [force]: fetches the latest official
# HMW Launcher 2.x (Avalonia, via api.horizonmw.org/downloads/latest, falling
# back to pinned 2.0.0) into Siliconium's cache — never running legacy 1.x
# WebView2 launchers that may sit inside an older game folder.

hmw_store="$home/mods/horizonmw"
hmw_copies="$home/horizonmw"
hmw_api_url="https://api.horizonmw.org/downloads/latest"
hmw_fallback_ver="2.0.0"
hmw_fallback_url="https://s3.horizonmw.org/hmw/downloads/2.0.0_1788099721128_HMW_Launcher.zip"
hmw_fallback_sha="ac366929246e0d8a97ea62e094c3661aa673f3835f1e8a2a01ce00904bcf9b94"
hmw_dir=
hmw_launcher_dir=
hmw_launcher_exe="HMW Launcher.exe"
hmw_error=

sil_hmw_is_steam() {
  local p canon low
  canon=$1
  if [ -d "$1" ]; then
    canon=$(cd -P -- "$1" 2>/dev/null && pwd -P) || canon=$1
  fi
  for p in "$1" "$canon"; do
    low=$(printf '%s/' "$p" | tr '[:upper:]' '[:lower:]')
    case "$low" in */steamapps/common/*) return 0 ;; esac
  done
  return 1
}

. "$kit/tools/steam-copy.sh"
sil_hmw_clone() {   # <Steam's folder> <copy>
  [ -d "$2" ] || printf '==> %s\n' "Making Horizon MW's own copy of Modern Warfare Remastered (Steam's files stay untouched)"
  sil_copy_make horizonmw "$1" "$2" && return 0
  case "$sil_copy_error" in
    clones) hmw_error="Could not make Horizon MW's copy of Modern Warfare Remastered: format the external drive as APFS (or move the game to an APFS drive) for zero-space clones." ;;
    ?*) hmw_error=$sil_copy_error ;;
    *) hmw_error="Could not update Horizon MW's copy of Modern Warfare Remastered." ;;
  esac
  return 1
}

sil_hmw_target_dir() {   # <game folder> -> sets hmw_dir (even before hmw-mod.exe is installed)
  local src=$1 dir
  hmw_dir= hmw_error=
  if [ -z "$src" ] || [ ! -d "$src" ] || [ ! -f "$src/h1_mp64_ship.exe" ]; then
    hmw_error="Choose your Modern Warfare Remastered Multiplayer folder (the one with h1_mp64_ship.exe)."
    return 1
  fi
  if sil_hmw_is_steam "$src"; then
    dir=$(sil_copy_target_dir horizonmw "$src")
    sil_hmw_clone "$src" "$dir" || { hmw_error=${hmw_error:-"Could not make Horizon MW's copy in $dir."}; return 1; }
  else
    dir=$src
  fi
  # Restore profile kept by "Remove setup", if any
  if [ ! -e "$dir/players2" ] && [ -d "$hmw_copies/kept/$(basename "$dir")/players2" ]; then
    mv "$hmw_copies/kept/$(basename "$dir")/players2" "$dir/players2"
  fi
  hmw_dir=$dir
  return 0
}

sil_hmw_prepare() {   # <game folder>
  sil_hmw_target_dir "$1" || return 1
  if [ ! -f "$hmw_dir/hmw-mod.exe" ]; then
    hmw_error="hmw-mod.exe was not found in this folder yet. Open HMW Launcher from the Horizon MW tab to download and verify Horizon MW files, then press Multiplayer again."
    return 1
  fi
  return 0
}

# Query api.horizonmw.org/downloads/latest for the newest official HMW Launcher
# zip (2.x Avalonia build). Prints "<version> <size> <url>" on success, or
# empty output when offline/unavailable so callers can preserve a newer cached build.
sil_hmw_latest_meta() {
  local meta
  meta=$(curl -fsSL --proto '=https' --connect-timeout 8 --max-time 15 "$hmw_api_url" 2>/dev/null |
    /usr/bin/python3 -I -c 'import sys, json, urllib.parse
try:
    d = json.load(sys.stdin)
    ver = str(d.get("version") or "").strip()
    url = str(d.get("fileUrl") or "").strip()
    sz = int(d.get("fileSize") or 0)
    u = urllib.parse.urlparse(url)
    host = (u.hostname or "").lower()
    if ver and u.scheme == "https" and (host == "horizonmw.org" or host.endswith(".horizonmw.org")) and url.lower().endswith(".zip"):
        print(ver, sz, url)
except Exception:
    pass' 2>/dev/null || true)
  [ -n "$meta" ] && printf '%s\n' "$meta"
  return 0
}

sil_hmw_launcher_fetch() {   # [force=1]
  local force=${1:-0}
  local ldir="$hmw_store/launcher" zip="$hmw_store/HMW_Launcher.zip"
  local cur_ver="" want_ver="" want_sz=0 want_url="" got_sz=0 got_sha="" have_cached=0
  mkdir -p "$hmw_store" || { hmw_error="Could not create $hmw_store."; return 1; }
  if [ -f "$ldir/$hmw_launcher_exe" ] && [ -s "$ldir/$hmw_launcher_exe" ] &&
     [ -f "$ldir/libSkiaSharp.dll" ] && [ -s "$ldir/libSkiaSharp.dll" ]; then
    have_cached=1
  fi
  if [ -f "$ldir/version.txt" ]; then
    # Strip UTF-8 BOM and whitespace from version.txt
    cur_ver=$(LC_ALL=C tr -d '\357\273\277\r\n ' < "$ldir/version.txt" 2>/dev/null || true)
  fi
  # Always check api.horizonmw.org/downloads/latest so outdated launchers update
  # automatically (or when the user clicks Update HMW Launcher).
  read -r want_ver want_sz want_url < <(sil_hmw_latest_meta) || true
  if [ -z "$want_url" ]; then
    # Metadata lookup failed: keep a complete working cached launcher rather than
    # auto-downgrading a newer 2.x build back to pinned 2.0.0.
    if [ "$force" != 1 ] && [ "$have_cached" = 1 ]; then
      hmw_launcher_dir=$ldir
      return 0
    fi
    want_ver=$hmw_fallback_ver
    want_sz=0
    want_url=$hmw_fallback_url
  fi

  if [ "$force" != 1 ] && [ "$have_cached" = 1 ] && [ -n "$cur_ver" ] && [ "$cur_ver" = "$want_ver" ]; then
    hmw_launcher_dir=$ldir
    return 0
  fi

  printf '==> %s\n' "Downloading HMW Launcher ($want_ver)"
  rm -f "$zip.download"
  if ! curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 -o "$zip.download" "$want_url"; then
    rm -f "$zip.download"
    # If offline but we already have a working 2.x launcher cached, let it open
    if [ "$force" != 1 ] && [ -f "$ldir/$hmw_launcher_exe" ] && [ -f "$ldir/libSkiaSharp.dll" ]; then
      hmw_launcher_dir=$ldir
      return 0
    fi
    hmw_error="Could not download HMW Launcher from horizonmw.org: check your internet connection and try again."
    return 1
  fi
  if [ "$want_url" = "$hmw_fallback_url" ]; then
    got_sha=$(shasum -a 256 "$zip.download" | cut -d' ' -f1)
    if [ "$got_sha" != "$hmw_fallback_sha" ]; then
      rm -f "$zip.download"
      hmw_error="HMW Launcher's download checksum did not match: try again later."
      return 1
    fi
  elif [ "${want_sz:-0}" -gt 0 ] 2>/dev/null; then
    got_sz=$(stat -f %z "$zip.download" 2>/dev/null || echo 0)
    if [ "$got_sz" != "$want_sz" ]; then
      rm -f "$zip.download"
      hmw_error="HMW Launcher's download was incomplete ($got_sz of $want_sz bytes): try again."
      return 1
    fi
  fi
  mv -f "$zip.download" "$zip"
  rm -rf "$ldir.new" && mkdir -p "$ldir.new"
  if ! /usr/bin/unzip -q -o "$zip" -d "$ldir.new"; then
    rm -rf "$ldir.new"
    hmw_error="Could not unpack HMW Launcher."
    return 1
  fi
  # Handle either top-level files or a single subfolder inside the zip
  if [ ! -f "$ldir.new/$hmw_launcher_exe" ]; then
    local found sub
    found=$(find "$ldir.new" -maxdepth 3 -name "$hmw_launcher_exe" -print -quit 2>/dev/null || true)
    if [ -n "$found" ]; then
      sub=${found%/"$hmw_launcher_exe"}
      mv "$sub" "$ldir.flat" && rm -rf "$ldir.new" && mv "$ldir.flat" "$ldir.new"
    fi
  fi
  if [ ! -f "$ldir.new/$hmw_launcher_exe" ] || [ ! -s "$ldir.new/$hmw_launcher_exe" ] ||
     [ ! -f "$ldir.new/libSkiaSharp.dll" ] || [ ! -s "$ldir.new/libSkiaSharp.dll" ]; then
    rm -rf "$ldir.new"
    hmw_error="HMW Launcher archive was incomplete (missing $hmw_launcher_exe or libSkiaSharp.dll)."
    return 1
  fi
  [ -f "$ldir.new/version.txt" ] || printf '%s\n' "$want_ver" > "$ldir.new/version.txt"
  rm -rf "$ldir.old"
  if [ -d "$ldir" ]; then
    mv "$ldir" "$ldir.old" || { rm -rf "$ldir.new"; hmw_error="Could not stage HMW Launcher update."; return 1; }
  fi
  if ! mv "$ldir.new" "$ldir"; then
    [ -d "$ldir.old" ] && mv "$ldir.old" "$ldir" || true
    rm -rf "$ldir.new"
    hmw_error="Could not install HMW Launcher update."
    return 1
  fi
  rm -rf "$ldir.old"
  rm -f "$zip"
  hmw_launcher_dir=$ldir
  return 0
}

sil_hmw_launcher_prepare() {   # [game folder] [force=1]
  local src=${1:-} force=${2:-0}
  hmw_launcher_dir= hmw_error=
  if [ -n "$src" ]; then
    sil_hmw_target_dir "$src" || return 1
  fi
  # Always use Siliconium's managed HMW Launcher 2.x (Avalonia/SkiaSharp) —
  # legacy 1.x WebView2 launchers inside older MWR folders crash under Wine.
  sil_hmw_launcher_fetch "$force"
}

sil_hmw_apply_switches() {
  steam_title mwr mp || { hmw_error="unknown game: mwr-mp"; return 1; }
  s_id=mwr s_part=mp s_own=0 s_client=horizonmw s_name="Horizon MW" s_exe=hmw-mod.exe
  # The Horizon MW tab's switches stand in for the shared H1_* / DISPLAY_MODE switches
  H1_DXMT_FIX=${HMW_DXMT_FIX:-1}
  H1_SCREEN=${HMW_SCREEN:-1}
  DISPLAY_MODE=${HMW_DISPLAY_MODE:-1}
  H1_ASYNC=${HMW_ASYNC:-1}
  H1_FRAME_PACING=${HMW_FRAME_PACING:-1}
}

sil_hmw_use() {   # <game folder>
  sil_hmw_apply_switches || return 1
  sil_hmw_prepare "$1"
}

sil_hmw_use_launcher() {   # <game folder> [force=1]
  sil_hmw_apply_switches || return 1
  sil_hmw_launcher_prepare "$1" "${2:-0}"
}
