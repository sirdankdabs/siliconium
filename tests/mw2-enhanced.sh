#!/bin/bash
# Offline regression suite for Modern Warfare 2 Enhanced (github.com/stxlvn/mw2_enhanced):
# - GitHub API (pretty + minified) and web-page rate-limit fallback with SHA-256 verification
# - PE bitness gate (x64 vs x86 mismatch rejection) & atomic cache swap
# - Issue #10 Wine dbghelp crash fix ([log] crashdump=0) + [update] check=0 + [input] sdlpads=0
# - IW-Pad mixing ([native] solopad=0 + padwidth=0) and standalone restore (solopad=1 + padwidth=1)
# - Stale crash-leftover winmm.dll cleanup across an auto-update + refusal of third-party winmm.dll
# - Full persistent state round-trip (sndeq.txt, looks, voicefix, progress, settings.ini, etc.)
# - Startup CLI auto-update (`mw2enhanced.sh update auto`) and stale lock reclamation
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mw2enhanced.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Helper: build a valid PE32/PE32+ DLL or EXE (>= 204800 bytes) with distinct payload tag
make_pe() {   # <out> <64|32> <tag> [dll|exe]
  /usr/bin/python3 -I - "$1" "$2" "$3" "${4:-dll}" <<'PY'
import struct, sys
out, bits, tag, kind = sys.argv[1], int(sys.argv[2]), sys.argv[3].encode(), sys.argv[4]
sz = 0x34000
b = bytearray(sz)
b[0:2] = b"MZ"
pe = 0x80
struct.pack_into("<I", b, 60, pe)
b[pe:pe+4] = b"PE\0\0"
struct.pack_into("<H", b, pe + 4, 0x8664 if bits == 64 else 0x014C)
struct.pack_into("<H", b, pe + 6, 1)  # NumberOfSections
opt_sz = 0xF0 if bits == 64 else 0xE0
struct.pack_into("<H", b, pe + 20, opt_sz)
struct.pack_into("<H", b, pe + 22, 0x0002 if kind == "exe" else 0x2002)
struct.pack_into("<H", b, pe + 24, 0x020B if bits == 64 else 0x010B)
struct.pack_into("<I", b, pe + 24 + 56, 0x40000)  # SizeOfImage
sec = pe + 24 + opt_sz
b[sec:sec+8] = b".text\0\0\0"
struct.pack_into("<IIII", b, sec + 8, 0x30000, 0x1000, 0x30000, 0x1000)
b[0x1000:0x1000+len(tag)] = tag
open(out, "wb").write(b)
PY
}

make_archive() {   # <zip out> <64|32> <ver> <tag>
  local zout=$1 bits=$2 ver=$3 tag=$4 d
  d="$tmp/pkg-$ver-$bits-$RANDOM"
  mkdir -p "$d/mw2coop/scripts/maps"
  make_pe "$d/winmm.dll" "$bits" "$tag"
  printf '// mw2coop %s\n' "$ver" > "$d/mw2coop/scripts/maps/_mw2coop.gsc"
  printf 'mw2coop release %s\n' "$ver" > "$d/mw2coop/release.txt"
  (cd "$d" && /usr/bin/bsdtar -a -cf "$zout" winmm.dll mw2coop)
  rm -rf "$d"
}

# Build synthetic x64 v1.8.6, x64 v1.9.0, x86 v1.9.0, and mismatched-arch zip fixtures
z186_64="$tmp/mw2coop-v1.8.6.zip"
z190_64="$tmp/mw2coop-v1.9.0.zip"
z190_86="$tmp/mw2coop-v1.9.0-x86.zip"
zbad_arch="$tmp/mw2coop-badarch.zip"
make_archive "$z186_64" 64 v1.8.6 "M2E-186-X64"
make_archive "$z190_64" 64 v1.9.0 "M2E-190-X64"
make_archive "$z190_86" 32 v1.9.0 "M2E-190-X86"
make_archive "$zbad_arch" 32 v1.9.1 "M2E-WRONG-ARCH"
sha186_64=$(shasum -a 256 "$z186_64" | cut -d' ' -f1)
sha190_64=$(shasum -a 256 "$z190_64" | cut -d' ' -f1)
sha190_86=$(shasum -a 256 "$z190_86" | cut -d' ' -f1)
shabad=$(shasum -a 256 "$zbad_arch" | cut -d' ' -f1)

