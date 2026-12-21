# Siliconium: Windows paths for Mac folders, sourced by the kit's scripts.
#
# Windows (and .NET/Mono programs in particular, like Plutonium's installer)
# cannot use a folder whose name ends in a space or a dot, or holds one of
# < > : " | ? * \ — macOS allows all of them. "Z:\Users\me\Downloads\CoD \Games"
# is read as "...\CoD\Games", which does not exist, so Plutonium's installer
# crashed with DirectoryNotFoundException before its window opened.
#
# Black Ops II (T6) also truncates long .ipak paths (~167 chars when installed
# in prefix-steam's steamapps/common and passed to Plutonium's prefix via Z:\),
# leaving blank menus and crashing with "ipak file not found: base" (issue #3).
#
# sil_winpath maps unsafe or long directory paths (> 80 Windows chars) through
# a drive letter of the current $WINEPREFIX:
#   - unsafe ancestor: deepest unsafe folder ("P:\Games\World At War")
#   - inside $WINEPREFIX/drive_c: native "C:\..." (no extra drive letter)
#   - long Steam library game (.../steamapps/common/<Game>): steamapps/
#     grandparent when "<X>:\common\<Game>" fits within 80 chars (e.g.
#     "P:\common\Call of Duty Black Ops III") so clients like BOIII/Ezz that
#     walk two levels up for Workshop maps (../../workshop/content/311210) can
#     reach steamapps/workshop instead of stopping at the drive root (issue #6)
#   - other long directory outside drive_c: parent folder when "<X>:\<basename>"
#     fits within 80 chars, else the folder itself ("P:\").
# Wine matches drive roots by inode, so working directories follow.

# true when one path component cannot be represented on Windows
sil_component_unsafe() {
  case "$1" in
    *' '|*'.') [ "$1" != . ] && [ "$1" != .. ] ;;
    *[\<\>\:\"\|\?\*\\]*) return 0 ;;
    *) return 1 ;;
  esac
}

