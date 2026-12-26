# Siliconium: Modern Warfare 2 Enhanced (github.com/stxlvn/mw2_enhanced)
# for Steam's Modern Warfare 2 (2009) Campaign — standalone or combined with
# IW-Pad. Sourced by tools/steam-mods.sh.
#
# Sets:
#   m2e_ver    installed/updated MW2 Enhanced version string (e.g. v1.7.5)
#   m2e_error  error message on failure
#
# Auto-updates from stxlvn/mw2_enhanced's official GitHub releases with SHA-256
# verification and offline fallback to the last verified cached copy. Installs
# winmm.dll and mw2coop/ into the game folder only while the game runs, keeps
# settings, saves and logs in Siliconium's folder between sessions, and removes
# its files cleanly on exit so Steam's files stay untouched.

sil_m2e_pe_arch() {   # <exe>: prints x64 or x86
  local f=$1 o magic
  [ -f "$f" ] && [ "$(head -c 2 "$f" 2>/dev/null)" = MZ ] || { echo x64; return 0; }
  o=$(od -An -t u4 -j 60 -N 4 "$f" 2>/dev/null | tr -d ' \n')
  [ -n "$o" ] || { echo x64; return 0; }
  magic=$(od -An -t u2 -j $((o + 24)) -N 2 "$f" 2>/dev/null | tr -d ' \n')
  if [ "$magic" = 267 ]; then echo x86; else echo x64; fi
}

