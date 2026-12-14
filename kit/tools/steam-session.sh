# Shared by the Steam client and game launchers. The client runs from its
# own Steam folder. A web helper (or another profile) cannot sign in for it.
steam_client_running() {
  local pid cwd
  while read -r pid; do
    [ -n "$pid" ] || continue
    cwd=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
    [ -n "$cwd" ] && [ "$cwd" -ef "$steamdir" ] && return 0
  done < <(ps -axww -o pid=,comm= | LC_ALL=C awk '
    tolower($0) ~ /[[:space:]\\\/]steam[.]exe$/ { print $1 }')
  return 1
}

# A connection history can contain both a successful login and a later
# logout. Only the last state in this session counts. Handle log rotation.
steam_connection_mark() {
  stat -f '%i:%z' "$steamdir/logs/connection_log.txt" 2>/dev/null || printf '0:0\n'
}

steam_logged_on() {
  local from=${1:-0:0} now offset=0
  if [ "$from" != 0:0 ]; then
    now=$(steam_connection_mark)
    if [ "${from%:*}" = "${now%:*}" ] && [ "${now#*:}" -ge "${from#*:}" ]; then
      offset=${from#*:}
    fi
  fi
  LC_ALL=C tail -c "+$((offset + 1))" "$steamdir/logs/connection_log.txt" 2>/dev/null |
    LC_ALL=C awk '/^\[[^]]+\] \[[a-zA-Z ]+,/ { ok = ($0 ~ /^\[[^]]+\] \[Logged On,/) }
                   END { exit !ok }'
}

steam_ready() {
  steam_logged_on "${1:-0:0}" && steam_client_running
}

steam_wait_login() {
  local from=$1 tries=$2 n missing=0
  for ((n=0; n<tries; n++)); do
    steam_ready "$from" && return 0
    # Allow Steam's updater to relaunch, but don't spin for three minutes
    # if the client has already exited.
    if [ $((n % 4)) = 3 ]; then
      if steam_client_running; then missing=0; else missing=$((missing+1)); fi
      [ "$missing" -lt 5 ] || return 1
    fi
    sleep 0.5
  done
  return 1
}
