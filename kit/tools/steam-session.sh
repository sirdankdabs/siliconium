# Shared by the Steam client and game launchers. The client runs from its
# own Steam folder. A web helper (or another profile) cannot sign in for it.
STEAM_CLIENT_PID=
STEAM_CLIENT_ETIME=
STEAM_PREFIX_PROC_PID=
STEAM_PREFIX_PROC_NAME=

steam_path_in_scope() {
  local cwd=${1:-} steam_real=${2:-} prefix_real=${3:-} cwd_real=""
  [ -n "$cwd" ] || return 1
  if [ -e "$steamdir" ] && [ "$cwd" -ef "$steamdir" ]; then
    return 0
  fi
  if [ -d "$cwd" ]; then
    cwd_real=$(cd -P -- "$cwd" 2>/dev/null && pwd -P) || cwd_real=$cwd
  else
    cwd_real=$cwd
  fi
  if [ -n "$steam_real" ]; then
    case "${cwd_real%/}/" in
      "${steam_real%/}/"*) return 0 ;;
    esac
  fi
  if [ -n "$prefix_real" ]; then
    case "${cwd_real%/}/" in
      "${prefix_real%/}/"*) return 0 ;;
    esac
  fi
  return 1
}

# Check whether a PID is still present in the process table (works for both real
# macOS PIDs and mocked ps tables in unit tests). Never exits early inside awk
# so large process tables cannot trigger SIGPIPE under pipefail.
# Returns: 0 = still present, 1 = absent, 2 = ps probe failed.
steam_ps_has_pid() {
  local target=${1:-} ps_pids rc=0
  case "$target" in ''|*[!0-9]*) return 2 ;; esac
  ps_pids=$(ps -axww -o pid= 2>/dev/null) || return 2
  printf '%s\n' "$ps_pids" | LC_ALL=C awk -v t="$target" '
    $1 == t { found = 1 }
    END { exit (found ? 0 : 1) }
  ' || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  return 2
}

# Inspect a single PID's macOS BSD process state via `ps -p <pid> -o stat=`.
# Prints "zombie" (first char Z: dead/reaped-pending), "exiting" (contains E:
# P_WEXIT kernel teardown where cwd/FDs are already closed), or "other" (live
# process or non-stat mock ps output).
steam_ps_pid_state() {
  local target=${1:-} st_out=""
  case "$target" in ''|*[!0-9]*) printf 'other\n'; return 0 ;; esac
  st_out=$(ps -p "$target" -o stat= 2>/dev/null) || { printf 'other\n'; return 0; }
  printf '%s\n' "$st_out" | LC_ALL=C awk '
    { lines++; line = $0 }
    END {
      if (lines == 1) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
        if (line ~ /^[A-Za-z][A-Za-z0-9+<>=]*$/) {
          if (substr(line, 1, 1) == "Z") { print "zombie"; exit 0 }
          if (index(line, "E") > 0) { print "exiting"; exit 0 }
        }
      }
      print "other"
    }'
}