# the deepest unsafe ancestor (or the path itself) of an absolute path; empty if none
sil_unsafe_root() {
  local path=${1%/} prefix= rest comp root=
  rest=${path#/}
  while [ -n "$rest" ]; do
    comp=${rest%%/*}
    prefix="$prefix/$comp"
    sil_component_unsafe "$comp" && root=$prefix
    [ "$rest" = "$comp" ] && break
    rest=${rest#*/}
  done
  printf '%s' "$root"
}

# drive letter (lowercase, no colon) of $WINEPREFIX mapped to <dir>; makes one if needed
sil_drive_for() {
  [ -n "${WINEPREFIX:-}" ] || return 1
  local dir=$1 dd="$WINEPREFIX/dosdevices" l target
  [ -d "$dd" ] || return 1
  for l in p q r s t u v w x y o n m l k j i g; do
    target=$(readlink "$dd/$l:" 2>/dev/null) || continue
    [ "$target" = "$dir" ] && { printf '%s' "$l"; return 0; }
  done
  for l in p q r s t u v w x y o n m l k j i g; do
    [ -e "$dd/$l:" ] || [ -L "$dd/$l:" ] && continue
    ln -s "$dir" "$dd/$l:" 2>/dev/null || continue
    printf '%s' "$l"; return 0
  done
  return 1
}

# Rewrite saved Windows paths in Plutonium's config.json when a legacy drive
# letter mapped to .../steamapps/common is upgraded to .../steamapps.
sil_rewrite_plutonium_drive() {   # <config.json> <old_letter> <new_letter> <common_name>
  local cfg=$1 old_l=$2 new_l=$3 common=$4 old_u new_u tmp
  [ -f "$cfg" ] || return 0
  old_u=$(printf '%s' "$old_l" | tr '[:lower:]' '[:upper:]')
  new_u=$(printf '%s' "$new_l" | tr '[:lower:]' '[:upper:]')
  tmp=$(mktemp "$(dirname -- "$cfg")/.sil-config.XXXXXX") || return 0
  if awk -v old_l="$old_l" -v old_u="$old_u" -v new_u="$new_u" -v common="$common" '
    BEGIN {
      lcommon = tolower(common)
      nkeys = split("t4Path t5Path t6Path iw5Path", keys, " ")
      changed = 0
    }
    {
      line = $0
      for (ki = 1; ki <= nkeys; ki++) {
        kpat = "\"" keys[ki] "\""
        out = ""
        rest = line
        while ((p = index(rest, kpat)) > 0) {
          after_k = substr(rest, p + length(kpat))
          if (match(after_k, /^[[:space:]]*:[[:space:]]*"/)) {
            vstart = p + length(kpat) + RLENGTH
            val_and_more = substr(rest, vstart)
            vlen = -1
            esc = 0
            for (i = 1; i <= length(val_and_more); i++) {
              c = substr(val_and_more, i, 1)
              if (esc) { esc = 0; continue }
              if (c == "\\") { esc = 1; continue }
              if (c == "\"") { vlen = i - 1; break }
            }
            if (vlen >= 3) {
              val = substr(val_and_more, 1, vlen)
              d1 = substr(val, 1, 1)
              if (d1 == old_l || d1 == old_u) {
                if (substr(val, 2, 3) == ":\\\\") {
                  tail = substr(val, 5)
                  if (tolower(substr(tail, 1, length(common) + 2)) != lcommon "\\\\") {
                    val = new_u ":\\\\" common "\\\\" tail
                    changed = 1
                  }
                } else if (substr(val, 2, 2) == ":/") {
                  tail = substr(val, 4)
                  if (tolower(substr(tail, 1, length(common) + 1)) != lcommon "/") {
                    val = new_u ":/" common "/" tail
                    changed = 1
                  }
                }
              }
              out = out substr(rest, 1, vstart - 1) val "\""
              rest = substr(val_and_more, vlen + 2)
              continue
            }
          }
          out = out substr(rest, 1, p + length(kpat) - 1)
          rest = after_k
        }
        line = out rest
      }
      print line
    }
    END { exit(changed ? 0 : 2) }
  ' "$cfg" > "$tmp"; then
    chmod 600 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$cfg" || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
}

# Migrate legacy v1.4.2-v1.4.5 dosdevices symlinks pointing to .../steamapps/common
# up to .../steamapps so Wine does not resolve GetCurrentDirectoryW() through the
# deeper common/ drive and cut off ../../workshop/content/<appid> (issue #6).
sil_upgrade_steamapps_drive() {   # <common_dir> <steamapps_dir> <common_name>
  local common_dir=${1%/} gp_dir=${2%/} common_name=$3 dd l target gp_letter= new_l
  local pl_cfg gp_txt cur cur_lc old_l_lc new_u common_lc rest
  [ -n "${WINEPREFIX:-}" ] && [ -d "$WINEPREFIX/dosdevices" ] || return 0
  dd="$WINEPREFIX/dosdevices"
  common_lc=$(printf '%s' "$common_name" | tr '[:upper:]' '[:lower:]')
  for l in p q r s t u v w x y o n m l k j i g; do
    target=$(readlink "$dd/$l:" 2>/dev/null) || continue
    [ "${target%/}" = "$gp_dir" ] && { gp_letter=$l; break; }
  done
  for l in p q r s t u v w x y o n m l k j i g; do
    target=$(readlink "$dd/$l:" 2>/dev/null) || continue
    [ "${target%/}" = "$common_dir" ] || continue
    if [ -z "$gp_letter" ]; then
      ln -sfn "$gp_dir" "$dd/$l:" 2>/dev/null || continue
      gp_letter=$l
    else
      rm -f "$dd/$l:" 2>/dev/null || true
    fi
    new_l=$gp_letter
    pl_cfg="$WINEPREFIX/drive_c/users/crossover/AppData/Local/Plutonium/config.json"
    sil_rewrite_plutonium_drive "$pl_cfg" "$l" "$new_l" "$common_name"
    gp_txt="$WINEPREFIX/drive_c/users/crossover/AppData/Local/boiii/user/game_path.txt"
    if [ -f "$gp_txt" ]; then
      cur=$(tr -d '\r\n' < "$gp_txt" 2>/dev/null || true)
      cur_lc=$(printf '%s' "$cur" | tr '[:upper:]' '[:lower:]')
      old_l_lc=$(printf '%s' "$l" | tr '[:upper:]' '[:lower:]')
      new_u=$(printf '%s' "$new_l" | tr '[:lower:]' '[:upper:]')
      case "$cur_lc" in
        "$old_l_lc:\\$common_lc\\"*) ;;
        "$old_l_lc:/$common_lc/"*) ;;
        "$old_l_lc:\\"*)
          rest=${cur#??\\}
          printf '%s' "$new_u:\\$common_name\\$rest" > "$gp_txt" 2>/dev/null || true ;;
        "$old_l_lc:/"*)
          rest=${cur#??/}
          printf '%s' "$new_u:/$common_name/$rest" > "$gp_txt" 2>/dev/null || true ;;
      esac
    fi
  done
}

