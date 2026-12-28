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

# Helper: build a synthetic mw2coop-dlss-<ver>.zip archive
make_dlss_archive() {   # <zip out> <ver> <tag>
  local zout=$1 ver=$2 tag=$3 d
  d="$tmp/dlss-pkg-$ver-$RANDOM"
  mkdir -p "$d/mw2coop/dlss"
  make_pe "$d/mw2coop/dlss/mw2coop_dlss.dll" 64 "$tag" dll
  printf 'NOTICE %s\n' "$ver" > "$d/NOTICE-DLSS.txt"
  (cd "$d" && /usr/bin/bsdtar -a -cf "$zout" mw2coop NOTICE-DLSS.txt)
  rm -rf "$d"
}

zdlss190="$tmp/mw2coop-dlss-v1.9.0.zip"
make_dlss_archive "$zdlss190" v1.9.0 "M2E-DLSS-190"
sha_dlss190=$(shasum -a 256 "$zdlss190" | cut -d' ' -f1)

# 6. Issue #11 crash/soft-lock guard (default & missing-GPTK4 sanitization) + shadercache persistence
(
  home="$tmp/h6" game="$tmp/g6"
  mkdir -p "$home/cache" "$home/logs" "$game"
  make_pe "$game/iw4sp.exe" 64 "GAME-IW4SP-64" exe
  m_store="$home/mods" m_record="$home/cache/steam-mw2/mod-installed.list"
  s_id=mw2 s_part=sp s_exe=iw4sp.exe s_api=d3d9x64
  . "$kit/tools/steam-mods.sh"
  reg() { :; }
  mkdir -p "$home/mods/mw2enhanced/files/x64" "$home/mods/mw2enhanced/state"
  /usr/bin/bsdtar -xf "$z190_64" -C "$home/mods/mw2enhanced/files/x64"
  printf 'v1.9.0\n' > "$home/mods/mw2enhanced/version-x64.txt"
  curl() {
    case " $* " in
      *"api.github.com"*) printf '{"tag_name":"v1.9.0","assets":[]}\n' ;;
      *) return 99 ;;
    esac
  }

  # 6a. Pre-seed soft-locked settings.ini (exact Issue #11 repro: directx12=1, fsr3=1, dlss=1, d3d9on12=1)
  printf '[display]\r\nwide_aspect=1\r\nborderless=1\r\nd3d9on12=1\r\ndirectx12=1\r\nfsr3=1\r\ndlss=1\r\n' \
    > "$home/mods/mw2enhanced/state/settings.ini"
  STEAM_MOD_MW2=mw2enhanced
  unset STEAM_MW2_DX12 MW2E_DX12 || true
  steam_mod_prepare "$game"
  [ "$m2e_dx12_active" = 0 ]
  [ "$m2e_dx12_sanitized" = 1 ]
  [ "$m2e_dx12_missing_gptk4" = 0 ]
  grep -Fxq 'directx12=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'd3d9on12=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'fsr3=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'dlss=0' "$game/mw2coop/settings.ini"
  grep -Fq 'wide_aspect=1' "$game/mw2coop/settings.ini"
  [ ! -e "$game/d3dcompiler_47.dll" ]

  # 6b. Populate shadercache during session and verify persistence across remove + next prepare
  mkdir -p "$game/mw2coop/shadercache"
  printf 'VARIANTS-BIN' > "$game/mw2coop/shadercache/variants.bin"
  printf 'CSO-SHADER-1' > "$game/mw2coop/shadercache/00001234.cso"
  steam_mod_remove "$game"
  [ ! -e "$game/mw2coop" ]
  [ -f "$home/mods/mw2enhanced/state/shadercache/variants.bin" ]
  [ -f "$home/mods/mw2enhanced/state/shadercache/00001234.cso" ]

  # 6c. Requesting STEAM_MW2_DX12=1 without Apple GPTK 4 must STILL sanitize & never activate DX12
  printf '[display]\ndirectx12=1\nfsr3=1\ndlss=1\n' > "$home/mods/mw2enhanced/state/settings.ini"
  STEAM_MW2_DX12=1 steam_mod_prepare "$game"
  [ "$m2e_dx12_active" = 0 ]
  [ "$m2e_dx12_missing_gptk4" = 1 ]
  [ "$m2e_dx12_sanitized" = 1 ]
  grep -Fxq 'directx12=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'fsr3=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'dlss=0' "$game/mw2coop/settings.ini"
  # shadercache was restored cleanly into the game folder
  [ -f "$game/mw2coop/shadercache/variants.bin" ]
  [ -f "$game/mw2coop/shadercache/00001234.cso" ]

  # 6d. Crash recovery without $m_record rescues shadercache cleanly
  printf 'CSO-SHADER-2' > "$game/mw2coop/shadercache/00005678.cso"
  rm -f "$m_record"
  unset STEAM_MW2_DX12
  steam_mod_prepare "$game"
  [ -f "$game/mw2coop/shadercache/00005678.cso" ]
  steam_mod_remove "$game"
  [ -f "$home/mods/mw2enhanced/state/shadercache/00005678.cso" ]
)
echo "6. Issue #11 crash/soft-lock guard (default & missing-GPTK4) and shadercache persistence passed"

