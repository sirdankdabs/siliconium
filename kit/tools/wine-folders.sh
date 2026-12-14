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

sil_picker_folders() {
  local prefix=$1 mac=$HOME desk="$1/drive_c/users/crossover/Desktop"
  case "${SIL_PICKER_DOWNLOADS:-}" in
    /*/Downloads) [ -d "$SIL_PICKER_DOWNLOADS" ] && mac=${SIL_PICKER_DOWNLOADS%/Downloads} ;;
  esac
  if [ -d "$desk" ] && [ ! -L "$desk" ]; then
    sil_picker_link "$desk/Mac Home" "$mac" "$HOME"
    sil_picker_link "$desk/Downloads" "$mac/Downloads" "$HOME/Downloads"
    sil_picker_link "$desk/Documents" "$mac/Documents" "$HOME/Documents"
    sil_picker_link "$desk/My Mac Desktop" "$mac/Desktop" "$HOME/Desktop"
  fi
  if [ -d "$prefix/dosdevices" ]; then
    sil_picker_link "$prefix/dosdevices/h:" "$mac" "$HOME"
  fi
}