# Windows path of a Mac path, for the current $WINEPREFIX
sil_winpath() {
  local path=${1:-} root letter rest win c_root c_root_phys parent base parent_base gp gp_base parent_lc gp_lc
  [ "$path" != "/" ] && path=${path%/}
  root=$(sil_unsafe_root "$path")
  if [ -n "$root" ] && letter=$(sil_drive_for "$root"); then
    rest=${path#"$root"}
    rest=${rest//\//\\}
    win="$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]'):${rest:-\\}"
  elif [ -n "${WINEPREFIX:-}" ]; then
    c_root="${WINEPREFIX%/}/drive_c"
    case "$path/" in
      "$c_root/"*)
        rest=${path#"$c_root"}
        rest=${rest//\//\\}
        printf '%s' "C:${rest:-\\}"
        return 0 ;;
    esac
    if [ -d "$c_root" ]; then
      c_root_phys=$(cd -P -- "$c_root" 2>/dev/null && pwd -P || true)
      case "$path/" in
        "${c_root_phys:-/nonexistent}/"*)
          rest=${path#"$c_root_phys"}
          rest=${rest//\//\\}
          printf '%s' "C:${rest:-\\}"
          return 0 ;;
      esac
    fi
    win="Z:${path//\//\\}"
  else
    win="Z:${path//\//\\}"
  fi
  # Steam library layout (.../steamapps/common/<Game>): map steamapps/ (two
  # levels above the game) instead of steamapps/common/ so clients like
  # BOIII/Ezz can reach ../../workshop/content/<appid> while keeping short paths
  # for BO2's .ipak loader (e.g. Q:\common\Call of Duty Black Ops II, 35 chars).
  if [ -d "$path" ]; then
    parent=$(dirname -- "$path")
    base=$(basename -- "$path")
    if [ -n "$parent" ] && [ "$parent" != "/" ] && [ "$parent" != "$path" ] && [ -d "$parent" ]; then
      parent_base=$(basename -- "$parent")
      gp=$(dirname -- "$parent")
      gp_base=$(basename -- "$gp")
      parent_lc=$(printf '%s' "$parent_base" | tr '[:upper:]' '[:lower:]')
      gp_lc=$(printf '%s' "$gp_base" | tr '[:upper:]' '[:lower:]')
      if [ "$parent_lc" = common ] && [ "$gp_lc" = steamapps ] && [ -d "$gp" ] &&
         [ "$gp" != "/" ] && [ "$gp" != "$parent" ]; then
        sil_upgrade_steamapps_drive "$parent" "$gp" "$parent_base"
        if [ "${#win}" -gt 80 ] &&
           ! sil_component_unsafe "$parent_base" && ! sil_component_unsafe "$base" &&
           [ $(( ${#parent_base} + ${#base} + 4 )) -le 80 ] &&
           letter=$(sil_drive_for "$gp"); then
          printf '%s' "$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]'):\\$parent_base\\$base"
          return 0
        fi
      fi
    fi
  fi
  # Shorten long directory paths (e.g. Steam Library games accessed from
  # Plutonium's prefix via Z:\Users\<user>\Library\Application Support\...)
  # so engines with fixed path buffers (such as BO2's .ipak loader) always
  # receive a short Windows path.
  if [ "${#win}" -gt 80 ] && [ -d "$path" ]; then
    parent=$(dirname -- "$path")
    base=$(basename -- "$path")
    if [ -n "$parent" ] && [ "$parent" != "/" ] && [ "$parent" != "$path" ] && [ -d "$parent" ] &&
       ! sil_component_unsafe "$base" && [ $(( ${#base} + 3 )) -le 80 ] &&
       letter=$(sil_drive_for "$parent"); then
      printf '%s' "$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]'):\\$base"
      return 0
    fi
    if letter=$(sil_drive_for "$path"); then
      printf '%s' "$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]'):\\"
      return 0
    fi
  fi
  printf '%s' "$win"
}
