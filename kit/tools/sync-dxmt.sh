# Siliconium: Unified DXMT v0.80 engine updater (shared by launch.sh, steam.sh,
# battlenet.sh, and bo3-modtools.sh).
#
# Atomically updates winemetal.so and the 32/64-bit winemetal.dll + d3d11.dll
# pair on existing Siliconium v0.80 engines (matching Mach-O LC_UUID and
# winemetal.dll SHA-256). Fast-paths in <1 ms via cmp -s once up to date.
# WINEMETAL_FIX=0 or DXMT_LATENCY_FIX=0 restores .sil-original backups.

install_own_winemetal() {
  local so_drv="$engine/lib/wine/x86_64-unix/winemetal.so"
  local so_new="$kit/payload/dxmt/x86_64-unix/winemetal.so"
  local dll64="$engine/lib/wine/x86_64-windows/winemetal.dll"
  local rel drv src have_uuid dll_sha staged
  local wm_fix="${WINEMETAL_FIX:-}" lat_fix="${DXMT_LATENCY_FIX:-}"
  local files=(
    x86_64-unix/winemetal.so
    x86_64-windows/winemetal.dll
    x86_64-windows/d3d11.dll
    i386-windows/winemetal.dll
    i386-windows/d3d11.dll
  )
  [ -f "$so_new" ] && [ -f "$so_drv" ] && [ -f "$dll64" ] || return 0
  if [ -n "${home:-}" ] && [ -f "$home/settings.conf" ] && { [ -z "$wm_fix" ] || [ -z "$lat_fix" ]; }; then
    local _k _v _wm_cfg="" _lat_cfg=""
    while IFS='=' read -r _k _v || [ -n "${_k:-}" ]; do
      case "$_k" in ''|\#*) continue ;; esac
      _k=${_k//[[:space:]]/}
      _v=${_v%%#*}; _v=${_v%"${_v##*[![:space:]]}"}; _v=${_v#"${_v%%[![:space:]]*}"}
      case "$_k" in
        WINEMETAL_FIX)    [[ $_v =~ ^[0-9]+$ ]] && _wm_cfg=$_v ;;
        DXMT_LATENCY_FIX) [[ $_v =~ ^[0-9]+$ ]] && _lat_cfg=$_v ;;
      esac
    done < "$home/settings.conf" 2>/dev/null || true
    [ -z "$wm_fix" ] && wm_fix=$_wm_cfg
    [ -z "$lat_fix" ] && lat_fix=$_lat_cfg
  fi
  if [ "${wm_fix:-1}" = 0 ] || [ "${lat_fix:-1}" = 0 ]; then
    for rel in "${files[@]}"; do
      drv="$engine/lib/wine/$rel"
      if [ -f "$drv.sil-original" ] && ! cmp -s "$drv" "$drv.sil-original"; then
        staged=$(mktemp "$drv.XXXXXX") || return 1
        cp -p "$drv.sil-original" "$staged" && mv -f "$staged" "$drv" || { rm -f "$staged"; return 1; }
      fi
    done
    return 0
  fi
  local all_match=1
  for rel in "${files[@]}"; do
    [ -f "$kit/payload/dxmt/$rel" ] && [ -f "$engine/lib/wine/$rel" ] || return 0
    cmp -s "$engine/lib/wine/$rel" "$kit/payload/dxmt/$rel" || all_match=0
  done
  [ "$all_match" = 1 ] && return 0
  have_uuid=$(/usr/bin/python3 -I - "$so_drv" <<'PY' 2>/dev/null
import struct, sys
try:
    b = open(sys.argv[1], "rb").read(8192)
    if struct.unpack_from("<I", b, 0)[0] != 0xfeedfacf: sys.exit(0)
    ncmds = struct.unpack_from("<I", b, 16)[0]
    off = 32
    for _ in range(ncmds):
        if off + 8 > len(b): break
        cmd, sz = struct.unpack_from("<II", b, off)
        if cmd == 0x1b and sz >= 24:
            print(b[off + 8:off + 24].hex()); break
        off += sz
except Exception:
    pass
PY
  )
  case "$have_uuid" in
    dcb7ddb5ac5937bfbd4005a8f8c416b6|97b23dea742633d680d5b929673bd44a|6aadcfdf34d0392a894df4c0b2972826|fa95b6f0a36f325bbbe0d17bfac34dd3|44affb2dd50b3d0ca7c552fd1e148c77|3853386b83633f179c70e4b7487747f1|21250011ba383c9197201ec063b2cc33) ;;
    *) return 0 ;;
  esac
  dll_sha=$(shasum -a 256 < "$dll64" 2>/dev/null) || return 1
  case "${dll_sha%% *}" in
    514245d533c750599614311a792c45ed600aef52948571d98c0fc70fd3df16e0|3903396d4107935e758535395937de30f04eaf4d1334babfc46a07c34783af81) ;;
    *) return 0 ;;
  esac
  for rel in "${files[@]}"; do
    drv="$engine/lib/wine/$rel"
    src="$kit/payload/dxmt/$rel"
    cmp -s "$drv" "$src" && continue
    staged=$(mktemp "$drv.XXXXXX") || return 1
    if ! cp -p "$src" "$staged" ||
       { [ "$rel" = x86_64-unix/winemetal.so ] && ! codesign -v "$staged" 2>/dev/null && ! codesign -fs - "$staged" 2>/dev/null; } ||
       { [ ! -e "$drv.sil-original" ] && ! ln "$drv" "$drv.sil-original"; } ||
       ! mv -f "$staged" "$drv"; then
      rm -f "$staged"
      return 1
    fi
  done
}