# 1. Fresh download via minified GitHub API + SHA-256 verification + instant cache hit
(
  home="$tmp/h1"
  mkdir -p "$home"
  . "$kit/tools/mw2enhanced.sh"
  SIL_M2E_QUIET=1
  api_hits=0 dl_hits=0
  curl() {
    local out= url=
    while [ $# -gt 0 ]; do
      case "$1" in
        -o) out=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
      esac
    done
    case "$url" in
      "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest")
        api_hits=$((api_hits + 1))
        printf '{"tag_name":"v1.8.6","assets":[{"name":"mw2coop-v1.8.6.zip","digest":"sha256:%s"}]}\n' "$sha186_64" ;;
      "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.8.6/mw2coop-v1.8.6.zip")
        dl_hits=$((dl_hits + 1))
        cp "$z186_64" "$out" ;;
      *) echo "Unexpected URL: $url" >&2; return 99 ;;
    esac
  }
  sil_m2e_fetch x64
  [ "$m2e_ver" = v1.8.6 ]
  [ "$dl_hits" -eq 1 ]
  [ "$(cat "$home/mods/mw2enhanced/version-x64.txt")" = v1.8.6 ]
  sil_m2e_cached_ok "$home/mods/mw2enhanced/files/x64" x64
  ! sil_m2e_cached_ok "$home/mods/mw2enhanced/files/x64" x86

  # Second fetch when already on v1.8.6 must short-circuit without re-downloading
  sil_m2e_fetch x64
  [ "$m2e_ver" = v1.8.6 ]
  [ "$dl_hits" -eq 1 ]
)
echo "1. Minified GitHub API fetch, PE arch gate, and cache short-circuit passed"

# 2. Rate-limited api.github.com -> GitHub HTML expanded_assets fallback -> atomic upgrade v1.8.6 -> v1.9.0
#    Plus wrong SHA-256 and wrong PE arch rejection preserving v1.9.0 intact
(
  home="$tmp/h2"
  mkdir -p "$home"
  . "$kit/tools/mw2enhanced.sh"
  SIL_M2E_QUIET=1
  # Seed v1.8.6 first
  mkdir -p "$home/mods/mw2enhanced/files/x64"
  /usr/bin/bsdtar -xf "$z186_64" -C "$home/mods/mw2enhanced/files/x64"
  printf 'v1.8.6\n' > "$home/mods/mw2enhanced/version-x64.txt"

  curl() {
    local out= url=
    while [ $# -gt 0 ]; do
      case "$1" in
        -o) out=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
      esac
    done
    case "$url" in
      "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest")
        return 22 ;;  # simulated 403 rate limit
      "https://github.com/stxlvn/mw2_enhanced/releases/latest")
        printf '<include-fragment src="/stxlvn/mw2_enhanced/releases/expanded_assets/v1.9.0"></include-fragment>\n' ;;
      "https://github.com/stxlvn/mw2_enhanced/releases/expanded_assets/v1.9.0")
        printf '<a href="/stxlvn/mw2_enhanced/releases/download/v1.9.0/mw2coop-v1.9.0.zip"></a><span>sha256:%s</span>\n' "$sha190_64" ;;
      "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.9.0/mw2coop-v1.9.0.zip")
        cp "$z190_64" "$out" ;;
      *) echo "Unexpected URL: $url" >&2; return 99 ;;
    esac
  }
  sil_m2e_fetch x64
  [ "$m2e_ver" = v1.9.0 ]
  [ "$(cat "$home/mods/mw2enhanced/version-x64.txt")" = v1.9.0 ]
  LC_ALL=C grep -aFq 'M2E-190-X64' "$home/mods/mw2enhanced/files/x64/winmm.dll"

  # Bad SHA-256 on v1.9.1 must keep verified v1.9.0 intact
  curl() {
    local out= url=
    while [ $# -gt 0 ]; do
      case "$1" in
        -o) out=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
      esac
    done
    case "$url" in
      "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest")
        printf '{"tag_name":"v1.9.1","assets":[{"name":"mw2coop-v1.9.1.zip","digest":"sha256:%s"}]}\n' "$(printf '0%.0s' {1..64})" ;;
      "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.9.1/mw2coop-v1.9.1.zip")
        cp "$z190_64" "$out" ;;
      *) return 99 ;;
    esac
  }
  sil_m2e_fetch x64
  [ "$m2e_ver" = v1.9.0 ]
  [ "$(cat "$home/mods/mw2enhanced/version-x64.txt")" = v1.9.0 ]

  # Valid SHA-256 but wrong PE architecture (32-bit DLL in x64 asset) must also keep v1.9.0 intact
  curl() {
    local out= url=
    while [ $# -gt 0 ]; do
      case "$1" in
        -o) out=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
      esac
    done
    case "$url" in
      "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest")
        printf '{"tag_name":"v1.9.1","assets":[{"name":"mw2coop-v1.9.1.zip","digest":"sha256:%s"}]}\n' "$shabad" ;;
      "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.9.1/mw2coop-v1.9.1.zip")
        cp "$zbad_arch" "$out" ;;
      *) return 99 ;;
    esac
  }
  sil_m2e_fetch x64
  [ "$m2e_ver" = v1.9.0 ]
  LC_ALL=C grep -aFq 'M2E-190-X64' "$home/mods/mw2enhanced/files/x64/winmm.dll"
)
echo "2. Rate-limit HTML fallback, atomic upgrade, and bad-SHA/wrong-arch preservation passed"