# 7. DX12 + Apple MetalFX (DLSS) staging, FSR 3 auto-mapping, native d3dcompiler_47.dll & zero GPTK4 state leak
(
  home="$tmp/h7" game="$tmp/g7"
  mkdir -p "$home/cache/gptk4/D3DMetal.framework/Versions/A" \
           "$home/cache/gptk4/external" \
           "$home/cache/gptk4/wine/x86_64-windows" \
           "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64" \
           "$home/logs" "$game"
  make_pe "$game/iw4sp.exe" 64 "GAME-IW4SP-64" exe
  printf 'D3DMetal-4-stub' > "$home/cache/gptk4/D3DMetal.framework/Versions/A/D3DMetal"
  printf 'libd3dshared' > "$home/cache/gptk4/external/libd3dshared.dylib"
  make_pe "$home/cache/gptk4/wine/x86_64-windows/d3d12.dll" 64 "GPTK4-D3D12" dll
  make_pe "$home/cache/gptk4/wine/x86_64-windows/nvngx-on-metalfx.dll" 64 "GPTK4-METALFX" dll
  # Plant a fake Wine builtin d3dcompiler_47.dll in cef.win7x64 and verify real native one in cef.win64 is picked
  mkdir -p "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64"
  make_pe "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64/d3dcompiler_47.dll" 64 "WINE-STUB" dll
  printf 'Wine builtin DLL' | dd of="$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64/d3dcompiler_47.dll" bs=1 seek=64 conv=notrunc 2>/dev/null
  make_pe "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64/d3dcompiler_47.dll" 64 "MS-NATIVE-D3DC47" dll

  m_store="$home/mods" m_record="$home/cache/steam-mw2/mod-installed.list"
  s_id=mw2 s_part=sp s_exe=iw4sp.exe s_api=d3d9x64
  WINEPREFIX="$home/prefix-steam"
  . "$kit/tools/steam-mods.sh"
  reg() { :; }
  mkdir -p "$home/mods/mw2enhanced/files/x64" "$home/mods/mw2enhanced/state/dlss"
  /usr/bin/bsdtar -xf "$z190_64" -C "$home/mods/mw2enhanced/files/x64"
  printf 'v1.9.0\n' > "$home/mods/mw2enhanced/version-x64.txt"
  printf 'user-custom-note\n' > "$home/mods/mw2enhanced/state/dlss/user_custom.txt"
  printf '[display]\ndirectx12=1\nfsr3=1\ndlss=0\n' > "$home/mods/mw2enhanced/state/settings.ini"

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
        printf '{"tag_name":"v1.9.0","assets":[]}\n' ;;
      "https://api.github.com/repos/stxlvn/mw2_enhanced/releases/tags/v1.9.0")
        printf '{"tag_name":"v1.9.0","assets":[{"name":"mw2coop-dlss-v1.9.0.zip","digest":"sha256:%s"}]}\n' "$sha_dlss190" ;;
      "https://github.com/stxlvn/mw2_enhanced/releases/download/v1.9.0/mw2coop-dlss-v1.9.0.zip")
        cp "$zdlss190" "$out" ;;
      *) echo "Unexpected URL: $url" >&2; return 99 ;;
    esac
  }

  # 7a. DX12 + MetalFX active: downloads mw2coop_dlss.dll, stages nvngx* + native d3dcompiler_47.dll, maps fsr3=1 -> dlss=1
  STEAM_MOD_MW2=mw2enhanced STEAM_MW2_DX12=1 SIL_M2E_QUIET=1 steam_mod_prepare "$game"
  [ "$m2e_dx12_active" = 1 ]
  [ "$m2e_dx12_metalfx" = 1 ]
  [ "$m2e_dx12_d3dc" = 1 ]
  [ "$m2e_dx12_fsr3_mapped" = 1 ]
  grep -Fxq 'directx12=1' "$game/mw2coop/settings.ini"
  grep -Fxq 'd3d9on12=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'borderless=1' "$game/mw2coop/settings.ini"
  grep -Fxq 'fsr3=0' "$game/mw2coop/settings.ini"
  grep -Fxq 'dlss=1' "$game/mw2coop/settings.ini"
  LC_ALL=C grep -aFq 'M2E-DLSS-190' "$game/mw2coop/dlss/mw2coop_dlss.dll"
  LC_ALL=C grep -aFq 'GPTK4-METALFX' "$game/mw2coop/dlss/nvngx_dlss.dll"
  LC_ALL=C grep -aFq 'GPTK4-METALFX' "$game/mw2coop/dlss/_nvngx.dll"
  LC_ALL=C grep -aFq 'GPTK4-METALFX' "$game/mw2coop/dlss/nvngx.dll"
  LC_ALL=C grep -aFq 'MS-NATIVE-D3DC47' "$game/d3dcompiler_47.dll"
  grep -Fq 'e_d3dc d3dcompiler_47.dll' "$m_record"
  grep -Eq '^e_d3dc_sha [0-9a-f]{64}$' "$m_record"

  # On exit: winmm.dll, d3dcompiler_47.dll, and mw2coop/ are removed; GPTK4 nvngx* DLLs NEVER persist into state/dlss; user_custom.txt DOES persist
  steam_mod_remove "$game"
  [ ! -e "$game/winmm.dll" ]
  [ ! -e "$game/d3dcompiler_47.dll" ]
  [ ! -e "$game/mw2coop" ]
  [ ! -e "$home/mods/mw2enhanced/state/dlss/nvngx_dlss.dll" ]
  [ ! -e "$home/mods/mw2enhanced/state/dlss/_nvngx.dll" ]
  [ ! -e "$home/mods/mw2enhanced/state/dlss/nvngx.dll" ]
  [ ! -e "$home/mods/mw2enhanced/state/dlss/mw2coop_dlss.dll" ]
  [ -f "$home/mods/mw2enhanced/state/dlss/user_custom.txt" ]

  # 7b. Wine builtin d3dcompiler_47.dll alone (removing real MS one) must NOT be staged
  rm -f "$home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64/d3dcompiler_47.dll"
  ! sil_m2e_find_d3dcompiler47 >/dev/null

  # 7c. User-supplied AMD FidelityFX DLLs preserve fsr3=1 without remapping; pre-existing user d3dcompiler_47.dll is untouched
  mkdir -p "$home/mods/mw2enhanced/state/fsr3"
  printf 'amd-loader' > "$home/mods/mw2enhanced/state/fsr3/amd_fidelityfx_loader_dx12.dll"
  printf 'amd-upscaler' > "$home/mods/mw2enhanced/state/fsr3/amd_fidelityfx_upscaler_dx12.dll"
  printf '[display]\ndirectx12=1\nfsr3=1\ndlss=0\n' > "$home/mods/mw2enhanced/state/settings.ini"
  printf 'USER-OWN-D3DC47' > "$game/d3dcompiler_47.dll"
  STEAM_MOD_MW2=mw2enhanced STEAM_MW2_DX12=1 SIL_M2E_QUIET=1 steam_mod_prepare "$game"
  [ "$m2e_dx12_fsr3_mapped" = 0 ]
  grep -Fxq 'fsr3=1' "$game/mw2coop/settings.ini"
  grep -Fxq 'dlss=0' "$game/mw2coop/settings.ini"
  steam_mod_remove "$game"
  [ "$(cat "$game/d3dcompiler_47.dll")" = "USER-OWN-D3DC47" ]
  rm -f "$game/d3dcompiler_47.dll"
)
echo "7. DX12 + MetalFX staging, FSR3->MetalFX mapping, native d3dcompiler_47.dll & zero GPTK4 leak passed"

