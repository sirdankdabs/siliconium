# Verify exact Wine 12 + Apple GPTK 4.0b4 CrossArchitecture binary hashes
# before enabling private translator boundary hooks for Black Ops 6 Campaign.
# digest.sh is normally sourced before calling sil_bo6_crossarch_abi; a local
# fallback handles standalone invocation as well.
_bo6_crossarch_digest_file() {
  if type sil_digest_file >/dev/null 2>&1; then
    sil_digest_file "$1"
    return $?
  fi
  local output
  if output=$(/usr/bin/openssl dgst -sha256 -r "$1" 2>/dev/null) &&
     [[ "${output%% *}" =~ ^[0-9a-f]{64}$ ]]; then
    printf '%s\n' "${output%% *}"
  else
    output=$(/usr/bin/shasum -a 256 < "$1") || return 1
    printf '%s\n' "${output%% *}"
  fi
}

sil_bo6_crossarch_abi() { # <staged Wine engine>
  local engine="${1:-}"
  [ -n "$engine" ] && [ -d "$engine" ] || return 0
  local translator="$engine/lib/wine/aarch64-unix/libcrossarchitecture.so"
  local windows="$engine/lib/wine/aarch64-windows"
  local framework="$engine/lib/external/CrossArchitecture.framework/CrossArchitecture"
  [ -f "$translator" ] && [ -f "$framework" ] || return 0
  [ -f "$windows/ntdll.dll" ] && [ -f "$windows/libcrossarchitecture.dll" ] || return 0
  case "$(_bo6_crossarch_digest_file "$windows/ntdll.dll")" in
    a05f032e31980a075d7dad18b6b33132ef88fcdf21124ea89ca7048591d03208|\
    4b8ce816a6bd1d9845366104b3f49fbc7749d019a1976876cbdc24dbec1fe8ac) ;;
    *) return 0 ;;
  esac
  [ "$(_bo6_crossarch_digest_file "$windows/libcrossarchitecture.dll")" = ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ] &&
    [ "$(_bo6_crossarch_digest_file "$translator")" = 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ] &&
    [ "$(_bo6_crossarch_digest_file "$framework")" = 124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9 ] || return 0
  printf 'gptk4b4\n'
}

if [ "${BASH_SOURCE[0]:-}" = "$0" ] && [ $# -ge 1 ]; then
  sil_bo6_crossarch_abi "$1"
fi
