# Shared by the Steam client and game launchers. The client runs from its
# own Steam folder. A web helper (or another profile) cannot sign in for it.
STEAM_CLIENT_PID=
STEAM_CLIENT_ETIME=

steam_client_running() {
  local pid etime cwd
  STEAM_CLIENT_PID=
  STEAM_CLIENT_ETIME=
  while read -r pid etime; do
    [ -n "$pid" ] || continue
    cwd=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
    if [ -n "$cwd" ] && [ "$cwd" -ef "$steamdir" ]; then
      STEAM_CLIENT_PID=$pid
      STEAM_CLIENT_ETIME=$etime
      return 0
    fi
  done < <(ps -axww -o pid=,etime=,comm= | LC_ALL=C awk '
    tolower($0) ~ /[[:space:]\\\/]steam[.]exe$/ {
      if ($2 ~ /^([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+$/) print $1, $2
      else print $1, ""
    }')
  return 1
}

steam_etime_seconds() {
  local e=${1:-} days=0 hrs=0 mins=0 secs=0 rest
  [ -n "$e" ] || return 1
  case "$e" in
    *-*)
      days=${e%%-*}
      rest=${e#*-}
      ;;
    *)
      rest=$e
      ;;
  esac
  case "$rest" in
    *:*:*)
      hrs=${rest%%:*}
      rest=${rest#*:}
      mins=${rest%%:*}
      secs=${rest#*:}
      ;;
    *:*)
      mins=${rest%%:*}
      secs=${rest#*:}
      ;;
    *) return 1 ;;
  esac
  case "$days$hrs$mins$secs" in ''|*[!0-9]*) return 1 ;; esac
  printf '%d\n' $(( (10#$days * 86400) + (10#$hrs * 3600) + (10#$mins * 60) + 10#$secs ))
}

# A connection history can contain both a successful login and a later
# logout or fresh startup. Only the last state in this session counts.
# Handle log rotation.
steam_connection_mark() {
  stat -f '%i:%z' "$steamdir/logs/connection_log.txt" 2>/dev/null || printf '0:0\n'
}

steam_record_session_mark() {
  local mark_file
  [ -n "${home:-}" ] || return 0
  mark_file="$home/cache/steam-session.mark"
  mkdir -p "$home/cache" 2>/dev/null || return 0
  steam_connection_mark > "$mark_file" 2>/dev/null || true
}

steam_clear_session_mark() {
  [ -n "${home:-}" ] || return 0
  rm -f "$home/cache/steam-session.mark" 2>/dev/null || true
}

steam_session_mark() {
  local mark_file mark=""
  if [ -n "${home:-}" ]; then
    mark_file="$home/cache/steam-session.mark"
    if [ -f "$mark_file" ]; then
      IFS= read -r mark < "$mark_file" 2>/dev/null || mark=""
    fi
  fi
  case "$mark" in
    *[!0-9:]*|''|*:*:*|:*|*:) mark="0:0" ;;
    *:*) ;;
    *) mark="0:0" ;;
  esac
  printf '%s\n' "$mark"
}

steam_logged_on() {
  local from=${1:-0:0} min_ts=${2:-} now offset=0
  if [ "$from" != 0:0 ]; then
    now=$(steam_connection_mark)
    if [ "${from%:*}" = "${now%:*}" ] && [ "${now#*:}" -ge "${from#*:}" ]; then
      offset=${from#*:}
    fi
  fi
  LC_ALL=C tail -c "+$((offset + 1))" "$steamdir/logs/connection_log.txt" 2>/dev/null |
    LC_ALL=C awk -v min_ts="$min_ts" '
      {
        low = tolower($0)
        if ($0 ~ /^\[[^]]+\] \[[a-zA-Z ]+,/) {
          if ($0 ~ /^\[[^]]+\] \[Logged On,/) {
            ts = $0
            sub(/^\[/, "", ts)
            sub(/\].*$/, "", ts)
            if (min_ts != "" && ts ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ && ts < min_ts) {
              ok = 0
            } else {
              ok = 1
            }
          } else {
            ok = 0
          }
        } else if (low ~ /^\[[^]]+\] (\[[0-9]+,[0-9]+\] )?(log session started|startup([^a-z0-9]|$)|connect\(\)|connecting([^a-z0-9]|$)|disconnected([^a-z0-9]|$)|logging off([^a-z0-9]|$)|logged off([^a-z0-9]|$))/) {
          ok = 0
        }
      }
      END { exit !ok }'
}

# Readiness check scoped to the currently running Steam.exe session:
# rejects historical connection_log.txt entries written before Steam started
# (using recorded launch offset, process start time vs log mtime, and log timestamps).
steam_session_logged_on() {
  local from=${1:-} age now_sec proc_start log_mtime min_ts=""
  [ -n "$from" ] || from=$(steam_session_mark)
  if [ -n "${STEAM_CLIENT_ETIME:-}" ]; then
    if age=$(steam_etime_seconds "$STEAM_CLIENT_ETIME"); then
      log_mtime=$(stat -f '%m' "$steamdir/logs/connection_log.txt" 2>/dev/null || echo 0)
      now_sec=$(date +%s)
      proc_start=$((now_sec - age))
      if [ "${log_mtime:-0}" -lt $((proc_start - 1)) ]; then
        return 1
      fi
      min_ts=$(date -r $((proc_start - 2)) '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)
    fi
  fi
  steam_logged_on "$from" "$min_ts"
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