# 8. Per-Apple-Silicon-chip DX12 tuning (M1 Base, M2 Base 4K, M1 Pro 160Hz, M3 Pro 36GB, M4 Max 64GB, macOS 15 gate, user-edit preservation)
(
  home="$tmp/h8" game="$tmp/g8"
  mkdir -p "$home/mods/mw2enhanced/state" "$game/mw2coop"
  . "$kit/tools/mw2enhanced.sh"
  . "$kit/tools/dx12-common.sh"

  check_chip() {
    local brand=$1 cores=$2 mem_gb_in=$3 os_ver=$4 dw=$5 dh=$6 hz=$7 want_tier=$8 want_mtl4=$9 want_draw=${10} want_q=${11} want_ssao=${12}
    rm -f "$home/mods/mw2enhanced/state/.sil-dx12-tuned"
    printf '[display]\ndirectx12=1\n' > "$game/mw2coop/settings.ini"
    m2e_dx12_metalfx=1
    sysctl() {
      case "$2" in
        hw.memsize) echo $((mem_gb_in * 1073741824)) ;;
        hw.perflevel0.physicalcpu|hw.physicalcpu) echo 8 ;;
        hw.nperflevels) echo 2 ;;
        machdep.cpu.brand_string) echo "$brand" ;;
      esac
    }
    ioreg() { printf '  "gpu-core-count" = %s\n' "$cores"; }
    sw_vers() { echo "$os_ver"; }
    unset MW2E_D3DM_MTL4 MW2E_MAX_DRAWABLES || true
    sil_mw2enhanced_apply_dx12_tuning "$game" "$dw" "$dh" "$hz"
    [ "$m2e_dx12_tier" = "$want_tier" ] || { echo "tier got=$m2e_dx12_tier want=$want_tier ($brand)" >&2; exit 1; }
    [ "$m2e_dx12_mtl4" = "$want_mtl4" ] || { echo "mtl4 got=$m2e_dx12_mtl4 want=$want_mtl4 ($brand $os_ver)" >&2; exit 1; }
    [ "$m2e_dx12_drawables" = "$want_draw" ] || { echo "draw got=$m2e_dx12_drawables want=$want_draw ($hz Hz)" >&2; exit 1; }
    [ "$m2e_dx12_upscale_quality" = "$want_q" ] || { echo "preset got=$m2e_dx12_upscale_quality want=$want_q ($brand ${dw}x${dh})" >&2; exit 1; }
    grep -Fxq "upscale_quality=$want_q" "$game/mw2coop/settings.ini"
    grep -Fxq "ssao=$want_ssao" "$game/mw2coop/settings.ini"
    grep -Fxq 'dx12thread=1' "$game/mw2coop/settings.ini"
    grep -Fxq 'lowlatency=0' "$game/mw2coop/settings.ini"
    grep -Fxq 'dlss=1' "$game/mw2coop/settings.ini"
  }

  check_chip "Apple M1"      8  8  27.3 1920 1080  60 base 0 2 balanced    0
  check_chip "Apple M2"      8 16  27.3 3840 2160  60 base 0 2 performance 0
  check_chip "Apple M1 Pro" 16 16  27.3 2304 1296 160 pro  0 3 quality     0
  check_chip "Apple M3 Pro" 18 36  27.3 2560 1440 120 pro  1 3 quality     0
  check_chip "Apple M4 Max" 40 64  27.3 3840 2160 120 max  1 3 quality     1
  check_chip "Apple M4 Max" 40 64  15.8 3840 2160 120 max  0 3 quality     1

  # Explicit MW2E_D3DM_MTL4 override + second-launch user edit preservation
  sysctl() {
    case "$2" in
      hw.memsize) echo $((16 * 1073741824)) ;;
      hw.perflevel0.physicalcpu|hw.physicalcpu) echo 8 ;;
      hw.nperflevels) echo 2 ;;
      machdep.cpu.brand_string) echo "Apple M1 Pro" ;;
    esac
  }
  ioreg() { printf '  "gpu-core-count" = 16\n'; }
  sw_vers() { echo "27.3"; }
  printf '[display]\ndirectx12=1\ndlss=0\nupscale_quality=dlaa\nssao=1\n' > "$game/mw2coop/settings.ini"
  MW2E_D3DM_MTL4=1 sil_mw2enhanced_apply_dx12_tuning "$game" 2304 1296 160
  [ "$m2e_dx12_mtl4" = 1 ]
  grep -Fxq 'upscale_quality=dlaa' "$game/mw2coop/settings.ini"
  grep -Fxq 'ssao=1' "$game/mw2coop/settings.ini"
  grep -Fxq 'dlss=0' "$game/mw2coop/settings.ini"
)
echo "8. Per-Apple-Silicon-chip DX12 tuning (Base/Pro/Max, 4K, Metal 3/4, user-edit preservation) passed"