sil_m2e_pe_ok() {   # <dll file>: valid PE binary, whole, >= 200 KB
  local f=$1 sz o magic n s i end max=0
  [ -f "$f" ] || return 1
  sz=$(stat -f %z "$f" 2>/dev/null) || return 1
  [ "${sz:-0}" -ge 204800 ] || return 1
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

sil_m2e_cached_ok() {   # <files dir>
  sil_m2e_pe_ok "$1/winmm.dll" && [ -d "$1/mw2coop" ] && [ -f "$1/mw2coop/scripts/maps/_mw2coop.gsc" ]
}

sil_m2e_fetch() {   # <arch: x64|x86>
  local arch=${1:-x64}
  local store="$home/mods/mw2enhanced"
  local files="$store/files/$arch"
  local ver_file="$store/version-$arch.txt"
  local cached_ver= remote_ver= dl_url= want_sha= json= asset= need_dl=0 tmp= got=
  # Verified pinned fallback if GitHub API is unreachable/rate-limited on first download
  local pin_ver="v1.7.5" pin_url pin_sha
  if [ "$arch" = x86 ]; then
    pin_url="https://github.com/stxlvn/mw2_enhanced/releases/download/v1.7.5/mw2coop-v1.7.5-x86.zip"
    pin_sha="819ecf15f3b6104a9831b4503f1ea9cf441ab67bb2f7e6df92219772f3d7d446"
  else
    pin_url="https://github.com/stxlvn/mw2_enhanced/releases/download/v1.7.5/mw2coop-v1.7.5.zip"
    pin_sha="baf18b96ec0e15951be9500fdfa96bd40b37033e9c1e26a59ee7a3f6d9dd62db"
  fi

  mkdir -p "$files" || { m2e_error="Could not create $files."; return 1; }
  [ -f "$ver_file" ] && cached_ver=$(tr -d '\r\n' < "$ver_file" 2>/dev/null || true)

  # Check latest GitHub release (short timeout so offline launches stay instant).
  json=$(curl -fsSL --connect-timeout 6 --max-time 12 \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest" 2>/dev/null || true)
  if [ -n "$json" ]; then
    remote_ver=$(printf '%s' "$json" | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"(v[0-9]+\.[0-9]+[^"]*)".*/\1/p' | head -1)
    if [ -n "$remote_ver" ]; then
      if [ "$arch" = x86 ]; then
        asset="mw2coop-${remote_ver}-x86.zip"
      else
        asset="mw2coop-${remote_ver}.zip"
      fi
      # Extract matching asset's digest and download URL from GitHub JSON.
      want_sha=$(printf '%s\n' "$json" | awk -v target="\"$asset\"" '
        index($0, "\"name\"") && index($0, target) { found=1; next }
        found && index($0, "\"digest\"") {
          if (match($0, /sha256:[0-9a-f]{64}/)) {
            print substr($0, RSTART + 7, 64)
            exit
          }
        }
        found && index($0, "\"browser_download_url\"") { found=0 }
      ')
      dl_url="https://github.com/stxlvn/mw2_enhanced/releases/download/${remote_ver}/${asset}"
      # If GitHub digest was absent, fetch the companion .sha256 asset from the same release.
      if [ -z "$want_sha" ]; then
        want_sha=$(curl -fsSL --connect-timeout 6 --max-time 10 "${dl_url}.sha256" 2>/dev/null | awk '{print tolower($1); exit}')
        [[ "$want_sha" =~ ^[0-9a-f]{64}$ ]] || want_sha=
      fi
      # Require a verified SHA-256 and official repo URL.
      case "$dl_url" in
        https://github.com/stxlvn/mw2_enhanced/releases/download/*) ;;
        *) dl_url= want_sha= remote_ver= ;;
      esac
      [ -n "$want_sha" ] || { dl_url= remote_ver=; }
    fi
  fi

  if ! sil_m2e_cached_ok "$files"; then
    need_dl=1
  elif [ -n "$remote_ver" ] && [ "$remote_ver" != "$cached_ver" ]; then
    need_dl=1
  fi

  if [ "$need_dl" = 1 ]; then
    if [ -z "$dl_url" ] || [ -z "$want_sha" ]; then
      remote_ver=$pin_ver
      dl_url=$pin_url
      want_sha=$pin_sha
    fi
    if [ -n "$cached_ver" ] && [ "$cached_ver" != "$remote_ver" ]; then
      printf '==> %s\n' "Updating MW2 Enhanced ($cached_ver -> $remote_ver)…"
    else
      printf '==> %s\n' "Downloading MW2 Enhanced ($remote_ver)…"
    fi
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-mw2e.XXXXXX") || { m2e_error="Could not make a temporary folder."; return 1; }
    local dl_ok=1
    if [ -f "$kit/tools/dl-progress.sh" ]; then
      . "$kit/tools/dl-progress.sh"
      sil_curl_progress "Downloading MW2 Enhanced ($remote_ver)" 0 "$tmp/mw2e.zip" -fsSL --connect-timeout 10 --max-time 120 --retry 2 "$dl_url" || dl_ok=0
    else
      curl -fsSL --connect-timeout 10 --max-time 120 --retry 2 -o "$tmp/mw2e.zip" "$dl_url" || dl_ok=0
    fi
    if [ "$dl_ok" = 1 ]; then
      got=$(shasum -a 256 "$tmp/mw2e.zip" 2>/dev/null | cut -d' ' -f1)
      if [ "$got" = "$want_sha" ] && mkdir "$tmp/x" && /usr/bin/bsdtar -xf "$tmp/mw2e.zip" -C "$tmp/x" &&
         sil_m2e_cached_ok "$tmp/x"; then
        rm -rf "$files/winmm.dll" "$files/mw2coop"
        cp -p "$tmp/x/winmm.dll" "$files/winmm.dll" && cp -Rp "$tmp/x/mw2coop" "$files/mw2coop" || {
          rm -rf "$tmp"
          m2e_error="Could not store MW2 Enhanced in $files."
          return 1
        }
        printf '%s\n' "$remote_ver" > "$ver_file"
        cached_ver=$remote_ver
        rm -rf "$tmp"
      else
        rm -rf "$tmp"
        if sil_m2e_cached_ok "$files"; then
          : # Keep playing on the verified cached copy
        else
          m2e_error="MW2 Enhanced's download failed verification: choose None for now."
          return 1
        fi
      fi
    else
      rm -rf "$tmp"
      if sil_m2e_cached_ok "$files"; then
        : # Offline fallback to cached copy
      else
        m2e_error="Could not download MW2 Enhanced from github.com/stxlvn/mw2_enhanced: check your internet connection and press Play again."
        return 1
      fi
    fi
  fi

  m2e_ver="${cached_ver:-$pin_ver}"
  return 0
}

# Set or append key=value inside [section] of an INI file (preserving all other keys/comments).
sil_m2e_ini_set() {   # <ini_file> <section> <key> <value>
  local file=$1 sec=$2 key=$3 val=$4 tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/siliconium-ini.XXXXXX") || return 1
  if [ -f "$file" ]; then
    awk -v sec="$sec" -v key="$key" -v val="$val" '
      BEGIN { in_sec = 0; seen_sec = 0; wrote = 0 }
      /^[[:space:]]*\[[^]]+\][[:space:]]*\r?$/ {
        if (in_sec && !wrote) { print key "=" val; wrote = 1 }
        line = $0; sub(/\r$/, "", line)
        gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", line)
        in_sec = (tolower(line) == tolower(sec))
        if (in_sec) seen_sec = 1
        print
        next
      }
      {
        if (in_sec) {
          line = $0; sub(/\r$/, "", line)
          if (line ~ "^[[:space:]]*" key "[[:space:]]*=") {
            print key "=" val
            wrote = 1
            next
          }
        }
        print
      }
      END {
        if (in_sec && !wrote) { print key "=" val; wrote = 1 }
        if (!seen_sec) {
          if (NR > 0) print ""
          print "[" sec "]"
          print key "=" val
        }
      }
    ' "$file" > "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  else
    printf '[%s]\n%s=%s\n' "$sec" "$key" "$val" > "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  fi
}

