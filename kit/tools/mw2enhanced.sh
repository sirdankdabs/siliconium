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

sil_m2e_pe_ok() {   # <dll file> [expected_arch: x64|x86] [min_bytes]
  local f=$1 want_arch=${2:-} min_sz=${3:-204800} sz o magic opt_magic n s i end max=0
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  sz=$(stat -f %z "$f" 2>/dev/null) || return 1
  [ "${sz:-0}" -ge "$min_sz" ] || return 1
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

# Read key inside [section] of an INI file (case-insensitive, trims CR and whitespace).
sil_m2e_ini_get() {   # <ini_file> <section> <key>
  local file=$1 sec=$2 key=$3
  [ -f "$file" ] || return 0
  awk -v sec="$sec" -v key="$key" '
    BEGIN { in_sec = 0; lsec = tolower(sec); lkey = tolower(key) }
    /^[[:space:]]*\[[^]]+\][[:space:]]*\r?$/ {
      line = $0; sub(/\r$/, "", line)
      gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", line)
      in_sec = (tolower(line) == lsec)
      next
    }
    in_sec {
      line = $0; sub(/\r$/, "", line)
      if (line ~ /^[[:space:]]*[;#]/) next
      if (tolower(line) ~ "^[[:space:]]*" lkey "[[:space:]]*=") {
        sub(/^[^=]*=/, "", line)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
        val = line
      }
    }
    END { if (length(val)) print val }
  ' "$file" 2>/dev/null || true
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

sil_m2e_native_ntdll() {
  local os payload="$kit/payload/bo7/native-wine"
  os=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || true)
  os=${os%%.*}
  case "$os" in ''|*[!0-9]*) os=0 ;; esac
  if [ "$os" -ge 27 ]; then
    printf '%s\n' "$payload/x86_64-unix/ntdll.so"
  else
    printf '%s\n' "$payload/pre27/ntdll.so"
  fi
}

sil_m2e_has_gptk4_dx12() {
  local gptk="$home/cache/gptk4" ntdll
  { [ -f "$gptk/D3DMetal.framework/Versions/A/D3DMetal" ] || [ -f "$gptk/D3DMetal.framework/D3DMetal" ]; } &&
    [ -f "$gptk/external/libd3dshared.dylib" ] &&
    [ -f "$gptk/wine/x86_64-windows/d3d12.dll" ] || return 1
  ntdll=$(sil_m2e_native_ntdll)
  [ -s "$ntdll" ]
}

sil_m2e_has_gptk4_metalfx() {
  sil_m2e_has_gptk4_dx12 && [ -f "$home/cache/gptk4/wine/x86_64-windows/nvngx-on-metalfx.dll" ]
}

sil_m2e_dx12_requested() {
  [ "${STEAM_MW2_DX12:-0}" = 1 ] || [ "${MW2E_DX12:-0}" = 1 ]
}

# Fetch and SHA-256 verify stxlvn/mw2_enhanced's open-source DLSS bridge
# archive (mw2coop-dlss-<ver>.zip -> mw2coop_dlss.dll; zero NVIDIA binaries).
sil_m2e_fetch_dlss_locked() {   # <ver>
  local ver=${1:-v1.8.6}
  local store="$home/mods/mw2enhanced"
  local dest="$store/files/dlss/mw2coop_dlss.dll"
  local ver_file="$store/version-dlss.txt"
  local cached_ver= asset="mw2coop-dlss-${ver}.zip" dl_url= want_sha= json= norm= page= tmp= got= dll_src= dl_ok=1

  mkdir -p "$store/files/dlss" || return 1
  [ -f "$ver_file" ] && cached_ver=$(tr -d '\r\n' < "$ver_file" 2>/dev/null || true)
  if [ "$cached_ver" = "$ver" ] && sil_m2e_pe_ok "$dest" x64 32768; then
    return 0
  fi

  dl_url="https://github.com/stxlvn/mw2_enhanced/releases/download/${ver}/${asset}"
  if [ "$ver" = "v1.8.6" ]; then
    want_sha="25f99f84e5a27b3512ef041e852a7813438e5c2588b9ca6d7c513f6f6c11720e"
  else
    json=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 12 \
      -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/tags/${ver}" 2>/dev/null || true)
    if [ -n "$json" ]; then
      norm=$(printf '%s\n' "$json" | tr ',{}' '\n\n\n' | sed 's/^[[:space:]]*//; s/^\("[a-z_]*"\)[[:space:]]*:[[:space:]]*/\1:/')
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
    fi
    if [ -z "$want_sha" ]; then
      want_sha=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 10 \
        "${dl_url}.sha256" 2>/dev/null | awk '{print tolower($1); exit}')
      [[ "$want_sha" =~ ^[0-9a-f]{64}$ ]] || want_sha=
    fi
    if [ -z "$want_sha" ]; then
      page=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 6 --max-time 12 \
        "https://github.com/stxlvn/mw2_enhanced/releases/expanded_assets/${ver}" 2>/dev/null || true)
      if [ -n "$page" ]; then
        want_sha=$(printf '%s\n' "$page" | tr '"<>' '\n\n\n' | awk -v path="/releases/download/${ver}/${asset}" '
          /\/releases\/download\// { on = (length($0) >= length(path) && substr($0, length($0) - length(path) + 1) == path) }
          on && match($0, /sha256:[0-9a-fA-F]{64}/) {
            print tolower(substr($0, RSTART + 7, 64))
            on = 0
          }
        ' | awk 'NR==1 { print }')
      fi
    fi
  fi

  if ! [[ "$want_sha" =~ ^[0-9a-f]{64}$ ]]; then
    sil_m2e_pe_ok "$dest" x64 32768 && return 0
    return 1
  fi

  if [ "${SIL_M2E_QUIET:-0}" != 1 ]; then
    printf '==> %s\n' "Downloading MW2 Enhanced MetalFX/DLSS bridge ($ver)…"
  fi
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-mw2e-dlss.XXXXXX") || return 1
  if [ "${SIL_M2E_QUIET:-0}" != 1 ] && [ -f "$kit/tools/dl-progress.sh" ]; then
    . "$kit/tools/dl-progress.sh"
    sil_curl_progress "Downloading MW2 Enhanced DLSS bridge ($ver)" 0 "$tmp/dlss.zip" \
      -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 60 --retry 2 "$dl_url" || dl_ok=0
  else
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 60 --retry 2 -o "$tmp/dlss.zip" "$dl_url" || dl_ok=0
  fi
  if [ "$dl_ok" = 1 ]; then
    got=$(shasum -a 256 "$tmp/dlss.zip" 2>/dev/null | cut -d' ' -f1)
    if [ "$got" = "$want_sha" ] && mkdir "$tmp/x" && /usr/bin/bsdtar -xf "$tmp/dlss.zip" -C "$tmp/x"; then
      if [ -f "$tmp/x/mw2coop/dlss/mw2coop_dlss.dll" ]; then
        dll_src="$tmp/x/mw2coop/dlss/mw2coop_dlss.dll"
      elif [ -f "$tmp/x/mw2coop_dlss.dll" ]; then
        dll_src="$tmp/x/mw2coop_dlss.dll"
      fi
      if [ -n "$dll_src" ] && sil_m2e_pe_ok "$dll_src" x64 32768; then
        if cp -p "$dll_src" "$dest.tmp.$$" && mv -f "$dest.tmp.$$" "$dest"; then
          printf '%s\n' "$ver" > "$ver_file.tmp.$$" && mv -f "$ver_file.tmp.$$" "$ver_file"
          rm -rf "$tmp"
          return 0
        fi
        rm -f "$dest.tmp.$$"
      fi
    fi
  fi
  rm -rf "$tmp"
  sil_m2e_pe_ok "$dest" x64 32768
}