# 9. x86_64 Direct Scanout guard (libdx12-direct-scanout-x86_64.dylib): binary gates + Rosetta runtime probe
(
  ds_lib="$kit/payload/dx12/libdx12-direct-scanout-x86_64.dylib"
  [ -f "$ds_lib" ] || { echo "Missing $ds_lib" >&2; exit 1; }
  lipo -verify_arch x86_64 "$ds_lib"
  lipo -verify_arch arm64 "$ds_lib"
  [ "$(otool -D "$ds_lib" | tail -n 1)" = "@rpath/libdx12-direct-scanout-x86_64.dylib" ]
  otool -arch all -l "$ds_lib" | grep -q 'minos 15.0'
  codesign --verify --strict "$ds_lib" 2>/dev/null
  ! strings -a "$ds_lib" | grep -q '/Users/'
  nm -arch x86_64 -gU "$ds_lib" | grep -q ' _sil_dx12_direct_scanout_x64_active$'

  cat > "$tmp/probe_x64_ds.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <stdio.h>

int main(void) {
    @autoreleasepool {
        int *active_ptr = (int *)dlsym(RTLD_DEFAULT, "sil_dx12_direct_scanout_x64_active");
        int active = active_ptr ? *active_ptr : -1;

        CAMetalLayer *sdr90 = [CAMetalLayer layer];
        sdr90.wantsExtendedDynamicRangeContent = NO;
        sdr90.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        MTLPixelFormat got_sdr90 = sdr90.pixelFormat;
        sdr90.wantsExtendedDynamicRangeContent = YES;
        MTLPixelFormat got_hdr90r = sdr90.pixelFormat;
        sdr90.wantsExtendedDynamicRangeContent = NO;
        MTLPixelFormat got_sdr90a = sdr90.pixelFormat;

        CAMetalLayer *sdr81 = [CAMetalLayer layer];
        sdr81.wantsExtendedDynamicRangeContent = NO;
        sdr81.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
        MTLPixelFormat got_sdr81 = sdr81.pixelFormat;

        CAMetalLayer *f16 = [CAMetalLayer layer];
        f16.pixelFormat = MTLPixelFormatRGBA16Float;
        MTLPixelFormat got_f16 = f16.pixelFormat;

        printf("DS64 active=%d sdr90=%lu hdr90r=%lu sdr90a=%lu sdr81=%lu f16=%lu\n",
               active, (unsigned long)got_sdr90, (unsigned long)got_hdr90r,
               (unsigned long)got_sdr90a, (unsigned long)got_sdr81, (unsigned long)got_f16);
    }
    return 0;
}
EOF
  clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch x86_64 -mmacosx-version-min=15.0 \
    -framework AppKit -framework QuartzCore -framework Metal \
    -o "$tmp/probe_x64_ds" "$tmp/probe_x64_ds.m"
  codesign -fs - "$tmp/probe_x64_ds" >/dev/null 2>&1

  # 9a. Arms on iw4sp.exe and promotes SDR 10-bit -> BGRA8 while preserving HDR restore, sRGB81, and F16
  out=$(DYLD_INSERT_LIBRARIES="$ds_lib" "$tmp/probe_x64_ds" "C:\\mw2\\iw4sp.exe" 2>"$tmp/ds_arm.err")
  [ "$out" = "DS64 active=1 sdr90=80 hdr90r=90 sdr90a=80 sdr81=81 f16=115" ] || { echo "Unexpected probe out: $out" >&2; exit 1; }
  grep -Fq '[dx12-ds-x64] armed Direct Scanout guard for iw4sp.exe' "$tmp/ds_arm.err"

  # 9b. Silent no-op on iw-pad.exe, Steam.exe, and when SIL_DIRECT_SCANOUT=0 or MW2E_DIRECT_SCANOUT=0
  out=$(DYLD_INSERT_LIBRARIES="$ds_lib" "$tmp/probe_x64_ds" "iw-pad.exe" 2>"$tmp/ds_noop1.err")
  [ "$out" = "DS64 active=0 sdr90=90 hdr90r=90 sdr90a=90 sdr81=81 f16=115" ]
  [ ! -s "$tmp/ds_noop1.err" ]

  out=$(SIL_DIRECT_SCANOUT=0 DYLD_INSERT_LIBRARIES="$ds_lib" "$tmp/probe_x64_ds" "iw4sp.exe" 2>"$tmp/ds_noop2.err")
  [ "$out" = "DS64 active=0 sdr90=90 hdr90r=90 sdr90a=90 sdr81=81 f16=115" ]
  [ ! -s "$tmp/ds_noop2.err" ]

  out=$(MW2E_DIRECT_SCANOUT=0 DYLD_INSERT_LIBRARIES="$ds_lib" "$tmp/probe_x64_ds" "iw4sp.exe" 2>"$tmp/ds_noop3.err")
  [ "$out" = "DS64 active=0 sdr90=90 hdr90r=90 sdr90a=90 sdr81=81 f16=115" ]
  [ ! -s "$tmp/ds_noop3.err" ]
)
echo "9. x86_64 Direct Scanout guard binary gates & live Rosetta runtime probe passed"