# 3. Prepare/remove lifecycle: Issue #10 crashdump=0, IW-Pad solopad=0+padwidth=0 & standalone restore,
#    persistent user state round-trip, and stale crash-leftover cleanup across auto-update
(
  home="$tmp/h3" game="$tmp/g3"
  mkdir -p "$home/cache" "$home/logs" "$game"
  make_pe "$game/iw4sp.exe" 64 "GAME-IW4SP-64" exe
  m_store="$home/mods" m_record="$home/cache/steam-mw2/mod-installed.list"
  s_id=mw2 s_part=sp s_exe=iw4sp.exe s_api=d3d9x64
  . "$kit/tools/steam-mods.sh"
  reg() { :; }
  mkdir -p "$home/mods/mw2enhanced/files/x64"
  /usr/bin/bsdtar -xf "$z186_64" -C "$home/mods/mw2enhanced/files/x64"
  printf 'v1.8.6\n' > "$home/mods/mw2enhanced/version-x64.txt"
  curl() {
    case " $* " in
      *"api.github.com"*) printf '{"tag_name":"v1.8.6","assets":[]}\n' ;;
      *) return 99 ;;
    esac
  }

  # 3a. Combined MW2 Enhanced + IW-Pad on fresh settings.ini
  STEAM_MOD_MW2=mw2enhanced_iwpad
  steam_mod_prepare "$game"
  [ -f "$game/winmm.dll" ]
  [ -f "$game/iw-pad.exe" ]
  [ -f "$game/iw-pad.dll" ]
  grep -Fxq 'check=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'sdlpads=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'crashdump=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'padwidth=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'solopad=0' "$game/mw2coop/settings.ini"
  grep -Eq '^e_sha [0-9a-f]{64}$' "$m_record"

  # Create persistent user state files/dirs + log during "session"
  printf 'eq-state\n' > "$game/mw2coop/sndeq.txt"
  printf 'map trainer\n' > "$game/mw2coop/commands.txt"
  mkdir -p "$game/mw2coop/looks" "$game/mw2coop/voicefix" "$game/mw2coop/shots" "$game/mw2coop/progress"
  printf 'cat\n' > "$game/mw2coop/looks/catalog.txt"
  printf 'vf\n' > "$game/mw2coop/voicefix/created.txt"
  printf 'bmp\n' > "$game/mw2coop/shots/s1.bmp"
  printf 'save1\n' > "$game/mw2coop/progress/save_1.txt"
  printf 'session log\n' > "$game/mw2coop/mw2coop.log"

  steam_mod_remove "$game"
  [ ! -e "$game/winmm.dll" ]
  [ ! -e "$game/mw2coop" ]
  [ ! -e "$game/iw-pad.exe" ]
  [ ! -e "$game/iw-pad.dll" ]
  grep -Fxq 'session log' "$home/logs/mw2-enhanced.log"
  for item in settings.ini sndeq.txt commands.txt looks/catalog.txt voicefix/created.txt shots/s1.bmp progress/save_1.txt; do
    [ -f "$home/mods/mw2enhanced/state/$item" ] || { echo "Missing persisted $item" >&2; exit 1; }
  done

  # 3b. Switch to standalone MW2 Enhanced: restores padwidth=1 and solopad=1 while keeping crashdump=0/sdlpads=0/check=0
  STEAM_MOD_MW2=mw2enhanced
  steam_mod_prepare "$game"
  grep -Fxq 'check=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'sdlpads=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'crashdump=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'padwidth=1' "$game/mw2coop/settings.ini"
  grep -Fxq 'solopad=1' "$game/mw2coop/settings.ini"
  [ -f "$game/mw2coop/sndeq.txt" ]
  [ -f "$game/mw2coop/looks/catalog.txt" ]
  [ ! -e "$game/iw-pad.exe" ]

  # 3c. Simulate a crash leaving v1.8.6 winmm.dll in $game while Siliconium auto-updates cache to v1.9.0
  #     Also test Windows CRLF settings.ini enforcement.
  printf '[log]\r\ncrashdump=1\r\n[input]\r\nsdlpads=1\r\n[update]\r\ncheck=1\r\n' > "$game/mw2coop/settings.ini"
  rm -rf "$home/mods/mw2enhanced/files/x64"
  mkdir -p "$home/mods/mw2enhanced/files/x64"
  /usr/bin/bsdtar -xf "$z190_64" -C "$home/mods/mw2enhanced/files/x64"
  printf 'v1.9.0\n' > "$home/mods/mw2enhanced/version-x64.txt"
  curl() {
    case " $* " in
      *"api.github.com"*) printf '{"tag_name":"v1.9.0","assets":[]}\n' ;;
      *) return 99 ;;
    esac
  }
  # Next launch must clean stale v1.8.6 winmm.dll via recorded e_sha and stage v1.9.0 cleanly
  steam_mod_prepare "$game"
  LC_ALL=C grep -aFq 'M2E-190-X64' "$game/winmm.dll"
  grep -Fxq 'crashdump=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'sdlpads=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'check=0' "$game/mw2coop/settings.ini"

  # 3c2. Simulate crash + deleted $m_record + cache bump back to v1.8.6: .siliconium-managed SHA must still rescue state & swap winmm.dll
  printf 'rescued-eq\n' > "$game/mw2coop/sndeq.txt"
  rm -f "$m_record"
  rm -rf "$home/mods/mw2enhanced/files/x64"
  mkdir -p "$home/mods/mw2enhanced/files/x64"
  /usr/bin/bsdtar -xf "$z186_64" -C "$home/mods/mw2enhanced/files/x64"
  printf 'v1.8.6\n' > "$home/mods/mw2enhanced/version-x64.txt"
  curl() {
    case " $* " in
      *"api.github.com"*) printf '{"tag_name":"v1.8.6","assets":[]}\n' ;;
      *) return 99 ;;
    esac
  }
  steam_mod_prepare "$game"
  LC_ALL=C grep -aFq 'M2E-186-X64' "$game/winmm.dll"
  grep -Fxq 'rescued-eq' "$game/mw2coop/sndeq.txt"
  steam_mod_remove "$game"
  [ ! -e "$game/winmm.dll" ] && [ ! -e "$game/mw2coop" ]

  # 3d. Third-party winmm.dll must STILL be refused and left untouched
  printf 'third-party-dll' > "$game/winmm.dll"
  if steam_mod_prepare "$game"; then
    echo "Expected refusal on third-party winmm.dll" >&2
    exit 1
  fi
  [ "$(cat "$game/winmm.dll")" = "third-party-dll" ]
  rm -f "$game/winmm.dll"
)
echo "3. Issue #10 crashdump=0, IW-Pad solopad/padwidth toggle, state persistence, and stale crash recovery passed"