sil_m2e_fetch_dlss() {   # <ver>
  local ver=${1:-v1.8.6} store="$home/mods/mw2enhanced" rc=0
  if ! sil_m2e_lock_acquire "$store"; then
    sil_m2e_pe_ok "$store/files/dlss/mw2coop_dlss.dll" x64 32768 && return 0
    return 1
  fi
  sil_m2e_fetch_dlss_locked "$ver" || rc=$?
  sil_m2e_lock_release "$store"
  return "$rc"
}

# Locate Steam's already-installed native 64-bit d3dcompiler_47.dll (required
# by MW2 Enhanced's DX12 motion-vector compute shader because Wine's builtin
# d3dcompiler_47.dll rejects RWTexture2D.GetDimensions). Zero downloads.
sil_m2e_find_d3dcompiler47() {
  local cand
  for cand in \
    "${WINEPREFIX:-/nonexistent}/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64/d3dcompiler_47.dll" \
    "${WINEPREFIX:-/nonexistent}/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64/d3dcompiler_47.dll" \
    "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64/d3dcompiler_47.dll" \
    "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64/d3dcompiler_47.dll"; do
    if sil_m2e_pe_ok "$cand" x64 204800 &&
       ! LC_ALL=C dd if="$cand" bs=1 skip=64 count=32 2>/dev/null | grep -Fq 'Wine '; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

# Prevent issue #11 startup crash / soft-lock (winmm+0x129688 NULL fence deref in
# nat12.c when D3D12CreateDevice fails without GPTK 4): force DX12 / upscaling
# keys to 0 whenever MW2 Enhanced DX12 mode is not active.
sil_m2e_sanitize_dx12_ini() {   # <ini_file>
  local ini=$1 v_dx12 v_9on12 v_fsr3 v_dlss
  [ -f "$ini" ] || return 0
  v_dx12=$(sil_m2e_ini_get "$ini" display directx12)
  v_9on12=$(sil_m2e_ini_get "$ini" display d3d9on12)
  v_fsr3=$(sil_m2e_ini_get "$ini" display fsr3)
  v_dlss=$(sil_m2e_ini_get "$ini" display dlss)
  if { [ -n "$v_dx12" ] && [ "$v_dx12" != 0 ]; } ||
     { [ -n "$v_9on12" ] && [ "$v_9on12" != 0 ]; } ||
     { [ -n "$v_fsr3" ] && [ "$v_fsr3" != 0 ]; } ||
     { [ -n "$v_dlss" ] && [ "$v_dlss" != 0 ]; }; then
    sil_m2e_ini_set "$ini" display directx12 0 || true
    sil_m2e_ini_set "$ini" display d3d9on12 0 || true
    sil_m2e_ini_set "$ini" display fsr3 0 || true
    sil_m2e_ini_set "$ini" display dlss 0 || true
    m2e_dx12_sanitized=1
  fi
}

# Remove only Siliconium-staged files from mw2coop/dlss/ so user-supplied DLLs
# persist cleanly while GPTK 4 nvngx-on-metalfx copies never linger in state/.
sil_m2e_clean_staged_dlss() {   # <mw2coop_dir>
  local d="$1/dlss" f
  [ -d "$d" ] && [ -f "$d/.siliconium-staged" ] && [ ! -L "$d/.siliconium-staged" ] || return 0
  while IFS= read -r f || [ -n "$f" ]; do
    f=${f%$'\r'}
    case "$f" in ''|*/*|.|..) continue ;; esac
    [ ! -L "$d/$f" ] && rm -f "$d/$f" 2>/dev/null || true
  done < "$d/.siliconium-staged"
  rm -f "$d/.siliconium-staged" 2>/dev/null || true
  rmdir "$d" 2>/dev/null || true
}

# Per-Apple-Silicon-chip DX12 & MetalFX tuning (called from launch.sh once
# display dimensions and refresh rate are known).
# Populates caller-scoped:
#   m2e_dx12_mtl4, m2e_dx12_drawables, m2e_dx12_tier, m2e_dx12_upscale_quality,
#   m2e_dx12_chip_summary
sil_mw2enhanced_apply_dx12_tuning() {   # <game folder> <dw> <dh> <hz>
  local dir=$1 dw=${2:-0} dh=${3:-0} hz=${4:-60}
  local state="$home/mods/mw2enhanced/state"
  local ini="$dir/mw2coop/settings.ini"
  local os_major px t_ssao=0 t_soft=0 t_shadow=0 cur_dlss cur_fsr3

  declare -F sil_dx12_detect_hw >/dev/null 2>&1 || . "$kit/tools/dx12-common.sh"
  sil_dx12_detect_hw

  os_major=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || true)
  os_major=${os_major%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=15 ;; esac

  # Metal 4 vs Metal 3: live benchmarks on M1 Pro 16 GB showed Metal 3 delivers
  # faster frame pacing (131.8 vs 124.8 FPS; 2.56-3.88 ms GPU with fast IR).
  # Use Metal 4 automatically on M4+ or M3 with >= 24 GB unified memory on
  # macOS 27+, and Metal 3 on M1/M2, <= 16 GB Macs, or macOS < 27.
  case "${MW2E_D3DM_MTL4:-auto}" in
    1) if [ "$os_major" -ge 27 ]; then m2e_dx12_mtl4=1; else m2e_dx12_mtl4=0; fi ;;
    0) m2e_dx12_mtl4=0 ;;
    *)
      if [ "$os_major" -ge 27 ] && { [ "${chip_gen:-1}" -ge 4 ] || { [ "${chip_gen:-1}" -ge 3 ] && [ "${mem_gb:-16}" -ge 24 ]; }; }; then
        m2e_dx12_mtl4=1
      else
        m2e_dx12_mtl4=0
      fi ;;
  esac

  case "${MW2E_MAX_DRAWABLES:-auto}" in
    2|3) m2e_dx12_drawables=$MW2E_MAX_DRAWABLES ;;
    *)
      case "$hz" in ''|*[!0-9]*) hz=60 ;; esac
      if [ "$hz" -gt 90 ]; then m2e_dx12_drawables=3; else m2e_dx12_drawables=2; fi ;;
  esac

  case "$dw" in ''|*[!0-9]*) dw=0 ;; esac
  case "$dh" in ''|*[!0-9]*) dh=0 ;; esac
  if [ "$dw" -gt 0 ] && [ "$dh" -gt 0 ]; then
    px=$((dw * dh))
  else
    px=2073600
  fi

  if [ "${gpu_cores:-16}" -le 10 ]; then
    m2e_dx12_tier=base
    if [ "$px" -ge 8294400 ]; then m2e_dx12_upscale_quality=performance; else m2e_dx12_upscale_quality=balanced; fi
    t_ssao=0 t_soft=0 t_shadow=0
  elif [ "${gpu_cores:-16}" -ge 24 ] && [ "${gpu_score:-160}" -ge 320 ]; then
    m2e_dx12_tier=max
    m2e_dx12_upscale_quality=quality
    t_ssao=1 t_soft=1 t_shadow=0
  else
    m2e_dx12_tier=pro
    if [ "$px" -ge 8294400 ]; then m2e_dx12_upscale_quality=balanced; else m2e_dx12_upscale_quality=quality; fi
    t_ssao=0 t_soft=0 t_shadow=0
  fi

  m2e_dx12_chip_summary="${cpu_brand:-Apple Silicon} (${gpu_cores:-16}c GPU, ${mem_gb:-16} GB, tier=${m2e_dx12_tier}, metal=$((m2e_dx12_mtl4 ? 4 : 3)), drawables=${m2e_dx12_drawables}, preset=${m2e_dx12_upscale_quality})"

  # Seed hardware-optimal DX12/upscaling settings once so later user changes in
  # Settings > Enhanced are always preserved.
  if [ -f "$ini" ] && [ ! -f "$state/.sil-dx12-tuned" ]; then
    sil_m2e_ini_set "$ini" display dx12thread 1 || true
    sil_m2e_ini_set "$ini" display lowlatency 0 || true
    sil_m2e_ini_set "$ini" display ssao "$t_ssao" || true
    sil_m2e_ini_set "$ini" display softshadows "$t_soft" || true
    sil_m2e_ini_set "$ini" display shadowmap "$t_shadow" || true
    sil_m2e_ini_set "$ini" display upscale_quality "$m2e_dx12_upscale_quality" || true
    if [ "${m2e_dx12_metalfx:-0}" = 1 ]; then
      cur_dlss=$(sil_m2e_ini_get "$ini" display dlss)
      cur_fsr3=$(sil_m2e_ini_get "$ini" display fsr3)
      if [ "${cur_dlss:-0}" = 0 ] && [ "${cur_fsr3:-0}" = 0 ]; then
        sil_m2e_ini_set "$ini" display dlss 1 || true
      fi
    fi
    mkdir -p "$state" 2>/dev/null || true
    : > "$state/.sil-dx12-tuned"
  fi
}

sil_m2e_state_items="settings.ini settings.ini.bak player.ini safearea.ini sndeq.txt commands.txt progress reports shots looks voicefix fsr3 dlss shadercache"

sil_mw2enhanced_prepare() {   # <game folder> <with_iwpad: 0|1> [append]
  local dir=$1 with_iwpad=${2:-0} mode=${3:-new}
  local arch store="$home/mods/mw2enhanced" files state="$home/mods/mw2enhanced/state"
  local item ini dll_sha= managed_sha= cur_sha= stale_d3dc_sha= d3dc_src= d3dc_sha= nvngx_src= staged_list= cur_fsr3= cur_dlss=
  m2e_error= m2e_ver=
  m2e_dx12_active=0 m2e_dx12_metalfx=0 m2e_dx12_d3dc=0 m2e_dx12_sanitized=0 m2e_dx12_missing_gptk4=0 m2e_dx12_fsr3_mapped=0
  arch=$(sil_m2e_pe_arch "$dir/$s_exe")
  files="$store/files/$arch"

  sil_m2e_fetch "$arch" || return 1

  if [ -d "$dir/mw2coop" ] && [ ! -L "$dir/mw2coop" ] && [ -f "$dir/mw2coop/.siliconium-managed" ] && [ ! -L "$dir/mw2coop/.siliconium-managed" ]; then
    managed_sha=$(tr -d '\r\n' < "$dir/mw2coop/.siliconium-managed" 2>/dev/null || true)
    [[ "$managed_sha" =~ ^[0-9a-f]{64}$ ]] || managed_sha=
    if [ -f "$dir/mw2coop/.siliconium-d3dc-sha" ] && [ ! -L "$dir/mw2coop/.siliconium-d3dc-sha" ]; then
      stale_d3dc_sha=$(tr -d '\r\n' < "$dir/mw2coop/.siliconium-d3dc-sha" 2>/dev/null || true)
      [[ "$stale_d3dc_sha" =~ ^[0-9a-f]{64}$ ]] || stale_d3dc_sha=
    fi
  fi

  # Clean up a Siliconium-staged d3dcompiler_47.dll left behind by an earlier crash.
  if [ -n "$stale_d3dc_sha" ] && [ -f "$dir/d3dcompiler_47.dll" ] && [ ! -L "$dir/d3dcompiler_47.dll" ]; then
    cur_sha=$(shasum -a 256 "$dir/d3dcompiler_47.dll" 2>/dev/null | cut -d' ' -f1)
    [ "$cur_sha" = "$stale_d3dc_sha" ] && rm -f "$dir/d3dcompiler_47.dll"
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
    sil_m2e_clean_staged_dlss "$dir/mw2coop"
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

  # Restore persistent user state (settings, player id, co-op saves, EQ state, shader cache, optional add-ons).
  for item in $sil_m2e_state_items; do
    if [ -e "$state/$item" ]; then
      rm -rf "$dir/mw2coop/$item"
      mv "$state/$item" "$dir/mw2coop/$item"
    fi
  done
  sil_m2e_clean_staged_dlss "$dir/mw2coop"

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

  # DirectX 12 + Apple MetalFX Temporal (via GPTK 4) opt-in & Issue #11 crash guard:
  # - When disabled (default) or GPTK 4 is unavailable: sanitize directx12/d3d9on12/fsr3/dlss=0
  #   so toggling upscaling in Settings > Enhanced can never crash or soft-lock startup.
  # - When enabled on 64-bit MW2 with Apple GPTK 4: stage mw2coop_dlss.dll + user's GPTK 4
  #   nvngx-on-metalfx.dll (zero NVIDIA binaries) + Steam's native 64-bit d3dcompiler_47.dll.
  if [ "$arch" = x64 ] && sil_m2e_dx12_requested; then
    if sil_m2e_has_gptk4_dx12; then
      m2e_dx12_active=1
      sil_m2e_ini_set "$ini" display directx12 1 || true
      sil_m2e_ini_set "$ini" display d3d9on12 0 || true
      [ "${STEAM_SCREEN:-1}" != 0 ] && { sil_m2e_ini_set "$ini" display borderless 1 || true; }

      if [ ! -e "$dir/d3dcompiler_47.dll" ] && [ ! -L "$dir/d3dcompiler_47.dll" ]; then
        if d3dc_src=$(sil_m2e_find_d3dcompiler47); then
          if cp -pf "$d3dc_src" "$dir/d3dcompiler_47.dll"; then
            d3dc_sha=$(shasum -a 256 "$dir/d3dcompiler_47.dll" 2>/dev/null | cut -d' ' -f1)
            if [ -n "$d3dc_sha" ]; then
              printf '%s\n' "$d3dc_sha" > "$dir/mw2coop/.siliconium-d3dc-sha"
              printf 'e_d3dc_sha %s\n' "$d3dc_sha" >> "$m_record"
            fi
            printf 'e_d3dc d3dcompiler_47.dll\n' >> "$m_record"
            m2e_dx12_d3dc=1
          fi
        fi
      fi

      nvngx_src="$home/cache/gptk4/wine/x86_64-windows/nvngx-on-metalfx.dll"
      if [ "${MW2E_METALFX:-1}" != 0 ] && [ -f "$nvngx_src" ]; then
        if sil_m2e_fetch_dlss "$m2e_ver" && sil_m2e_pe_ok "$store/files/dlss/mw2coop_dlss.dll" x64 32768; then
          mkdir -p "$dir/mw2coop/dlss"
          staged_list="$dir/mw2coop/dlss/.siliconium-staged"
          : > "$staged_list"
          if [ ! -e "$dir/mw2coop/dlss/mw2coop_dlss.dll" ]; then
            cp -pf "$store/files/dlss/mw2coop_dlss.dll" "$dir/mw2coop/dlss/mw2coop_dlss.dll" &&
              printf 'mw2coop_dlss.dll\n' >> "$staged_list"
          fi
          for item in nvngx_dlss.dll _nvngx.dll nvngx.dll; do
            if [ ! -e "$dir/mw2coop/dlss/$item" ]; then
              cp -pf "$nvngx_src" "$dir/mw2coop/dlss/$item" &&
                printf '%s\n' "$item" >> "$staged_list"
            fi
          done
          if [ -f "$dir/mw2coop/dlss/mw2coop_dlss.dll" ] && [ -f "$dir/mw2coop/dlss/nvngx_dlss.dll" ]; then
            m2e_dx12_metalfx=1
          fi
        fi
      fi

      # If user picked FSR 3 in-game without supplying AMD's FidelityFX DLLs, route it
      # through Apple MetalFX Temporal (dlss=1) so both in-game upscalers work seamlessly.
      cur_fsr3=$(sil_m2e_ini_get "$ini" display fsr3)
      cur_dlss=$(sil_m2e_ini_get "$ini" display dlss)
      if [ "${cur_fsr3:-0}" != 0 ] && [ "${cur_dlss:-0}" = 0 ]; then
        if [ ! -f "$dir/mw2coop/fsr3/amd_fidelityfx_loader_dx12.dll" ] ||
           [ ! -f "$dir/mw2coop/fsr3/amd_fidelityfx_upscaler_dx12.dll" ]; then
          sil_m2e_ini_set "$ini" display fsr3 0 || true
          if [ "$m2e_dx12_metalfx" = 1 ]; then
            sil_m2e_ini_set "$ini" display dlss 1 || true
            m2e_dx12_fsr3_mapped=1
          fi
        fi
      fi
    else
      m2e_dx12_missing_gptk4=1
      sil_m2e_sanitize_dx12_ini "$ini"
    fi
  else
    sil_m2e_sanitize_dx12_ini "$ini"
  fi

  return 0
}

sil_mw2enhanced_remove() {   # <game folder> <arch> [recorded_sha] [d3dc_sha]
  local dir=$1 arch=${2:-x64} rec_sha=${3:-} rec_d3dc_sha=${4:-}
  local store="$home/mods/mw2enhanced"
  local files="$store/files/$arch"
  local state="$store/state"
  local item managed_sha= managed_d3dc_sha= cur_sha= tries=0

  if [ -d "$dir/mw2coop" ] && [ ! -L "$dir/mw2coop" ] && [ -f "$dir/mw2coop/.siliconium-managed" ]; then
    managed_sha=$(tr -d '\r\n' < "$dir/mw2coop/.siliconium-managed" 2>/dev/null || true)
    [[ "$managed_sha" =~ ^[0-9a-f]{64}$ ]] || managed_sha=
    if [ -f "$dir/mw2coop/.siliconium-d3dc-sha" ] && [ ! -L "$dir/mw2coop/.siliconium-d3dc-sha" ]; then
      managed_d3dc_sha=$(tr -d '\r\n' < "$dir/mw2coop/.siliconium-d3dc-sha" 2>/dev/null || true)
      [[ "$managed_d3dc_sha" =~ ^[0-9a-f]{64}$ ]] || managed_d3dc_sha=
    fi
    # Archive the latest mw2coop.log into Siliconium's logs folder.
    if [ -s "$dir/mw2coop/mw2coop.log" ]; then
      mkdir -p "$home/logs" 2>/dev/null || true
      cp -f "$dir/mw2coop/mw2coop.log" "$home/logs/mw2-enhanced.log" 2>/dev/null || true
    fi
    # Remove Siliconium-staged DLSS/MetalFX bridge files before persisting user state.
    sil_m2e_clean_staged_dlss "$dir/mw2coop"
    # Keep persistent state (settings, saves, player id, EQ state, shader cache, reports, optional add-ons) in Siliconium.
    mkdir -p "$state" 2>/dev/null || true
    for item in $sil_m2e_state_items; do
      if [ -e "$dir/mw2coop/$item" ]; then
        rm -rf "$state/$item"
        mv "$dir/mw2coop/$item" "$state/$item" 2>/dev/null || true
      fi
    done
    while [ -d "$dir/mw2coop" ] && [ "$tries" -lt 4 ]; do
      rm -rf "$dir/mw2coop" 2>/dev/null && break
      tries=$((tries + 1))
      sleep 0.25
    done
  fi
  if [ -f "$dir/d3dcompiler_47.dll" ] && [ ! -L "$dir/d3dcompiler_47.dll" ]; then
    if [ -n "$rec_d3dc_sha" ] || [ -n "$managed_d3dc_sha" ]; then
      cur_sha=$(shasum -a 256 "$dir/d3dcompiler_47.dll" 2>/dev/null | cut -d' ' -f1)
      if [ -n "$cur_sha" ] && { [ "$cur_sha" = "$rec_d3dc_sha" ] || [ "$cur_sha" = "$managed_d3dc_sha" ]; }; then
        rm -f "$dir/d3dcompiler_47.dll"
      fi
    fi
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
  local steam_mod= own_mod= own_dir= steam_dir= steam_state= arch= line= key= val= steam_dx12=0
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
            STEAM_MW2_DX12=1|MW2E_DX12=1) steam_dx12=1 ;;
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
      if [ "$steam_dx12" = 1 ] && sil_m2e_has_gptk4_metalfx; then
        sil_m2e_fetch_dlss "$m2e_ver" || true
      fi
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
