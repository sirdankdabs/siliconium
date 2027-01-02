#!/bin/bash
# Siliconium: Black Ops III's Mod Tools (Steam app 455130: the Mod Tools
# launcher, Radiant with its effects editor, the Asset Property Editor, the map
# compiler and linker), from Steam's own downloads, in Steam's prefix
# (prefix-steam). Steam's files are never changed.
#
# The tools work in one folder holding the game and themselves (on Windows
# they were installed into the game's folder; Steam now gives them a folder of
# their own, "Call of Duty Black Ops III 455130", and the launcher no longer
# finds the game). So they run from a workspace in Siliconium's folder,
# bo3-modtools/Call of Duty Black Ops III (tools/steam-copy.sh, as CoD4X's and
# IW7-Mod's copies): at each start the game and the tools are put there as
# APFS clones (no disk space), and a minute after the tools close Steam's
# files leave it again. What stays is the player's work: maps, compiled maps,
# mods, assets, the tools' databases. Uninstalling the game or the tools in
# Steam never deletes it.
#
#   bo3-modtools.sh status          state=installed|downloading|missing
#                                   game=<the game's folder>  tools=<the tools' folder>
#                                   workspace=<the workspace>  work=<the Mac folder>
#   bo3-modtools.sh work [--reveal] the Mac folder of the player's work,
#                                   Documents/Black Ops III Mod Tools: links to
#                                   the workspace's work folders (Finder opens
#                                   them like folders; inside the tools it is
#                                   Documents\Black Ops III Mod Tools, as Wine's
#                                   Documents is the Mac's); --reveal shows it
#   bo3-modtools.sh start           opens the Mod Tools launcher; returns when
#                                   every tool (and a map test it started) is closed
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
. "$kit/tools/configure-ds4.sh"
if [ -f "$kit/tools/rosetta-hot-pages.sh" ]; then
  . "$kit/tools/rosetta-hot-pages.sh"
  sil_rosetta_hot_pages_load_settings "$home/settings.conf"
  sil_rosetta_hot_pages_resolve other
fi
engine="$home/engine"
export WINEPREFIX="$home/prefix-steam" WINEMSYNC=1 WINEDEBUG=${WINEDEBUG:--all} CX_ROOT="$engine"
# the same Wine server link as Steam's (steam.sh): one server for the prefix
mkdir -p "$home/campaign" "$home/logs"
ln -sfn "$engine/bin/wineserver" "$home/campaign/wineserver"
export WINESERVER="$home/campaign/wineserver"
wine="$engine/lib/wine/x86_64-unix/wine"
app=455130
log="$home/logs/bo3-modtools.log"
step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

game=$(bash "$kit/steam.sh" gamedir 311210)
tools=$(bash "$kit/steam.sh" gamedir "$app")
state=$(bash "$kit/steam.sh" state "$app")
[ -n "$game" ] || state=missing
. "$kit/tools/steam-copy.sh"
if [ -n "$game" ] && [ -d "$game" ]; then
  ws=$(sil_copy_target_dir bo3-modtools "$game")
else
  ws="$home/bo3-modtools/Call of Duty Black Ops III"
fi
# The player's work in the workspace (fixed paths below its root, as the tools
# and the launcher build them): map sources (map_source/<xx>/<map>.map), the
# maps and mods being built (usermaps, mods), the assets made for them
work_dirs="map_source usermaps mods model_export source_data texture_assets sound_assets"
work="$HOME/Documents/Black Ops III Mod Tools"

# The Mac folder: one link per work folder of the workspace (those that
# exist; map_source, usermaps and mods always do). Links only: nothing is
# copied, and anything else the player keeps there is never touched.
make_work() {
  local d
  mkdir -p "$work" "$ws/map_source" "$ws/usermaps" "$ws/mods" || return 1
  for d in $work_dirs; do
    [ -d "$ws/$d" ] || continue
    if [ -L "$work/$d" ]; then
      [ "$(readlink "$work/$d")" = "$ws/$d" ] && continue
      rm -f "$work/$d"
    fi
    [ -e "$work/$d" ] || ln -s "$ws/$d" "$work/$d"
  done
}
# Variables for every program of the prefix: Wine gives them the values in
# its registry (HKCU\Environment) over the ones passed from here (measured
# 2026-11-22), and the tools' own launcher script stores them there with
# setx, which Wine does not have. One import of every value (regedit, UTF-16
# as launch.sh's)
reg_import() {   # [<key>] <name>=<value> | -<name> (removed) ...
  local f kv n v
  f=$(mktemp "$home/cache/sil-reg.XXXXXX") || return 1
  { printf '\xff\xfe'
    { printf 'Windows Registry Editor Version 5.00\r\n\r\n'
      for kv in "$@"; do
        # (a name can be a path: its backslashes escaped as the value's)
        case "$kv" in
          \[*) printf '\r\n%s\r\n' "$kv"; continue ;;
          -*) n=${kv#-}; n=${n//\\/\\\\}; printf '"%s"=-\r\n' "${n//\"/\\\"}"; continue ;;
        esac
        n=${kv%%=*}; n=${n//\\/\\\\}; n=${n//\"/\\\"}
        v=${kv#*=}; v=${v//\\/\\\\}; v=${v//\"/\\\"}
        printf '"%s"="%s"\r\n' "$n" "$v"
      done
    } | iconv -f UTF-8 -t UTF-16LE
  } > "$f"
  "$wine" regedit /S "$(sil_winpath "$f")" > /dev/null 2>&1
  rm -f "$f"
}

case "${1:-}" in
status)
  echo "state=$state"
  echo "game=$game"
  echo "tools=$tools"
  echo "workspace=$ws"
  echo "work=$work"
  ;;
work)
  make_work || die "could not make $work"
  [ "${2:-}" = --reveal ] && open "$work"
  ;;
