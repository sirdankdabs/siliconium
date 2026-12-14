# Steam registers these three legacy titles on its own first launch. Direct
# launches (including IW-Pad) need the registration in this Wine prefix.
steam_classic_has_key() {
  local path value
  for path in "$ck_target" "HKLM\\Software\\Activision\\$ck_sub" "HKCU\\Software\\Activision\\$ck_sub"; do
    value=$(env -u WINELOADER "$plain_wine" reg query "$path" /v "$ck_val" 2>/dev/null |
      awk -v v="$ck_val" 'tolower($1)==tolower(v) && $2=="REG_SZ" {
        $1=""; $2=""; sub(/^[ \t]+/, ""); gsub(/\r/, ""); print; exit }') || continue
    [ ${#value} -ge 12 ] || continue
    if [ "$path" != "$ck_target" ]; then
      env -u WINELOADER "$plain_wine" reg add "$ck_target" /v "$ck_val" /t REG_SZ /d "$value" /f > /dev/null 2>&1 || continue
    fi
    return 0
  done
  return 1
}

# Keep quit arguments away from the shared Steam command line.
# Tag the temporary campaign via the game's +set syntax. Match the exact
# executable AND this request before stopping it. Never use a name-wide kill.
steam_registration_pid() {
  local pid name args cwd
  while read -r pid name; do
    [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" -gt 1 ] || continue
    name=${name##*\\}
    name=${name##*/}
    [ "$name" = "$ck_sp" ] || continue
    if [ "${1:-}" = any ]; then
      cwd=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
      if [ -z "$cwd" ] || [ "$cwd" -ef "$ck_dir" ]; then printf '%s\n' "$pid"; return 0; fi
      continue
    fi
    args=$(ps -ww -p "$pid" -o args= 2>/dev/null) || continue
    case " $args " in
      *" +set sil_registration $ck_token "*) printf '%s\n' "$pid"; return 0 ;;
    esac
  done < <(ps -axww -o pid=,comm=)
  return 1
}

steam_register_classic() {
  local ck_sub ck_val ck_sp ck_target ck_token ck_dir=${steam_original_dir:-$dir} pid i ready=0 stopped=0
  [ -z "${s_client:-}" ] && [ "$s_own" = 0 ] || return 0
  case "$s_id" in
    cod1) ck_sub="Call of Duty" ck_val=codkey ck_sp=CoDSP.exe ;;
    uo)   ck_sub="Call of Duty United Offensive" ck_val=key ck_sp=CoDUOSP.exe ;;
    cod2) ck_sub="Call of Duty 2" ck_val=codkey ck_sp=CoD2SP_s.exe ;;
    *) return 0 ;;
  esac
  ck_target="HKLM\\Software\\Wow6432Node\\Activision\\$ck_sub"
  if steam_registration_pid any >/dev/null; then
    die "A campaign is already running for $s_name. Close it before pressing Play again."
  fi
  steam_classic_has_key && return 0
  printf '==> Fetching your %s CD key from Steam…\n' "$s_name"
  ck_token="sil$$-${RANDOM}-${RANDOM}"
  (cd "$steamdir" && env -u WINELOADER "$plain_wine" Steam.exe -applaunch "$s_app" \
    +set sil_registration "$ck_token" > /dev/null 2>&1) &
  # Steam can write the key before queueing the campaign. Do not start
  # a second copy while this request is still pending.
  for ((i=0; i<60; i++)); do
    sleep 0.25
    if [ "$ready" = 0 ] && [ $((i % 2)) = 0 ] && steam_classic_has_key; then
      ready=1
      printf '==> Finishing first-time setup for %s…\n' "$s_name"
      printf 'Siliconium: Steam registered %s\n' "$s_name" >> "$log"
    fi
    if [ "$ready" = 1 ] && [ "$stopped" = 0 ] && pid=$(steam_registration_pid); then
      kill -TERM "$pid" 2>/dev/null || true
      stopped=1
    fi
    if [ "$stopped" = 1 ] && [ "$ready" = 1 ] && ! steam_registration_pid >/dev/null; then break; fi
    if [ $((i % 4)) = 3 ] && ! steam_ready; then break; fi
    if [ "$i" = 15 ] && [ "$ready" = 0 ]; then
      printf '==> Check Steam for a first-time setup prompt…\n'
      env -u WINELOADER bash "$kit/steam.sh" open >/dev/null 2>&1 || true
    fi
  done
  # If setup failed, only close a temporary window carrying this request's tag.
  if [ "$stopped" = 0 ] && pid=$(steam_registration_pid); then
    kill -TERM "$pid" 2>/dev/null || true
  fi
  "$kit/tools/displaymode" restore-gamma 2>/dev/null || true
  if [ "$ready" = 0 ] && ! steam_classic_has_key; then
    die "Steam hasn't registered $s_name. Open Steam, finish first-time setup and try Play again."
  fi
  if steam_registration_pid any >/dev/null || steam_registration_pid >/dev/null; then
    die "Close the first-time setup window for $s_name, then press Play again."
  fi
}
