# Universal SDL GameController mapping database loader for Siliconium.
# Sourced by configure-ds4.sh, crossarch-controllers.sh, cod3-native.sh, and cod3.sh.
#
# Precedence (highest to lowest, matching SDL2 & SDL3 native load order):
#   1. Explicit SDL_GAMECONTROLLERCONFIG env var (untouched; SDL applies last)
#   2. Explicit caller SDL_GAMECONTROLLERCONFIG_FILE override (never overwritten)
#   3. Optional user override file: "$SIL_HOME/gamecontrollerdb.txt"
#   4. Bundled Siliconium mappings: "$kit/tools/gamecontrollerdb.txt"

sil_configure_sdl_gamecontrollerdb() {
  local _src _raw_dir tools_dir bundled sil_home user_db cache_dir merged tmp
  _src="${BASH_SOURCE[0]}"
  if [[ "$_src" == */* ]]; then _raw_dir="${_src%/*}"; else _raw_dir="."; fi
  tools_dir=$(cd "$_raw_dir" 2>/dev/null && pwd) || tools_dir="${kit:-}/tools"
  bundled="$tools_dir/gamecontrollerdb.txt"
  [ -f "$bundled" ] || return 0

  # Preserve any explicit caller override that we did not set ourselves.
  if [ -n "${SDL_GAMECONTROLLERCONFIG_FILE+x}" ] &&
     ! { [ "${_sil_gcdb_managed:-0}" = 1 ] && [ "${SDL_GAMECONTROLLERCONFIG_FILE:-}" = "${_sil_gcdb_val:-}" ]; }; then
    export SDL_GAMECONTROLLERCONFIG_FILE
    _sil_gcdb_managed=0
    return 0
  fi

  sil_home=${home:-${SIL_HOME:-${HOME:+"$HOME/Library/Application Support/Siliconium"}}}
  user_db="${sil_home:+$sil_home/gamecontrollerdb.txt}"
  if [ -n "$user_db" ] && [ -f "$user_db" ] && [ ! -L "$user_db" ] && [ -r "$user_db" ]; then
    cache_dir="$sil_home/cache"
    merged="$cache_dir/gamecontrollerdb.txt"
    if [ ! -L "$cache_dir" ] && mkdir -p "$cache_dir" 2>/dev/null; then
      tmp=$(mktemp "$cache_dir/.gamecontrollerdb.XXXXXX" 2>/dev/null || true)
      if [ -n "$tmp" ]; then
        if { cat "$bundled"; printf '\n# User overrides\n'; cat "$user_db"; printf '\n'; } > "$tmp" 2>/dev/null &&
           mv -f "$tmp" "$merged" 2>/dev/null; then
          export SDL_GAMECONTROLLERCONFIG_FILE="$merged"
          _sil_gcdb_managed=1
          _sil_gcdb_val=$merged
          return 0
        fi
        rm -f "$tmp" 2>/dev/null || true
      fi
    fi
  fi

  export SDL_GAMECONTROLLERCONFIG_FILE="$bundled"
  _sil_gcdb_managed=1
  _sil_gcdb_val=$bundled
}
