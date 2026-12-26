#!/bin/bash
# Siliconium: external drive & Steam/Battle.net storage helper.
# Sourced by steam.sh, battlenet.sh, steam-copy.sh, or run directly.
#
# Exposes writable external volumes (mounted under /Volumes/*) to Wine prefixes
# as stable fixed hard drives (D:, E:, F:, H: ... in dosdevices/ and
# HKLM\Software\Wine\Drives = "hd") so Steam and Battle.net see them with their
# real free space, and manages Steam's libraryfolders.vdf safely without
# requiring Xcode Command Line Tools (pure bash + POSIX awk + macOS tools).

sil_ext_home=${home:-${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}}

# --- Filesystem & mount inspection -------------------------------------------

# True when <path> is on an APFS filesystem (supports zero-space clonefile).
sil_ext_is_apfs() {
  [ -e "${1:-}" ] && df -T apfs "$1" > /dev/null 2>&1
}

# True when <path1> and <path2> live on the same mounted volume.
sil_ext_same_volume() {
  local d1 d2
  d1=$(stat -f %d "${1:-}" 2> /dev/null) || return 1
  d2=$(stat -f %d "${2:-}" 2> /dev/null) || return 1
  [ -n "$d1" ] && [ "$d1" = "$d2" ]
}

# Parse macOS `mount` output: prints "<mountpoint>\t<fstype>\t<opts>" per mount.
# Handles spaces, apostrophes, and parentheses inside volume names by matching
# the final " (<opts>)" suffix on each line.
sil_ext_mounts() {
  /sbin/mount 2> /dev/null | /usr/bin/awk '
    {
      p = index($0, " on ")
      if (p <= 0) next
      rest = substr($0, p + 4)
      idx = 0
      for (i = length(rest); i >= 2; i--) {
        if (substr(rest, i - 1, 2) == " (") { idx = i - 1; break }
      }
      if (idx <= 1 || substr(rest, length(rest), 1) != ")") next
      mp = substr(rest, 1, idx - 1)
      opts = substr(rest, idx + 2, length(rest) - idx - 2)
      c = index(opts, ",")
      fs = (c > 0) ? substr(opts, 1, c - 1) : opts
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", fs)
      printf "%s\t%s\t%s\n", mp, fs, opts
    }
  '
}

# Mount point holding <path> (works even if <path> contains spaces).
sil_ext_mountpoint() {
  local p=${1:-}
  [ -e "$p" ] || return 1
  df -Pk "$p" 2> /dev/null | /usr/bin/awk '
    NR == 2 {
      # Fields 1..5 are Filesystem, 1024-blocks, Used, Available, Capacity.
      # Everything from field 6 onward is Mounted on (may contain spaces).
      line = $0
      for (i = 1; i <= 5; i++) {
        sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+/, "", line)
      }
      print line
      exit
    }
  '
}