# 10. End-to-end sandboxed launch.sh execution for Steam MW2 Enhanced DX12 + MetalFX + Direct Scanout + mouse fix
(
  sb="$tmp/launch-sb"
  sb_home="$sb/home"
  sb_kit="$sb/kit"
  sb_bin="$sb/bin"
  sb_game="$sb/game-mw2"
  mkdir -p "$sb_home/prefix-steam/drive_c/windows/system32" \
           "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64" \
           "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/logs" \
           "$sb_home/prefix-steam/dosdevices" \
           "$sb_home/cache/gptk4/D3DMetal.framework/Versions/A" \
           "$sb_home/cache/gptk4/external" \
           "$sb_home/cache/gptk4/wine/x86_64-windows" \
           "$sb_home/engine/bin" \
           "$sb_home/engine/lib/wine/x86_64-unix" \
           "$sb_home/engine/lib/wine/x86_64-windows" \
           "$sb_home/engine/lib/wine/i386-windows" \
           "$sb_home/engine/lib64" \
           "$sb_home/mods/mw2enhanced/files/x64" \
           "$sb_home/mods/mw2enhanced/files/dlss" \
           "$sb_home/mods/mw2enhanced/state" \
           "$sb_home/logs" "$sb_bin" "$sb_game/players"
  ditto "$kit" "$sb_kit"
  ln -sfn "$sb_home/prefix-steam/drive_c" "$sb_home/prefix-steam/dosdevices/c:"
  ln -sfn "/" "$sb_home/prefix-steam/dosdevices/z:"
  printf 'WINE REGISTRY Version 2\n' > "$sb_home/prefix-steam/system.reg"
  printf 'WINE REGISTRY Version 2\n' > "$sb_home/prefix-steam/user.reg"
  printf '1.7.6\n' > "$sb_home/engine/siliconium.version"
  touch "$sb_home/engine/lib/wine/x86_64-unix/"{winemac.so,winecoreaudio.so,ntdll.so,winebus.so,winemetal.so} \
        "$sb_home/engine/lib/wine/x86_64-windows/"{d3d11.dll,winemetal.dll,d3d9.dll} \
        "$sb_home/engine/lib/wine/i386-windows/"{d3d9.dll,xinput1_3.dll,dsound.dll}
  cat > "$sb_home/engine/bin/wineserver" <<'SH'
#!/bin/bash
exit 0
SH
  cat > "$sb_home/engine/lib/wine/x86_64-unix/wine" <<'SH'
#!/bin/bash
case "${1:-}" in
  regedit|wineboot|cmd|reg) exit 0 ;;