# 4. Standalone CLI startup auto-update (`mw2enhanced.sh update auto`) & stale lock reclamation
(
  sb="$tmp/cli-sb"
  mkdir -p "$sb/kit/tools" "$sb/home/mods/mw2enhanced/.update.lock" "$sb/bin"
  cp "$kit/tools/mw2enhanced.sh" "$sb/kit/tools/mw2enhanced.sh"
  # Plant a stale lock held by a dead PID (999999)
  printf '999999\n' > "$sb/home/mods/mw2enhanced/.update.lock/pid"

  cat > "$sb/bin/curl" <<SH
#!/bin/bash
out= url=
while [ \$# -gt 0 ]; do
  case "\$1" in
    -o) out=\$2; shift 2 ;;
    https://*) url=\$1; shift ;;
    *) shift ;;
  esac
done
case "\$url" in
  "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/latest")
    printf '{"tag_name":"v1.9.0","assets":[{"name":"mw2coop-v1.9.0.zip","digest":"sha256:%s"},{"name":"mw2coop-v1.9.0-x86.zip","digest":"sha256:%s"}]}\n' "$sha190_64" "$sha190_86" ;;
  "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.9.0/mw2coop-v1.9.0.zip")
    cp "$z190_64" "\$out" ;;
  "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.9.0/mw2coop-v1.9.0-x86.zip")
    cp "$z190_86" "\$out" ;;
  *) exit 99 ;;
