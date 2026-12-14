# Siliconium: COD1Plus (1.6X / cod1reloaded) multiplayer client for Call of Duty
# (github.com/cod1plus/client), sourced by tools/steam-mods.sh when selected as
# Call of Duty's Multiplayer fix.
#
# Sets:
#   c1p_dir    APFS clone workspace where CoDMP.exe runs with COD1Plus's mss32.dll
#   c1p_ver    installed/updated COD1Plus version string (e.g. 1.6.19)
#   c1p_error  error message on failure
#
# Auto-updates on every launch from the creator's official GitHub release
# (releases/latest/download/manifest.json + mss32.dll + zz_cod1x_ui.pk3 +
# default cod1reloaded.ini), with seamless offline fallback to the cached copy.
# Runs inside an APFS clone (tools/steam-copy.sh) so Steam's Call of Duty folder
# and Campaign (CoDSP.exe / original mss32.dll) are never modified.

sil_cod1plus_pe_ok() {   # <dll file>: valid PE32 binary, whole, >= 500 KB
  local f=$1 sz o magic n s i end max=0
  [ -f "$f" ] || return 1
  sz=$(stat -f %z "$f" 2>/dev/null) || return 1
  [ "${sz:-0}" -ge 524288 ] || return 1
  [ "$(head -c 2 "$f" 2>/dev/null)" = MZ ] || return 1
  o=$(od -An -t u4 -j 60 -N 4 "$f" 2>/dev/null | tr -d ' \n')
  [ -n "$o" ] && [ "$o" -lt "$sz" ] || return 1
  magic=$(dd if="$f" bs=1 skip="$o" count=4 2>/dev/null | od -An -t x1 | tr -d ' \n')
  [ "$magic" = 50450000 ] || return 1
  n=$(od -An -t u2 -j $((o + 6)) -N 2 "$f" 2>/dev/null | tr -d ' \n')
  s=$((o + 24 + $(od -An -t u2 -j $((o + 20)) -N 2 "$f" 2>/dev/null | tr -d ' \n')))
  for (( i = 0; i < ${n:-0}; i++ )); do
    end=$(( $(od -An -t u4 -j $((s + 40 * i + 20)) -N 4 "$f" 2>/dev/null | tr -d ' \n') + $(od -An -t u4 -j $((s + 40 * i + 16)) -N 4 "$f" 2>/dev/null | tr -d ' \n') ))
    [ "$end" -gt "$max" ] && max=$end
  done
  [ "$max" -gt 0 ] && [ "$sz" -ge "$max" ]
}

sil_cod1plus_fetch() {
  local store="$home/mods/cod1plus"
  local files="$store/files"
  local base="https://github.com/cod1plus/client/releases/latest/download"
  local cached_ver= remote_ver= dl_url= manifest= tmp= need_dl=0
  mkdir -p "$files" || { c1p_error="Could not create $files."; return 1; }
  [ -f "$store/version.txt" ] && cached_ver=$(tr -d '\r\n' < "$store/version.txt" 2>/dev/null || true)

  # Check latest release manifest on every start (short timeout so offline launches stay instant).
  manifest=$(curl -fsSL --connect-timeout 6 --max-time 15 "$base/manifest.json" 2>/dev/null || true)
  if [ -n "$manifest" ]; then
    remote_ver=$(printf '%s' "$manifest" | sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -1)
    dl_url=$(printf '%s' "$manifest" | sed -nE 's/.*"download_url"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -1)
  fi
  # Restrict download URL strictly to the official cod1plus/client GitHub releases.
  case "$dl_url" in
    https://github.com/cod1plus/client/releases/*) ;;
    *) dl_url="$base/mss32.dll" ;;
  esac

  if ! sil_cod1plus_pe_ok "$files/mss32.dll" || [ ! -s "$files/zz_cod1x_ui.pk3" ]; then
    need_dl=1
  elif [ -n "$remote_ver" ] && [ "$remote_ver" != "$cached_ver" ]; then
    need_dl=1
  fi

  if [ "$need_dl" = 1 ]; then
    local label="${remote_ver:-latest}"
    if [ -n "$cached_ver" ] && [ -n "$remote_ver" ]; then
      printf '==> %s\n' "Updating COD1Plus ($cached_ver -> $remote_ver)…"
    else
      printf '==> %s\n' "Downloading COD1Plus ($label)…"
    fi
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-cod1plus.XXXXXX") || { c1p_error="Could not make a temporary folder."; return 1; }
    local dl_ok=1
    if [ -f "$kit/tools/dl-progress.sh" ]; then
      . "$kit/tools/dl-progress.sh"
      sil_curl_progress "Downloading COD1Plus ($label)" 0 "$tmp/mss32.dll" -fsSL --connect-timeout 10 --max-time 90 --retry 2 "$dl_url" || dl_ok=0
    else
      curl -fsSL --connect-timeout 10 --max-time 90 --retry 2 -o "$tmp/mss32.dll" "$dl_url" || dl_ok=0
    fi
    if [ "$dl_ok" = 1 ]; then
      curl -fsSL --connect-timeout 10 --max-time 30 --retry 2 -o "$tmp/zz_cod1x_ui.pk3" "$base/zz_cod1x_ui.pk3" || dl_ok=0
    fi
    if [ "$dl_ok" = 1 ]; then
      curl -fsSL --connect-timeout 10 --max-time 30 --retry 2 -o "$tmp/cod1reloaded.ini" "$base/cod1reloaded.ini" 2>/dev/null || true
    fi
    if [ "$dl_ok" = 1 ] && sil_cod1plus_pe_ok "$tmp/mss32.dll" && [ "$(head -c 2 "$tmp/zz_cod1x_ui.pk3" 2>/dev/null)" = PK ]; then
      mv -f "$tmp/mss32.dll" "$files/mss32.dll"
      mv -f "$tmp/zz_cod1x_ui.pk3" "$files/zz_cod1x_ui.pk3"
      [ -s "$tmp/cod1reloaded.ini" ] && mv -f "$tmp/cod1reloaded.ini" "$files/cod1reloaded.ini"
      [ -n "$remote_ver" ] && printf '%s\n' "$remote_ver" > "$store/version.txt"
      cached_ver="${remote_ver:-$cached_ver}"
      rm -rf "$tmp"
    else
      rm -rf "$tmp"
      if sil_cod1plus_pe_ok "$files/mss32.dll" && [ -s "$files/zz_cod1x_ui.pk3" ]; then
        # Keep playing on the last verified cached copy if offline or download failed.
        :
      else
        c1p_error="Could not download COD1Plus from github.com/cod1plus/client: check your internet connection and press Play again."
        return 1
      fi
    fi
  fi

  c1p_ver="${cached_ver:-unknown}"
  return 0
}

