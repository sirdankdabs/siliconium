# Siliconium: verified Microsoft DirectX June 2010 runtime DLL helper (x86 & x64).
# Sourced by launch.sh (expects $home to be set).
#
# Provides exact Microsoft DirectX DLLs needed by Call of Duty titles:
#   d3dx9_43        GLDirect 5 HLSL effects (Call of Duty 2003, United Offensive)
#   d3dcompiler_43  GLDirect 5 fx_2_0 shader compiler (Wine builtin vkd3d fails fx_2_0)
#   xaudio2_7       Black Ops / Black Ops II gunfire & weapon audio (x86)
#   xaudio2_7_x64   Modern Warfare 2 Enhanced sndfx reverb/EQ compatibility (x64)
#   xaudio2_0       World at War music & 2D sound (x86)
#
# Lookup order (never ships or redistributes Microsoft binaries):
#   1. Shared verified cache: $home/cache/dx-redist/<name>.dll
#   2. Existing native copies already installed in Siliconium's prefixes
#   3. Local game folders' DirectX redistributable CABs (any common layout)
#   4. One-time download of Microsoft's official directx_Jun2010_redist.exe
#      (SHA-256 verified, all 4 DLLs extracted with bsdtar, temp archive removed).

SIL_DX_REDIST_URL="https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe"
SIL_DX_REDIST_SHA256="053f76dcbb28802e23341b6a787e3b0791c0fa5c8d4d011b1044172dbf89c73b"
: "${SIL_DX_REDIST_DOWNLOAD_FAILED:=0}"

sil_dx_meta() {
  # Sets sil_dx_cab, sil_dx_member, sil_dx_sha for lowercase key ($1)
  sil_dx_cab= sil_dx_member= sil_dx_sha=
  case "$1" in
    d3dx9_43)
      sil_dx_cab="Jun2010_d3dx9_43_x86.cab"
      sil_dx_member="d3dx9_43.dll"
      sil_dx_sha="0b28546be22c71834501f7d7185ede5d79742457331c7ee09efc14490dd64f5f" ;;
    d3dcompiler_43)
      sil_dx_cab="Jun2010_D3DCompiler_43_x86.cab"
      sil_dx_member="D3DCompiler_43.dll"
      sil_dx_sha="2f23182ec6f4889397ac4bf03d62536136c5bdba825c7d2c4ef08c827f3a8a1c" ;;
    xaudio2_7)
      sil_dx_cab="Jun2010_XAudio_x86.cab"
      sil_dx_member="XAudio2_7.dll"
      sil_dx_sha="d1690b602cb317f7f1e1e13e3fc5819ad8b5b38a92d812078afb1b408ccc4b69" ;;
    xaudio2_7_x64)
      sil_dx_cab="Jun2010_XAudio_x64.cab"
      sil_dx_member="XAudio2_7.dll"
      sil_dx_sha="f8636ccc37bbfc84107992b60e4226eb7237417112267ed64b08f72983ac4314" ;;
    xaudio2_0)
      sil_dx_cab="Mar2008_XAudio_x86.cab"
      sil_dx_member="XAudio2_0.dll"
      sil_dx_sha="e435b73193bdf651f7ae564eba05266595ac672db45e0e22dce92d0bcb3c6513" ;;
    *) return 1 ;;
  esac
}

sil_dx_sha_ok() {   # <file> <expected_sha256>
  [ -f "$1" ] || return 1
  [ "$(/usr/bin/shasum -a 256 "$1" 2>/dev/null | awk '{print $1}')" = "$2" ]
}

sil_dx_extract_cab() {   # <cab> <member> <dest> <expected_sha256>
  local cab=$1 member=$2 dest=$3 sha=$4 tmp
  [ -f "$cab" ] || return 1
  tmp=$(mktemp -d) || return 1
  if /usr/bin/bsdtar -xf "$cab" -C "$tmp" "$member" 2>/dev/null && sil_dx_sha_ok "$tmp/$member" "$sha"; then
    mkdir -p "$(dirname -- "$dest")" && cp -f "$tmp/$member" "$dest.tmp" && mv -f "$dest.tmp" "$dest"
    rm -rf "$tmp"
    return 0
  fi
  rm -rf "$tmp"
  return 1
}