# Mount info for <path>: "<mountpoint>|<fstype>|<readonly 0|1>|<total_bytes>|<avail_bytes>|<is_external 0|1>"
sil_ext_mount_info() {
  local p=${1:-} mp fs="unknown" opts="" ro=0 total=0 avail=0 ext=0 root_dev p_dev m_mp m_fs m_opts
  [ -e "$p" ] || return 1
  mp=$(sil_ext_mountpoint "$p") || return 1
  [ -n "$mp" ] || return 1
  IFS=' ' read -r total avail < <(df -Pk "$p" 2> /dev/null | /usr/bin/awk 'NR == 2 { printf "%.0f %.0f\n", $2 * 1024, $4 * 1024 }')
  while IFS=$'\t' read -r m_mp m_fs m_opts; do
    if [ "$m_mp" = "$mp" ]; then
      fs=$m_fs
      opts=$m_opts
      break
    fi
  done < <(sil_ext_mounts)
  case ",$opts," in *", read-only,"*|*",read-only,"*) ro=1 ;; esac
  root_dev=$(stat -f %d / 2> /dev/null || echo "")
  p_dev=$(stat -f %d "$mp" 2> /dev/null || echo "")
  if [ "$mp" != "/" ] && [ -n "$root_dev" ] && [ -n "$p_dev" ] && [ "$p_dev" != "$root_dev" ]; then
    case "$mp" in
      /System/Volumes/*) ext=0 ;;
      *) ext=1 ;;
    esac
  fi
  printf '%s|%s|%s|%s|%s|%s\n' "$mp" "$fs" "$ro" "${total:-0}" "${avail:-0}" "$ext"
}

# Volume UUID for <mountpoint> (best-effort via diskutil; "-" when unavailable).
sil_ext_vol_uuid() {
  local mp=${1:-} u=""
  if [ -x /usr/sbin/diskutil ]; then
    u=$(/usr/sbin/diskutil info "$mp" 2> /dev/null | /usr/bin/awk -F':[[:space:]]+' '/Volume UUID/ { print $2; exit }')
  fi
  printf '%s\n' "${u:-"-"}"
}

# True when <mountpoint> appears to be a virtual disk image (.dmg) via diskutil.
sil_ext_is_disk_image() {
  local mp=${1:-} info
  [ -x /usr/sbin/diskutil ] || return 1
  info=$(/usr/sbin/diskutil info "$mp" 2> /dev/null) || return 1
  printf '%s\n' "$info" | grep -qiE 'Protocol:[[:space:]]*Disk Image|Virtual:[[:space:]]*Yes|Disk Image'
}

# List currently mounted writable local external volumes under /Volumes/*:
# one line per volume: "<mountpoint>\t<fstype>"
sil_ext_list_mounted_external() {
  local root_dev mp fs opts m_dev
  root_dev=$(stat -f %d / 2> /dev/null || echo "")
  while IFS=$'\t' read -r mp fs opts; do
    case "$mp" in
      /Volumes/.timemachine*|/Volumes/Recovery|/Volumes/Preboot|/Volumes/VM|/Volumes/Update) continue ;;
      /Volumes/?*) ;;
      *) continue ;;
    esac
    case ",$opts," in
      *", nobrowse,"*|*",nobrowse,"*) continue ;;
      *", read-only,"*|*",read-only,"*) continue ;;
      *", automounted,"*|*",automounted,"*) continue ;;
    esac
    case ",$opts," in
      *", local,"*|*",local,"*) ;;
      *) continue ;;
    esac
    case "$fs" in
      apfs|hfs|exfat|msdos|ntfs|ufs) ;;
      *) continue ;;
    esac
    [ -d "$mp" ] || continue
    m_dev=$(stat -f %d "$mp" 2> /dev/null || echo "")
    [ -n "$root_dev" ] && [ "$m_dev" = "$root_dev" ] && continue
    sil_ext_is_disk_image "$mp" && continue
    printf '%s\t%s\n' "$mp" "$fs"
  done < <(sil_ext_mounts)
}

# --- Stable Wine drive-letter mapping ----------------------------------------

# Preferred drive letters for external volumes: d, e, f, h never collide with
# c:, z:, or kit/tools/winpath.sh (which allocates from p..y then o..g).
sil_ext_conf() {
  printf '%s/external-drives.conf\n' "$sil_ext_home"
}

# Drive letter (lowercase, no colon) persistently assigned to <target_dir>.
# Reuses existing mapping by exact path or by Volume UUID (survives renames).
sil_ext_letter_for() {   # <target_dir> [extra_prefix]
  local dir=${1%/} extra_prefix=${2:-} conf uuid="" l mp u used=" c z " cand pfx t tmp
  [ -n "$dir" ] || return 1
  conf=$(sil_ext_conf)
  mkdir -p "$sil_ext_home" 2> /dev/null || return 1
  case "$dir" in /Volumes/?*) uuid=$(sil_ext_vol_uuid "$dir") ;; esac
  if [ -f "$conf" ]; then
    # 1. Exact path match (verify Volume UUID matches when both recorded and mounted
    #    UUIDs are known so two different drives named /Volumes/Games never collide!)
    while IFS=$'\t' read -r l mp u; do
      [ -n "$l" ] && [ -n "$mp" ] || continue
      if [ "${mp%/}" = "$dir" ]; then
        if [ -n "$uuid" ] && [ "$uuid" != "-" ] && [ -n "$u" ] && [ "$u" != "-" ] && [ "$u" != "$uuid" ]; then
          used+="$l "
          continue
        fi
        printf '%s\n' "$l"
        return 0
      fi
      used+="$l "
    done < "$conf"
    # 2. Volume UUID match (drive was renamed in Finder)
    if [ -n "$uuid" ] && [ "$uuid" != "-" ]; then
      while IFS=$'\t' read -r l mp u; do
        [ -n "$l" ] && [ -n "$u" ] || continue
        if [ "$u" = "$uuid" ]; then
          tmp=$(mktemp "$sil_ext_home/.ext-drives.XXXXXX" 2> /dev/null) || { printf '%s\n' "$l"; return 0; }
          SIL_LETTER="$l" SIL_NEWMP="$dir" SIL_UUID="$uuid" /usr/bin/awk -F'\t' -v OFS='\t' '
            $1 == ENVIRON["SIL_LETTER"] { $2 = ENVIRON["SIL_NEWMP"]; $3 = ENVIRON["SIL_UUID"] }
            { print }
          ' "$conf" > "$tmp" && mv -f "$tmp" "$conf" || rm -f "$tmp"
          printf '%s\n' "$l"
          return 0
        fi
      done < "$conf"
    fi
  fi
  # Check if any prefix already has a dosdevices symlink pointing to <dir>
  for pfx in "$sil_ext_home/prefix-steam" "$sil_ext_home/prefix-battlenet" "$extra_prefix"; do
    [ -n "$pfx" ] && [ -d "$pfx/dosdevices" ] || continue
    for cand in d e f h g i j k l m n o; do
      case "$used" in *" $cand "*) continue ;; esac
      if [ -L "$pfx/dosdevices/$cand:" ]; then
        t=$(readlink "$pfx/dosdevices/$cand:" 2> /dev/null || true)
        if [ "${t%/}" = "$dir" ]; then
          printf '%s\t%s\t%s\n' "$cand" "$dir" "${uuid:-"-"}" >> "$conf"
          printf '%s\n' "$cand"
          return 0
        fi
        used+="$cand "
      elif [ -e "$pfx/dosdevices/$cand:" ]; then
        used+="$cand "
      fi
    done
  done
  # Allocate the first free letter
  for cand in d e f h g i j k l m n o; do
    case "$used" in *" $cand "*) continue ;; esac
    printf '%s\t%s\t%s\n' "$cand" "$dir" "${uuid:-"-"}" >> "$conf"
    printf '%s\n' "$cand"
    return 0
  done
  return 1
}

# True when <prefix>/system.reg already marks "<letter>:"="hd" under Software\Wine\Drives.
sil_ext_reg_has_hd() {   # <prefix> <letter>
  local reg="$1/system.reg" l=$2
  [ -f "$reg" ] || return 1
  /usr/bin/awk -v want="\"$l:\"=" '
    /^\[Software\\\\Wine\\\\Drives\]/ { in_sec = 1; next }
    /^\[/ { in_sec = 0 }
    in_sec && index(tolower($0), tolower(want "\"hd\"")) == 1 { found = 1; exit }
    END { exit(found ? 0 : 1) }
  ' "$reg"
}

# Map <letter>: -> <target_dir> in <prefix>/dosdevices and mark it DRIVE_FIXED ("hd").
sil_ext_link_drive() {   # <prefix> <letter> <target_dir> [wine_bin]
  local pfx=$1 l=$2 dir=${3%/} wine_bin=${4:-} dd link cur
  [ -n "$pfx" ] && [ -d "$pfx/dosdevices" ] || return 0
  dd="$pfx/dosdevices"
  link="$dd/$l:"
  cur=$(readlink "$link" 2> /dev/null || true)
  if [ ! -L "$link" ] || [ "${cur%/}" != "$dir" ]; then
    ln -sfn "$dir" "$link" 2> /dev/null || return 1
  fi
  if [ -n "$wine_bin" ] && [ -x "$wine_bin" ] && [ -f "$pfx/system.reg" ] && ! sil_ext_reg_has_hd "$pfx" "$l"; then
    env -u WINELOADER WINEPREFIX="$pfx" "$wine_bin" reg add 'HKLM\Software\Wine\Drives' /v "$l:" /t REG_SZ /d hd /f > /dev/null 2>&1 || true
  fi
  return 0
}

# Sync all persisted mappings and currently mounted writable external volumes
# into <prefix>/dosdevices (and HKLM\Software\Wine\Drives).
sil_ext_sync_prefix() {   # <prefix> [wine_bin]
  local pfx=${1:-} wine_bin=${2:-} conf l mp u fs
  [ -n "$pfx" ] && [ -d "$pfx/dosdevices" ] || return 0
  conf=$(sil_ext_conf)
  if [ -f "$conf" ]; then
    local live_u=""
    while IFS=$'\t' read -r l mp u; do
      [ -n "$l" ] && [ -n "$mp" ] || continue
      if [ -n "$u" ] && [ "$u" != "-" ] && [ -d "$mp" ]; then
        case "$mp" in
          /Volumes/?*)
            live_u=$(sil_ext_vol_uuid "$mp" 2>/dev/null || true)
            if [ -n "$live_u" ] && [ "$live_u" != "-" ] && [ "$live_u" != "$u" ]; then
              # Remove any stale dosdevices symlink pointing this drive letter at the
              # mismatched volume so Wine never resolves the old letter to the wrong disk.
              if [ -L "$pfx/dosdevices/$l:" ]; then
                local cur_target
                cur_target=$(readlink "$pfx/dosdevices/$l:" 2>/dev/null || true)
                if [ "${cur_target%/}" = "${mp%/}" ]; then
                  rm -f "$pfx/dosdevices/$l:" 2>/dev/null || true
                fi
              fi
              continue
            fi ;;
        esac
      fi
      sil_ext_link_drive "$pfx" "$l" "$mp" "$wine_bin" || true
    done < "$conf"
  fi
  while IFS=$'\t' read -r mp fs; do
    [ -n "$mp" ] || continue
    l=$(sil_ext_letter_for "$mp" "$pfx") || continue
    sil_ext_link_drive "$pfx" "$l" "$mp" "$wine_bin" || true
  done < <(sil_ext_list_mounted_external)
  return 0
}

# Convert a Windows path (C:\..., D:\..., Z:\Volumes\...) to a Mac path using
# <prefix>/dosdevices. Works even if an external volume is currently unmounted.
sil_ext_win_to_mac() {   # <prefix> <win_path>
  local pfx=$1 raw=$2 p d rest target base
  # Decode escaped VDF separators before ordinary Windows separators.
  p=${raw//\\\\/\/}
  p=${p//\\/\/}
  case "$p" in
    [A-Za-z]:*)
      d=$(printf '%s' "${p%%:*}" | tr 'A-Z' 'a-z')
      rest=${p#?:}
      ;;
    *) return 1 ;;
  esac
  while [ "${rest%/}" != "$rest" ]; do rest=${rest%/}; done
  if [ "$d" = z ]; then
    [ -n "$rest" ] && printf '%s\n' "$rest" || printf '/\n'
    return 0
  fi
  if [ "$d" = c ]; then
    printf '%s%s\n' "${pfx%/}/drive_c" "$rest"
    return 0
  fi
  if [ -L "$pfx/dosdevices/$d:" ]; then
    target=$(readlink "$pfx/dosdevices/$d:" 2> /dev/null || true)
    case "$target" in
      /*) base=${target%/} ;;
      ?*) base=$(cd -P -- "$pfx/dosdevices/$d:" 2> /dev/null && pwd -P) || base="$pfx/dosdevices/$target" ;;
      *) return 1 ;;
    esac
    printf '%s%s\n' "$base" "$rest"
    return 0
  elif [ -d "$pfx/dosdevices/$d:" ]; then
    base=$(cd -P -- "$pfx/dosdevices/$d:" 2> /dev/null && pwd -P) || return 1
    printf '%s%s\n' "${base%/}" "$rest"
    return 0
  fi
  # Fallback: check persisted external-drives.conf in case prefix symlink isn't synced yet
  local conf l mp u live_u
  conf=$(sil_ext_conf)
  if [ -f "$conf" ]; then
    while IFS=$'\t' read -r l mp u; do
      if [ "$l" = "$d" ] && [ -n "$mp" ]; then
        if [ -n "$u" ] && [ "$u" != "-" ] && [ -d "$mp" ]; then
          case "$mp" in
            /Volumes/?*)
              live_u=$(sil_ext_vol_uuid "$mp" 2>/dev/null || true)
              if [ -n "$live_u" ] && [ "$live_u" != "-" ] && [ "$live_u" != "$u" ]; then
                continue
              fi ;;
          esac
        fi
        printf '%s%s\n' "${mp%/}" "$rest"
        return 0
      fi
    done < "$conf"
  fi
  return 1
}

# --- Steam library path normalization & VDF editing --------------------------

# True when one path component cannot be safely represented in Windows paths.
sil_ext_component_unsafe() {
  case "$1" in
    *' '|*'.') [ "$1" != . ] && [ "$1" != .. ] ;;
    *[\<\>\:\"\|\?\*\\]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Normalize a user-chosen folder for a Steam library:
#  - clicking steamapps/ directly -> its parent
#  - folder already holding steamapps/ -> use as-is (keeps existing games!)
#  - folder holding SteamLibrary/steamapps/ -> reuse SteamLibrary/
#  - drive root (/Volumes/MySSD) or non-empty folder not named SteamLibrary ->
#    use <folder>/SteamLibrary so Steam files stay tidy
sil_ext_normalize_steam_dir() {
  local raw=${1:-} d base base_lc parent mp has_files
  [ -n "$raw" ] && [ -d "$raw" ] || return 1
  d=$(cd -P -- "$raw" 2> /dev/null && pwd -P) || d=${raw%/}
  [ "$d" != "/" ] && d=${d%/}
  base=$(basename -- "$d")
  base_lc=$(printf '%s' "$base" | tr 'A-Z' 'a-z')
  if [ "$base_lc" = steamapps ]; then
    parent=$(dirname -- "$d")
    [ -n "$parent" ] && [ "$parent" != "/" ] && [ -d "$parent" ] && d=$parent
    printf '%s\n' "$d"
    return 0
  fi
  if [ -d "$d/steamapps" ]; then
    printf '%s\n' "$d"
    return 0
  fi
  if [ -d "$d/SteamLibrary/steamapps" ]; then
    printf '%s\n' "$d/SteamLibrary"
    return 0
  fi
  mp=$(sil_ext_mountpoint "$d" 2> /dev/null || echo "")
  if [ "$d" = "$mp" ]; then
    printf '%s\n' "$d/SteamLibrary"
    return 0
  fi
  if [ "$base_lc" = steamlibrary ]; then
    printf '%s\n' "$d"
    return 0
  fi
  has_files=$(find "$d" -mindepth 1 -maxdepth 1 ! -name '.DS_Store' ! -name '._*' -print -quit 2> /dev/null || true)
  if [ -n "$has_files" ]; then
    printf '%s\n' "$d/SteamLibrary"
  else
    printf '%s\n' "$d"
  fi
}

# Ensure <mac_lib_dir> is mapped to a stable drive letter in <prefix> (and
# Battle.net's prefix if present). Prints: "<letter>|<win_path>|<mountpoint>".
sil_ext_map_steam_dir() {   # <prefix> <mac_lib_dir> [wine_bin]
  local pfx=$1 dir=${2%/} wine_bin=${3:-} mp letter rel comp unsafe=0 win_l win_path parent base is_ext_mp=0
  mp=$(sil_ext_mountpoint "$dir") || return 1
  case "$mp" in
    /|/System/Volumes/*) is_ext_mp=0 ;;
    *) case "$dir/" in "${mp%/}/"*) is_ext_mp=1 ;; esac ;;
  esac
  if [ "$is_ext_mp" = 1 ]; then
    rel=${dir#"${mp%/}"}
    # Check relative subpath components for Windows-unsafe names
    local rest=${rel#/}
    while [ -n "$rest" ]; do
      comp=${rest%%/*}
      sil_ext_component_unsafe "$comp" && { unsafe=1; break; }
      [ "$rest" = "$comp" ] && break
      rest=${rest#*/}
    done
    if [ "$unsafe" = 0 ] && [ -n "$rel" ]; then
      letter=$(sil_ext_letter_for "$mp" "$pfx") || return 1
      sil_ext_link_drive "$pfx" "$letter" "$mp" "$wine_bin" || return 1
      [ -d "$sil_ext_home/prefix-battlenet/dosdevices" ] &&
        sil_ext_link_drive "$sil_ext_home/prefix-battlenet" "$letter" "$mp" "" || true
      win_l=$(printf '%s' "$letter" | tr 'a-z' 'A-Z')
      win_path="${win_l}:$(printf '%s' "$rel" | tr '/' '\\')"
      printf '%s|%s|%s\n' "$letter" "$win_path" "$mp"
      return 0
    fi
  fi
  # Internal disk folder (outside drive_c) or unsafe subpath: map parent dir to
  # its own drive letter so Steam treats it as a distinct drive (D:\SteamLibrary).
  parent=$(dirname -- "$dir")
  base=$(basename -- "$dir")
  if [ -n "$parent" ] && [ "$parent" != "/" ] && ! sil_ext_component_unsafe "$base"; then
    letter=$(sil_ext_letter_for "$parent" "$pfx") || return 1
    sil_ext_link_drive "$pfx" "$letter" "$parent" "$wine_bin" || return 1
    win_l=$(printf '%s' "$letter" | tr 'a-z' 'A-Z')
    win_path="${win_l}:\\$base"
    printf '%s|%s|%s\n' "$letter" "$win_path" "$mp"
    return 0
  fi
  letter=$(sil_ext_letter_for "$dir" "$pfx") || return 1
  sil_ext_link_drive "$pfx" "$letter" "$dir" "$wine_bin" || return 1
  win_l=$(printf '%s' "$letter" | tr 'a-z' 'A-Z')
  printf '%s|%s|%s\n' "$letter" "${win_l}:\\" "$mp"
}