# Positive, prefix-scoped check for Steam.exe AND all Steam helper processes
# inside this prefix ($steamdir / $WINEPREFIX).
# Returns:
#   0 = at least one prefix-scoped Steam process is running
#   1 = positively confirmed zero prefix-scoped Steam processes remain
#   2 = probe error (ps or lsof failed on a live candidate); callers MUST fail safely
steam_prefix_processes_state() {
  local ps_out candidates pid etime proc_name lsof_out lsof_rc cwd alive_rc pstate
  local steam_real="" prefix_real="" found_pid="" found_name="" found_client_pid="" found_client_etime=""
  STEAM_PREFIX_PROC_PID=
  STEAM_PREFIX_PROC_NAME=
  STEAM_CLIENT_PID=
  STEAM_CLIENT_ETIME=

  ps_out=$(ps -axww -o pid=,etime=,args= 2>/dev/null) || return 2
  candidates=$(printf '%s\n' "$ps_out" | LC_ALL=C awk '
    {
      low = tolower($0)
      if (low ~ /(^|[[:space:]\\\/])(steam|steamwebhelper|steamservice|steamerrorreporter|steamcmd|gameoverlayui|streaming_client|gldriverquery|vulkandriverquery|write_mini_dump)[.]exe([[:space:]]|$)/) {
        pid = $1
        et = ""
        if ($2 ~ /^([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+$/) {
          et = $2
        }
        if (low ~ /(^|[[:space:]\\\/])steam[.]exe([[:space:]]|$)/) pname = "steam.exe"
        else pname = "steam-helper"
        printf "%s|%s|%s\n", pid, et, pname
      }
    }') || return 2

  [ -n "$candidates" ] || return 1

  [ -d "$steamdir" ] && steam_real=$(cd -P -- "$steamdir" 2>/dev/null && pwd -P || true)
  [ -n "${WINEPREFIX:-}" ] && [ -d "$WINEPREFIX" ] && prefix_real=$(cd -P -- "$WINEPREFIX" 2>/dev/null && pwd -P || true)

  while IFS='|' read -r pid etime proc_name; do
    [ -n "$pid" ] || continue
    lsof_rc=0
    lsof_out=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null) || lsof_rc=$?
    cwd=$(printf '%s\n' "$lsof_out" | LC_ALL=C awk '/^n/ && !seen { print substr($0, 2); seen = 1 }')
    if [ "$lsof_rc" -ne 0 ] || [ -z "$cwd" ]; then
      alive_rc=0
      steam_ps_has_pid "$pid" || alive_rc=$?
      if [ "$alive_rc" -eq 1 ]; then
        continue
      fi
      if [ "$alive_rc" -ne 0 ]; then
        return 2
      fi
      # Dead zombies (Z) have already exited; mid-exit processes (E / P_WEXIT)
      # have closed their cwd vnode in the kernel and should wait another poll
      # instead of triggering a false process-inspection failure.
      pstate=$(steam_ps_pid_state "$pid")
      if [ "$pstate" = "zombie" ]; then
        continue
      fi
      if [ "$pstate" = "exiting" ]; then
        if [ -z "$found_pid" ]; then
          found_pid=$pid
          found_name=$proc_name
        fi
        if [ "$proc_name" = "steam.exe" ] && [ -z "$found_client_pid" ]; then
          found_client_pid=$pid
          found_client_etime=$etime
        fi
        continue
      fi
      # Brief retry catches a helper exiting in the race window between ps and lsof.
      if [ "${SIL_STEAM_LSOF_RETRY:-1}" != 0 ]; then
        sleep 0.05
        lsof_rc=0
        lsof_out=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null) || lsof_rc=$?
        cwd=$(printf '%s\n' "$lsof_out" | LC_ALL=C awk '/^n/ && !seen { print substr($0, 2); seen = 1 }')
        if [ "$lsof_rc" -ne 0 ] || [ -z "$cwd" ]; then
          alive_rc=0
          steam_ps_has_pid "$pid" || alive_rc=$?
          if [ "$alive_rc" -eq 1 ]; then
            continue
          fi
          if [ "$alive_rc" -eq 0 ]; then
            pstate=$(steam_ps_pid_state "$pid")
            if [ "$pstate" = "zombie" ]; then
              continue
            fi
            if [ "$pstate" = "exiting" ]; then
              if [ -z "$found_pid" ]; then
                found_pid=$pid
                found_name=$proc_name
              fi
              if [ "$proc_name" = "steam.exe" ] && [ -z "$found_client_pid" ]; then
                found_client_pid=$pid
                found_client_etime=$etime
              fi
              continue
            fi
          fi
          return 2
        fi
      else
        return 2
      fi
    fi
    if steam_path_in_scope "$cwd" "$steam_real" "$prefix_real"; then
      if [ -z "$found_pid" ]; then
        found_pid=$pid
        found_name=$proc_name
      fi
      if [ "$proc_name" = "steam.exe" ] && [ -z "$found_client_pid" ]; then
        found_client_pid=$pid
        found_client_etime=$etime
      fi
    fi
  done <<< "$candidates"

  if [ -n "$found_client_pid" ]; then
    STEAM_CLIENT_PID=$found_client_pid
    STEAM_CLIENT_ETIME=$found_client_etime
    STEAM_PREFIX_PROC_PID=$found_client_pid
    STEAM_PREFIX_PROC_NAME="steam.exe"
    return 0
  fi
  if [ -n "$found_pid" ]; then
    STEAM_PREFIX_PROC_PID=$found_pid
    STEAM_PREFIX_PROC_NAME=$found_name
    return 0
  fi
  return 1
}

steam_client_running() {
  local ps_out candidates pid etime cwd lsof_out lsof_rc
  STEAM_CLIENT_PID=
  STEAM_CLIENT_ETIME=
  ps_out=$(ps -axww -o pid=,etime=,comm= 2>/dev/null) || return 2
  candidates=$(printf '%s\n' "$ps_out" | LC_ALL=C awk '
    tolower($0) ~ /[[:space:]\\\/]steam[.]exe([[:space:]]|$)/ {
      if ($2 ~ /^([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+$/) print $1, $2
      else print $1, ""
    }') || return 2
  [ -n "$candidates" ] || return 1
  while read -r pid etime; do
    [ -n "$pid" ] || continue
    lsof_rc=0
    lsof_out=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null) || lsof_rc=$?
    [ "$lsof_rc" -eq 0 ] || continue
    cwd=$(printf '%s\n' "$lsof_out" | LC_ALL=C awk '/^n/ && !seen { print substr($0, 2); seen = 1 }')
    if [ -n "$cwd" ] && [ "$cwd" -ef "$steamdir" ]; then
      STEAM_CLIENT_PID=$pid
      STEAM_CLIENT_ETIME=$etime
      return 0
    fi
  done <<< "$candidates"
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
  local pid=${1:-0} mark_file conn now_sec
  [ -n "${home:-}" ] || return 0
  mark_file="$home/cache/steam-session.mark"
  mkdir -p "$home/cache" 2>/dev/null || return 0
  conn=$(steam_connection_mark)
  now_sec=$(date +%s 2>/dev/null || echo 0)
  printf '%s:%s:%s\n' "$conn" "$now_sec" "$pid" > "$mark_file" 2>/dev/null || true
}

steam_clear_session_mark() {
  [ -n "${home:-}" ] || return 0
  rm -f "$home/cache/steam-session.mark" 2>/dev/null || true
}

# Returns normalized "<inode>:<size>:<epoch>:<pid>" when a trustworthy launch
# marker exists, or empty string (exit 1) when no valid launch marker exists.
# Never falls back to "0:0" on missing or corrupt markers.
steam_session_mark() {
  local mark_file raw="" f1="" f2="" f3="" f4="" extra=""
  if [ -n "${home:-}" ]; then
    mark_file="$home/cache/steam-session.mark"
    if [ -f "$mark_file" ] && [ ! -L "$mark_file" ]; then
      IFS= read -r raw < "$mark_file" 2>/dev/null || raw=""
    fi
  fi
  [ -n "$raw" ] || return 1
  IFS=':' read -r f1 f2 f3 f4 extra <<< "$raw"
  [ -z "$extra" ] || return 1
  case "$f1" in ''|*[!0-9]*) return 1 ;; esac
  case "$f2" in ''|*[!0-9]*) return 1 ;; esac
  if [ -n "$f3" ]; then
    case "$f3" in *[!0-9]*) return 1 ;; esac
  else
    f3=0
  fi
  if [ -n "$f4" ]; then
    case "$f4" in *[!0-9]*) return 1 ;; esac
  else
    f4=0
  fi
  # Reject bare 0:0 and unassociated legacy 2-field markers (no epoch and no PID):
  # without launch timestamp or PID attribution they are ambiguous and must not
  # be blindly bound to the current Steam.exe PID.
  if [ "$f3" -eq 0 ] && [ "$f4" -eq 0 ]; then
    return 1
  fi
  if [ "$f1" = "0" ] && [ "$f3" = "0" ]; then
    return 1
  fi
  printf '%s:%s:%s:%s\n' "$f1" "$f2" "$f3" "$f4"
  return 0
}

