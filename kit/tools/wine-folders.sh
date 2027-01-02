# Folder shortcuts for Windows dialogs that open on the Wine desktop.
# In a preview, HOME is disposable. Use the same explicit Downloads location
# as the macOS picker. Keep existing folders and unrelated shortcuts intact.
sil_picker_link() {  # destination, target, previously managed target
  local dest=$1 target=$2 previous=$3
  [ -d "$target" ] || return 0
  if [ -L "$dest" ]; then
    [ -n "$previous" ] && [ "$(readlink "$dest")" = "$previous" ] && [ "$previous" != "$target" ] || return 0
    ln -sfn "$target" "$dest"
  elif [ ! -e "$dest" ]; then
    ln -s "$target" "$dest"
  fi
}

sil_picker_sync_external_drives() {  # desktop_dir
  local desk=$1 ext_dir="$1/External Drives"
  local tools_dir="" mp="" fs="" entry="" cur_t="" vname="" found=0
  local ext_vols=()

  if ! declare -F sil_ext_list_mounted_external >/dev/null 2>&1; then
    if [ -n "${kit:-}" ] && [ -f "$kit/tools/external-drives.sh" ]; then
      . "$kit/tools/external-drives.sh"
    else
      tools_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)
      [ -n "$tools_dir" ] && [ -f "$tools_dir/external-drives.sh" ] && . "$tools_dir/external-drives.sh"
    fi
  fi

  if declare -F sil_ext_list_mounted_external >/dev/null 2>&1; then
    while IFS=$'\t' read -r mp fs; do
      [ -n "$mp" ] && [ -d "$mp" ] && ext_vols+=("$mp")
    done < <(sil_ext_list_mounted_external 2>/dev/null || true)
  fi

  # Never overwrite a symlink or regular file named "External Drives".
  if [ -L "$ext_dir" ] || { [ -e "$ext_dir" ] && [ ! -d "$ext_dir" ]; }; then
    return 0
  fi

  # Prune stale symlinks pointing to unmounted or missing volumes (never touch non-symlinks).
  if [ -d "$ext_dir" ]; then
    for entry in "$ext_dir"/*; do
      [ -L "$entry" ] || continue
      cur_t=$(readlink "$entry" 2>/dev/null || true)
      found=0
      if [ -n "$cur_t" ] && [ -d "$cur_t" ] && [ "${#ext_vols[@]}" -gt 0 ]; then
        for mp in "${ext_vols[@]}"; do
          if [ "${cur_t%/}" = "${mp%/}" ]; then
            found=1
            break
          fi
        done
      fi
      if [ "$found" = 0 ]; then
        rm -f "$entry" 2>/dev/null || true
      fi
    done
  fi

  if [ "${#ext_vols[@]}" -gt 0 ]; then
    mkdir -p "$ext_dir" 2>/dev/null || return 0
    for mp in "${ext_vols[@]}"; do
      vname=$(basename -- "${mp%/}")
      case "$vname" in ""|"/"|"."|"..") continue ;; esac
      if [ -L "$ext_dir/$vname" ]; then
        cur_t=$(readlink "$ext_dir/$vname" 2>/dev/null || true)
        [ "${cur_t%/}" = "${mp%/}" ] || ln -sfn "$mp" "$ext_dir/$vname"
      elif [ ! -e "$ext_dir/$vname" ]; then
        ln -s "$mp" "$ext_dir/$vname"
      fi
    done
  fi

  if [ -d "$ext_dir" ] && [ ! -L "$ext_dir" ]; then
    rmdir "$ext_dir" 2>/dev/null || true
  fi
}

sil_picker_folders() {
  local prefix=$1 mac=$HOME udir="" ubase="" ulow="" desk="" h_link="" h_cur=""
  case "${SIL_PICKER_DOWNLOADS:-}" in
    /*/Downloads) [ -d "$SIL_PICKER_DOWNLOADS" ] && mac=${SIL_PICKER_DOWNLOADS%/Downloads} ;;
  esac
  if [ -d "$prefix/drive_c/users" ] && [ ! -L "$prefix/drive_c/users" ]; then
    for udir in "$prefix/drive_c/users"/*; do
      [ -d "$udir" ] && [ ! -L "$udir" ] || continue
      ubase=${udir##*/}
      ulow=$(printf '%s' "$ubase" | tr '[:upper:]' '[:lower:]')
      case "$ulow" in
        .*|public|default|"default user"|"all users") continue ;;
      esac
      desk="$udir/Desktop"
      if [ -d "$desk" ] && [ ! -L "$desk" ]; then
        sil_picker_link "$desk/Mac Home" "$mac" "$HOME"
        sil_picker_link "$desk/Downloads" "$mac/Downloads" "$HOME/Downloads"
        sil_picker_link "$desk/Documents" "$mac/Documents" "$HOME/Documents"
        sil_picker_link "$desk/My Mac Desktop" "$mac/Desktop" "$HOME/Desktop"
        sil_picker_sync_external_drives "$desk"
      fi
    done
  fi
  if [ -d "$prefix/dosdevices" ] && [ ! -L "$prefix/dosdevices" ]; then
    h_link="$prefix/dosdevices/h:"
    sil_picker_link "$h_link" "$mac" "$HOME"
    if [ -L "$h_link" ] || [ -e "$h_link" ]; then
      [ -L "$h_link" ] && h_cur=$(readlink "$h_link" 2>/dev/null || true)
      if [ "${h_cur%/}" != "${mac%/}" ] && [ "${h_cur%/}" != "${HOME%/}" ]; then
        sil_picker_link "$prefix/dosdevices/u:" "$mac" "$HOME"
      fi
    fi
  fi
}