# Create <mac_lib_dir>/steamapps/common and <mac_lib_dir>/libraryfolder.vdf
# (preserving existing contentid if already present). Prints the contentid.
sil_ext_ensure_libraryfolder_vdf() {   # <mac_lib_dir> <label>
  local dir=${1%/} label=${2:-} vdf cid="" esc_label
  mkdir -p "$dir/steamapps/common" || return 1
  vdf="$dir/libraryfolder.vdf"
  if [ -f "$vdf" ]; then
    cid=$(/usr/bin/sed -n -E 's/^[[:space:]]*"contentid"[[:space:]]*"([0-9]+)"/\1/p' "$vdf" 2> /dev/null | head -1)
  fi
  if [ -z "$cid" ] || [ "$cid" = "0" ]; then
    cid=$(od -An -N7 -tu8 /dev/urandom 2> /dev/null | tr -d ' \n')
    [ -n "$cid" ] && [ "$cid" != "0" ] || cid=$(date +%s)0001
  fi
  if [ ! -f "$vdf" ]; then
    esc_label=$(printf '%s' "$label" | /usr/bin/sed 's/\\/\\\\/g; s/"/\\"/g')
    cat > "$vdf.sil-tmp" <<EOF && mv -f "$vdf.sil-tmp" "$vdf" || { rm -f "$vdf.sil-tmp"; return 1; }
"libraryfolder"
{
	"contentid"		"$cid"
	"label"		"$esc_label"
}
EOF
  fi
  printf '%s\n' "$cid"
}

