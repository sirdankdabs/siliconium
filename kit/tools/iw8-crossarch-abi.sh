# The optional ARM64EC boundary depends on private translator layouts. Match
# the actual runtime and game, not a version label, before enabling it.
# digest.sh is sourced by each CrossArchitecture launcher.
sil_iw8_mw167_sha256=f2db05ac8b69e6a4042c896a8cabe03b3074e2df72cf610de606b76f6bdd192a
sil_iw8_mw167_steam_sha256=f9d5ea88b4537e2e5eb4ada4f678362e5689698e7a76bd0ea80c74fe15dd9b8b
sil_iw8_iw8x_sha256=68fb1cbcb2924182724004039de55a4c50152bb6561803c4898b7930b38132f0
sil_iw8_crossarch_abi() { # <mw167|wz144|wz138|iw8x> <game exe> <staged Wine engine>
  local game_sha translator="$3/lib/wine/aarch64-unix/libcrossarchitecture.so"
  local windows="$3/lib/wine/aarch64-windows"
  local framework="$3/lib/external/CrossArchitecture.framework/CrossArchitecture"
  case "$1" in
    mw167|wz144|wz138|iw8x) ;;
    *) return 0 ;;
  esac
  [ -f "$2" ] && [ -f "$translator" ] && [ -f "$framework" ] || return 0
  [ -f "$windows/ntdll.dll" ] && [ -f "$windows/libcrossarchitecture.dll" ] || return 0
  # The Wine side of the ARM64EC boundary can change independently of GPTK.
  case "$(sil_digest_file "$windows/ntdll.dll")" in
    a05f032e31980a075d7dad18b6b33132ef88fcdf21124ea89ca7048591d03208|\
    4b8ce816a6bd1d9845366104b3f49fbc7749d019a1976876cbdc24dbec1fe8ac) ;;
    *) return 0 ;;
  esac
  [ "$(sil_digest_file "$windows/libcrossarchitecture.dll")" = ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ] || return 0
  [ "$(sil_digest_file "$translator")" = 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ] &&
    [ "$(sil_digest_file "$framework")" = 124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9 ] || return 0
  game_sha=$(sil_digest_file "$2")
  case "$1" in
    mw167)
      case "$game_sha" in
        "$sil_iw8_mw167_sha256"|"$sil_iw8_mw167_steam_sha256") ;;
        *) return 0 ;;
      esac
      ;;
    wz144) [ "$game_sha" = 742af29b060f94c3ff22b8c638455f927721836aee4c6b80f3525c2e633db997 ] || return 0 ;;
    wz138) [ "$game_sha" = da42a3b63632a3cfb1a111044e800c1c436a581bdac1cc2ca2e2885d4711a3e8 ] || return 0 ;;
    iw8x)  [ "$game_sha" = "$sil_iw8_iw8x_sha256" ] || return 0 ;;
  esac
  printf '%s\n' "$1"
}