start)
  [ -x "$wine" ] || die "install the Siliconium engine first"
  [ -f "$kit/tools/sync-dxmt.sh" ] && . "$kit/tools/sync-dxmt.sh" && install_own_winemetal || true
  # Keep the shared engine's own Wine Unix modules synced (same SHA-256
  # allowlists as launch.sh) so opening Mod Tools directly gets every update.
  mt_sync_module() {
    local driver="$engine/lib/wine/x86_64-unix/$1"
    local patched="$kit/payload/x86_64-unix/$1" digest staged
    shift
    [ -f "$patched" ] && grep -Fxq 'base=own 0.2.3' "$engine/siliconium.version" 2>/dev/null || return 0
    cmp -s "$driver" "$patched" && return 0
    digest=$(shasum -a 256 < "$driver") || return 1
    case " $* " in *" ${digest%% *} "*) ;; *) return 0 ;; esac
    staged=$(mktemp "$driver.XXXXXX") || return 1
    if ! cp -p "$patched" "$staged" ||
       { ! codesign -v "$staged" 2>/dev/null && ! codesign -fs - "$staged" 2>/dev/null; } ||
       { [ ! -e "$driver.sil-original" ] && ! ln "$driver" "$driver.sil-original"; } ||
       ! mv -f "$staged" "$driver"; then
      rm -f "$staged"; return 1
    fi
  }
  mt_sync_module ntdll.so \
    d3cbebc31c425a6edeb275f1fa1dc43af6db66af452febafb799e42a534bad6f \
    ecd38a1b1eb54e8626b02916dc0c8ad670f9c73d01b2c349d251469297e0d720 \
    d72f4350b1a9533fa772482e6734da57b4b5f611711d57994756a71fa0778715 \
    7d48fea8725d61f3fad9068e5693ee69f61680c961eafe6acf80b60501516531 \
    8062ae779b0fa10f5913d0cff992ef69bd16243ae1f1c6789bc562147d713ca8 \
    2068ba701d0c64ec4a9a4304103380582487beaa8f6df4f98bee997c75623dfc \
    cf6619544a4201c18b4b337f6cbc15dc6a3a2cf489ab4d3aedbadcc167d64ae4 \
    1de9e9e85c2733340b94d3414e1272b939e6e16b1ccb2a8820c1529604f976d6 || true
  mt_sync_module winebus.so \
    b6790857a870c4fb717b048f9524e9754548c21ccd89a30c1b04a8c4d68b64da \
    3c859730eaf6256ce2fac5fae0641d9db00bbf70ff591661b62fca7e26a82bca \
    dcebc1e398e2a2ea96d8a481391aca5c7329f2b9de613032ea46c7cc3f7d0d71 \
    84af9eed34201aedb4a7fb76a890c87031696ac35f28e6bff29a5b0d9342763f \
    1e8e5e30b24ff999a97d97cd5733f59c694dc1e01d1f66bbd7c5aa6e3d1b60a0 \
    2491ada4fb6774e48089e027725bf89bf0230a454ac71e58149bd23ff035dc5c || true
  mt_sync_module winecoreaudio.so \
    570a756b9f72d4e26769431ea419719cebfbd14c9f1c52ddcd8abd2b61510883 \
    fb6c9d52aefb1180e4c716c52f873929f91e6e0290a6955f23fe69cf7ab85c8d \
    ac720fac925251b1d22065cca7c7f7c73e16d4610edc4ec6c393e3d16f7f4744 \
    e718898df611dc623e33eb1858994a4647506e3a97db881273e942a1593411f9 \
    01261c3e94eb9e0de78aaeca4b1704e7f31e4887a9201c550fcb523f3ce1f2e0 || true
  mt_sync_module winemac.so \
    9e1546c897a168aec2387f771a058a9afae0eea0c392a98339137e6fc464bf9f \
    db3332fdf57b72dda60dfdaf59ef978fdd55a7a7e0596455195b7edbdd4e350a \
    c44cf8ab1819267438299b0ce2573ffa015ca77260fbbb63e26823b26d3a639c \
    6afccb6313e968b4ba6d8ba9346f1d33f36be14b32967eb9af4079376fdea1c2 \
    60213e14b7d1c501219605d9d523b9f1888ca946565d9dc0c4069db1ccd038cb \
    9b5bb6fc39ff94d1020576e3155f79a6afc81dcc91b4b3b70c60e6841553b4a0 \
    5624f8cc1a09006bbb3f6c57938ef76ac48e566d820ca1e0f39d216da85d5a69 \
    f3a79c3d8d1f09588e78726263bab22f6acd045849de2a479bfae25150b04045 \
    6be7a63ece9504e8f4a7d8e8f4b2409f5bb683ea281cdd39509eef105eff380e \
    2509d6c5a391e5da36a1c97a9cc61bfbffa5b2275f36e197bc4c777ca1e27dd0 \
    5412976bc72c5b4843eed6fac2048910befbebef21abf50ebf5627a44386547a \
    0724dd99b4ad120402a956b9b1836647ccc9431201916c77938ac69f9e55ac95 \
    eb5eb337107f33cf3fe728e2abd6b3ee6b84bc000768ff0f9d790e045b00108e \
    2af530d00139527d319ddf3821c1c849029842b2b02c9490453eab610066debd \
    4e621b5de62d1f4e9f26d3c6219693298ec4edb23f3a693ab793232bb2106137 \
    96033465f2e08f71281d46e7a97b44545a05b182290e3992c47945c17b8a09b7 \
    c730b0cefc86a1654bea4c42a18a537a18dbf134b904d4536c2cdab5078e427e \
    23f4edc1dd8364a7a20c63a51a3c361a9404ab8d846ef6536bfb073057200ae9 \
    a366206465593aa556e7545e06318385afd1f97d35085e877f599bb5a6a40cfa \
    3bd209cc5f59c7e797a743993097a42f0007e4830f8dfdc6f942fcddcef4dc87 \
    35ecf0321046b4113d0451cd33936a6b8f0a979a13c351c2156a4797483438a2 \
    2e976572e0a8ca15ac7a6df317d5a749c956c19d9cd44a9627f9c21e2028e4ed \
    83509a4ac62cdaf219323e2349f0cd8ee4421c7018d0b98c0d1e00425bc94b30 \
    22b7ca4e6bab572c54bac7172944d2cf4dd196482cea16333a9b78a4282da1d8 \
    df03e116ae509ba5a89dddba7b685adc45b99863f8642f85a66b93edb5f3c4b3 \
    b5d7d9df4d61caf1c1c1f04b22a26b765c6fb4b5ba529f813bb4a1caa087960d \
    08e935394e5fa2007ae9be5f44d9c5adeb4ea0a57298f2684cfa33f7bda689dd \
    a966a2aa05ce3560242febe51dab9ca931d5e1f0cb11228ea18231fbdb693bc5 \
    24312ae4de1846aa71d7d6f0df0ecd02d3f4d1c48bd6bae6e2dfc081f14e93ac \
    61605201fb844ee08a49201a5576acbada102db678eac8fefbf77b8e6a93932f \
    21c6edac00000713fd43dbe09f50e3c47efdc3e4c6ff87b456351ae44ee452b6 || true
  [ -n "$game" ] && [ -f "$game/BlackOps3.exe" ] || die "Black Ops III is not downloaded in Steam: the Mod Tools need the game"
  [ "$state" = installed ] && [ -n "$tools" ] || die "the Mod Tools are not downloaded yet: press Mod Tools in the Steam Library"
  launcher=bin/modlauncher.exe
  [ -f "$tools/$launcher" ] || die "the Mod Tools launcher ($launcher) is not in Steam's download: let Steam verify the Mod Tools"
  mkdir -p "$home/cache"
  . "$kit/tools/winpath.sh"
  pgrep -f "$(sil_copy_exe bo3-modtools "$ws")" > /dev/null && die "the Mod Tools are already open"
  # Steam in the background: the launcher signs in to it (Workshop publishing)
  # and a map test starts the game, which needs it
  step "Starting Steam"
  bash "$kit/steam.sh" ready || exit 1
  step "Preparing the Mod Tools workspace"
  over=; [ "$tools" != "$game" ] && over=$tools
  sil_copy_make bo3-modtools "$game" "$ws" "$over" || {
    [ "$sil_copy_error" = clones ] &&
      die "the Mod Tools need Black Ops III and the Mod Tools on the same APFS drive (your Mac's disk or an APFS external SSD): Siliconium merges them without copying them"
    die "${sil_copy_error:-could not prepare the Mod Tools workspace in $ws}"; }
  # a minute after the tools close, Steam's files leave the workspace; the
  # game's community fix (below) leaves it at once, and helper processes stop.
  mt_watch_pid=
  lfp=
  mt_cleanup() {
    [ -n "${lfp:-}" ] && kill "$lfp" 2> /dev/null || true
    [ -n "${mt_watch_pid:-}" ] && kill "$mt_watch_pid" 2> /dev/null || true
    declare -F steam_mod_remove > /dev/null && steam_mod_remove "$ws"
    ( /bin/bash "$kit/tools/steam-copy.sh" release bo3-modtools "$sil_copy_dir" "$sil_copy_gen" 60 > /dev/null 2>&1 & )
  }
  trap mt_cleanup EXIT
  make_work || printf '%s\n' "Warning: could not make $work" >&2
  # The launcher's own script (modtools_launcher.bat): both roots = the
  # workspace, the asset cache in its share\assetconvert. Drawing: Radiant's,
  # the Asset Editor's and the game's Direct3D 11 on Metal (DXMT), new
  # shaders compiled in the background (no stall while flying through a map),
  # frames paced at the display's refresh rate
  # The workspace as a drive of its own (X:\): the tools start each other with
  # unquoted command lines (GdtDBTrayLauncher runs bin\GdtDBTray.N.tmp), which
  # Windows and Wine split at each space and try word by word; under
  # "Application Support" a stray file named ~/Library/Application stopped
  # that search, GdtDBTray never ran, and Radiant's lighting crashed loading
  # the map (2026-11-22). No spaces, and short paths (MAX_PATH) for deep assets
  if letter=$(sil_drive_for "$ws"); then root="$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]'):\\"
  else root="$(sil_winpath "$ws")\\"; fi
  # (a hold a killed game left behind is undone first, as launch.sh does)
  "$kit/tools/displaymode" restore >> "$home/logs/displaymode.log" 2>&1 || true
  read -r dw dh hz < <("$kit/tools/displaymode" current 2>/dev/null || true)
  # A map test's screen as the Steam Library's Black Ops III (launch.sh,
  # tools/steam-games.sh BOIII_SCREEN): the desktop's size at the rate of the
  # mode the map test's hold (mt_watch) will use, as launch.sh: displaymode
  # plan, the hold's own rule (a scaled 2560x1440 HiDPI desktop at 154 Hz:
  # its 1x mode's 160 Hz; an unscaled HiDPI desktop kept: its own rate)
  # Read global settings first, then apply Steam BO3 per-title overrides
  # (STEAM_BO3_*) matching launch.sh so Settings -> Black Ops III reaches Mod Tools.
  for _mt_key in DISPLAY_MODE KEEP_HIDPI HIDE_ON_CMDTAB MAXFPS BO2_FRAME_PACING BO2_ASYNC DXMT_LATENCY_FIX WINEMETAL_FIX SIL_DXMT_OCCLUSION_GUARD WINE_MAC_MOUSELOOK BOIII_GRAPHICS BOIII_SCREEN STEAM_SCREEN; do
    if [ -z "${!_mt_key+x}" ]; then
      _mt_val=$(sed -n "s/^[[:space:]]*${_mt_key}[[:space:]]*=[[:space:]]*\\([A-Za-z0-9_-]*\\).*/\\1/p" \
                "$home/settings.conf" 2> /dev/null | tail -n 1)
      [ -n "$_mt_val" ] && printf -v "$_mt_key" '%s' "$_mt_val"
    fi
  done
  for _mt_key in DISPLAY_MODE KEEP_HIDPI HIDE_ON_CMDTAB MAXFPS DXMT_LATENCY_FIX WINEMETAL_FIX STEAM_SCREEN; do
    _mt_pk="STEAM_BO3_${_mt_key}"
    _mt_val="${!_mt_pk:-}"
    if [ -z "${!_mt_pk+x}" ]; then
      _mt_val=$(sed -n "s/^[[:space:]]*${_mt_pk}[[:space:]]*=[[:space:]]*\\([A-Za-z0-9_-]*\\).*/\\1/p" \
                "$home/settings.conf" 2> /dev/null | tail -n 1)
    fi
    if [ -n "$_mt_val" ]; then
      if [ "$_mt_key" = MAXFPS ] && [ "$_mt_val" = auto ]; then unset MAXFPS
      else printf -v "$_mt_key" '%s' "$_mt_val"; fi
      printf -v "$_mt_pk" '%s' "$_mt_val"
    fi
  done
  # Read BO3_AUDIO_DEVICE verbatim (preserving spaces, ":", "#", ",", quotes,
  # trailing "=", and backslashes that appear in real macOS CoreAudio DeviceUIDs).
  if [ -z "${BO3_AUDIO_DEVICE+x}" ] && [ -f "$home/settings.conf" ]; then
    _mt_aud_found=0
    _mt_aud_val=
    while IFS= read -r _mt_line || [ -n "${_mt_line:-}" ]; do
      _mt_line=${_mt_line%$'\r'}
      case "$_mt_line" in *=*) ;; *) continue ;; esac
      _mt_ak=${_mt_line%%=*}
      _mt_av=${_mt_line#*=}
      case "$_mt_ak" in ''|\#*) continue ;; esac
      _mt_ak=${_mt_ak//[[:space:]]/}
      if [ "$_mt_ak" = BO3_AUDIO_DEVICE ]; then
        _mt_aud_val=${_mt_av//$'\r'/}
        _mt_aud_found=1
      fi
    done < "$home/settings.conf"
    [ "$_mt_aud_found" = 1 ] && BO3_AUDIO_DEVICE=$_mt_aud_val
  fi
  if [ "${DISPLAY_MODE:-1}" != 0 ] && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
    case "${KEEP_HIDPI:-1}" in 0) mt_keep=0 ;; 2) mt_keep=2 ;; *) mt_keep=1 ;; esac
    read -r _ _ plan_hz _ < <(SIL_KEEP_UNSCALED=$mt_keep "$kit/tools/displaymode" plan "$dw" "$dh" 2> /dev/null || true)
    [[ ${plan_hz:-} =~ ^[1-9][0-9]*$ ]] && hz=$plan_hz
  fi
  mt_cap=${MAXFPS:-${hz:-0}}
  [[ $mt_cap =~ ^[1-9][0-9]*$ ]] || mt_cap=0
  if [ "${BO2_ASYNC:-1}" != 0 ]; then dxmt="d3d11.asyncPipelineCompile=True;"
  else dxmt="d3d11.asyncPipelineCompile=False;"; fi
  if [ "$mt_cap" != 0 ] && [ "${BO2_FRAME_PACING:-1}" != 0 ]; then
    dxmt="d3d11.preferredMaxFrameRate=$mt_cap;$dxmt"
  fi
  [ "${DXMT_LATENCY_FIX:-1}" != 0 ] &&
    dxmt="${dxmt}d3d11.displaySyncEnabled=${DXMT_DISPLAY_SYNC:-0};d3d11.maxFrameLatency=${DXMT_MAX_LATENCY:-1};d3d11.maximumDrawableCount=${DXMT_MAX_DRAWABLES:--1};d3d11.presentSyncMode=${DXMT_PRESENT_SYNC:-1};d3d11.framebufferOnly=True;"
  # The tools' database of assets (gdtdb/gdt.db, the player's own file) keeps
  # the path each source file had: when the workspace's Windows path changes,
  # every asset showed up twice ("Duplicate ... asset"). It is rebuilt then
  # (gdtdb /update, ~20 s at the launcher's start)
  if [ "$(cat "$home/bo3-modtools/.root" 2> /dev/null)" != "$root" ]; then
    mkdir -p "$home/bo3-modtools"
    rm -f "$ws/gdtdb/gdt.db" "$ws/gdtdb/gdt.db-wal" "$ws/gdtdb/gdt.db-shm"
    printf '%s' "$root" > "$home/bo3-modtools/.root"
  fi
  # Microsoft's Visual C++ 2012 runtime, which Steam downloads with the Mod
  # Tools (Steamworks Shared, _CommonRedist\vcredist\2012) and runs on Windows
  # before their first start: the tools use its Concurrency Runtime, which
  # Wine's msvcr110 leaves unimplemented (Radiant's lighting hung, the linker
  # needs it). Installed once, as Steam does (/quiet /norestart); the other
  # programs of the prefix keep Wine's own (its default load order)
  s32="$WINEPREFIX/drive_c/windows/system32"
  ms_crt() { [ -f "$s32/msvcr110.dll" ] && [ -f "$s32/msvcp110.dll" ] &&
             [ "$(dd if="$s32/msvcr110.dll" bs=1 skip=64 count=16 2> /dev/null)" != "Wine builtin DLL" ] &&
             [ "$(dd if="$s32/msvcp110.dll" bs=1 skip=64 count=16 2> /dev/null)" != "Wine builtin DLL" ]; }
  if ! ms_crt; then
    shared=$(bash "$kit/steam.sh" gamedir 228980)
    redist="$shared/_CommonRedist/vcredist/2012/vcredist_x64.exe"
    [ -f "$redist" ] || die "Microsoft's Visual C++ 2012 runtime is missing from Steam's download: let Steam verify the Mod Tools"
    step "Installing Microsoft's Visual C++ 2012 runtime (from Steam)"
    "$wine" "$(sil_winpath "$redist")" /quiet /norestart > /dev/null 2>&1
    ms_crt || die "Microsoft's Visual C++ 2012 runtime did not install"
  fi
  # Beside the tools in the workspace: msvcr110.dll = ours, forwarding every
  # export to Microsoft's (here as msvcr110_ms.dll) but _resetstkoflw
  # (tools/msvcr110-forward.c). Radiant calls that at start; Microsoft's and
  # Wine's put a guard page in the stack in use, every page below it then
  # faulted once as the stack grew, and under Rosetta 2 one of those faults (a
  # push inside translated code) ended Radiant before its window ("rosetta
  # error: unexpectedly need to EmulateForward on a synchronous exception").
  # It also makes the Concurrency Runtime call FlushProcessWriteBuffers one
  # thread at a time: Wine on macOS reads every thread's registers there, and
  # two threads doing it at once froze for good (the runtime's workers all
  # asleep; Radiant's light bake stopped at random, 2026-11-22). And it lets
  # the asset database's folder watch work (filter 0x1ff includes a change
  # kind Wine refuses: two of Radiant's threads spun, and Radiant never
  # finished closing, so the launcher's Build stopped after Light)
  cmp -s "$kit/payload/bo3-modtools/msvcr110.dll" "$ws/bin/msvcr110.dll" ||
    cp "$kit/payload/bo3-modtools/msvcr110.dll" "$ws/bin/msvcr110.dll" || die "could not prepare the Mod Tools' runtime"
  cmp -s "$s32/msvcr110.dll" "$ws/bin/msvcr110_ms.dll" ||
    cp "$s32/msvcr110.dll" "$ws/bin/msvcr110_ms.dll" || die "could not prepare the Mod Tools' runtime"
  # The asset database's tray program (bin\GdtDBTray.exe, which the tools
  # start as bin\GdtDBTray.<n>.tmp) is 32-bit: Microsoft's 32-bit runtime too
  # (Steam runs both installers), and our 32-bit msvcr110 in its place in
  # Steam's prefix (syswow64; the tray finds the tools' 64-bit one in bin
  # first and passes it by), Microsoft's beside it as msvcr110_ms.dll
  # (tools/msvcr110-forward.c, 32-bit build; Microsoft's file kept as
  # msvcr110.dll.sil-original). Only the tray uses it (overrides below):
  # Wine's own msvcr110 does not defer to another file there, so every other
  # program of the prefix keeps Wine's. It makes the tray's folder watch work
  # (as Radiant's above) and fixes how a read of gdtDb's output that fails
  # (gdtDb has ended) reports itself: Wine signalled it as finished, the
  # tray's log line for that case crashed it, and "GdtDBTray.0.tmp has
  # encountered a serious problem" showed at every start of the tools
  # (2026-11-22)
  s64="$WINEPREFIX/drive_c/windows/syswow64"
  wine_dll() { [ "$(dd if="$1" bs=1 skip=64 count=16 2> /dev/null)" = "Wine builtin DLL" ]; }
  x86=$kit/payload/bo3-modtools/msvcr110-x86.dll
  if ! { [ -f "$s64/msvcr110_ms.dll" ] && ! wine_dll "$s64/msvcr110_ms.dll" &&
         [ -f "$s64/msvcp110.dll" ] && ! wine_dll "$s64/msvcp110.dll"; }; then
    # ours there but Microsoft's missing: its file back first (or Wine's)
    cmp -s "$x86" "$s64/msvcr110.dll" && [ -f "$s64/msvcr110.dll.sil-original" ] &&
      cp -p "$s64/msvcr110.dll.sil-original" "$s64/msvcr110.dll"
    if wine_dll "$s64/msvcr110.dll" || wine_dll "$s64/msvcp110.dll"; then
      redist="$(bash "$kit/steam.sh" gamedir 228980)/_CommonRedist/vcredist/2012/vcredist_x86.exe"
      [ -f "$redist" ] || die "Microsoft's Visual C++ 2012 runtime (32-bit) is missing from Steam's download: let Steam verify the Mod Tools"
      step "Installing Microsoft's Visual C++ 2012 runtime, 32-bit (from Steam)"
      "$wine" "$(sil_winpath "$redist")" /quiet /norestart > /dev/null 2>&1
    fi
    { ! wine_dll "$s64/msvcr110.dll" && ! cmp -s "$x86" "$s64/msvcr110.dll" &&
      cp -p "$s64/msvcr110.dll" "$s64/msvcr110_ms.dll"; } ||
      die "Microsoft's Visual C++ 2012 runtime (32-bit) did not install"
  fi
  if ! cmp -s "$x86" "$s64/msvcr110.dll"; then
    [ -e "$s64/msvcr110.dll.sil-original" ] || cp -p "$s64/msvcr110.dll" "$s64/msvcr110.dll.sil-original"
    cp "$x86" "$s64/msvcr110.dll" || die "could not prepare the Mod Tools' runtime (32-bit)"
  fi
  # Textures: the tools convert their TIFF images to 64-bit RGBA through WIC,
  # which Wine could not do from 16-bit gray, 24-bit BGR or 32-bit BGRA (no
  # texture loaded; Radiant crashed loading a map). Our windowscodecs.dll
  # (patches/wine-windowscodecs-64bpprgba.patch) goes where COM loads it from,
  # Steam's prefix system32 (Wine's own kept as windowscodecs.dll.sil-original);
  # only the tools below use it (per-exe overrides), every other program keeps
  # the engine's builtin one (Wine's default load order)
  if ! cmp -s "$kit/payload/bo3-modtools/windowscodecs.dll" "$s32/windowscodecs.dll"; then
    [ -e "$s32/windowscodecs.dll.sil-original" ] || cp -p "$s32/windowscodecs.dll" "$s32/windowscodecs.dll.sil-original"
    cp "$kit/payload/bo3-modtools/windowscodecs.dll" "$s32/windowscodecs.dll" || die "could not prepare the Mod Tools' image converter"
  fi
  # Radiant's Direct3D 11 beside it (bin\d3d11.dll; Radiant only, the other
  # tools keep the engine's: overrides below): the engine's DXMT with
  # patches/dxmt-discard-flush, which sends DXMT's pending work to the GPU
  # after 1024 buffers renamed by DISCARD maps (DXMT's own profile for
  # Radiant_modtools.exe). Radiant's light bake without a window (the
  # launcher's Light) maps one constant buffer with DISCARD ~80,000 times a
  # second and never flushes or presents; DXMT reuses a renamed buffer only
  # once the GPU has finished the work it was renamed in, which was never
  # sent, so Radiant took a new Metal buffer every few maps (+250-400 MB/s;
  # once 74 GB with the swap full, 2026-11-22). The games keep the engine's DXMT
  # When DXMT_LATENCY_FIX=0 or WINEMETAL_FIX=0 rolled back winemetal.dll, skip
  # deploying bo3-modtools/d3d11.dll (which imports low-latency winemetal symbols)
  # so Radiant falls back cleanly to builtin d3d11.dll instead of crashing on load.
  mt_radiant_d3d11=builtin
  if [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ]; then
    cmp -s "$kit/payload/bo3-modtools/d3d11.dll" "$ws/bin/d3d11.dll" ||
      cp "$kit/payload/bo3-modtools/d3d11.dll" "$ws/bin/d3d11.dll" || die "could not prepare Radiant's Direct3D 11"
    mt_radiant_d3d11=native,builtin
  elif [ -f "$ws/bin/d3d11.dll" ] && cmp -s "$kit/payload/bo3-modtools/d3d11.dll" "$ws/bin/d3d11.dll"; then
    rm -f "$ws/bin/d3d11.dll"
  fi
  # Radiant's lighting ray-traces with Intel Embree (bin\embree64r.dll), which
  # pins each of its worker threads with SetThreadIdealProcessorEx and gives
  # up after the first one when that fails; Wine's is a stub that fails, and
  # Embree's scene build then waited for the missing workers for good (the
  # bake stopped at "Probes...."). bin\embree64r.dll = ours
  # (tools/embree-forward.c): every export forwarded to Steam's, here as
  # embree64r_steam.dll (an APFS clone), with that one call made to work
  cmp -s "$kit/payload/bo3-modtools/embree64r.dll" "$ws/bin/embree64r.dll" ||
    cp "$kit/payload/bo3-modtools/embree64r.dll" "$ws/bin/embree64r.dll" || die "could not prepare Radiant's ray tracer"
  cmp -s "$tools/bin/embree64r.dll" "$ws/bin/embree64r_steam.dll" ||
    { rm -f "$ws/bin/embree64r_steam.dll"; cp -c "$tools/bin/embree64r.dll" "$ws/bin/embree64r_steam.dll" 2> /dev/null ||
      cp "$tools/bin/embree64r.dll" "$ws/bin/embree64r_steam.dll"; } || die "could not prepare Radiant's ray tracer"
  # A map's sounds: the linker builds its sound zone with sound\snd_convert.exe
  # (.NET; Wine Mono here). Its classes are marked beforefieldinit, which lets
  # a runtime run their static constructors early: Mono's JIT ran them while
  # compiling Main, before Main had read the folders from its command line,
  # SoundData's then combined a null folder (ArgumentNullException), no sound
  # zone was written, the link ended with an error (80/208) and maps had none
  # of their own sounds (2026-11-22). Microsoft's runtime runs them at first
  # use. The workspace's copy has that flag cleared on the 16 classes with a
  # static constructor (one bit each), so Mono runs them at first use too: for
  # the Steam release the kit knows (SHA-256), any other stays as Steam's
  snd=$ws/sound/snd_convert.exe
  snd_steam=03ee891962a3e57b120f932a31b6a504b9ce4455f2755497db40cc3db59acb06
  snd_ours=9288d792de695786b603a0526479df6a8626c4d78750451b640d26e6ac0d3c42
  if [ "$(shasum -a 256 "$snd" 2> /dev/null | cut -d' ' -f1)" = "$snd_steam" ]; then
    rm -f "$snd.sil" && cp "$snd" "$snd.sil" &&
      for o in 140204 140358 140680 140876 141240 141268 141380 141450 141506 \
               142136 142178 142290 142374 142430 142458 142682; do
        printf '\000' | dd of="$snd.sil" bs=1 seek="$o" count=1 conv=notrunc 2> /dev/null || break
      done
    if [ "$(shasum -a 256 "$snd.sil" 2> /dev/null | cut -d' ' -f1)" = "$snd_ours" ]; then mv -f "$snd.sil" "$snd"
    else rm -f "$snd.sil"; printf '%s\n' "Warning: could not prepare the sound converter (maps keep no sounds of their own)" >> "$log"; fi
  elif [ "$(shasum -a 256 "$snd" 2> /dev/null | cut -d' ' -f1)" != "$snd_ours" ]; then
    printf '%s\n' "Warning: unknown sound converter in Steam's Mod Tools: left as it is" >> "$log"
  fi
  # Radiant's layered-material library (bin\t7_layered_material_library.txt:
  # t7_modtools.prj.json names it, Radiant opens it from its own folder) is not
  # in Steam's download. Without it Radiant took the library as changed, and
  # after the launcher's Light (no window) it asked "...has unsaved changes.
  # Would you like to save?" instead of closing, so the Build never reached
  # Link (2026-11-22). An empty library, as Radiant itself saves one (format
  # version 1, no entries), once: from then on it is the player's file, where
  # Radiant's Layered Material Editor saves (an empty file is "corrupt")
  [ -e "$ws/bin/t7_layered_material_library.txt" ] ||
    printf 'LayeredMaterialLibrary 1\n' > "$ws/bin/t7_layered_material_library.txt" ||
    die "could not prepare Radiant's layered-material library"
  # The community fix the player chose for Black Ops III in the Steam Library
  # (tools/steam-mods.sh, STEAM_MOD_BO3), when it also suits a map test
  # (md_tools: Clean Ops): a map test is the game started from the workspace
  # (the launcher's Run), so the fix goes there while the tools run, as into
  # Steam's folder for Play, and leaves with them (the exit trap above). None
  # or another fix: the game as before (what an earlier start left goes)
  [ -n "${STEAM_MOD_BO3+x}" ] ||
    STEAM_MOD_BO3=$(sed -n 's/^[[:space:]]*STEAM_MOD_BO3[[:space:]]*=[[:space:]]*\([A-Za-z0-9_]*\).*/\1/p' \
                    "$home/settings.conf" 2> /dev/null | tail -n 1)
  reg_pending=()
  reg() {   # steam-mods.sh's registry calls (as launch.sh's): into the import below
    local op=$1 key=$2 name= data=
    shift 2
    while [ $# -gt 0 ]; do case "$1" in /v) name=$2; shift 2 ;; /d) data=$2; shift 2 ;; *) shift ;; esac; done
    reg_pending+=("[HKEY_CURRENT_USER\\${key#HKCU\\}]")
    if [ "$op" = add ]; then reg_pending+=("$name=$data"); else reg_pending+=("-$name"); fi
  }
  s_id=bo3 s_part=sp s_exe=BlackOps3.exe s_pad=native s_argv=() steam_x87_programs= m_tools=1
  . "$kit/tools/steam-mods.sh"
  m_record="$home/bo3-modtools/mod-installed.list"
  steam_mod_prepare "$ws" || die "$m_error"
  if [ "$m_mod" = cleanops ] && declare -F sil_rosetta_hot_pages_resolve >/dev/null 2>&1; then
    sil_rosetta_hot_pages_resolve cleanops
  fi
  steam_mod_args "$ws"
  [ "$m_mod" = none ] || printf '%s\n' "Community fix for map tests: $m_mod" >> "$log"
  # A map test runs as the launcher's Steam app: the launcher starts
  # BlackOps3.exe with its own environment (as on Windows), where Steam's
  # sign-in leaves its app ID. A fix whose server checks the game's Steam
  # ticket (md_appid: Clean Ops takes Black Ops III's only, and closed the
  # game) needs the game's: the launcher then runs as that app (Steam shows the
  # tools as Black Ops III). Tried first (2026-11-23): the launcher from bin\
  # with a steam_appid.txt naming the tools and one naming Black Ops III where
  # the map test starts; Steam still counted the game as the tools' (455130)
  # and Clean Ops refused it again. None or another fix: the tools' app
  mt_app=$app
  if [ "$m_mod" != none ] && steam_mod_def "$m_mod" && [ -n "$md_appid" ]; then mt_app=$md_appid; fi
  # The Steam Library's cursor fix (launch.sh: an invisible Mac cursor, the Dock
  # and menu bar hidden) stays in the prefix after a game and reached the
  # tools the launcher starts (logs: "[Si14]: BO2 cursor workaround enabled"):
  # an editor needs the Mac's own pointer. The next game sets it again.
  # Per tool (AppDefaults): Microsoft's runtime (msvcr110 = ours, above) for
  # those that use its Concurrency Runtime; the image converter for those that
  # load textures; Radiant also with Microsoft's dbghelp.dll from bin (Wine's
  # destroyed one heap twice when Radiant's lighting threads used it at once)
  # and with its own Direct3D 11 (above; the other tools: the engine's); the
  # tray program with our 32-bit runtime (above), under each name it runs as
  # A map test's fullscreen through the window compositor, not by capturing
  # the display (the Steam Library's Play sets its own before each start): a
  # captured display left everything black behind a windowed game and the
  # player could not record the screen (2026-11-23)
  # A map test hides on Cmd-Tab like the Steam Library's games (launch.sh
  # SIL_HIDE_ON_DEACTIVATE: only a window that covers the screen, so the
  # tools' own windows never hide); HIDE_ON_CMDTAB=0: off
  # (the desktop's HiDPI mode while it is hidden, SIL_DISPLAYMODE_RECORD: only
  # with CMDTAB_DESKTOP_MODE=1, as in launch.sh; the game stays at 1x)
  [ -n "${HIDE_ON_CMDTAB+x}" ] ||
    HIDE_ON_CMDTAB=$(sed -n 's/^[[:space:]]*HIDE_ON_CMDTAB[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' \
                     "$home/settings.conf" 2> /dev/null | tail -n 1)
  [ -n "${CMDTAB_DESKTOP_MODE+x}" ] ||
    CMDTAB_DESKTOP_MODE=$(sed -n 's/^[[:space:]]*CMDTAB_DESKTOP_MODE[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' \
                          "$home/settings.conf" 2> /dev/null | tail -n 1)
  unset SIL_HIDE_ON_DEACTIVATE SIL_DISPLAYMODE_RECORD
  if [ "${HIDE_ON_CMDTAB:-1}" != 0 ] && [ "${CMDTAB_DESKTOP_MODE:-0}" = 1 ]; then
    hide_env=(__CX_UNIX_SIL_HIDE_ON_DEACTIVATE=1 "__CX_UNIX_SIL_DISPLAYMODE_RECORD=$home/cache/displaymode-desktop")
    export SIL_HIDE_ON_DEACTIVATE=1 SIL_DISPLAYMODE_RECORD="$home/cache/displaymode-desktop"
  elif [ "${HIDE_ON_CMDTAB:-1}" != 0 ]; then
    hide_env=(__CX_UNIX_SIL_HIDE_ON_DEACTIVATE=1 -__CX_UNIX_SIL_DISPLAYMODE_RECORD)
    export SIL_HIDE_ON_DEACTIVATE=1
  else hide_env=(-__CX_UNIX_SIL_HIDE_ON_DEACTIVATE -__CX_UNIX_SIL_DISPLAYMODE_RECORD); fi
  mt_occ_env=(-__CX_UNIX_SIL_DXMT_OCCLUSION_GUARD)
  if [ -n "${SIL_DXMT_OCCLUSION_GUARD:-}" ]; then
    export SIL_DXMT_OCCLUSION_GUARD
    mt_occ_env=("__CX_UNIX_SIL_DXMT_OCCLUSION_GUARD=$SIL_DXMT_OCCLUSION_GUARD")
  fi
  mt_rhp_env=()
  if [ -n "${SIL_ROSETTA_HOT_PAGES:-}" ]; then
    mt_rhp_env+=("__CX_UNIX_SIL_ROSETTA_HOT_PAGES=$SIL_ROSETTA_HOT_PAGES")
  else
    mt_rhp_env+=(-__CX_UNIX_SIL_ROSETTA_HOT_PAGES)
  fi
  if [ -n "${X87_JIT_HOT_PAGES:-}" ]; then
    mt_rhp_env+=("__CX_UNIX_X87_JIT_HOT_PAGES=$X87_JIT_HOT_PAGES")
  else
    mt_rhp_env+=(-__CX_UNIX_X87_JIT_HOT_PAGES)
  fi
  unset SIL_AUDIO_OUTPUT_UID SIL_AUDIO_FOLLOW_DEFAULT __CX_UNIX_SIL_AUDIO_OUTPUT_UID __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT
  _mt_audio_uid=${BO3_AUDIO_DEVICE:-}
  _mt_audio_uid=${_mt_audio_uid//$'\r'/}
  _mt_audio_uid=${_mt_audio_uid//$'\n'/}
  _mt_audio_low=$(printf '%s' "$_mt_audio_uid" | tr '[:upper:]' '[:lower:]')
  if [ -n "$_mt_audio_uid" ] && [ "$_mt_audio_low" != auto ] && [ "$_mt_audio_low" != default ]; then
    export SIL_AUDIO_OUTPUT_UID="$_mt_audio_uid"
    mt_audio_env=("__CX_UNIX_SIL_AUDIO_OUTPUT_UID=$_mt_audio_uid" -__CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT)
  else
    export SIL_AUDIO_FOLLOW_DEFAULT=1
    mt_audio_env=(-__CX_UNIX_SIL_AUDIO_OUTPUT_UID __CX_UNIX_SIL_AUDIO_FOLLOW_DEFAULT=1)
  fi
  mt_ml_mode="${WINE_MAC_MOUSELOOK:-2}"
  export WINE_MAC_MOUSELOOK="$mt_ml_mode"
  ov='HKEY_CURRENT_USER\Software\Wine\AppDefaults'
  tray=("[$ov\\GdtDBTray.exe\\DllOverrides]" msvcr110=native,builtin)
  for n in 0 1 2 3 4 5 6 7 8 9; do tray+=("[$ov\\GdtDBTray.$n.tmp\\DllOverrides]" msvcr110=native,builtin); done
  reg_import "${tray[@]}" '[HKEY_CURRENT_USER\Environment]' \
             "TA_GAME_PATH=$root" "TA_TOOLS_PATH=$root" "TA_LOCAL_ASSET_CACHE=${root}share\\assetconvert\\" \
             CX_GRAPHICS_BACKEND=dxmt "DXMT_CONFIG=$dxmt" -__CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR \
             -DXMT_SHADER_CACHE_PATH -DXMT_METALFX_SPATIAL_SWAPCHAIN \
             "__CX_UNIX_WINE_MAC_MOUSELOOK=$mt_ml_mode" "${mt_occ_env[@]}" "${mt_rhp_env[@]}" \
             "${hide_env[@]}" "${mt_audio_env[@]}" \
             '[HKEY_CURRENT_USER\Software\Wine\Drivers\winecoreaudio.drv]' -DefaultOutput -DefaultVoiceOutput \
             "[$ov\\Radiant_modtools.exe\\DllOverrides]" msvcr110=native,builtin msvcp110=native,builtin \
               windowscodecs=native,builtin dbghelp=native,builtin "d3d11=$mt_radiant_d3d11" \
             "[$ov\\asseteditor_modtools.exe\\DllOverrides]" msvcr110=native,builtin msvcp110=native,builtin \
               windowscodecs=native,builtin d3d11=builtin \
             "[$ov\\cod2map64.exe\\DllOverrides]" msvcr110=native,builtin msvcp110=native,builtin \
               windowscodecs=native,builtin d3d11=builtin \
             "[$ov\\linker_modtools.exe\\DllOverrides]" msvcr110=native,builtin msvcp110=native,builtin d3d11=builtin \
             "[$ov\\umbraconvert.exe\\DllOverrides]" windowscodecs=native,builtin \
             "[$ov\\BlackOps3.exe\\Mac Driver]" CaptureDisplaysForFullscreen=n \
             ${reg_pending[@]+"${reg_pending[@]}"}
  unset SIL_BO2_TRANSPARENT_CURSOR __CX_UNIX_SIL_BO2_TRANSPARENT_CURSOR
  # The linker hung for good after its first image with all 10 cores of an
  # M1 Pro shown to it (0 % CPU; ProtonDB reports the same on Linux): with the
  # performance cores only (8 there) it links (mp_cube: 16.9 s; 4 cores:
  # 23.2 s). Every tool started from here inherits it
  pcores=$(sysctl -n hw.perflevel0.logicalcpu 2> /dev/null || sysctl -n hw.ncpu)
  case "$pcores" in
    [1-9]|[1-9][0-9]) cpus=$(seq -s, 0 $((pcores - 1))); export WINE_CPU_TOPOLOGY="$pcores:${cpus%,}" ;;
  esac
  # A map test starts Black Ops III: Media Foundation's video decoders through
  # the engine's GStreamer, as for the Steam Library's Black Ops III
  export GST_PLUGIN_SYSTEM_PATH_1_0="$engine/lib64/gstreamer-1.0" GST_PLUGIN_PATH_1_0= \
         GST_REGISTRY_1_0="$home/cache/gstreamer-registry.bin"
  # macOS Game Mode, as for the games (tools/game-bundle.sh; GAME_MODE=0 in
  # settings.conf: off): the launcher runs on the "Siliconium Game" loader
  # (WINELOADER), and so does a map test. Wine starts every program another
  # one starts on its own loader, whatever the parent runs on (tested
  # 2026-11-23: the map test ran on it, no Game Mode); the one hook it has
  # per program (X87_SIDECAR_PROGRAMS, read from the launcher's environment)
  # starts BlackOps3.exe through payload/bo3-modtools/bundle-exec, which puts
  # the game on WINELOADER's loader (no x87 sidecar: a 64-bit game). The other
  # tools stay windowed on Wine's loader; Steam and the setup above stay on
  # the engine's own loader
  [ -n "${GAME_MODE+x}" ] ||
    GAME_MODE=$(sed -n 's/^[[:space:]]*GAME_MODE[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' \
                "$home/settings.conf" 2> /dev/null | tail -n 1)
  . "$kit/tools/game-bundle.sh"
  mt_wine=$wine gm_env=(-u WINELOADER -u X87_SIDECAR_PATH -u X87_SIDECAR_PROGRAMS)
  # The map test's hook is on (the player's choice, 2026-11-24: the map test
  # runs as "Siliconium Game", in Game Mode, as the Steam Library's games);
  # MODTOOLS_GAME_MODE=0 in settings.conf: the game on Wine's own loader
  [ -n "${MODTOOLS_GAME_MODE+x}" ] ||
    MODTOOLS_GAME_MODE=$(sed -n 's/^[[:space:]]*MODTOOLS_GAME_MODE[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' \
                         "$home/settings.conf" 2> /dev/null | tail -n 1)
  if [ "${GAME_MODE:-1}" != 0 ] && gb=$(game_bundle "$wine"); then
    mt_wine=$gb
    gm_env=(-u X87_SIDECAR_PATH -u X87_SIDECAR_PROGRAMS WINELOADER="$gb")
    if [ "${MODTOOLS_GAME_MODE:-1}" != 0 ] && [ -x "$kit/payload/bo3-modtools/bundle-exec" ]; then
      gm_env=(WINELOADER="$gb" X87_SIDECAR_PATH="$kit/payload/bo3-modtools/bundle-exec" X87_SIDECAR_PROGRAMS=BlackOps3.exe)
    fi
  fi
  # A map test's screen as the Steam Library's Black Ops III (BOIII_SCREEN):
  # fullscreen at the desktop's size and rate, written before each start, in
  # the workspace's own settings (players/config.ini, Key = "value" // range).
  # A map test at another size (1920x1080 on a 2560x1440 desktop) made Wine
  # switch the display's mode: seconds of black screen at each Cmd-Tab
  mt_ini() {   # <key> <value>
    local f="$ws/players/config.ini" tmp
    mkdir -p "$ws/players" || return 0
    [ -f "$f" ] || : > "$f"
    tmp=$(mktemp "$f.XXXXXX") || return 0
    K="$1" V="$2" awk '
      BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"] }
      !done && index($0, k " = \"") == 1 {
        rest = substr($0, length(k) + 5); q = index(rest, "\"")
        if (q) { print k " = \"" v "\"" substr(rest, q + 1); done = 1; next }
      }
      { print }
      END { if (!done) printf "%s = \"%s\"\r\n", k, v }
    ' "$f" > "$tmp" && mv -f "$tmp" "$f" || rm -f "$tmp"
  }
  # Seed first-start Apple Silicon BO3 defaults into ws/players/config.ini
  # when missing (matching Steam BO3 in steam-games.sh).
  if [ "${BOIII_GRAPHICS:-1}" != 0 ] && [ ! -f "$home/bo3-modtools/.defaults-bo3" ] && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
    mt_ram_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
    mt_gpu_cores=$(ioreg -rd1 -c IOAccelerator 2>/dev/null | awk -F'= ' '/gpu-core-count/{print $2; exit}')
    [[ ${mt_gpu_cores:-} =~ ^[0-9]+$ ]] || mt_gpu_cores=10
    mt_vmem=0.95 mt_tex=0 mt_res=100
    [ "$mt_ram_gb" -le 8 ] && { mt_vmem=0.75; mt_tex=1; }
    if [ "${dw:-0}" -ge 3200 ]; then mt_res=70
    elif [ "${dw:-0}" -ge 2000 ]; then mt_res=80
    elif [ "$mt_gpu_cores" -le 10 ] && [ "${dw:-0}" -ge 1900 ]; then mt_res=85
    fi
    mt_ini AutoDetectHasRun 1
    mt_ini RestrictGraphicsOptions 0
    mt_ini FullScreenMode 1
    mt_ini WindowSize "${dw}x$dh"
    mt_ini RefreshRate "${hz:-60}"
    mt_ini Vsync 0
    mt_ini BackbufferCount 3
    mt_ini MaxFrameLatency 2
    mt_ini VideoMemory "$mt_vmem"
    mt_ini ResolutionPercent "$mt_res"
    mt_ini MeshQuality 0
    mt_ini TextureQuality "$mt_tex"
    mt_ini TextureFilter 2
    mt_ini DisableDynamicLightShadows 0
    mt_ini DisableDynamicSunShadows 0
    mt_ini SpotShadowTextureSize 2048
    mt_ini ShadowFiltering 1
    mt_ini VolumetricLightingEnabled 0
    mt_ini OITLayers 8
    mt_ini SSAOTechnique "GTAO Medium Quality"
    mt_ini AATechnique "Filmic SMAA T2x"
    mt_ini SubsurfaceScattering 0
    mt_ini MotionBlur Off
    mkdir -p "$home/bo3-modtools" && : > "$home/bo3-modtools/.defaults-bo3"
  fi
  if { [ "${STEAM_BO3_STEAM_SCREEN:-}" = 1 ] || { [ "${STEAM_SCREEN:-1}" != 0 ] && [ "${BOIII_SCREEN:-1}" != 0 ]; }; } && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
    mt_ini FullScreenMode 1
    mt_ini WindowSize "${dw}x$dh"
    [ -n "${hz:-}" ] && mt_ini RefreshRate "$hz"
    [ -n "${hz:-}${MAXFPS:-}" ] && mt_ini MaxFPS "$mt_cap"
  fi
  # While a map test runs, as for the Steam Library's games (launch.sh): the
  # display held as for the Steam Library's games (launch.sh hold_1x_size: an
  # unscaled HiDPI desktop kept, a scaled one at 1x), and the focus helper
  # (payload/iw6/iw6-focus), which restores the game's window at once after
  # Cmd-Tab. Each map test gets its own; they end with it
  mt_watch() {
    local g keep
    _mt_w_fp= _mt_w_waiter= _mt_w_dm=
    trap '[ -n "${_mt_w_fp:-}" ] && kill "$_mt_w_fp" 2>/dev/null; [ -n "${_mt_w_waiter:-}" ] && kill "$_mt_w_waiter" 2>/dev/null; [ -n "${_mt_w_dm:-}" ] && kill "$_mt_w_dm" 2>/dev/null; true' EXIT TERM INT
    # (as launch.sh's hold_1x_size: a scaled desktop held at 1x; KEEP_HIDPI=2 keeps it)
    case "${KEEP_HIDPI:-1}" in 0) keep=0 ;; 2) keep=2 ;; *) keep=1 ;; esac
    while :; do
      g=$(pgrep -f '\\BlackOps3\.exe' | head -n 1)
      if [ -z "$g" ]; then
        pgrep -f "$tools_re" > /dev/null || return 0
        sleep 1; continue
      fi
      ( while pgrep -qf '\\BlackOps3\.exe'; do sleep 2; done ) > /dev/null 2>&1 &
      _mt_w_waiter=$!
      if [ "${DISPLAY_MODE:-1}" != 0 ] && [ -n "${dw:-}" ] && [ -n "${dh:-}" ]; then
        SIL_KEEP_UNSCALED=$keep "$kit/tools/displaymode" "$dw" "$dh" "$_mt_w_waiter" >> "$home/logs/displaymode.log" 2>&1 &
        _mt_w_dm=$!
      fi
      if [ -x "$kit/payload/iw6/iw6-focus" ] && [ -f "$kit/payload/iw6/iw6-restore.exe" ]; then
        local mt_hide=1
        [ "${HIDE_ON_CMDTAB:-1}" = 0 ] && mt_hide=0
        SIL_FOCUS_FROM="io.github.siliconium:Steam.exe:modlauncher.exe" \
        SIL_HIDE_ON_DEACTIVATE="$mt_hide" \
          "$kit/payload/iw6/iw6-focus" 0 "$wine" "$kit/payload/iw6/iw6-restore.exe" BlackOps3.exe >> "$log" 2>&1 &
        _mt_w_fp=$!
      fi
      wait "$_mt_w_waiter"
      [ -n "${_mt_w_fp:-}" ] && kill "$_mt_w_fp" 2> /dev/null
      _mt_w_fp= _mt_w_waiter= _mt_w_dm=
    done
  }
  printf '%s\n' "--- $(date) Mod Tools: $ws ($root)${gb:+ [Game Mode loader]}" >> "$log"
  step "Opening the Mod Tools"
  # Started directly with Steam's app ID (the tools', or a fix's: above), as
  # the Steam Library starts its games, by its path on the workspace's drive:
  # the process then names it, as the tools it starts do (with "./bin/…" the
  # wait below did not see it)
  (cd "$ws" && env "${gm_env[@]}" SteamAppId=$mt_app SteamGameId=$mt_app "$mt_wine" "${root}bin\\modlauncher.exe" >> "$log" 2>&1 &)
  # Every tool runs from the workspace (bin\…), and a map test is the game
  # from there: wait until none of them is left
  tools_re=$(sil_copy_exe bo3-modtools "$ws")
  for _ in $(seq 1 60); do pgrep -f "$tools_re" > /dev/null && break; sleep 1; done
  pgrep -f "$tools_re" > /dev/null || die "the Mod Tools did not start (see logs/bo3-modtools.log)"
  # (mt_watch matches the game by its process name, "P:\\BlackOps3.exe": the helpers name it without a folder)
  mt_watch &
  mt_watch_pid=$!
  # The launcher's own window as a game's (launch.sh focus_helper): in front
  # when it appears (if Siliconium or Steam still is) and restored at once
  # after Cmd-Tab; it ends with the launcher
  lfp=
  if [ -x "$kit/payload/iw6/iw6-focus" ] && [ -f "$kit/payload/iw6/iw6-restore.exe" ]; then
    SIL_FOCUS_FROM="io.github.siliconium:Steam.exe" \
    SIL_HIDE_ON_DEACTIVATE=0 \
      "$kit/payload/iw6/iw6-focus" 0 "$wine" "$kit/payload/iw6/iw6-restore.exe" modlauncher.exe >> "$log" 2>&1 &
    lfp=$!
  fi
  while pgrep -f "$tools_re" > /dev/null; do sleep 2; done
  [ -n "$lfp" ] && kill "$lfp" 2> /dev/null
  # The tray program stays on after the tools (on Windows it sits in the
  # notification area; the next start of the tools ends it and starts a new
  # one): ended with them, as Windows ends a program (TerminateProcess)
  pgrep -fl 'GdtDBTray\.[0-9]+\.tmp' 2> /dev/null | grep -o 'GdtDBTray\.[0-9]*\.tmp' | sort -u |
    while IFS= read -r t; do "$wine" taskkill /F /IM "$t" > /dev/null 2>&1; done
  printf '%s\n' "--- $(date) Mod Tools closed" >> "$log"
  ;;
*)
  die "usage: bo3-modtools.sh status | work [--reveal] | start"
  ;;
esac