esac
if [ "${1:-}" = "./iw4sp.exe" ]; then
  {
    printf 'WINELOADER=%s\n' "${WINELOADER:-}"
    printf 'WINEDLLPATH=%s\n' "${WINEDLLPATH:-}"
    printf 'CX_ROOT=%s\n' "${CX_ROOT:-}"
    printf 'DXMT_CONFIG=%s\n' "${DXMT_CONFIG:-}"
    printf 'CX_GRAPHICS_BACKEND=%s\n' "${CX_GRAPHICS_BACKEND:-}"
    printf 'CX_ACTIVE_GRAPHICS_BACKEND=%s\n' "${CX_ACTIVE_GRAPHICS_BACKEND:-}"
    printf 'CX_APPLEGPTK_LIBD3DSHARED_PATH=%s\n' "${CX_APPLEGPTK_LIBD3DSHARED_PATH:-}"
    printf 'D3DM_MTL4=%s\n' "${D3DM_MTL4:-}"
    printf 'D3DM_ENABLE_METALFX=%s\n' "${D3DM_ENABLE_METALFX:-}"
    printf 'D3DM_NVNGX_PATH=%s\n' "${D3DM_NVNGX_PATH:-}"
    printf 'D3DM_FAST_IR=%s\n' "${D3DM_FAST_IR:-}"
    printf 'D3DM_BOUNDS_CHECK=%s\n' "${D3DM_BOUNDS_CHECK:-}"
    printf 'D3DM_MAX_FPS=%s\n' "${D3DM_MAX_FPS:-}"
    printf 'WINE_METAL_MAX_DRAWABLES=%s\n' "${WINE_METAL_MAX_DRAWABLES:-}"
    printf 'WINE_MAC_MOUSELOOK=%s\n' "${WINE_MAC_MOUSELOOK:-}"
    printf 'SIL_BO2_TRANSPARENT_CURSOR=%s\n' "${SIL_BO2_TRANSPARENT_CURSOR:-}"
    printf 'DYLD_INSERT_LIBRARIES=%s\n' "${DYLD_INSERT_LIBRARIES:-}"
    printf 'WINEDLLOVERRIDES=%s\n' "${WINEDLLOVERRIDES:-}"
    printf 'MTLD3D_CONFIG=%s\n' "${MTLD3D_CONFIG:-}"
    printf 'DIRHELPER_USER_DIR_SUFFIX=%s\n' "${DIRHELPER_USER_DIR_SUFFIX:-}"
  } > "$SIL_HOME/mw2e-launch.env"
  mkdir -p "$PWD/mw2coop/shadercache"
  printf 'CSO-RUN' > "$PWD/mw2coop/shadercache/live.cso"