steam_logged_on() {
  local from=${1:-0:0} min_ts=${2:-} strict_ts=${3:-0} now offset=0
  if [ "$from" != 0:0 ]; then
    now=$(steam_connection_mark)
    if [ "${from%:*}" = "${now%:*}" ] && [ "${now#*:}" -ge "${from#*:}" ]; then
      offset=${from#*:}
    elif [ "$#" -ge 2 ]; then
      # Log rotated or truncated between outer offset validation and inner consumption:
      # falling back to byte offset 0 MUST enforce strict >= min_ts timestamps (STEAM-1-A).
      strict_ts=1
    fi
  fi
  if [ "$strict_ts" = "1" ]; then
    case "$min_ts" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]" "[0-9][0-9]:[0-9][0-9]:[0-9][0-9]) ;;
      *) return 1 ;;
    esac
  fi
  LC_ALL=C tail -c "+$((offset + 1))" "$steamdir/logs/connection_log.txt" 2>/dev/null |
    LC_ALL=C awk -v min_ts="$min_ts" -v strict_ts="$strict_ts" '
      {
        low = tolower($0)
        if ($0 ~ /^\[[^]]+\] \[[a-zA-Z ]+,/) {
          if ($0 ~ /^\[[^]]+\] \[Logged On,/) {
            ts = $0
            sub(/^\[/, "", ts)
            sub(/\].*$/, "", ts)
            is_date = (ts ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/)
            if (min_ts != "") {
              if (is_date) {
                ok = (ts >= min_ts) ? 1 : 0
              } else {
                ok = (strict_ts == 1) ? 0 : 1
              }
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
# requires trustworthy current-session evidence (a recorded launch marker bound
# to the current client instance OR a valid process start time with >= start_epoch
# log mtime and timestamp). Treats missing or ambiguous evidence as pending (1)
# and refreshes attribution when Steam.exe restarts with a new PID.
steam_session_logged_on() {
  local explicit_mark=${1:-} raw_mark="" from_file=0
  local m_inode=0 m_size=0 m_epoch=0 m_pid=0 extra=""
  local has_mark=0 has_proc_age=0 age=0 now_sec=0 proc_start=0
  local min_epoch=0 log_mtime=0 min_ts="" from_arg="0:0" strict_ts=0

  if [ -z "${STEAM_CLIENT_PID:-}" ]; then
    steam_client_running || return 1
  fi

  if [ -n "$explicit_mark" ]; then
    raw_mark=$explicit_mark
  else
    if raw_mark=$(steam_session_mark); then
      from_file=1
    else
      raw_mark=""
    fi
  fi

  if [ -n "$raw_mark" ]; then
    IFS=':' read -r m_inode m_size m_epoch m_pid extra <<< "$raw_mark"
    case "${m_inode}${m_size}${m_epoch:-0}${m_pid:-0}" in
      ''|*[!0-9]*) raw_mark="" ;;
      *)
        m_epoch=${m_epoch:-0}
        m_pid=${m_pid:-0}
        if [ -z "$extra" ] && { [ "$m_inode" -gt 0 ] || [ "$m_epoch" -gt 0 ]; }; then
          # Unassociated legacy 2-field markers (no epoch and no PID) are ambiguous;
          # never trust their offset or bind them blindly to the current PID.
          if [ "$m_epoch" -gt 0 ] || [ "$m_pid" -gt 0 ]; then
            has_mark=1
          fi
        fi
        ;;
    esac
  fi

  if [ -n "${STEAM_CLIENT_ETIME:-}" ]; then
    if age=$(steam_etime_seconds "$STEAM_CLIENT_ETIME"); then
      now_sec=$(date +%s)
      proc_start=$((now_sec - age))
      has_proc_age=1
    fi
  fi

  # Detect client restart (Steam updater relaunched a new Steam.exe PID).
  if [ "$has_mark" -eq 1 ] && [ -n "${STEAM_CLIENT_PID:-}" ]; then
    if [ "$m_pid" -gt 0 ] && [ "$m_pid" != "$STEAM_CLIENT_PID" ]; then
      # Marker belongs to a previous Steam.exe instance: invalidate old offset.
      has_mark=0
      m_inode=0
      m_size=0
      m_epoch=0
      m_pid=0
      if [ "$from_file" -eq 1 ]; then
        if [ "$has_proc_age" -eq 1 ]; then
          mkdir -p "$home/cache" 2>/dev/null || true
          printf '0:0:%s:%s\n' "$proc_start" "$STEAM_CLIENT_PID" > "$home/cache/steam-session.mark" 2>/dev/null || true
        else
          steam_clear_session_mark
        fi
      fi
    elif [ "$m_pid" -eq 0 ] && [ "$from_file" -eq 1 ]; then
      if [ "$has_proc_age" -eq 1 ] && [ "$m_epoch" -gt 0 ] && [ "$proc_start" -gt $((m_epoch + 2)) ]; then
        # Client started strictly after the recorded launch mark: refresh attribution.
        has_mark=0
        m_inode=0
        m_size=0
        m_epoch=0
        mkdir -p "$home/cache" 2>/dev/null || true
        printf '0:0:%s:%s\n' "$proc_start" "$STEAM_CLIENT_PID" > "$home/cache/steam-session.mark" 2>/dev/null || true
      else
        # Bind the launch mark to the live Steam.exe PID so future restarts are caught.
        mkdir -p "$home/cache" 2>/dev/null || true
        printf '%s:%s:%s:%s\n' "$m_inode" "$m_size" "$m_epoch" "$STEAM_CLIENT_PID" > "$home/cache/steam-session.mark" 2>/dev/null || true
      fi
    fi
  fi

  # Missing or ambiguous evidence (neither trustworthy launch marker nor process age)
  # MUST remain pending; never fall back to accepting historical logs.
  if [ "$has_mark" -eq 0 ] && [ "$has_proc_age" -eq 0 ]; then
    return 1
  fi

  [ -f "$steamdir/logs/connection_log.txt" ] || return 1

  if [ "$has_proc_age" -eq 1 ]; then
    min_epoch=$proc_start
  fi
  if [ "$has_mark" -eq 1 ] && [ "$m_epoch" -gt "$min_epoch" ]; then
    min_epoch=$m_epoch
  fi

  if [ "$min_epoch" -gt 0 ]; then
    log_mtime=$(stat -f '%m' "$steamdir/logs/connection_log.txt" 2>/dev/null || echo 0)
    if [ "${log_mtime:-0}" -lt "$min_epoch" ]; then
      return 1
    fi
    min_ts=$(date -r "$min_epoch" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)
  fi

  local has_trusted_offset=0 cur_mark cur_inode cur_size
  if [ "$has_mark" -eq 1 ] && [ "$m_inode" -gt 0 ]; then
    cur_mark=$(steam_connection_mark)
    cur_inode=${cur_mark%:*}
    cur_size=${cur_mark#*:}
    if [ "$cur_inode" = "$m_inode" ] && [ "$cur_size" -ge "$m_size" ]; then
      has_trusted_offset=1
    fi
  fi

  if [ "$has_trusted_offset" -eq 1 ]; then
    from_arg="${m_inode}:${m_size}"
    strict_ts=0
  else
    # Without a trustworthy same-inode byte offset (including epoch-only
    # PID-restart markers, rotated/truncated logs, and markerless readiness),
    # ALWAYS require a valid >= min_ts timestamp rather than accepting
    # unparseable timestamps via recent file mtime.
    [ -n "$min_ts" ] || return 1
    from_arg="0:0"
    strict_ts=1
  fi

  steam_logged_on "$from_arg" "$min_ts" "$strict_ts"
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