sil_dx_fetch_microsoft() {
  [ "${SIL_DX_REDIST_DOWNLOAD_FAILED:-0}" = 1 ] && return 1
  local cache="$home/cache/dx-redist" tmp exe key sil_dx_cab sil_dx_member sil_dx_sha
  mkdir -p "$cache" || return 1
  tmp=$(mktemp -d) || return 1
  exe="$tmp/directx_Jun2010_redist.exe"
  printf '==> %s\n' "Downloading DirectX June 2010 runtime from Microsoft (one-time)..."
  if /usr/bin/curl -fsSL --proto '=https' --tlsv1.2 --retry 2 --connect-timeout 15 -o "$exe" "$SIL_DX_REDIST_URL" 2>/dev/null &&
     sil_dx_sha_ok "$exe" "$SIL_DX_REDIST_SHA256"; then
    mkdir -p "$tmp/cabs"
    /usr/bin/bsdtar -xf "$exe" -C "$tmp/cabs" \
      Jun2010_d3dx9_43_x86.cab \
      Jun2010_D3DCompiler_43_x86.cab \
      Jun2010_XAudio_x86.cab \
      Jun2010_XAudio_x64.cab \
      Mar2008_XAudio_x86.cab 2>/dev/null || true
    for key in d3dx9_43 d3dcompiler_43 xaudio2_7 xaudio2_7_x64 xaudio2_0; do
      sil_dx_meta "$key" || continue
      [ -f "$cache/$key.dll" ] && continue
      sil_dx_extract_cab "$tmp/cabs/$sil_dx_cab" "$sil_dx_member" "$cache/$key.dll" "$sil_dx_sha" || true
    done
    rm -rf "$tmp"
    return 0
  fi
  rm -rf "$tmp"
  SIL_DX_REDIST_DOWNLOAD_FAILED=1
  return 1
}

# sil_dx_ensure <key> [extra_search_dirs...]:
# Sets SIL_DX_DLL to the verified native DLL path and returns 0, or returns 1 if unavailable.
# Runs in the current shell so progress lines ("==> ...") stream cleanly to the UI.
sil_dx_ensure() {
  local key=$1 sil_dx_cab sil_dx_member sil_dx_sha; shift
  SIL_DX_DLL=
  sil_dx_meta "$key" || return 1
  local cache="$home/cache/dx-redist"
  local dest="$cache/$key.dll"

  # 1. Fast path: already verified in shared cache
  if sil_dx_sha_ok "$dest" "$sil_dx_sha"; then
    SIL_DX_DLL="$dest"
    return 0
  fi
  mkdir -p "$cache" 2>/dev/null || return 1

  # 2. Reuse verified native copies already present in Siliconium's prefixes
  local cand dll_base=${key%_x64} win_dir=syswow64
  [ "$dll_base" != "$key" ] && win_dir=system32
  for cand in \
    "$home/prefix/$key.native.dll" \
    "$home/prefix-steam/$key.native.dll" \
    "$home/prefix-steam/drive_c/windows/$win_dir/$dll_base.dll" \
    "$home/prefix/drive_c/windows/$win_dir/$dll_base.dll"; do
    if sil_dx_sha_ok "$cand" "$sil_dx_sha"; then
      cp -f "$cand" "$dest.tmp" && mv -f "$dest.tmp" "$dest" && { SIL_DX_DLL="$dest"; return 0; }
    fi
  done

  # 3. Extract from any local game folder's DirectX redistributable CABs
  local steam_common="$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common"
  local search_dirs=() d sub
  for d in "$@"; do [ -n "$d" ] && [ -d "$d" ] && search_dirs+=("$d"); done
  for d in \
    "${BO1_DIR:-}" "${BO2_DIR:-}" "${WAW_DIR:-}" \
    "${OWN_BO1_DIR:-}" "${OWN_BO2_DIR:-}" "${OWN_WAW_DIR:-}" \
    "$steam_common/Steamworks Shared" \
    "$steam_common/Call of Duty Modern Warfare 2" \
    "$steam_common/Call of Duty Black Ops" \
    "$steam_common/Call of Duty Black Ops II" \
    "$steam_common/Call of Duty World at War"; do
    [ -n "$d" ] && [ -d "$d" ] && search_dirs+=("$d")
  done
  for d in ${search_dirs[@]+"${search_dirs[@]}"}; do
    for sub in "redist/DirectX" "DirectX" "_CommonRedist/DirectX/Jun2010" "Redist"; do
      if [ -f "$d/$sub/$sil_dx_cab" ] &&
         sil_dx_extract_cab "$d/$sub/$sil_dx_cab" "$sil_dx_member" "$dest" "$sil_dx_sha"; then
        SIL_DX_DLL="$dest"
        return 0
      fi
    done
  done

  # 4. One-time download from Microsoft's official DirectX June 2010 redistributable
  if sil_dx_fetch_microsoft && sil_dx_sha_ok "$dest" "$sil_dx_sha"; then
    SIL_DX_DLL="$dest"
    return 0
  fi
  return 1
}
