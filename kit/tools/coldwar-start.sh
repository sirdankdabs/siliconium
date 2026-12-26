# Only the empty marker left after an interrupted Cold War session indicates
# the previous launch did not reach normal shutdown. Leave user settings alone.
coldwar_keep_settings() {
  local marker="$1/BlackOpsColdWar.start"
  [ "${COLDWAR_KEEP_SETTINGS:-1}" = 1 ] || return 0
  [ -f "$marker" ] && [ ! -L "$marker" ] && [ ! -s "$marker" ] || return 0
  if /usr/sbin/lsof -t "$marker" >/dev/null 2>&1; then return 0; fi
  if /bin/rm -- "$marker" 2>/dev/null; then
    echo "==> Keeping Cold War settings after an interrupted session"
  else
    echo "==> Cannot clear the Cold War startup marker. Select Ignore to keep settings."
  fi
}

# ps -o comm reports the executable, sometimes with trailing whitespace.
# Ignore the separate crash handler and other titles.
coldwar_process_list() {
  LC_ALL=C awk '{
    sub(/[[:space:]]+$/, "")
    sub(/^.*[\\\/]/, "")
    if (tolower($0) == "blackopscoldwar.exe") found=1
  } END { exit !found }'
}

# Wine tasklist reports only this prefix. Match the executable column, ignoring
# the case, localized column headers and spacing between columns.
coldwar_t9_list() {
  LC_ALL=C awk 'tolower($1) == "t9modmanager.exe" { found=1 } END { exit !found }'
}

# The shell receives only the low byte of a Windows exit status. Require the
# matching Wine diagnostic before identifying a specific Windows exception.
coldwar_exit_reason() {
  if [ "$1" = 29 ] && grep -qi 'Unhandled illegal instruction' "$2"; then
    echo "Cold War stopped with an illegal instruction (0xC000001D) in Wine ARM64. See logs/coldwar/latest.log."
  elif [ "$1" = 67 ]; then
    if grep -Fq 'waiting for user confirmation in Steam' "$2" 2>/dev/null; then
      echo "Steam is waiting for you to accept a Cold War prompt (such as the EULA) before launching. Check Steam's window or launch Cold War once from Steam, then try again. See logs/coldwar/latest.log."
    elif grep -Fq 'Cold War Steam applaunch failed:' "$2" 2>/dev/null; then
      echo "Steam could not launch BlackOpsColdWar.exe. Open Steam in Steam Library to make sure Cold War is owned, updated, and has free disk space, then try again. See logs/coldwar/latest.log."
    else
      echo "Steam did not start BlackOpsColdWar.exe. Open Steam in Steam Library to make sure Cold War is updated and ready, then try again. See logs/coldwar/latest.log."
    fi
  elif grep -qi 'could not start CrossArchitecture' "$2"; then
    echo "Apple CrossArchitecture could not start. Check the GPTK 4 import in Cold War settings."
  else
    echo "Cold War exited with code $1. See logs/coldwar/latest.log."
  fi
}