fi
exit 0
SH
  chmod 755 "$sb_home/engine/bin/wineserver" "$sb_home/engine/lib/wine/x86_64-unix/wine"

  make_pe "$sb_game/iw4sp.exe" 64 "GAME-IW4SP-64" exe
  printf 'seta r_fullscreen "1"\nseta r_mode "1920x1080"\n' > "$sb_game/players/config.cfg"
  /usr/bin/bsdtar -xf "$z190_64" -C "$sb_home/mods/mw2enhanced/files/x64"
  printf 'v1.9.0\n' > "$sb_home/mods/mw2enhanced/version-x64.txt"
  make_pe "$sb_home/mods/mw2enhanced/files/dlss/mw2coop_dlss.dll" 64 "M2E-DLSS-190" dll
  printf 'v1.9.0\n' > "$sb_home/mods/mw2enhanced/version-dlss.txt"

  printf 'D3DMetal-4' > "$sb_home/cache/gptk4/D3DMetal.framework/Versions/A/D3DMetal"
  printf 'D3DMetal-4.0b4\n' > "$sb_home/cache/gptk4/VERSION"
  printf 'libd3dshared' > "$sb_home/cache/gptk4/external/libd3dshared.dylib"
  make_pe "$sb_home/cache/gptk4/wine/x86_64-windows/d3d12.dll" 64 "GPTK4-D3D12" dll
  make_pe "$sb_home/cache/gptk4/wine/x86_64-windows/nvngx-on-metalfx.dll" 64 "GPTK4-METALFX" dll
  make_pe "$sb_home/prefix-steam/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64/d3dcompiler_47.dll" 64 "MS-NATIVE-D3DC47" dll

  cat > "$sb_kit/steam.sh" <<SH
#!/bin/bash
case "\${1:-}:\${2:-}" in
  gamedir:10180|gamedir:10190) printf '%s\n' "$sb_game" ;;
  *) exit 0 ;;
esac
SH
  chmod 755 "$sb_kit/steam.sh"
  printf '\nsteam_ready() { return 0; }\n' >> "$sb_kit/tools/steam-session.sh"
  cat > "$sb_kit/tools/displaymode" <<'SH'
#!/bin/bash
case "${1:-}" in
  restore|restore-gamma) exit 0 ;;
  current) printf '2304 1296 160\n' ;;
  name) printf 'Stub Display\n' ;;
  plan-full)
    printf 'KEEP=%s\n' "${SIL_KEEP_UNSCALED:-}" > "$SIL_HOME/displaymode-keep.txt"
    printf '2304 1296 160 2304 1296 160 1x\n' ;;
  *) printf 'displaymode: 2304x1296 at 1x, 160 Hz, until pid %s ends\n' "${3:-0}" ;;
esac
SH
  chmod 755 "$sb_kit/tools/displaymode"
  # Stub ps so launch.sh sees iw4sp.exe start once and exit on the next poll
  cat > "$sb_bin/ps" <<'SH'
#!/bin/bash
if [ "${1:-}" = "-axo" ]; then
  f="$SIL_HOME/.ps-seen"
  if [ ! -f "$f" ]; then
    : > "$f"
    printf '99991 ./iw4sp.exe\n'
  fi
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ]; then
  printf '85.0\n'
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ]; then
  printf 'iw4sp.exe\n'
  exit 0
fi
exec /bin/ps "$@"
SH
  cat > "$sb_bin/curl" <<'SH'