# Collect installed apps in <mac_lib_dir>/steamapps/appmanifest_*.acf as
# "<appid>\t<size_on_disk>" lines.
sil_ext_scan_library_apps() {   # <mac_lib_dir>
  local dir=${1%/} f appid sz
  for f in "$dir"/steamapps/appmanifest_*.acf; do
    [ -f "$f" ] || continue
    appid=${f##*/appmanifest_}; appid=${appid%.acf}
    case "$appid" in *[!0-9]*|'') continue ;; esac
    sz=$(/usr/bin/sed -n -E 's/^[[:space:]]*"SizeOnDisk"[[:space:]]*"([0-9]+)"/\1/p' "$f" 2> /dev/null | head -1)
    printf '%s\t%s\n' "$appid" "${sz:-0}"
  done
}

# List entries from Steam's libraryfolders.vdf (prefers config/, falls back to
# steamapps/). Prints pipe-separated lines (so empty labels never collapse):
#   "<index>|<win_path>|<label>|<contentid>"
sil_ext_vdf_list() {   # <steamdir>
  local steamdir=$1 vdf=""
  if [ -f "$steamdir/config/libraryfolders.vdf" ]; then
    vdf="$steamdir/config/libraryfolders.vdf"
  elif [ -f "$steamdir/steamapps/libraryfolders.vdf" ]; then
    vdf="$steamdir/steamapps/libraryfolders.vdf"
  fi
  if [ -z "$vdf" ]; then
    printf '0|C:\\Program Files (x86)\\Steam||0\n'
    return 0
  fi
  /usr/bin/awk '
    function unesc(s,    out, i, c, n) {
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i < n) { i++; out = out substr(s, i, 1) }
        else out = out c
      }
      return out
    }
    function clean(s) { gsub(/\|/, " ", s); return s }
    function next_tok(    c, j, out, n) {
      n = length(buf)
      while (pos <= n) {
        c = substr(buf, pos, 1)
        if (c ~ /[ \t\r\n]/) { pos++; continue }
        if (c == "/" && substr(buf, pos, 2) == "//") {
          while (pos <= n && substr(buf, pos, 1) != "\n") pos++
          continue
        }
        if (c == "{" || c == "}") { pos++; tok_type = c; tok_val = c; return 1 }
        if (c == "\"") {
          pos++; out = ""
          while (pos <= n) {
            c = substr(buf, pos, 1)
            if (c == "\\" && pos < n) { out = out substr(buf, pos, 2); pos += 2 }
            else if (c == "\"") { pos++; break }
            else { out = out c; pos++ }
          }
          tok_type = "s"; tok_val = out; return 1
        }
        j = pos
        while (pos <= n && substr(buf, pos, 1) !~ /[ \t\r\n{}"]/) pos++
        tok_type = "s"; tok_val = substr(buf, j, pos - j); return 1
      }
      return 0
    }
    { buf = buf $0 "\n" }
    END {
      pos = 1
      if (!next_tok()) exit
      if (tolower(tok_val) != "libraryfolders") exit
      if (!next_tok() || tok_type != "{") exit
      while (next_tok()) {
        if (tok_type == "}") break
        key = tok_val
        if (!next_tok()) break
        if (tok_type == "{") {
          p = ""; lbl = ""; cid = "0"; depth = 1
          while (depth > 0 && next_tok()) {
            if (tok_type == "{") { depth++; continue }
            if (tok_type == "}") { depth--; continue }
            if (depth == 1) {
              k2 = tolower(tok_val)
              if (!next_tok()) break
              if (tok_type == "{") { depth++; continue }
              if (k2 == "path") p = unesc(tok_val)
              else if (k2 == "label") lbl = unesc(tok_val)
              else if (k2 == "contentid") cid = unesc(tok_val)
            }
          }
          if (key ~ /^[0-9]+$/ && p != "") {
            printf "%s|%s|%s|%s\n", key, clean(p), clean(lbl), clean(cid)
          }
        } else {
          # Legacy flat format: "1" "D:\\SteamLibrary"
          if (key ~ /^[0-9]+$/ && tok_val != "") {
            printf "%s|%s||0\n", key, clean(unesc(tok_val))
          }
        }
      }
    }
  ' "$vdf"
}

# Add (or verify existing) Steam library entry in <vdf_file> atomically.
# Preserves all existing entries, apps, and metadata untouched.
sil_ext_vdf_add() {   # <vdf_file> <win_path_single_bs> <label> <contentid> <totalsize> [apps_tsv]
  local vdf=$1 win_path=$2 label=${3:-} cid=${4:-0} totalsize=${5:-0} apps_tsv=${6:-} tmp dir
  dir=$(dirname -- "$vdf")
  mkdir -p "$dir" || return 1
  tmp=$(mktemp "$dir/.libraryfolders.XXXXXX") || return 1
  if [ ! -s "$vdf" ]; then
    SIL_WP="$win_path" SIL_LBL="$label" SIL_CID="$cid" SIL_TSZ="$totalsize" SIL_APPS="$apps_tsv" \
      /usr/bin/awk '
      function esc(s,    out, i, c, n) {
        out = ""; n = length(s)
        for (i = 1; i <= n; i++) {
          c = substr(s, i, 1)
          if (c == "\\") out = out "\\\\"
          else if (c == "\"") out = out "\\\""
          else out = out c
        }
        return out
      }
      BEGIN {
        wp = ENVIRON["SIL_WP"]; lbl = ENVIRON["SIL_LBL"]
        cid = ENVIRON["SIL_CID"]; tsz = ENVIRON["SIL_TSZ"]; apps_file = ENVIRON["SIL_APPS"]
        print "\"libraryfolders\""
        print "{"
        print "\t\"0\""
        print "\t{"
        print "\t\t\"path\"\t\t\"C:\\\\Program Files (x86)\\\\Steam\""
        print "\t\t\"label\"\t\t\"\""
        print "\t\t\"contentid\"\t\t\"0\""
        print "\t\t\"totalsize\"\t\t\"0\""
        print "\t\t\"update_clean_bytes_tally\"\t\t\"0\""
        print "\t\t\"time_last_update_corruption\"\t\t\"0\""
        print "\t\t\"apps\""
        print "\t\t{"
        print "\t\t}"
        print "\t}"
        print "\t\"1\""
        print "\t{"
        printf "\t\t\"path\"\t\t\"%s\"\n", esc(wp)
        printf "\t\t\"label\"\t\t\"%s\"\n", esc(lbl)
        printf "\t\t\"contentid\"\t\t\"%s\"\n", cid
        printf "\t\t\"totalsize\"\t\t\"%s\"\n", tsz
        print "\t\t\"update_clean_bytes_tally\"\t\t\"0\""
        print "\t\t\"time_last_update_corruption\"\t\t\"0\""
        print "\t\t\"apps\""
        print "\t\t{"
        if (apps_file != "") {
          while ((getline line < apps_file) > 0) {
            split(line, a, "\t")
            if (a[1] != "") printf "\t\t\t\"%s\"\t\t\"%s\"\n", a[1], (a[2] != "" ? a[2] : "0")
          }
          close(apps_file)
        }
        print "\t\t}"
        print "\t}"
        print "}"
      }
    ' > "$tmp" && mv -f "$tmp" "$vdf" || { rm -f "$tmp"; return 1; }
    return 0
  fi
  if SIL_WP="$win_path" SIL_LBL="$label" SIL_CID="$cid" SIL_TSZ="$totalsize" SIL_APPS="$apps_tsv" \
    /usr/bin/awk '
    function esc(s,    out, i, c, n) {
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else out = out c
      }
      return out
    }
    function unesc(s,    out, i, c, n) {
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i < n) { i++; out = out substr(s, i, 1) }
        else out = out c
      }
      return out
    }
    function normp(s,    out, i, c, n) {
      s = tolower(s)
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        out = out (c == "/" ? "\\" : c)
      }
      while (length(out) > 3 && substr(out, length(out), 1) == "\\") out = substr(out, 1, length(out) - 1)
      return out
    }
    function next_tok(    c, j, out, n) {
      n = length(buf)
      while (pos <= n) {
        c = substr(buf, pos, 1)
        if (c ~ /[ \t\r\n]/) { pos++; continue }
        if (c == "/" && substr(buf, pos, 2) == "//") {
          while (pos <= n && substr(buf, pos, 1) != "\n") pos++
          continue
        }
        tok_start = pos
        if (c == "{" || c == "}") { pos++; tok_type = c; tok_val = c; return 1 }
        if (c == "\"") {
          pos++; out = ""
          while (pos <= n) {
            c = substr(buf, pos, 1)
            if (c == "\\" && pos < n) { out = out substr(buf, pos, 2); pos += 2 }
            else if (c == "\"") { pos++; break }
            else { out = out c; pos++ }
          }
          tok_type = "s"; tok_val = out; return 1
        }
        j = pos
        while (pos <= n && substr(buf, pos, 1) !~ /[ \t\r\n{}"]/) pos++
        tok_type = "s"; tok_val = substr(buf, j, pos - j); return 1
      }
      return 0
    }
    { buf = buf $0 "\n" }
    END {
      wp = ENVIRON["SIL_WP"]; lbl = ENVIRON["SIL_LBL"]
      cid = ENVIRON["SIL_CID"]; tsz = ENVIRON["SIL_TSZ"]; apps_file = ENVIRON["SIL_APPS"]
      want = normp(wp)
      pos = 1; max_idx = -1; found = 0; close_pos = 0
      if (!next_tok() || tolower(tok_val) != "libraryfolders") exit 2
      if (!next_tok() || tok_type != "{") exit 2
      while (next_tok()) {
        if (tok_type == "}") { close_pos = tok_start; break }
        key = tok_val
        if (key ~ /^[0-9]+$/ && (key + 0) > max_idx) max_idx = key + 0
        if (!next_tok()) break
        if (tok_type == "{") {
          depth = 1
          while (depth > 0 && next_tok()) {
            if (tok_type == "{") { depth++; continue }
            if (tok_type == "}") { depth--; continue }
            if (depth == 1) {
              k2 = tolower(tok_val)
              if (!next_tok()) break
              if (tok_type == "{") { depth++; continue }
              if (k2 == "path" && normp(unesc(tok_val)) == want) found = 1
            }
          }
        } else {
          if (key ~ /^[0-9]+$/ && normp(unesc(tok_val)) == want) found = 1
        }
      }
      if (close_pos <= 0) exit 2
      if (found) {
        printf "%s", buf
        exit 0
      }
      prefix = substr(buf, 1, close_pos - 1)
      suffix = substr(buf, close_pos)
      if (length(prefix) > 0 && substr(prefix, length(prefix), 1) != "\n") prefix = prefix "\n"
      next_idx = max_idx + 1
      printf "%s", prefix
      printf "\t\"%d\"\n", next_idx
      printf "\t{\n"
      printf "\t\t\"path\"\t\t\"%s\"\n", esc(wp)
      printf "\t\t\"label\"\t\t\"%s\"\n", esc(lbl)
      printf "\t\t\"contentid\"\t\t\"%s\"\n", cid
      printf "\t\t\"totalsize\"\t\t\"%s\"\n", tsz
      printf "\t\t\"update_clean_bytes_tally\"\t\t\"0\"\n"
      printf "\t\t\"time_last_update_corruption\"\t\t\"0\"\n"
      printf "\t\t\"apps\"\n"
      printf "\t\t{\n"
      if (apps_file != "") {
        while ((getline line < apps_file) > 0) {
          split(line, a, "\t")
          if (a[1] != "") printf "\t\t\t\"%s\"\t\t\"%s\"\n", a[1], (a[2] != "" ? a[2] : "0")
        }
        close(apps_file)
      }
      printf "\t\t}\n"
      printf "\t}\n"
      printf "%s", suffix
    }
  ' "$vdf" > "$tmp"; then
    mv -f "$tmp" "$vdf" || { rm -f "$tmp"; return 1; }
  else
    rm -f "$tmp"
    return 1
  fi
}

# Remove a library entry from <vdf_file> by Windows path (never removes C:\Program
# Files (x86)\Steam or index 0) and re-index numeric keys sequentially (0, 1, 2...).
sil_ext_vdf_remove() {   # <vdf_file> <win_path_single_bs>
  local vdf=$1 win_path=$2 tmp dir
  [ -s "$vdf" ] || return 0
  dir=$(dirname -- "$vdf")
  tmp=$(mktemp "$dir/.libraryfolders.XXXXXX") || return 1
  if SIL_WP="$win_path" /usr/bin/awk '
    function unesc(s,    out, i, c, n) {
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i < n) { i++; out = out substr(s, i, 1) }
        else out = out c
      }
      return out
    }
    function normp(s,    out, i, c, n) {
      s = tolower(s)
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        out = out (c == "/" ? "\\" : c)
      }
      while (length(out) > 3 && substr(out, length(out), 1) == "\\") out = substr(out, 1, length(out) - 1)
      return out
    }
    function next_tok(    c, j, out, n) {
      n = length(buf)
      while (pos <= n) {
        c = substr(buf, pos, 1)
        if (c ~ /[ \t\r\n]/) { pos++; continue }
        if (c == "/" && substr(buf, pos, 2) == "//") {
          while (pos <= n && substr(buf, pos, 1) != "\n") pos++
          continue
        }
        tok_start = pos
        if (c == "{" || c == "}") { pos++; tok_end = pos - 1; tok_type = c; tok_val = c; return 1 }
        if (c == "\"") {
          pos++; out = ""
          while (pos <= n) {
            c = substr(buf, pos, 1)
            if (c == "\\" && pos < n) { out = out substr(buf, pos, 2); pos += 2 }
            else if (c == "\"") { pos++; break }
            else { out = out c; pos++ }
          }
          tok_end = pos - 1; tok_type = "s"; tok_val = out; return 1
        }
        j = pos
        while (pos <= n && substr(buf, pos, 1) !~ /[ \t\r\n{}"]/) pos++
        tok_end = pos - 1; tok_type = "s"; tok_val = substr(buf, j, pos - j); return 1
      }
      return 0
    }
    { buf = buf $0 "\n" }
    END {
      want = normp(ENVIRON["SIL_WP"])
      if (want == "c:\\program files (x86)\\steam") { printf "%s", buf; exit 0 }
      pos = 1; n_items = 0
      if (!next_tok() || tolower(tok_val) != "libraryfolders") exit 2
      if (!next_tok() || tok_type != "{") exit 2
      while (next_tok()) {
        if (tok_type == "}") break
        key = tok_val
        if (!next_tok()) break
        if (tok_type == "{") {
          b_start = tok_start
          depth = 1; entry_path = ""
          while (depth > 0 && next_tok()) {
            if (tok_type == "{") { depth++; continue }
            if (tok_type == "}") { depth--; if (depth == 0) b_end = tok_end; continue }
            if (depth == 1) {
              k2 = tolower(tok_val)
              if (!next_tok()) break
              if (tok_type == "{") { depth++; continue }
              if (k2 == "path") entry_path = unesc(tok_val)
            }
          }
          if (key ~ /^[0-9]+$/ && key != "0" && normp(entry_path) == want) continue
          n_items++
          item_is_num[n_items] = (key ~ /^[0-9]+$/) ? 1 : 0
          item_key[n_items] = key
          item_is_block[n_items] = 1
          item_body[n_items] = substr(buf, b_start, b_end - b_start + 1)
        } else {
          if (key ~ /^[0-9]+$/ && key != "0" && normp(unesc(tok_val)) == want) continue
          n_items++
          item_is_num[n_items] = (key ~ /^[0-9]+$/) ? 1 : 0
          item_key[n_items] = key
          item_is_block[n_items] = 0
          item_body[n_items] = tok_val
        }
      }
      print "\"libraryfolders\""
      print "{"
      idx = 0
      for (i = 1; i <= n_items; i++) {
        k = item_is_num[i] ? (idx++) : item_key[i]
        if (item_is_block[i]) {
          printf "\t\"%s\"\n\t%s\n", k, item_body[i]
        } else {
          printf "\t\"%s\"\t\t\"%s\"\n", k, item_body[i]
        }
      }
      print "}"
    }
  ' "$vdf" > "$tmp"; then
    mv -f "$tmp" "$vdf" || { rm -f "$tmp"; return 1; }
  else
    rm -f "$tmp"
    return 1
  fi
}

# --- Standalone CLI ----------------------------------------------------------

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  case "${1:-}" in
    sync)
      sil_ext_sync_prefix "${2:?prefix}" "${3:-}" ;;
    mounted)
      sil_ext_list_mounted_external ;;
    mount-info)
      sil_ext_mount_info "${2:?path}" ;;
    win-to-mac)
      sil_ext_win_to_mac "${2:?prefix}" "${3:?winpath}" ;;
    normalize-steam)
      sil_ext_normalize_steam_dir "${2:?dir}" ;;
    *)
      printf 'ERROR: usage: external-drives.sh sync <prefix> [wine] | mounted | mount-info <path> | win-to-mac <prefix> <winpath> | normalize-steam <dir>\n' >&2
      exit 1 ;;
  esac
fi