sil_cod1plus_prepare() {   # <Call of Duty folder>
  local src=$1 store="$home/mods/cod1plus" files="$home/mods/cod1plus/files" dst main_dir src_main orig_mss
  c1p_dir= c1p_error= c1p_ver=
  [ -d "$src" ] && [ -f "$src/CoDMP.exe" ] || { c1p_error="CoDMP.exe was not found in $src."; return 1; }
  if [ -f "$src/mss32_original.dll" ]; then
    orig_mss="$src/mss32_original.dll"
  elif [ -f "$src/mss32.dll" ]; then
    orig_mss="$src/mss32.dll"
  else
    c1p_error="mss32.dll was not found in $src."
    return 1
  fi

  sil_cod1plus_fetch || return 1

  . "$kit/tools/steam-copy.sh"
  dst=$(sil_copy_target_dir cod1plus "$src")
  if [ "$src" -ef "$dst" ] || [ -L "$dst" ]; then
    c1p_error="Choose the original Call of Duty folder so COD1Plus can use a separate copy."
    return 1
  fi
  if ! sil_copy_make cod1plus "$src" "$dst"; then
    c1p_error="${sil_copy_error:-Could not prepare the COD1Plus copy of Call of Duty.}"
    return 1
  fi
  sil_copy_client=cod1plus

  main_dir=$(steam_subdir "$dst" main)
  # The clone can contain a manually installed pack or files left by an
  # interrupted Campaign in another profile. Keep them out of Multiplayer.
  if [ -L "$main_dir" ] || [ -L "$dst/mss32.dll" ] || [ -L "$dst/mss32_original.dll" ] ||
     [ -L "$main_dir/zz_cod1x_ui.pk3" ]; then
    c1p_error="COD1Plus needs a local Main folder and audio files in its copy of Call of Duty."
    return 1
  fi
  rm -f "$dst/iw-pad.exe" "$dst/iw-pad.dll" "$dst/iw-pad32.dll" "$main_dir/z_iwpad.pk3" ||
    { c1p_error="Could not separate the Campaign files from the COD1Plus copy."; return 1; }

  # Place original Miles DLL as mss32_original.dll and COD1Plus proxy as mss32.dll
  # strictly inside the APFS clone — Steam's Call of Duty folder is never touched.
  if [ ! -f "$dst/mss32_original.dll" ] || ! cmp -s "$orig_mss" "$dst/mss32_original.dll"; then
    cp -f "$orig_mss" "$dst/mss32_original.dll" || { c1p_error="Could not copy mss32_original.dll for COD1Plus."; return 1; }
  fi
  if ! cmp -s "$files/mss32.dll" "$dst/mss32.dll"; then
    cp -f "$files/mss32.dll" "$dst/mss32.dll" || { c1p_error="Could not install COD1Plus mss32.dll."; return 1; }
  fi

  mkdir -p "$main_dir"
  if ! cmp -s "$files/zz_cod1x_ui.pk3" "$main_dir/zz_cod1x_ui.pk3"; then
    cp -f "$files/zz_cod1x_ui.pk3" "$main_dir/zz_cod1x_ui.pk3" || { c1p_error="Could not install zz_cod1x_ui.pk3."; return 1; }
  fi

  # Seed default cod1reloaded.ini on first start (kept inside the clone across sessions).
  if [ ! -f "$dst/cod1reloaded.ini" ] && [ -s "$files/cod1reloaded.ini" ]; then
    cp -f "$files/cod1reloaded.ini" "$dst/cod1reloaded.ini"
  fi
  # Seed config_mp.cfg from the base game folder on first COD1Plus start so the
  # player keeps their binds/name.
  src_main=$(steam_subdir "$src" main)
  if [ ! -f "$main_dir/config_mp.cfg" ] && [ -f "$src_main/config_mp.cfg" ]; then
    cp -f "$src_main/config_mp.cfg" "$main_dir/config_mp.cfg"
  fi

  c1p_dir=$dst
  return 0
}