#!/bin/bash
exit 22
SH
  chmod 755 "$sb_bin/ps" "$sb_bin/curl"

  printf 'STEAM_MOD_MW2=mw2enhanced\nSTEAM_MW2_DX12=1\nGAME_MODE=1\n' > "$sb_home/settings.conf"
  PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" SIL_HOME="$sb_home" MW2_XAUDIO=0 CX_ROOT=/stale DXMT_CONFIG=stale \
    /bin/bash "$sb_kit/launch.sh" steam mw2-sp >/dev/null 2>&1

  envf="$sb_home/mw2e-launch.env"
  [ -f "$envf" ] || { echo "launch.sh did not invoke stub iw4sp.exe" >&2; cat "$sb_home/logs/steam-mw2-sp.log" >&2 || true; exit 1; }
  env_get() { awk -F= -v k="$1" '$1 == k { print substr($0, index($0, "=") + 1); exit }' "$envf"; }

  [[ "$(env_get WINELOADER)" = *"/cache/mw2e-dx12-engine/lib/wine/x86_64-unix/wine" ]]
  [[ "$(env_get WINEDLLPATH)" = *"/cache/mw2e-dx12-engine/lib/wine" ]]
  [ -z "$(env_get CX_ROOT)" ]
  [ -z "$(env_get DXMT_CONFIG)" ]
  [ "$(env_get CX_GRAPHICS_BACKEND)" = "d3dmetal" ]
  [ "$(env_get CX_ACTIVE_GRAPHICS_BACKEND)" = "d3dmetal" ]
  [[ "$(env_get CX_APPLEGPTK_LIBD3DSHARED_PATH)" = *"/cache/gptk4/external/libd3dshared.dylib" ]]
  [ "$(env_get D3DM_ENABLE_METALFX)" = "1" ]
  [[ "$(env_get D3DM_NVNGX_PATH)" = *'\mw2coop\dlss' ]]
  [ "$(env_get D3DM_FAST_IR)" = "1" ]
  [ "$(env_get D3DM_BOUNDS_CHECK)" = "0" ]
  [ "$(env_get D3DM_MAX_FPS)" = "160" ]
  [ "$(env_get WINE_METAL_MAX_DRAWABLES)" = "3" ]
  [ "$(env_get WINE_MAC_MOUSELOOK)" = "2" ]
  [ "$(env_get SIL_BO2_TRANSPARENT_CURSOR)" = "1" ]
  [ -z "$(env_get MTLD3D_CONFIG)" ]
  [[ "$(env_get DYLD_INSERT_LIBRARIES)" = *"libdx12-direct-scanout-x86_64.dylib"* ]]
  [[ "$(env_get DYLD_INSERT_LIBRARIES)" = *"libsil-classic-qos-x86_64.dylib"* ]]
  [[ "$(env_get WINEDLLOVERRIDES)" = *"d3dcompiler_47=n,b"* ]]
  [[ "$(env_get WINEDLLOVERRIDES)" = *"d3d12,d3d12core,d3d11,d3d10,dxgi=b"* ]]
  grep -Fxq 'KEEP=0' "$sb_home/displaymode-keep.txt"
  # Clean exit: game folder has zero staged files, shadercache persisted, GPTK4 nvngx not leaked into state
  [ ! -e "$sb_game/winmm.dll" ]
  [ ! -e "$sb_game/d3dcompiler_47.dll" ]
  [ ! -e "$sb_game/mw2coop" ]
  [ -f "$sb_home/mods/mw2enhanced/state/shadercache/live.cso" ]
  [ ! -e "$sb_home/mods/mw2enhanced/state/dlss/nvngx_dlss.dll" ]
  grep -Fq 'Siliconium: MW2 Enhanced DirectX 12 active' "$sb_home/logs/steam-mw2-sp.log"

  # Re-run with MAXFPS=0 ("No cap"): D3DM_MAX_FPS must be omitted
  rm -f "$sb_home/.ps-seen" "$envf"
  PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" SIL_HOME="$sb_home" MW2_XAUDIO=0 MAXFPS=0 \
    /bin/bash "$sb_kit/launch.sh" steam mw2-sp >/dev/null 2>&1
  [ -z "$(env_get D3DM_MAX_FPS)" ]
)
echo "10. End-to-end sandboxed launch.sh Steam MW2 Enhanced DX12 + MetalFX + Direct Scanout + mouse fix passed"
echo "ALL MW2 ENHANCED CHECKS PASSED"