esac
SH
  chmod +x "$sb/bin/curl"

  # 4a. No MW2 installed / not selected / not cached -> silent no-op (zero download)
  out=$(PATH="$sb/bin:/usr/bin:/bin" SIL_HOME="$sb/home" /bin/bash "$sb/kit/tools/mw2enhanced.sh" update auto)
  [ -z "$out" ]
  [ ! -e "$sb/home/mods/mw2enhanced/files/x64/winmm.dll" ]

  # 4b. MW2 downloading in Steam (steam.sh state 10180 == downloading) -> auto-downloads x64 and reclaims stale lock
  mkdir -p "$sb/home/prefix-steam"
  cat > "$sb/kit/steam.sh" <<'SH'
#!/bin/bash
case "${1:-}:${2:-}" in
  gamedir:10180) ;;
  state:10180) echo downloading ;;
esac
exit 0
SH
  chmod +x "$sb/kit/steam.sh"
  out=$(PATH="$sb/bin:/usr/bin:/bin" SIL_HOME="$sb/home" /bin/bash "$sb/kit/tools/mw2enhanced.sh" update auto)
  printf '%s\n' "$out" | grep -Fxq 'arch=x64 version=v1.9.0'
  [ "$(cat "$sb/home/mods/mw2enhanced/version-x64.txt")" = v1.9.0 ]
  [ ! -d "$sb/home/mods/mw2enhanced/.update.lock" ]
  LC_ALL=C grep -aFq 'M2E-190-X64' "$sb/home/mods/mw2enhanced/files/x64/winmm.dll"
)
echo "4. CLI startup auto-update (no-op gate, downloading trigger, stale lock reclamation) passed"

# 5. Native 64-bit XAudio2_7 helper (fixes Wine FAudio wrap_voice_sends +0x2028d crash under sndfx.c)
(
  home="$tmp/h5"
  mkdir -p "$home/prefix-steam/drive_c/windows/system32"
  . "$kit/tools/dx-redist.sh"
  sil_dx_meta xaudio2_7_x64
  [ "$sil_dx_cab" = "Jun2010_XAudio_x64.cab" ]
  [ "$sil_dx_member" = "XAudio2_7.dll" ]
  [ "$sil_dx_sha" = "f8636ccc37bbfc84107992b60e4226eb7237417112267ed64b08f72983ac4314" ]
  # Verify sil_dx_ensure reuses verified system32/xaudio2_7.dll cleanly (override sil_dx_meta sha for offline mock)
  printf 'MOCK-XAUDIO2-7-X64-PE\n' > "$home/prefix-steam/drive_c/windows/system32/xaudio2_7.dll"
  mock_sha=$(shasum -a 256 "$home/prefix-steam/drive_c/windows/system32/xaudio2_7.dll" | awk '{print $1}')
  sil_dx_meta() {
    [ "$1" = xaudio2_7_x64 ] || return 1
    sil_dx_cab="Jun2010_XAudio_x64.cab"
    sil_dx_member="XAudio2_7.dll"
    sil_dx_sha="$mock_sha"
  }
  SIL_DX_REDIST_DOWNLOAD_FAILED=1
  sil_dx_ensure xaudio2_7_x64
  [ "$SIL_DX_DLL" = "$home/cache/dx-redist/xaudio2_7_x64.dll" ]
  cmp -s "$home/prefix-steam/drive_c/windows/system32/xaudio2_7.dll" "$SIL_DX_DLL"
  # Verify launch.sh wires mw2:sp + mw2enhanced/mw2enhanced_iwpad to xaudio2_7_x64 in system32
  grep -Fq 'xa_key=xaudio2_7_x64 xa_dir=system32' "$kit/launch.sh"
)
echo "5. Native 64-bit XAudio2_7 helper and launch.sh wiring passed"
echo "ALL MW2 ENHANCED CHECKS PASSED"