sil_mw2enhanced_prepare() {   # <game folder> <with_iwpad: 0|1> [append]
  local dir=$1 with_iwpad=${2:-0} mode=${3:-new}
  local arch store="$home/mods/mw2enhanced" files state="$home/mods/mw2enhanced/state"
  local item ini
  m2e_error= m2e_ver=
  arch=$(sil_m2e_pe_arch "$dir/$s_exe")
  files="$store/files/$arch"

  sil_m2e_fetch "$arch" || return 1

  # Leave any user-installed winmm.dll / mw2coop untouched.
  if [ -e "$dir/winmm.dll" ] && ! cmp -s "$files/winmm.dll" "$dir/winmm.dll"; then
    m2e_error="The game's folder already has a winmm.dll that is not MW2 Enhanced's: Siliconium leaves your files alone (choose None)."
    return 1
  fi
  if [ -e "$dir/mw2coop" ] && [ ! -f "$dir/mw2coop/.siliconium-managed" ]; then
    m2e_error="The game's folder already has a mw2coop folder that was not placed by Siliconium: move it out or choose None."
    return 1
  fi

  mkdir -p "$(dirname "$m_record")" "$state"
  if [ "$mode" != append ]; then
    printf 'mod %s\n' "$m_mod" > "$m_record"
  fi
  printf 'e_arch %s\n' "$arch" >> "$m_record"

  # Stage winmm.dll and mw2coop/ cleanly.
  if [ ! -e "$dir/winmm.dll" ]; then
    cp -p "$files/winmm.dll" "$dir/winmm.dll" || { m2e_error="Could not copy winmm.dll into the game's folder."; return 1; }
  fi
  printf 'e_dll winmm.dll\n' >> "$m_record"

  rm -rf "$dir/mw2coop"
  cp -Rp "$files/mw2coop" "$dir/mw2coop" || {
    rm -f "$dir/winmm.dll"
    m2e_error="Could not copy mw2coop into the game's folder."
    return 1
  }
  : > "$dir/mw2coop/.siliconium-managed"
  printf 'e_dir mw2coop\n' >> "$m_record"

  # Restore persistent user state (settings, player id, co-op saves, upscaler DLLs).
  for item in settings.ini settings.ini.bak player.ini safearea.ini progress reports fsr3 dlss; do
    if [ -e "$state/$item" ]; then
      rm -rf "$dir/mw2coop/$item"
      mv "$state/$item" "$dir/mw2coop/$item"
    fi
  done

  ini="$dir/mw2coop/settings.ini"
  # Seed macOS/Wine-friendly defaults on first launch:
  # - [update] check=0: Siliconium keeps MW2 Enhanced up to date cleanly before launch.
  # - [input] sdlpads=0: Wine's winebus already exposes Xbox, PlayStation, Switch and
  #   8BitDo controllers via XInput with Siliconium's rumble fix, avoiding duplicate HID polling.
  if [ ! -f "$ini" ]; then
    printf '[update]\ncheck=0\n\n[input]\nsdlpads=0\n' > "$ini"
  else
    sil_m2e_ini_set "$ini" update check 0 || true
    sil_m2e_ini_set "$ini" input sdlpads 0 || true
  fi

  # When combined with IW-Pad: disable mw2_enhanced's R_TextWidth hook (0x9b30) via
  # [native] padwidth=0 so IW-Pad's button-glyph width hook succeeds cleanly in solo & co-op.
  # When launching MW2 Enhanced standalone, restore padwidth=1 if Siliconium had set it to 0.
  if [ "$with_iwpad" = 1 ]; then
    sil_m2e_ini_set "$ini" native padwidth 0 || true
    : > "$state/.sil-padwidth-auto"
  elif [ -f "$state/.sil-padwidth-auto" ]; then
    sil_m2e_ini_set "$ini" native padwidth 1 || true
    rm -f "$state/.sil-padwidth-auto"
  fi

  return 0
}

sil_mw2enhanced_remove() {   # <game folder> <arch>
  local dir=$1 arch=${2:-x64}
  local store="$home/mods/mw2enhanced"
  local files="$store/files/$arch"
  local state="$store/state"
  local item

  if [ -d "$dir/mw2coop" ] && [ -f "$dir/mw2coop/.siliconium-managed" ]; then
    # Archive the latest mw2coop.log into Siliconium's logs folder.
    if [ -s "$dir/mw2coop/mw2coop.log" ]; then
      mkdir -p "$home/logs" 2>/dev/null || true
      cp -f "$dir/mw2coop/mw2coop.log" "$home/logs/mw2-enhanced.log" 2>/dev/null || true
    fi
    # Keep persistent state (settings, saves, player id, reports, optional upscalers) in Siliconium.
    mkdir -p "$state" 2>/dev/null || true
    for item in settings.ini settings.ini.bak player.ini safearea.ini progress reports fsr3 dlss; do
      if [ -e "$dir/mw2coop/$item" ]; then
        rm -rf "$state/$item"
        mv "$dir/mw2coop/$item" "$state/$item" 2>/dev/null || true
      fi
    done
    rm -rf "$dir/mw2coop"
  fi
  if [ -f "$dir/winmm.dll" ]; then
    if [ ! -f "$files/winmm.dll" ] || cmp -s "$files/winmm.dll" "$dir/winmm.dll"; then
      rm -f "$dir/winmm.dll"
    fi
  fi
  return 0
}
