# Siliconium: Modern Warfare 2 Enhanced (github.com/stxlvn/mw2_enhanced)
# for Steam's Modern Warfare 2 (2009) Campaign - standalone or combined with
# IW-Pad. Sourced by tools/steam-mods.sh, or invoked directly as:
#   bash kit/tools/mw2enhanced.sh update [auto|x64|x86|all]
#
# Sets:
#   m2e_ver    installed/updated MW2 Enhanced version string (e.g. v1.8.6)
#   m2e_error  error message on failure
#
# Auto-updates from stxlvn/mw2_enhanced's official GitHub releases with SHA-256
# verification (including GitHub web fallback when api.github.com is rate-limited)
# and offline fallback to the last verified cached copy. Installs winmm.dll and
# mw2coop/ into the game folder only while the game runs, keeps settings, saves
# and logs in Siliconium's folder between sessions, and removes its files cleanly
# on exit so Steam's files stay untouched.

sil_m2e_pe_arch() {   # <exe>: prints x64 or x86
  local f=$1 o magic
  [ -f "$f" ] && [ "$(head -c 2 "$f" 2>/dev/null)" = MZ ] || { echo x64; return 0; }
  o=$(od -An -t u4 -j 60 -N 4 "$f" 2>/dev/null | tr -d ' \n')
  [ -n "$o" ] || { echo x64; return 0; }
  magic=$(od -An -t u2 -j $((o + 24)) -N 2 "$f" 2>/dev/null | tr -d ' \n')
  if [ "$magic" = 267 ]; then echo x86; else echo x64; fi
}

sil_m2e_pe_ok() {   # <dll file> [expected_arch: x64|x86]
  local f=$1 want_arch=${2:-} sz o magic opt_magic n s i end max=0
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  sz=$(stat -f %z "$f" 2>/dev/null) || return 1
  [ "${sz:-0}" -ge 204800 ] || return 1
  [ "$(head -c 2 "$f" 2>/dev/null)" = MZ ] || return 1
  o=$(od -An -t u4 -j 60 -N 4 "$f" 2>/dev/null | tr -d ' \n')
  [ -n "$o" ] && [ "$o" -lt "$sz" ] || return 1
  magic=$(dd if="$f" bs=1 skip="$o" count=4 2>/dev/null | od -An -t x1 | tr -d ' \n')
  [ "$magic" = 50450000 ] || return 1
  if [ -n "$want_arch" ]; then
    opt_magic=$(od -An -t u2 -j $((o + 24)) -N 2 "$f" 2>/dev/null | tr -d ' \n')
    case "$want_arch:$opt_magic" in
      x86:267|x64:523) ;;
      *) return 1 ;;
    esac
  fi
  n=$(od -An -t u2 -j $((o + 6)) -N 2 "$f" 2>/dev/null | tr -d ' \n')
  s=$((o + 24 + $(od -An -t u2 -j $((o + 20)) -N 2 "$f" 2>/dev/null | tr -d ' \n')))
  for (( i = 0; i < ${n:-0}; i++ )); do
    end=$(( $(od -An -t u4 -j $((s + 40 * i + 20)) -N 4 "$f" 2>/dev/null | tr -d ' \n') + $(od -An -t u4 -j $((s + 40 * i + 16)) -N 4 "$f" 2>/dev/null | tr -d ' \n') ))
    [ "$end" -gt "$max" ] && max=$end
  done
  [ "$max" -gt 0 ] && [ "$sz" -ge "$max" ]
}

sil_m2e_cached_ok() {   # <files dir> [expected_arch]
  sil_m2e_pe_ok "$1/winmm.dll" "${2:-}" && [ -d "$1/mw2coop" ] && [ -f "$1/mw2coop/scripts/maps/_mw2coop.gsc" ]
}

sil_m2e_lock_acquire() {   # <store dir>
  local lock="$1/.update.lock" tries=0 pid=
  mkdir -p "$1" 2>/dev/null || return 1
  while ! mkdir "$lock" 2>/dev/null; do
    pid=$(cat "$lock/pid" 2>/dev/null || true)
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
      if ! kill -0 "$pid" 2>/dev/null; then
        rm -rf "$lock" 2>/dev/null || true
        continue
      fi
    elif [ "$tries" -ge 4 ]; then
      # Lock directory without a live PID file after grace period: reclaim stale lock.
      rm -rf "$lock" 2>/dev/null || true
      continue
    fi
    tries=$((tries + 1))
    if [ "$tries" -ge 60 ]; then
      return 1
    fi
    sleep 0.5
  done
  printf '%s\n' "$$" > "$lock/pid" 2>/dev/null || true
  return 0
}

sil_m2e_lock_release() {   # <store dir>
  local lock="$1/.update.lock" pid=
  pid=$(cat "$lock/pid" 2>/dev/null || true)
  if [ -z "$pid" ] || [ "$pid" = "$$" ]; then
    rm -rf "$lock" 2>/dev/null || true
  fi
}

sil_m2e_fetch_locked() {   # <arch: x64|x86>
  local arch=${1:-x64}
  local store="$home/mods/mw2enhanced"
  local files="$store/files/$arch"
  local ver_file="$store/version-$arch.txt"
  local cached_ver= remote_ver= dl_url= want_sha= json= norm= page= asset= need_dl=0 tmp= got= stage= old=
  # Verified pinned fallback if GitHub is unreachable/rate-limited on first download
  local pin_ver="v1.8.6" pin_url pin_sha
  if [ "$arch" = x86 ]; then
    pin_url="https://github.com/stxlvn/mw2_enhanced/releases/download/v1.8.6/mw2coop-v1.8.6-x86.zip"
    pin_sha="3df0f552f3f35631e2b00fdfcaff2e2ac20887ae2666159c3c5ea70ab5bc5cd4"
  else
    pin_url="https://github.com/stxlvn/mw2_enhanced/releases/download/v1.8.6/mw2coop-v1.8.6.zip"
    pin_sha="620235e06fe796a3eef57d385e18211f15ff1ab75012c4c1f7386b54c9d907b4"
  fi

  mkdir -p "$store/files" || { m2e_error="Could not create $store/files."; return 1; }
  [ -f "$ver_file" ] && cached_ver=$(tr -d '\r\n' < "$ver_file" 2>/dev/null || true)

  # Check latest GitHub release (short timeout so offline launches stay instant).
  json=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 12 \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest" 2>/dev/null || true)
  if [ -n "$json" ]; then
    norm=$(printf '%s\n' "$json" | tr ',{}' '\n\n\n' | sed 's/^[[:space:]]*//; s/^\("[a-z_]*"\)[[:space:]]*:[[:space:]]*/\1:/')
    remote_ver=$(printf '%s\n' "$norm" | sed -nE 's/^"tag_name":"(v[0-9]+\.[0-9]+[A-Za-z0-9._-]*)".*/\1/p' | awk 'NR==1 { print }')
    if [ -n "$remote_ver" ]; then
      if [ "$remote_ver" = "$cached_ver" ] && sil_m2e_cached_ok "$files" "$arch"; then
        m2e_ver=$cached_ver
        return 0
      fi
      if [ "$arch" = x86 ]; then
        asset="mw2coop-${remote_ver}-x86.zip"
      else
        asset="mw2coop-${remote_ver}.zip"
      fi
      want_sha=$(printf '%s\n' "$norm" | awk -v target="\"name\":\"$asset\"" '
        $0 == target { found=1; next }
        found && /^"name":/ { found=0 }
        found && /^"digest":"sha256:[0-9a-fA-F]{64}"/ {
          s = $0
          sub(/^"digest":"sha256:/, "", s)
          sub(/".*/, "", s)
          print tolower(s)
          found=0
        }
      ' | awk 'NR==1 { print }')
      dl_url="https://github.com/stxlvn/mw2_enhanced/releases/download/${remote_ver}/${asset}"
      # If GitHub digest was absent, fetch the companion .sha256 asset from the same release.
      if [ -z "$want_sha" ]; then
        want_sha=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 10 \
          "${dl_url}.sha256" 2>/dev/null | awk '{print tolower($1); exit}')
        [[ "$want_sha" =~ ^[0-9a-f]{64}$ ]] || want_sha=
      fi
    fi
  else
    # Fallback when api.github.com is rate-limited (60 req/hr per shared IP):
    # GitHub's release web page exposes the latest tag and verified SHA-256 digests.
    page=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 12 \
      "https://github.com/stxlvn/mw2_enhanced/releases/latest" 2>/dev/null || true)
    if [ -n "$page" ]; then
      remote_ver=$(printf '%s\n' "$page" | tr '"' '\n' | sed -nE 's|.*/releases/expanded_assets/(v[0-9]+\.[0-9]+[A-Za-z0-9._-]*)$|\1|p' | awk 'NR==1 { print }')
      if [ -n "$remote_ver" ]; then
        if [ "$remote_ver" = "$cached_ver" ] && sil_m2e_cached_ok "$files" "$arch"; then
          m2e_ver=$cached_ver
          return 0
        fi
        if [ "$arch" = x86 ]; then
          asset="mw2coop-${remote_ver}-x86.zip"
        else
          asset="mw2coop-${remote_ver}.zip"
        fi
        dl_url="https://github.com/stxlvn/mw2_enhanced/releases/download/${remote_ver}/${asset}"
        page=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 12 \
          "https://github.com/stxlvn/mw2_enhanced/releases/expanded_assets/${remote_ver}" 2>/dev/null || true)
        if [ -n "$page" ]; then
          want_sha=$(printf '%s\n' "$page" | tr '"<>' '\n\n\n' | awk -v path="/releases/download/${remote_ver}/${asset}" '
            /\/releases\/download\// { on = (length($0) >= length(path) && substr($0, length($0) - length(path) + 1) == path) }
            on && match($0, /sha256:[0-9a-fA-F]{64}/) {
              print tolower(substr($0, RSTART + 7, 64))
              on = 0
            }
          ' | awk 'NR==1 { print }')
        fi
      fi
    fi
  fi

  # Require a verified SHA-256 and official repo URL.
  if [ -n "$remote_ver" ]; then
    case "$dl_url" in
      https://github.com/stxlvn/mw2_enhanced/releases/download/*) ;;
      *) dl_url= want_sha= remote_ver= ;;
    esac
    [[ "$want_sha" =~ ^[0-9a-f]{64}$ ]] || { dl_url= want_sha= remote_ver=; }
  fi

  if ! sil_m2e_cached_ok "$files" "$arch"; then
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
    if [ "${SIL_M2E_QUIET:-0}" != 1 ]; then
      if [ -n "$cached_ver" ] && [ "$cached_ver" != "$remote_ver" ]; then
        printf '==> %s\n' "Updating MW2 Enhanced ($cached_ver -> $remote_ver)…"
      else
        printf '==> %s\n' "Downloading MW2 Enhanced ($remote_ver)…"
      fi
    fi
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-mw2e.XXXXXX") || { m2e_error="Could not make a temporary folder."; return 1; }
    local dl_ok=1
    if [ "${SIL_M2E_QUIET:-0}" != 1 ] && [ -f "$kit/tools/dl-progress.sh" ]; then
      . "$kit/tools/dl-progress.sh"
      sil_curl_progress "Downloading MW2 Enhanced ($remote_ver)" 0 "$tmp/mw2e.zip" -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --retry 2 "$dl_url" || dl_ok=0
    else
      curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --retry 2 -o "$tmp/mw2e.zip" "$dl_url" || dl_ok=0
    fi
    if [ "$dl_ok" = 1 ]; then
      got=$(shasum -a 256 "$tmp/mw2e.zip" 2>/dev/null | cut -d' ' -f1)
      if [ "$got" = "$want_sha" ] && mkdir "$tmp/x" && /usr/bin/bsdtar -xf "$tmp/mw2e.zip" -C "$tmp/x" &&
         sil_m2e_cached_ok "$tmp/x" "$arch"; then
        stage="$store/files/.stage-$arch.$$"
        old="$store/files/.old-$arch.$$"
        rm -rf "$stage" "$old"
        if mkdir -p "$stage" && cp -p "$tmp/x/winmm.dll" "$stage/winmm.dll" && cp -Rp "$tmp/x/mw2coop" "$stage/mw2coop"; then
          [ -e "$files" ] && mv "$files" "$old"
          if mv "$stage" "$files"; then
            rm -rf "$old"
            printf '%s\n' "$remote_ver" > "$ver_file.tmp.$$" && mv -f "$ver_file.tmp.$$" "$ver_file"
            cached_ver=$remote_ver
            rm -rf "$tmp"
          else
            [ -e "$old" ] && [ ! -e "$files" ] && mv "$old" "$files" 2>/dev/null || true
            rm -rf "$stage" "$tmp"
            m2e_error="Could not store MW2 Enhanced in $files."
            return 1
          fi
        else
          rm -rf "$stage" "$tmp"
          m2e_error="Could not store MW2 Enhanced in $files."
          return 1
        fi
      else
        rm -rf "$tmp"
        if sil_m2e_cached_ok "$files" "$arch"; then
          : # Keep playing on the verified cached copy
        else
          m2e_error="MW2 Enhanced's download failed verification: choose None for now."
          return 1
        fi
      fi
    else
      rm -rf "$tmp"
      if sil_m2e_cached_ok "$files" "$arch"; then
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

sil_m2e_fetch() {   # <arch: x64|x86>
  local arch=${1:-x64} store="$home/mods/mw2enhanced" rc=0
  if ! sil_m2e_lock_acquire "$store"; then
    if sil_m2e_cached_ok "$store/files/$arch" "$arch"; then
      m2e_ver=$(tr -d '\r\n' < "$store/version-$arch.txt" 2>/dev/null || echo v1.8.6)
      return 0
    fi
    m2e_error="Another MW2 Enhanced update is still running. Wait a moment and try again."
    return 1
  fi
  sil_m2e_fetch_locked "$arch" || rc=$?
  sil_m2e_lock_release "$store"
  return "$rc"
}

# Set or append key=value inside [section] of an INI file (preserving all other keys/comments).
sil_m2e_ini_set() {   # <ini_file> <section> <key> <value>
  local file=$1 sec=$2 key=$3 val=$4 tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/siliconium-ini.XXXXXX") || return 1
  if [ -f "$file" ]; then
    awk -v sec="$sec" -v key="$key" -v val="$val" '
      BEGIN { in_sec = 0; seen_sec = 0; wrote = 0; lkey = tolower(key) }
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
          if (tolower(line) ~ "^[[:space:]]*" lkey "[[:space:]]*=") {
            if (!wrote) { print key "=" val; wrote = 1 }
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

sil_m2e_state_items="settings.ini settings.ini.bak player.ini safearea.ini sndeq.txt commands.txt progress reports shots looks voicefix fsr3 dlss"

sil_mw2enhanced_prepare() {   # <game folder> <with_iwpad: 0|1> [append]
  local dir=$1 with_iwpad=${2:-0} mode=${3:-new}
  local arch store="$home/mods/mw2enhanced" files state="$home/mods/mw2enhanced/state"
  local item ini dll_sha= managed_sha= cur_sha=
  m2e_error= m2e_ver=
  arch=$(sil_m2e_pe_arch "$dir/$s_exe")
  files="$store/files/$arch"

  sil_m2e_fetch "$arch" || return 1

  if [ -d "$dir/mw2coop" ] && [ ! -L "$dir/mw2coop" ] && [ -f "$dir/mw2coop/.siliconium-managed" ] && [ ! -L "$dir/mw2coop/.siliconium-managed" ]; then
    managed_sha=$(tr -d '\r\n' < "$dir/mw2coop/.siliconium-managed" 2>/dev/null || true)
    [[ "$managed_sha" =~ ^[0-9a-f]{64}$ ]] || managed_sha=
  fi

  # Leave any user-installed winmm.dll / mw2coop (or symlinks) untouched.
  if [ -L "$dir/winmm.dll" ]; then
    m2e_error="The game's folder already has a winmm.dll that is not MW2 Enhanced's: Siliconium leaves your files alone (choose None)."
    return 1
  fi
  if [ -e "$dir/winmm.dll" ] && ! cmp -s "$files/winmm.dll" "$dir/winmm.dll"; then
    cur_sha=$(shasum -a 256 "$dir/winmm.dll" 2>/dev/null | cut -d' ' -f1)
    if [ -z "$managed_sha" ] || [ "$cur_sha" != "$managed_sha" ]; then
      m2e_error="The game's folder already has a winmm.dll that is not MW2 Enhanced's: Siliconium leaves your files alone (choose None)."
      return 1
    fi
  fi
  if [ -L "$dir/mw2coop" ] || { [ -e "$dir/mw2coop" ] && [ ! -f "$dir/mw2coop/.siliconium-managed" ]; }; then
    m2e_error="The game's folder already has a mw2coop folder that was not placed by Siliconium: move it out or choose None."
    return 1
  fi

  dll_sha=$(shasum -a 256 "$files/winmm.dll" 2>/dev/null | cut -d' ' -f1)
  mkdir -p "$(dirname "$m_record")" "$state"
  if [ "$mode" != append ]; then
    printf 'mod %s\n' "$m_mod" > "$m_record"
  fi
  printf 'e_arch %s\n' "$arch" >> "$m_record"
  [ -n "$dll_sha" ] && printf 'e_sha %s\n' "$dll_sha" >> "$m_record"

  # If a Siliconium-managed mw2coop folder was left behind without a record file,
  # rescue its persistent user state before replacing the folder.
  if [ -d "$dir/mw2coop" ] && [ -f "$dir/mw2coop/.siliconium-managed" ]; then
    for item in $sil_m2e_state_items; do
      if [ -e "$dir/mw2coop/$item" ]; then
        rm -rf "$state/$item"
        mv "$dir/mw2coop/$item" "$state/$item" 2>/dev/null || true
      fi
    done
  fi

  # Stage winmm.dll and mw2coop/ cleanly.
  if [ ! -e "$dir/winmm.dll" ] || ! cmp -s "$files/winmm.dll" "$dir/winmm.dll"; then
    cp -pf "$files/winmm.dll" "$dir/winmm.dll" || { m2e_error="Could not copy winmm.dll into the game's folder."; return 1; }
  fi
  printf 'e_dll winmm.dll\n' >> "$m_record"

  rm -rf "$dir/mw2coop"
  cp -Rp "$files/mw2coop" "$dir/mw2coop" || {
    rm -f "$dir/winmm.dll"
    m2e_error="Could not copy mw2coop into the game's folder."
    return 1
  }
  printf '%s\n' "$dll_sha" > "$dir/mw2coop/.siliconium-managed"
  printf 'e_dir mw2coop\n' >> "$m_record"

  # Restore persistent user state (settings, player id, co-op saves, EQ state, optional add-ons).
  for item in $sil_m2e_state_items; do
    if [ -e "$state/$item" ]; then
      rm -rf "$dir/mw2coop/$item"
      mv "$state/$item" "$dir/mw2coop/$item"
    fi
  done

  ini="$dir/mw2coop/settings.ini"
  # Enforce macOS/Wine-safe settings:
  # - [update] check=0: Siliconium keeps MW2 Enhanced up to date automatically on startup and before launch.
  # - [input] sdlpads=0: Wine's winebus already exposes Xbox, PlayStation, Switch and
  #   8BitDo controllers via XInput with Siliconium's rumble fix, avoiding duplicate HID polling.
  # - [log] crashdump=0: mw2_enhanced's src/crash.c defines dump_exception_t without #pragma pack(4),
  #   causing Wine's 64-bit dbghelp.dll!dump_exception_info (+0x188b7) to dereference ExceptionPointers<<32
  #   and hard-crash the process even on benign first-chance VEH exceptions after the intro movie.
  #   Crash RVAs and stacks still log to mw2coop.log (archived to logs/mw2-enhanced.log).
  if [ ! -f "$ini" ]; then
    printf '[update]\ncheck=0\n\n[input]\nsdlpads=0\n\n[log]\ncrashdump=0\n' > "$ini"
  else
    sil_m2e_ini_set "$ini" update check 0 || true
    sil_m2e_ini_set "$ini" input sdlpads 0 || true
    sil_m2e_ini_set "$ini" log crashdump 0 || true
  fi

  # When combined with IW-Pad: disable BOTH mw2_enhanced's solo/co-op gamepad reader
  # ([native] solopad=0, added in v1.8.x) and its R_TextWidth hook ([native] padwidth=0)
  # so IW-Pad handles analog sticks, aim assist, rumble, menus and Xbox/PlayStation glyphs
  # without double input or hook/rumble/glyph collisions.
  # When launching MW2 Enhanced standalone, restore both to 1 if Siliconium had disabled them.
  if [ "$with_iwpad" = 1 ]; then
    sil_m2e_ini_set "$ini" native padwidth 0 || true
    sil_m2e_ini_set "$ini" native solopad 0 || true
    : > "$state/.sil-iwpad-auto"
    rm -f "$state/.sil-padwidth-auto"
  elif [ -f "$state/.sil-iwpad-auto" ] || [ -f "$state/.sil-padwidth-auto" ]; then
    sil_m2e_ini_set "$ini" native padwidth 1 || true
    sil_m2e_ini_set "$ini" native solopad 1 || true
    rm -f "$state/.sil-iwpad-auto" "$state/.sil-padwidth-auto"
  fi

  return 0
}

sil_mw2enhanced_remove() {   # <game folder> <arch> [recorded_sha]
  local dir=$1 arch=${2:-x64} rec_sha=${3:-}
  local store="$home/mods/mw2enhanced"
  local files="$store/files/$arch"
  local state="$store/state"
  local item managed_sha= cur_sha=

  if [ -d "$dir/mw2coop" ] && [ ! -L "$dir/mw2coop" ] && [ -f "$dir/mw2coop/.siliconium-managed" ]; then
    managed_sha=$(tr -d '\r\n' < "$dir/mw2coop/.siliconium-managed" 2>/dev/null || true)
    [[ "$managed_sha" =~ ^[0-9a-f]{64}$ ]] || managed_sha=
    # Archive the latest mw2coop.log into Siliconium's logs folder.
    if [ -s "$dir/mw2coop/mw2coop.log" ]; then
      mkdir -p "$home/logs" 2>/dev/null || true
      cp -f "$dir/mw2coop/mw2coop.log" "$home/logs/mw2-enhanced.log" 2>/dev/null || true
    fi
    # Keep persistent state (settings, saves, player id, EQ state, reports, optional add-ons) in Siliconium.
    mkdir -p "$state" 2>/dev/null || true
    for item in $sil_m2e_state_items; do
      if [ -e "$dir/mw2coop/$item" ]; then
        rm -rf "$state/$item"
        mv "$dir/mw2coop/$item" "$state/$item" 2>/dev/null || true
      fi
    done
    rm -rf "$dir/mw2coop"
  fi
  if [ -f "$dir/winmm.dll" ] && [ ! -L "$dir/winmm.dll" ]; then
    if [ -f "$files/winmm.dll" ] && cmp -s "$files/winmm.dll" "$dir/winmm.dll"; then
      rm -f "$dir/winmm.dll"
    elif [ -n "$rec_sha" ] || [ -n "$managed_sha" ]; then
      cur_sha=$(shasum -a 256 "$dir/winmm.dll" 2>/dev/null | cut -d' ' -f1)
      if [ -n "$cur_sha" ] && { [ "$cur_sha" = "$rec_sha" ] || [ "$cur_sha" = "$managed_sha" ]; }; then
        rm -f "$dir/winmm.dll"
      fi
    elif [ ! -f "$files/winmm.dll" ]; then
      rm -f "$dir/winmm.dll"
    fi
  fi
  return 0
}

# Standalone CLI mode: auto-update MW2 Enhanced when Siliconium opens.
sil_mw2enhanced_cli_update() {   # [auto|x64|x86|all]
  local mode=${1:-auto}
  local store="$home/mods/mw2enhanced"
  local steam_mod= own_mod= own_dir= steam_dir= steam_state= arch= line= key= val=
  local want_x64=0 want_x86=0 rc=0

  case "$mode" in
    x64) want_x64=1 ;;
    x86) want_x86=1 ;;
    all) want_x64=1; want_x86=1 ;;
    auto)
      if [ -f "$home/settings.conf" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
          line=${line%$'\r'}
          case "$line" in
            STEAM_MOD_MW2=*) steam_mod=${line#*=} ;;
            OWN_MOD_MW2=*)   own_mod=${line#*=} ;;
            OWN_MW2_DIR=*)   own_dir=${line#*=} ;;
          esac
        done < "$home/settings.conf"
      fi
      [ -f "$store/files/x64/winmm.dll" ] && want_x64=1
      [ -f "$store/files/x86/winmm.dll" ] && want_x86=1
      if [ -d "$home/prefix-steam" ] && [ -f "$kit/steam.sh" ]; then
        steam_dir=$(/bin/bash "$kit/steam.sh" gamedir 10180 2>/dev/null || true)
        if [ -n "$steam_dir" ] && [ -f "$steam_dir/iw4sp.exe" ]; then
          arch=$(sil_m2e_pe_arch "$steam_dir/iw4sp.exe")
          if [ "$arch" = x86 ]; then want_x86=1; else want_x64=1; fi
        else
          steam_state=$(/bin/bash "$kit/steam.sh" state 10180 2>/dev/null || true)
          if [ "$steam_state" = installed ] || [ "$steam_state" = downloading ]; then
            want_x64=1
          fi
        fi
      fi
      if [ -n "$own_dir" ] && [ -d "$own_dir" ]; then
        if [ -f "$own_dir/iw4x-sp.exe" ]; then
          arch=$(sil_m2e_pe_arch "$own_dir/iw4x-sp.exe")
          if [ "$arch" = x86 ]; then want_x86=1; else want_x64=1; fi
        elif [ -f "$own_dir/iw4sp.exe" ]; then
          arch=$(sil_m2e_pe_arch "$own_dir/iw4sp.exe")
          if [ "$arch" = x86 ]; then want_x86=1; else want_x64=1; fi
        fi
      fi
      if [ "$steam_mod" = mw2enhanced ] || [ "$steam_mod" = mw2enhanced_iwpad ] ||
         [ "$own_mod" = mw2enhanced ] || [ "$own_mod" = mw2enhanced_iwpad ] ||
         [ "${SIL_M2E_FORCE:-0}" = 1 ]; then
        if [ "$want_x64" = 0 ] && [ "$want_x86" = 0 ]; then
          want_x64=1
        fi
      fi
      ;;
    *)
      printf 'usage: mw2enhanced.sh update [auto|x64|x86|all]\n' >&2
      return 2
      ;;
  esac

  [ "$want_x64" = 1 ] || [ "$want_x86" = 1 ] || return 0

  SIL_M2E_QUIET=1
  if [ "$want_x64" = 1 ]; then
    m2e_ver= m2e_error=
    if sil_m2e_fetch x64; then
      printf 'arch=x64 version=%s\n' "$m2e_ver"
    else
      printf 'arch=x64 error=%s\n' "${m2e_error:-update failed}" >&2
      rc=1
    fi
  fi
  if [ "$want_x86" = 1 ]; then
    m2e_ver= m2e_error=
    if sil_m2e_fetch x86; then
      printf 'arch=x86 version=%s\n' "$m2e_ver"
    else
      printf 'arch=x86 error=%s\n' "${m2e_error:-update failed}" >&2
      rc=1
    fi
  fi
  return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  kit=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
  case "${1:-}" in
    update) sil_mw2enhanced_cli_update "${2:-auto}" ;;
    *) printf 'usage: mw2enhanced.sh update [auto|x64|x86|all]\n' >&2; exit 2 ;;
  esac
fi
