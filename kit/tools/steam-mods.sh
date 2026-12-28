# Siliconium: community fixes for the Steam Library's games, sourced by
# launch.sh after steam-games.sh. The player picks one per game in the app
# (settings.conf STEAM_MOD_<GAME>=<mod>; none or missing: the game exactly as
# without this file). A fix is downloaded once from its author's official
# source into Siliconium's own folder (mods/<mod>/files) and checked against
# the SHA-256s pinned in payload/steam/mods/<mod>.files or published with
# the release for auto-updating fixes. It never ships in the
# app. Its files go into the game's folder only while the part it is for
# runs and only where the game has no file of that name: the game's own files
# are never changed, and what was put there goes again when the game quits
# (or, after a crash, at the next start of that game).
#
# steam_mod_def <mod> sets:
#   md_game   the Steam Library game          md_parts  the parts it is for
#   md_base   URL its files are downloaded from (+ the path in <mod>.files)
#   md_zip    or: the release archive (URL, SHA-256, folder in it)
#   md_exe    the executable started instead of the game's (it becomes
#             s_exe: every per-executable setting follows it)
#   md_pad    native: the fix plays the controller itself (no pad-mapper)
#   md_start  a launcher started instead of the game's executable, which
#             starts the game itself (the game's process keeps its name)
#   md_extra  files the fix or the game makes in the game's folder because of
#             it: removed with the fix (only those the folder did not have)
#   md_dlls   DLLs the game loads from its folder (native first, this
#             executable only)
#   md_conf   the fix's settings files among its files: the player's copy
#             (kept in mods/<mod>/ when the game quits) is used once there is one
#   md_args   arguments added to the game's
#   md_keep   1: launch.sh sets those DLLs' load order itself every start
#             (nothing to undo when another fix or none is chosen)
#   md_load   DLLs the game loads from its folder in place of Wine's own: that
#             one file native (its full path in this executable's load order),
#             so the same DLL loaded from the system folder stays Wine's
#   md_self   files the fix updates itself (its own updater, from its author):
#             taken out when the game quits whatever they hold, with what the
#             updater leaves beside them (names starting like theirs that the
#             folder did not have); an updated copy (whole, and the fix's by
#             the internal name md_selfid in its version information) is kept
#             in mods/<mod>/self/ for the next start
#   md_state  folders and files the fix keeps its state in (settings, logs,
#             what it downloads) in the game's folder: kept in
#             mods/<mod>/state/ between games
#   md_tools  1: also used when the game's Mod Tools start it (a map test,
#             bo3-modtools.sh, which sets m_tools=1)
#   md_appid  the Steam app the game must run as for the fix (its server
#             checks the game's Steam ticket): the Mod Tools then run as that
#             app, so their map tests do too (bo3-modtools.sh)
steam_mod_all="cod1plus cod1plus_iwpad iw3spmod iwpad mw2enhanced mw2enhanced_iwpad t4me t6spmod t7patch bo1pad cleanops shield h2mod"
steam_mod_def() {
  md_game= md_parts= md_base= md_zip=() md_exe= md_start= md_extra= md_pad= md_dlls= md_conf= md_keep= md_args=()
  md_load= md_self= md_selfid= md_state= md_tools= md_appid=
  case "$1" in
    # COD1Plus (1.6X / cod1reloaded, github.com/cod1plus/client): Call of Duty
    # Multiplayer community client (modern server browser, competitive rulesets,
    # in-game Ctrl+M settings menu, widescreen/FOV, PAM & workshop downloads,
    # low-latency frame pacing). Auto-updates from its official GitHub release
    # on every launch and runs in a zero-space APFS clone (tools/cod1plus.sh) so
    # Steam's Call of Duty folder and Campaign stay untouched.
    cod1plus) md_game=cod1 md_parts=mp md_dlls=mss32 ;;
    # Picker metadata only. steam_mod_prepare resolves the actual fix first.
    cod1plus_iwpad) md_game=cod1 md_parts="sp mp" ;;
    # T4Me (T4M Enhanced, JBShady; no licence, so downloaded from its GitHub
    # release): World at War's campaign and Zombies with higher engine limits,
    # unlocked field of view, controller menu navigation and gamepad auto-aim,
    # a HUD-scale fix. Its d3d9.dll in the game's folder hands drawing to
    # dxvk.dll there: our own DXVK (the engine's, as World at War uses it
    # without the fix), not the stock DXVK it ships. Siliconium writes its
    # settings: our DXVK on, and its XAudio change off (World at War keeps the
    # game's own XAudio2 2.0, whose music Wine's would leave silent), and
    # dontaskagain.LAA, so it never offers to patch the game's executable
    # (Wine already gives it 4 GB: WINE_LARGE_ADDRESS_AWARE).
    t4me) md_game=waw md_parts=sp md_dlls=d3d9 md_keep=1 md_pad=native
          md_zip=(https://github.com/JBShady/T4M-Enhanced/releases/download/r49/d3d9.7z
                  c635e1de283d36a71f91c1ebc7fc1ab74b8017b1544ea6df13a9145123f0ce50 .) ;;
    # IW-Pad v0.1.3 (GalvarinoDev, GPL-3.0): controller support with console aim
    # assist, button prompts and menu navigation for the campaigns of Call of
    # Duty (2003), United Offensive, Call of Duty 2, and 64-bit/32-bit Modern
    # Warfare 2 and 3 (it checks the executable's build and does nothing on an
    # unknown build). iw-pad.exe starts the game with its arguments and loads
    # the matching DLL into it (plus the classic UI/glyph pack for CoD1/UO/CoD2);
    # its flag file makes MW2/MW3 write steam_appid.txt, so it is not restarted
    # through Steam; iw-pad.log is the DLL's own log. Its controller settings
    # (gpad_* and BUTTON_* / AUX* binds) stay in the player's config: the game
    # without it ignores them.
    iwpad) md_game="cod1 uo cod2 waw mw2 mw3" md_parts=sp md_start=iw-pad.exe md_pad=native
           md_extra="noship_create_steam_appid.txt steam_appid.txt iw-pad.log iw-pad.old.log"
           md_zip=(https://github.com/GalvarinoDev/IW-Pad/releases/download/v0.1.3/iw-pad.zip
                   85c420909d11e1ab0e1863eaa49b3e3f0b98e35376e1b34929fcd1431b28877e .) ;;
    # Modern Warfare 2 Enhanced (stxlvn, MIT / GPL-3.0-or-later;
    # github.com/stxlvn/mw2_enhanced): 2-player online & split-screen campaign
    # co-op, developer console (~), cg_weaponFov, raw mouse input, font/text
    # fixes, borderless fullscreen and experimental DX11/DX12 renderers for
    # Steam's Modern Warfare 2 (2009). Loaded via winmm.dll proxy + mw2coop/
    # (tools/mw2enhanced.sh); md_pad=native keeps pad-mapper.exe out of the way
    # so split-screen gamepads never collide with keyboard input.
    mw2enhanced) md_game=mw2 md_parts=sp md_dlls=winmm md_pad=native ;;
    # Modern Warfare 2 Enhanced + IW-Pad combined: loads MW2 Enhanced
    # (winmm.dll + mw2coop/, with [native] padwidth=0 and solopad=0 so IW-Pad's
    # controller input, aim assist, rumble, glyphs and R_TextWidth hook run
    # cleanly without double input) alongside IW-Pad v0.1.3 (iw-pad.exe -> iw-pad.dll)
    # for native analog controller support, console aim assist and Xbox/PS
    # button prompts in Solo Campaign and Online Co-op.
    mw2enhanced_iwpad) md_game=mw2 md_parts=sp md_dlls=winmm md_start=iw-pad.exe md_pad=native
                       md_extra="noship_create_steam_appid.txt steam_appid.txt iw-pad.log iw-pad.old.log"
                       md_zip=(https://github.com/GalvarinoDev/IW-Pad/releases/download/v0.1.3/iw-pad.zip
                               85c420909d11e1ab0e1863eaa49b3e3f0b98e35376e1b34929fcd1431b28877e .) ;;
    # T6SP-Mod (Rattpak; closed source, no licence, so downloaded from its
    # GitHub release): Black Ops II's campaign with a developer console,
    # unlocked settings (field of view above 90), gamepad aim assist
    # (pc_aim_assist) and its own settings (spmod.cfg, kept in Siliconium's
    # folder between games). Started with Steam's
    # SteamAppId, T6SP-Mod.exe runs the game in its own process (its window
    # is the game's): it is the executable, so every per-executable setting
    # (x87, display capture) follows it.
    t6spmod) md_game=bo2 md_parts=sp md_exe=T6SP-Mod.exe md_extra=__T6SP-Mod
             md_base=https://github.com/Rattpak/T6SP-Mod-Release/releases/download/v1.0.0-Beta/ ;;
    # Steam BO3 uses one executable for all modes. Only that executable gets
    # the manual package's DirectSound override. Skip Mod Tools map tests
    # (v3.09 crashed with +devmap under Wine) and the separate BOIII client.
    t7patch) md_game=bo3 md_parts=sp md_dlls=dsound md_state=crashes.log ;;
    # Clean Ops (nxghtwolf; closed source, no licence, so downloaded from its
    # author: the d3d11.dll cleanops.dev/download/ serves, from its GitHub at
    # the commit that published that build): Black Ops III's community patch
    # for Multiplayer (exploit and crash protection, its cheater blacklist,
    # its own lobby tools and server browser, an in-game menu). Its d3d11.dll
    # in the game's folder hands drawing on to the system's Direct3D 11: that
    # file alone loads native (md_load), so the Direct3D 11 it loads from the
    # system folder stays the engine's DXMT, as without it (a plain
    # d3d11=native,builtin chained to Steam's prefix's system32 d3d11.dll,
    # Advanced Warfare's DXMT; tested 2026-11-23). It updates itself from its
    # GitHub at the game's start (an older build may be refused online): its
    # newest copy is kept for the next start (md_self). Its folder (cleanops/:
    # settings, logs, the files it downloads the first time) and its menu's
    # window positions (imgui.ini, Dear ImGui's file, written into the game's
    # folder: seen 2026-11-23) are kept in Siliconium's folder between games.
    # A map test from the Mod Tools uses it too (md_tools), as Black Ops III
    # (md_appid): its server refused the Mod Tools' Steam ticket (app 455130,
    # which a map test inherits from the launcher) and it closed the game
    # ("Exiting: Could not establish a secure connection", 2026-11-23).
    cleanops) md_game=bo3 md_parts=sp md_load=d3d11 md_self=d3d11.dll md_selfid=cleanopsT7 md_tools=1
              md_state="cleanops imgui.ini" md_appid=311210
              md_base=https://raw.githubusercontent.com/notnightwolf/cleanopsT7/5f57da63a38d517f93d027baf428c83170cb7a81/ ;;
    # IW3SP-MOD (JerryALT, GPL-3.0; gitea.com/JerryALT/iw3sp_mod): Call of
    # Duty 4's campaign with its own controller support (console aim assist),
    # no frame cap, raw mouse. Its executable (iw3sp_mod.exe + game.dll) has
    # the game's code, so it is downloaded from the author's update server.
    # Its updater stays off (the checked files stay as they are); its
    # controller support is turned on the first time (steam_mod_args). Its
    # language choice (iw3sp_data/settings.json) is kept in Siliconium's
    # folder; __iw3sp_mod is the game's "did not quit properly" marker.
    # (+devmap on the command line left it on the loading screen: the app
    # never passes one.)
    iw3spmod) md_game=cod4 md_parts=sp md_base=https://jerryalt.codeberg.page/ md_exe=iw3sp_mod.exe md_pad=native
              md_extra=__iw3sp_mod md_args=(+set iw3sp_auto_update 0) ;;
    # BO1 Gamepad Plus (Castlesea, MIT; github.com/Castlesea/BO1-Gamepad-Plus):
    # Black Ops' campaign and Zombies (BlackOps.exe; it checks the game's build
    # and leaves its tweaks off on another). Its xinput1_3.dll in the game's
    # folder passes the controller on to Wine's XInput and adds radial stick
    # deadzones, the D-pad as arrow keys in menus, and aim dvars without the
    # console turn acceleration; its settings file (bo1pad.ini) is the
    # player's, kept between games; bo1pad.log is its log. Its borderless
    # launcher (an administrator .exe) is not used: Siliconium sets the
    # display itself.
    # NOT OFFERED by the app (session 11, v1.0 under Wine): it found no
    # controller (Wine's XInput loaded from system32 as native), its thread
    # crashed with the x87 sidecar (unexpected trap at a plain instruction)
    # and without the sidecar Zombies stayed on "Connecting..."; kept here so
    # a previous choice is still cleaned up.
    bo1pad) md_game=bo1 md_parts=sp md_dlls=xinput1_3 md_conf=bo1pad.ini md_extra=bo1pad.log
            md_zip=(https://github.com/Castlesea/BO1-Gamepad-Plus/releases/download/v1.0/BO1-Gamepad-Plus-v1.0.zip
                    4d50d41953e176f40ce303f8ab1d45e960d580c298cd69498d7f0152e5be0750 .) ;;
    # Shield (project-bo4, GPL-3.0; github.com/project-bo4/shield-development;
    # its "Build R2" for the game's June 2026 build from Scroptss' fork, the
    # offsets update sent to project-bo4 as PR #76: project-bo4's own R1 closes
    # the current game): Battle.net's Black Ops 4 without
    # its online services, from its XInput9_1_0.dll proxy in the game's folder
    # (native, BlackOps4.exe only): a built-in Demonware server emulator
    # (offline play), an in-game console, GSC and Lua mods. Its instructions
    # start the game as BlackOps4.exe, not through Battle.net: so does
    # tools/battlenet-games.sh with it. It needs the publisher files that
    # Battle.net's first start of the game downloads (the folder's LPC).
    # Its own settings, log and mods/plugins folders (made in the game's folder
    # at its first start, 2026-11-23) are kept in Siliconium's folder between
    # games; the offline profile it plays with is the game's own
    # (players/bnet-<id>), left in place.
    shield) md_game=bo4 md_parts=all md_dlls=xinput9_1_0 md_state="project-bo4 project-bo4.json project-bo4.log"
            md_base=https://github.com/Scroptss/shield-development/releases/download/XInput9_1_0.dll/ ;;
    # H2-Mod (alicealys, GPL-3.0; github.com/alicealys/h2-mod): runs Battle.net's
    # Modern Warfare 2 Campaign Remastered offline without Battle.net via a
    # zero-space symlink staging folder (tools/h2mod.sh) so Battle.net's files
    # stay completely untouched.
    h2mod) md_game=mw2r md_parts=all ;;
    *) return 1 ;;
  esac
}

m_mod=none m_error= m_start= m_iwpad_warn= m_iwpad_auto=0 m_iwpad_auto64=0 m_dir=
m_store="$home/mods"
steam_mod_for() { case " $md_game " in *" $1 "*) return 0 ;; esac; return 1; }
if [ "${s_client:-}" = own ]; then m_record="$home/cache/own-${s_id:-x}/mod-installed.list"
else m_record="$home/cache/steam-${s_id:-x}/mod-installed.list"; fi

# The Windows path Wine gives a Mac folder in Steam's prefix (Wine's own rule:
# the drive whose folder is the deepest one holding it, the first letter on a
# tie; the rest with backslashes), as a game started from there sees its folder
steam_mod_dospath() {   # <folder>
  local dir l t best= bl= rest
  dir=$(cd -P -- "$1" 2> /dev/null && pwd -P) || return 1
  for l in a b c d e f g h i j k l m n o p q r s t u v w x y z; do
    t=$(cd -P -- "$WINEPREFIX/dosdevices/$l:" 2> /dev/null && pwd -P) || continue
    case "$dir/" in "${t%/}/"*) [ ${#t} -gt ${#best} ] && best=$t bl=$l ;; esac
  done
  [ -n "$bl" ] || return 1
  rest=${dir#"${best%/}"}
  printf '%s:%s' "$(printf '%s' "$bl" | tr '[:lower:]' '[:upper:]')" "${rest//\//\\}"
}

# A copy of a file a fix updated itself (md_self): kept only when it is that
# fix's and whole (a Windows program as long as its sections say, whose
# version information has the fix's internal name, md_selfid), not a
# half-written one. Shell tools only (python3 may be Xcode's install prompt)
steam_mod_self_ok() {   # <copy> <the fix's internal name>
  local f=$1 o n s i end max=0
  [ -f "$f" ] && [ -n "$2" ] && [ "$(head -c 2 "$f" 2> /dev/null)" = MZ ] || return 1
  o=$(steam_mod_le "$f" 4 60)
  [ -n "$o" ] && [ "$(dd if="$f" bs=1 skip="$o" count=4 2> /dev/null | od -An -t x1 | tr -d ' \n')" = 50450000 ] || return 1
  n=$(steam_mod_le "$f" 2 $((o + 6))) s=$((o + 24 + $(steam_mod_le "$f" 2 $((o + 20)))))
  for (( i = 0; i < ${n:-0}; i++ )); do
    end=$(( $(steam_mod_le "$f" 4 $((s + 40 * i + 20))) + $(steam_mod_le "$f" 4 $((s + 40 * i + 16))) ))
    [ "$end" -gt "$max" ] && max=$end
  done
  [ "$max" -gt 0 ] && [ "$(stat -f %z "$f")" -ge "$max" ] || return 1
  [ "$(LC_ALL=C tr -d '\000' < "$f" | LC_ALL=C grep -c -a -F "InternalName$2")" -gt 0 ]
}
steam_mod_le() { od -An -t "u$2" -j "$3" -N "$2" "$1" 2> /dev/null | tr -d ' \n'; }   # <file> <bytes> <offset>

# Returns 0 if <file> has a valid PE header (MZ + PE\0\0). Sets steam_pe_magic
# to OptionalHeader Magic (267=PE32, 523=PE32+). Returns 1 for non-PE files.
steam_mod_pe_magic() {   # <file>
  local f=$1 o sig
  steam_pe_magic=
  [ -f "$f" ] && [ "$(steam_mod_le "$f" 2 0)" = 23117 ] || return 1
  o=$(steam_mod_le "$f" 4 60)
  [ "${o:-0}" -ge 64 ] || return 1
  sig=$(steam_mod_le "$f" 4 "$o")
  [ "$sig" = 17744 ] || return 1
  steam_pe_magic=$(steam_mod_le "$f" 2 $((o + 24)))
  [ -n "$steam_pe_magic" ]
}

steam_mod_is_pe32() {   # <file>
  local steam_pe_magic
  steam_mod_pe_magic "$1" && [ "$steam_pe_magic" = 267 ]
}

# Print 32 or 64 if <file> is a valid PE32/PE32+ Windows executable (not a DLL)
# with non-zero SizeOfImage; return 1 otherwise.
steam_mod_pe_exe_arch() {   # <file>
  local f=$1 o sig mach chars magic sz
  [ -f "$f" ] && [ "$(steam_mod_le "$f" 2 0)" = 23117 ] || return 1
  o=$(steam_mod_le "$f" 4 60)
  [ "${o:-0}" -ge 64 ] || return 1
  sig=$(steam_mod_le "$f" 4 "$o")
  [ "$sig" = 17744 ] || return 1
  mach=$(steam_mod_le "$f" 2 $((o + 4)))
  chars=$(steam_mod_le "$f" 2 $((o + 22)))
  magic=$(steam_mod_le "$f" 2 $((o + 24)))
  sz=$(steam_mod_le "$f" 4 $((o + 24 + 56)))
  [ "${sz:-0}" -gt 0 ] 2>/dev/null || return 1
  [ $(( ${chars:-0} & 8192 )) -eq 0 ] 2>/dev/null || return 1
  case "$mach:$magic" in
    332:267)   echo 32; return 0 ;;
    34404:523) echo 64; return 0 ;;
  esac
  return 1
}

steam_mod_iwpad_bundled_src() {   # <relative mod file path>
  local b=
  case "$1" in
    iw-pad32.dll) b="$kit/payload/steam/iw-pad32-auto.dll" ;;
    iw-pad.dll)   b="$kit/payload/steam/iw-pad64-auto.dll" ;;
    iw-pad.exe)   b="$kit/payload/steam/iw-pad-auto.exe" ;;
  esac
  [ -n "$b" ] && [ -f "$b" ] && printf '%s\n' "$b"
}

# Known upstream IW-Pad (v0.0.9 / v0.1.3) and historical Siliconium bundled
# SHA-256 digests so self-healing upgrades stale IW-Pad files without claiming
# unknown third-party DLLs/EXEs.
steam_mod_iwpad_known_sha() {   # <relative mod file path> <existing file>
  local path=$1 file=$2 sha known
  sha=$(shasum -a 256 "$file" 2>/dev/null | cut -d' ' -f1)
  [ -n "$sha" ] || return 1
  for known in \
    iw-pad32.dll:0607f3b4081b73a2da197658f6f6a03b4d2f5500ad549b4ceac6db9c24fa0730 \
    iw-pad32.dll:044861f8daf6bad7663b25a43a0e57bd815e7963cadb6adcafb05cd13a38bbc7 \
    iw-pad32.dll:7e197ce251180609fbc64674139996e6d7834f7474e324ec537517fe2751b18c \
    iw-pad32.dll:d586bf6098540aabc02709f750a4796e518704ce8e609ac07de4d685a263e858 \
    iw-pad32.dll:a18a0273716406f2febccae68777d27fb6b3e3cbee057c24d79b86f36623e7f9 \
    iw-pad32.dll:651dca9856eddcf42cd52c16632782f27a18da41e3e0f4f39989f40dda9c91d0 \
    iw-pad32.dll:ed28901115448e0ca4f40fab9db79b9b7f52a8bf690cce81d9c2a15f99ae4a13 \
    iw-pad32.dll:8500420ed95139912cbc28c93c5da6e4089fb04558d1665a17c82b68fb894782 \
    iw-pad32.dll:d6bcc2de031afa25c8ae16110b072eaf5045ecf6bfe8d596afa59d80d58a004d \
    iw-pad32.dll:69af8d7925dc5ae1232c775d97316d0bbc8af0867d3edf057cb1880e14fdfcea \
    iw-pad32.dll:10325e4c3eb0784735dfbaf835657b8117dff6c44734b84b9f9c20d667ec027f \
    iw-pad.dll:ac897241fde42a083df2116c28bc81dd6018738dec7d73ba24b18d6f96690868 \
    iw-pad.dll:540c816edef51e0026be9b0a8b077fff76c4def73b08bd64e6f12ebcdcfe1b8a \
    iw-pad.dll:74c45cb09d695d995a01272a1479d0073c5106f81c09f65cc5b5851503ab9aaa \
    iw-pad.dll:361bd2b6154c133b725528618d69deb54ba31795c8928969875f7eab49ffb8ac \
    iw-pad.dll:bc63b559dce36d4e99dab79fbbf27a967ff861e74f2a42abf2ad23a4f4b2f483 \
    iw-pad.dll:390a6c87922822adaafadbc0d4a3b25583d17172f35d1f97d32dc17926138ea6 \
    iw-pad.dll:30d07aea88764e0475297a88a56c30ea9de50a13ff719218ba57c9abcde68648 \
    iw-pad.dll:541812d2be2affda10c9238a63f2c45a7f009901e6e7e12d13a8a871cea996d3 \
    iw-pad.exe:1c605941bfb82e89448951d1acf604fac4634686a45e03e6ff9e729162c4c503 \
    iw-pad.exe:a7fe70f84f5989b18059fcc0671e7c91676513552cf342662632be2e275e44fb \
    iw-pad.exe:a646b4b0000ac2b0786ee7a82975c51327ee6d70511c7542298d5400fc17a5e2; do
    [ "$path:$sha" = "$known" ] && return 0
  done
  return 1
}

# Extract 4-part PE VS_FIXEDFILEINFO FileVersion ("a.b.c.d") using built-in Perl
# (no Xcode Command Line Tools prompt).
steam_mod_pe_ver() {   # <pe file>
  [ -f "$1" ] || return 1
  /usr/bin/perl -e '
    open my $fh, "<:raw", $ARGV[0] or exit 1;
    local $/; my $d = <$fh>;
    my $i = index($d, "\xbd\x04\xef\xfe");
    exit 1 if $i < 0 || $i + 24 > length($d);
    my ($sig, $sv, $fms, $fls) = unpack("V4", substr($d, $i, 16));
    printf "%u.%u.%u.%u\n", ($fms >> 16) & 0xffff, $fms & 0xffff, ($fls >> 16) & 0xffff, $fls & 0xffff;
  ' "$1" 2>/dev/null
}

# Return 0 when self_file is valid AND newer than base_file (prefer self_file),
# return 2 when self_file is valid but strictly older than base_file (stale,
# safe to prune so a newer pinned release is never downgraded), else return 1.
steam_mod_self_newer() {   # <self file> <base file> <self id>
  local sf=$1 bf=$2 id=$3 sv bv cmp_rc
  steam_mod_self_ok "$sf" "$id" || return 1
  [ -f "$bf" ] || return 0
  if sv=$(steam_mod_pe_ver "$sf") && bv=$(steam_mod_pe_ver "$bf"); then
    cmp_rc=$(LC_ALL=C awk -v a="$sv" -v b="$bv" 'BEGIN {
      na = split(a, xa, "."); nb = split(b, xb, ".");
      for (i = 1; i <= 4; i++) {
        va = (i <= na) ? xa[i] + 0 : 0;
        vb = (i <= nb) ? xb[i] + 0 : 0;
        if (va > vb) { print 1; exit }
        if (va < vb) { print -1; exit }
      }
      print 0
    }')
    case "$cmp_rc" in
      1)  return 0 ;;
      -1) return 2 ;;
      0)  ! cmp -s "$sf" "$bf" && [ "$sf" -nt "$bf" ] && return 0 || return 1 ;;
    esac
  fi
  ! cmp -s "$sf" "$bf" && [ "$sf" -nt "$bf" ]
}

# Steam and retail use the same T4 executable names. The SP binary also
# hosts Zombies. MP must never receive the SP scanner.
# WaW 1.2-1.7 added native XInput via gpad_present / gpad_sticksConfig /
# XInputGetState (PC WaW 1.7 has no gpad_enabled string; Steam's exe is also
# SteamStub-packed with a .bind section and patch 1.2+/1.7 ship main/iw_22..27).
steam_waw_controller() {
  local exe=$1 dir=${1%/*}
  waw_has_gpad=0 s_pad=map
  if LC_ALL=C grep -aEq 'gpad_present|gpad_sticksConfig|gpad_enabled|XInputGetState' "$exe" 2>/dev/null ||
     LC_ALL=C grep -aqF '.bind' "$exe" 2>/dev/null ||
     [ -f "$dir/main/iw_27.iwd" ] || [ -f "$dir/main/iw_22.iwd" ]; then
    waw_has_gpad=1 s_pad=native
  fi
  return 0
}

steam_waw_iwpad_status() {  # <log> [pre-launch inode]
  [ -f "$1" ] && [ ! -L "$1" ] && [ -s "$1" ] || return 0
  if [ -n "${2:-}" ]; then
    local ino
    ino=$(stat -f %i "$1" 2>/dev/null) && [ "$ino" != "$2" ] || return 0
  fi
  # These are the adapter's final initialization messages. Its scanner
  # can reject one candidate and still resolve another image successfully.
  LC_ALL=C awk '
    NR == 1 && !/^IW-Pad loaded/ { exit }
    /hooks installed/ { print "installed"; exit }
    /some hooks failed/ { print "partial"; exit }
    /^(unsupported game build .*|no game image found;) controller support disabled/ { print "disabled"; exit }
  ' "$1"
}

# Check whether $dir/$s_exe is supported by IW-Pad (known TimeDateStamp +
# SizeOfImage, any valid 32-bit WaW SP PE32, or any valid PE32/PE32+ MW2/MW3 SP
# executable so runtime match_known_game_by_code / AOB scanners + 20s unpack
# retry are reachable for SteamStub-repacked or LAA-patched builds, falling back
# cleanly to pad-mapper.exe on confirmed unsupported builds). On AlterWare host
# exes (iw5-mod.exe / iw4x-sp.exe), iw-pad.exe launches that host exe instead.
steam_mod_iwpad_check() {   # <game folder>
  local dir=$1 f o arch ts sz hex_ts hex_sz match
  m_iwpad_warn=
  m_iwpad_auto=0
  m_iwpad_auto64=0
  local host_exe=
  case "$s_id" in
    mw3) host_exe=iw5-mod.exe ;;
    mw2) host_exe=iw4x-sp.exe ;;
  esac
  if [ -n "$host_exe" ]; then
    match=$(find "$dir" -maxdepth 1 -iname "$host_exe" -print -quit 2>/dev/null || true)
    if [ -n "$match" ]; then
      arch=$(steam_mod_pe_exe_arch "$match" || true)
      if [ "$arch" = 64 ]; then
        s_exe=${match##*/}
        [ -f "$kit/payload/steam/iw-pad64-auto.dll" ] && m_iwpad_auto64=1
        return 0
      elif [ "$arch" = 32 ]; then
        s_exe=${match##*/}
        [ -f "$kit/payload/steam/iw-pad32-auto.dll" ] && m_iwpad_auto=1
        return 0
      fi
    fi
  fi
  f="$dir/$s_exe"
  if [ ! -f "$f" ]; then
    match=$(find "$dir" -maxdepth 1 -iname "$s_exe" -print -quit 2>/dev/null || true)
    [ -n "$match" ] && { f=$match; s_exe=${match##*/}; }
  fi
  if [ "$s_id" = waw ] || [ "$s_id" = cod1 ]; then
    # Validate an actual x86 PE image before selecting the bundled adapter.
    # WaW supports all 32-bit SP builds 1.0-1.7 (SteamStub-packed & unpacked);
    # the adapter suppresses 1.2-1.7's single-slot native gamepad at runtime.
    if [ "$s_id" = waw ] && [ "${waw_has_gpad:-0}" = 1 ]; then
      m_iwpad_warn="IW-Pad cannot load this $s_exe build. Using World at War's native controller support."
    else
      m_iwpad_warn="IW-Pad cannot load this $s_exe build. Using Siliconium's controller mapper."
    fi
    [ "$s_part" = sp ] && [ "${s_own:-0}" = 0 ] &&
      [ -s "$kit/payload/steam/iw-pad32-auto.dll" ] || return 1
    [ "$(steam_mod_pe_exe_arch "$f" || true)" = 32 ] || return 1
    m_iwpad_warn=
    if [ "$s_id" = waw ]; then m_iwpad_auto=1; return 0; fi
    # CoD1 also needs an exact match below.
  fi
  arch=$(steam_mod_pe_exe_arch "$f" || true)
  if [ -z "$arch" ]; then
    if [ -f "$f" ] && [ "$(head -c 2 "$f" 2> /dev/null)" = MZ ] && { [ "$s_id" = mw2 ] || [ "$s_id" = mw3 ]; }; then
      m_iwpad_warn="IW-Pad cannot load this $s_exe build. Using Siliconium's controller mapper."
      return 1
    fi
    return 0
  fi
  o=$(steam_mod_le "$f" 4 60)
  ts=$(steam_mod_le "$f" 4 $((o + 8)))
  sz=$(steam_mod_le "$f" 4 $((o + 24 + 56)))
  [ -n "$ts" ] && [ -n "$sz" ] || return 0
  hex_ts=$(printf '%08x' "$ts")
  hex_sz=$(printf '%x' "$sz")
  case "$s_id:$hex_ts:$hex_sz" in
    cod1:3f80eabf:146289e|cod1:40443fda:1467000|cod1:40443fda:146b000|cod1:40443fda:146389e)
      m_iwpad_auto=1
      return 0 ;;
    uo:412653f0:452a000|uo:412653f0:4524000)
      [ -f "$kit/payload/steam/iw-pad32-auto.dll" ] && m_iwpad_auto=1
      return 0 ;;
    cod2:442ca3f7:18cc000|cod2:442ca3f7:18ca000|cod2:00564544:18c4a46)
      [ -f "$kit/payload/steam/iw-pad32-auto.dll" ] && m_iwpad_auto=1
      return 0 ;;
    mw3:6a743a58:44be000|mw2:6aaaa257:4942000)
      [ -f "$kit/payload/steam/iw-pad64-auto.dll" ] && m_iwpad_auto64=1
      return 0 ;;
    mw3:50b8e96c:2444000|mw2:4b7215e1:2150000|mw2:4af4bdcc:2153000)
      [ -f "$kit/payload/steam/iw-pad32-auto.dll" ] && m_iwpad_auto=1
      return 0 ;;
  esac
  # Any other valid PE32/PE32+ MW2 or MW3 SP executable: reach runtime
  # match_known_game_by_code / 20s SteamStub unpack retry (and MW3 x86 AOB
  # scanner), with confirmed runtime fallback to pad-mapper.exe on unknown builds.
  if [ "$s_id" = mw2 ] || [ "$s_id" = mw3 ]; then
    if [ "$arch" = 64 ] && [ -f "$kit/payload/steam/iw-pad64-auto.dll" ]; then
      m_iwpad_auto64=1
      return 0
    elif [ "$arch" = 32 ] && [ -f "$kit/payload/steam/iw-pad32-auto.dll" ]; then
      m_iwpad_auto=1
      return 0
    fi
  fi
  m_iwpad_warn="IW-Pad v0.1.3 does not support this $s_exe build (PE timestamp 0x$hex_ts, imageSize 0x$hex_sz); falling back to Siliconium's controller mapper."
  return 1
}

# The fix chosen for this game and part (m_mod; none when there is none),
# downloaded and put into the game's folder. Returns 1 with m_error set.
# m_tools=1 (bo3-modtools.sh): only a fix that is also for a map test from the
# game's Mod Tools (md_tools); any other is left out there
steam_mod_prepare() {   # <game folder>
  local dir=$1 key want
  m_dir= m_mod=none m_start= m_iwpad_auto=0 m_iwpad_auto64=0 m_iwpad_warn= m_error=
  if [ "${s_client:-}" = own ]; then
    key="OWN_MOD_$(printf '%s' "$s_id" | tr '[:lower:]' '[:upper:]')"
    if [ -z "${!key+x}" ] && [ "$s_id" = bo2 ] && [ "$s_part" = sp ]; then
      want=t6spmod
    else
      want=${!key:-none}
    fi
  else
    key="STEAM_MOD_$(printf '%s' "$s_id" | tr '[:lower:]' '[:upper:]')"
    want=${!key:-none}
  fi
  case "$s_id:$want:$s_part" in
    cod1:cod1plus_iwpad:sp) want=iwpad ;;
    cod1:cod1plus_iwpad:mp) want=cod1plus ;;
    cod1:iwpad:mp) m_error="IW-Pad supports Campaign only. Choose COD1Plus + IW-Pad or None to play Multiplayer."; return 1 ;;
    cod1:cod1plus:sp) m_error="COD1Plus supports Multiplayer only. Choose COD1Plus + IW-Pad or None to play Campaign."; return 1 ;;
  esac
  steam_mod_remove "$dir"   # what a crash left behind
  [ "$want" = none ] && return 0
  steam_mod_def "$want" && steam_mod_for "$s_id" || return 0   # unknown here: the plain game
  case " $md_parts " in *" $s_part "*) ;; *) return 0 ;; esac
  [ -n "${m_tools:-}" ] && [ -z "$md_tools" ] && return 0
  if [ "$want" = t7patch ]; then
    [ -z "${s_client:-}" ] || return 0
    if [ "${s_app:-}:${s_exe:-}" != 311210:BlackOps3.exe ] || [ ! -s "$dir/BlackOps3.exe" ]; then
      m_error="Finish downloading Black Ops III in Steam before starting T7 Patch."
      return 1
    fi
    # Don't claim even a byte-identical manual installation or stack the two loaders.
    local dll
    for dll in dsound.dll t7patch.dll t7patchloader.dll d3d11.dll; do
      if [ -e "$dir/$dll" ] || [ -L "$dir/$dll" ]; then
        m_error="Black Ops III already has $dll. Move the existing fix out of the game folder before using T7 Patch."
        return 1
      fi
    done
  fi
  m_mod=$want
  if [ "$m_mod" = cod1plus ]; then
    . "$kit/tools/cod1plus.sh"
    if ! sil_cod1plus_prepare "$dir"; then
      m_error=$c1p_error
      m_mod=none
      return 1
    fi
    m_dir=$c1p_dir
    return 0
  fi
  if [ "$m_mod" = h2mod ]; then
    . "$kit/tools/h2mod.sh"
    if ! sil_h2mod_prepare "$dir"; then
      m_error=$h2_error
      m_mod=none
      return 1
    fi
    m_dir=$h2_dir
    s_exe=h2-mod.exe
    return 0
  fi
  if [ "$m_mod" = mw2enhanced ]; then
    . "$kit/tools/mw2enhanced.sh"
    if ! sil_mw2enhanced_prepare "$dir" 0; then
      m_error=$m2e_error
      m_mod=none
      return 1
    fi
    [ "$md_pad" = native ] && s_pad=native
    return 0
  fi
  if [ "$m_mod" = mw2enhanced_iwpad ]; then
    . "$kit/tools/mw2enhanced.sh"
    if steam_mod_iwpad_check "$dir"; then
      steam_mod_fetch iwpad || return 1
      steam_mod_install "$dir" iwpad || return 1
      if ! sil_mw2enhanced_prepare "$dir" 1 append; then
        steam_mod_remove "$dir"
        m_error=$m2e_error
        m_mod=none
        return 1
      fi
    else
      # Build unsupported by IW-Pad: fall back to MW2 Enhanced alone.
      m_mod=mw2enhanced
      if ! sil_mw2enhanced_prepare "$dir" 0; then
        m_error=$m2e_error
        m_mod=none
        return 1
      fi
      s_pad=native
      return 0
    fi
  else
    if [ "$m_mod" = iwpad ]; then
      if ! steam_mod_iwpad_check "$dir"; then
        m_mod=none
        return 0
      fi
    fi
    steam_mod_fetch "$m_mod" || return 1
    steam_mod_install "$dir" || return 1
    # Let Steam run BO3's pending first-time setup (including DirectX) before
    # creating the game process, even when T7 or Clean Ops is selected on a
    # fresh install (honoring STEAM_APPLAUNCH=0 as an explicit direct-launch
    # opt-out for Clean Ops; Mod Tools map tests stay unchanged).
    [ "$m_mod" != t7patch ] || s_own=1
    if [ "$m_mod" = cleanops ] && [ -z "${m_tools:-}" ] && [ "${STEAM_APPLAUNCH:-}" != 0 ]; then
      s_own=1
    fi
  fi
  [ -n "$md_exe" ] && s_exe=$md_exe
  m_start=$md_start
  [ "$md_pad" = native ] && s_pad=native
  # a fix that starts a 32-bit game its own way: the x87 sidecar's list names
  # it. Never add 64-bit games (PE32+ / d3d9x64 / d3d11x64, e.g. 64-bit MW2/MW3
  # with IW-Pad): x87sidecar is for 32-bit x87 games only and wrapping 64-bit
  # iw5sp.exe interfered with IW-Pad's injection. Check actual PE bitness when
  # available so 32-bit MW2/MW3 (iw4x-sp.exe / iw5-mod.exe / retail PE32,
  # including mw2enhanced_iwpad) still register before s_api is downgraded.
  if [ -n "$md_exe$md_start" ]; then
    local steam_pe_magic
    if steam_mod_pe_magic "$dir/$s_exe"; then
      [ "$steam_pe_magic" = 267 ] && steam_x87_programs="$steam_x87_programs:$s_exe"
    else
      case "${s_api:-}" in
        gl|d3d9|d3d11) steam_x87_programs="$steam_x87_programs:$s_exe" ;;
      esac
    fi
  fi
  return 0
}

# The fix's arguments and settings, after steam_args / steam_config
steam_mod_args() {   # <game folder>
  local m d dos=
  # the DLL overrides of this game's fixes: only the chosen one's stay (a
  # file's own load order by its full path in this folder, md_load)
  for m in $steam_mod_all; do
    [ "$m" = "$m_mod" ] && continue
    steam_mod_def "$m" && steam_mod_for "$s_id" && [ -z "$md_keep" ] || continue
    for d in $md_dlls; do reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v "$d" /f; done
    for d in $md_load; do
      [ -n "$dos" ] || dos=$(steam_mod_dospath "$1") || continue
      reg delete "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v "$dos\\$d" /f
    done
  done
  [ "$m_mod" = none ] && return 0
  steam_mod_def "$m_mod"
  for d in $md_dlls; do reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v "$d" /d native,builtin /f; done
  for d in $md_load; do
    [ -n "$dos" ] || dos=$(steam_mod_dospath "$1") || continue
    reg add "HKCU\\Software\\Wine\\AppDefaults\\$s_exe\\DllOverrides" /v "$dos\\$d" /d native,builtin /f
  done
  s_argv+=(${md_args[@]+"${md_args[@]}"})
  case "$m_mod" in
    t6spmod)
      # its settings (console colours, field of view...): the player's own
      if [ ! -e "$1/spmod.cfg" ]; then
        [ -f "$m_store/t6spmod/spmod.cfg" ] && cp "$m_store/t6spmod/spmod.cfg" "$1/spmod.cfg"
        printf 'c %s\n' spmod.cfg >> "$m_record"
      fi ;;
    iw3spmod)
      # It reads its own settings file (players/profiles/<p>/iw3sp_mod_config.cfg,
      # a copy of config.cfg the first time): the display's rate and Apple-tuned
      # settings every start, as steam_config writes in config.cfg
      local iw3_players p f iw3_pairs=()
      iw3_players=$(steam_subdir "$1" players)
      p=$(tr -d '\r\n' 2>/dev/null < "$iw3_players/profiles/active.txt")
      f="$iw3_players/profiles/$p/iw3sp_mod_config.cfg"
      if [ -n "$p" ] && [ -f "$f" ]; then
        [ "${STEAM_SCREEN:-1}" != 0 ] && iw3_pairs+=(r_fullscreen=1)
        [ "${STEAM_SCREEN:-1}" != 0 ] && [ -n "${dw:-}" ] && [ -n "${dh:-}" ] && iw3_pairs+=("r_mode=${dw}x${dh}")
        if [ -n "${hz:-}" ]; then
          iw3_pairs+=("r_displayRefresh=$hz Hz")
          if [ "${MAXFPS:-}" = 0 ]; then
            iw3_pairs+=(com_maxfps=0)
          elif [ "${maxfps:-0}" != 0 ] && { [ "${mtld3d_active:-0}" = 1 ] || [ "${s_api:-}" = d3d9 ]; }; then
            iw3_pairs+=(com_maxfps=0)
            [ "${mtld3d_active:-0}" = 1 ] && iw3_pairs+=(r_vsync=0)
          else
            iw3_pairs+=("com_maxfps=$(steam_maxfps "${maxfps:-$hz}")")
          fi
        fi
        if [ "${SKIP_INTRO:-1}" != 0 ]; then iw3_pairs+=(com_introPlayed=1); else iw3_pairs+=(com_introPlayed=0); fi
        if [ "${mtld3d_active:-0}" = 1 ]; then
          iw3_pairs+=(r_multiGpu=1 in_gpuSync=0 r_gpuSync=off)
          if [ "${IW_PRELOAD:-1}" != 0 ]; then iw3_pairs+=(r_preloadShaders=1); else iw3_pairs+=(r_preloadShaders=0); fi
        fi
        steam_cfg_borderless_primary "$f" && iw3_pairs+=(vid_xpos=0 vid_ypos=0)
        if [ "${MSAA_FIX:-1}" != 0 ] && grep -Eiq '^[[:space:]]*seta[[:space:]]+r_aaSamples[[:space:]]+"(8|16|32)"' "$f" 2>/dev/null; then
          iw3_pairs+=(r_aaSamples=4)
        fi
        [ ${#iw3_pairs[@]} -gt 0 ] && steam_cfg_batch "$f" "${iw3_pairs[@]}"
      fi
      # The controller, the first time (no button layout chosen yet): what its
      # menu does when the player turns the controller on (gamepadFirstExecIfEnabled:
      # the default stick and button layouts, then their bindings). Turned on
      # only by the dvar, the controller had no bindings and did not move the
      # player. Afterwards the player's own choice in its menu stays.
      if ! grep -Eq '^seta gpad_buttonConfig "[^"]+"' "$f" 2>/dev/null; then
        s_argv+=(+set gpad_enabled 1 +set gpad_sticksConfig thumbstick_default +set gpad_buttonConfig buttons_default
                 +exec thumbstick_default +exec buttons_default)
      fi
      # its language choice, kept between games
      local lang="$m_store/iw3spmod/settings.json"
      if [ ! -e "$1/iw3sp_data/settings.json" ]; then
        [ -f "$lang" ] && cp "$lang" "$1/iw3sp_data/settings.json"
        printf 'c %s\n' iw3sp_data/settings.json >> "$m_record"
      fi
      # DXVK's pipeline list is per executable: start from the game's own
      local c="$home/cache/${steam_cache_tag:-steam-$s_id}"
      [ -f "$c/iw3sp_mod.dxvk-cache" ] || { [ -f "$c/iw3sp.dxvk-cache" ] && cp "$c/iw3sp.dxvk-cache" "$c/iw3sp_mod.dxvk-cache"; }
      ;;
  esac
  return 0
}

# The fix's files in Siliconium's folder, each checked; missing or wrong ones
# downloaded from its official source
steam_mod_fetch() {   # <mod>
  local mod=$1 list="$kit/payload/steam/mods/$1.files" sum size path f tmp got idx=0 total
  if [ "$mod" = t7patch ]; then
    if ! /usr/bin/python3 -I "$kit/tools/t7patch.py" "$m_store/t7patch"; then
      m_error="Could not verify T7 Patch from Scroptss/T7Patch. Check your connection and try again, or choose None."
      return 1
    fi
    return 0
  fi
  if [ "$mod" = cleanops ] && [ "${CLEANOPS_AUTO_UPDATE:-1}" != 0 ] && [ -f "$kit/tools/cleanops.py" ]; then
    if ! /usr/bin/python3 -I "$kit/tools/cleanops.py" "$m_store/cleanops" "$list" "$md_base"; then
      m_error="Could not verify Clean Ops from cleanops.dev. Check your internet connection and try again, or choose None."
      return 1
    fi
    return 0
  fi
  [ -f "$list" ] || { m_error="Siliconium has no file list for $mod: reinstall Siliconium."; return 1; }
  if [ "$mod" = iwpad ]; then
    case "${s_id:-}" in
      waw|mw2|mw3)
        if [ -f "$kit/payload/steam/iw-pad32-auto.dll" ] &&
           [ -f "$kit/payload/steam/iw-pad64-auto.dll" ] &&
           [ -f "$kit/payload/steam/iw-pad-auto.exe" ]; then
          return 0
        fi ;;
    esac
  fi
  if [ ${#md_zip[@]} -gt 0 ]; then steam_mod_fetch_zip "$mod" "$list"; return; fi
  total=$(grep -cvE '^[[:space:]]*(#|$)' "$list" 2>/dev/null || echo 0)
  while read -r sum size path; do
    case "$sum" in ''|\#*) continue ;; esac
    idx=$((idx + 1))
    f="$m_store/$mod/files/$path"
    [ -f "$f" ] && [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$sum" ] && continue
    printf '==> %s\n' "Downloading $mod ($idx/$total: ${path##*/})…"
    mkdir -p "$(dirname "$f")" || { m_error="Could not create $m_store/$mod."; return 1; }
    tmp="$f.download"
    if ! curl -fsSL --retry 2 -o "$tmp" "$md_base$path"; then
      rm -f "$tmp"; m_error="Could not download $path of $mod from $md_base: check your internet connection and press Play again."; return 1
    fi
    got=$(shasum -a 256 "$tmp" | cut -d' ' -f1)
    if [ "$got" != "$sum" ]; then
      rm -f "$tmp"
      m_error="$mod's author has changed $path since Siliconium checked it: choose None for now (Siliconium needs an update to use the new version)."
      return 1
    fi
    mv -f "$tmp" "$f"
  done < "$list"
  return 0
}

# A fix published as one archive: the archive (its SHA-256 checked) is
# downloaded only when a file is missing or wrong; the listed files are taken
# from it and each checked
steam_mod_fetch_zip() {   # <mod> <file list>
  local mod=$1 list=$2 sum size path f ok=1 tmp got
  while read -r sum size path; do
    case "$sum" in ''|\#*) continue ;; esac
    f="$m_store/$mod/files/$path"
    [ -f "$f" ] && [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$sum" ] || { ok=; break; }
  done < "$list"
  [ -n "$ok" ] && return 0
  local label=$mod
  [ "$mod" != iwpad ] || label=IW-Pad
  printf '==> %s\n' "Downloading $label…"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-mod.XXXXXX") || { m_error="Could not make a temporary folder."; return 1; }
  if [ -f "$kit/tools/dl-progress.sh" ]; then
    . "$kit/tools/dl-progress.sh"
    if ! sil_curl_progress "Downloading $label" 0 "$tmp/a.zip" -fsSL --connect-timeout 15 --speed-limit 1 --speed-time 30 --retry 2 "${md_zip[0]}"; then
      rm -rf "$tmp"; m_error="Could not download $mod from ${md_zip[0]%/*}: check your internet connection and press Play again."; return 1
    fi
  elif ! curl -fsSL --connect-timeout 15 --speed-limit 1 --speed-time 30 --retry 2 -o "$tmp/a.zip" "${md_zip[0]}"; then
    rm -rf "$tmp"; m_error="Could not download $mod from ${md_zip[0]%/*}: check your internet connection and press Play again."; return 1
  fi
  got=$(shasum -a 256 "$tmp/a.zip" | cut -d' ' -f1)
  # bsdtar reads zip and 7z archives alike
  if [ "$got" != "${md_zip[1]}" ] || ! mkdir "$tmp/x" || ! /usr/bin/bsdtar -xf "$tmp/a.zip" -C "$tmp/x"; then
    rm -rf "$tmp"; m_error="$mod's download is not the one Siliconium checked: choose None for now (Siliconium needs an update)."; return 1
  fi
  while read -r sum size path; do
    case "$sum" in ''|\#*) continue ;; esac
    f="$m_store/$mod/files/$path"
    if [ "$(shasum -a 256 "$tmp/x/${md_zip[2]}/$path" 2>/dev/null | cut -d' ' -f1)" != "$sum" ]; then
      rm -rf "$tmp"; m_error="$mod's archive does not hold the checked $path: choose None for now."; return 1
    fi
    mkdir -p "$(dirname "$f")" && cp "$tmp/x/${md_zip[2]}/$path" "$f" || { rm -rf "$tmp"; m_error="Could not store $mod."; return 1; }
  done < "$list"
  rm -rf "$tmp"
  return 0
}

# Wine may expose a full Windows path to ps when Steam starts the game.
# Only match the program itself, never a helper mentioning BO3 in its args.
steam_bo3_pids() {
  ps -axww -o pid=,comm= | LC_ALL=C awk '
    tolower($0) ~ /[[:space:]\\\/]blackops3[.]exe$/ { print $1; found = 1 }
    END { exit !found }'
}

# Hold the same lock for None, Clean Ops and T7. A second launch must not
# remove the first one's DLLs or restart its Steam prefix. shlock reclaims
# the lock if the launcher itself died.
steam_bo3_lock() {
  if steam_bo3_pids >/dev/null; then return 1; fi
  mkdir -p "${m_record%/*}" && /usr/bin/shlock -p "$$" -f "${m_record%/*}/launch.lock"
}

# Steam tracks CrashUploader and cmd alongside BO3. Only use a newly
# registered game PID, even if a previous session used the same Windows PID.
steam_t7patch_exit() {   # <gameprocess_log.txt> <byte count before launch>
  [ -f "$1" ] || return 1
  LC_ALL=C tail -c "+$(($2 + 1))" "$1" 2>/dev/null | LC_ALL=C awk '
    $3 == "AppID" && $4 == "311210" {
      if ($5 == "adding" && $6 == "PID" && tolower($0) ~ /[\\\/]blackops3[.]exe"/) {
        pid = $7
        code = ""
      }
      if (pid && $5 == "no" && $6 == "longer" && $7 == "tracking" && $8 == "PID" &&
          $9 == pid "," && $10 == "exit" && $11 == "code") code = $12 + 0
    }
    END { if (length(code)) print code; else exit 1 }'
}

# Under Wine BO3 can write its own minidump and leave the fullscreen window
# alive. Only check the signature of a new game dump. Never upload its contents
# or treat a slow startup, a Steam assertion or a previous crash as a failure.
steam_t7patch_crash() {   # <game folder> <start marker>
  local dump
  [ -f "$2" ] || return 1
  for dump in "$1"/BlackOps3.exe.*.dmp; do
    [ -f "$dump" ] && [ ! -L "$dump" ] && [ "$dump" -nt "$2" ] || continue
    [ "$(head -c 4 "$dump" 2>/dev/null)" = MDMP ] && return 0
  done
  return 1
}

# Only retry a confirmed early Windows crash after the process has exited by
# itself. Never interrupt a live game, replay a normal quit, or switch fixes.
steam_t7patch_can_retry() {   # <Windows status> <seconds> <attempt> <game folder>
  case "$1" in -1073740791|-1073741819) ;; *) return 1 ;; esac
  [ "$2" -le 25 ] && [ "$3" = 1 ] || return 1
  [ "${s_own:-0}" = 1 ] && [ "${m_mod:-}" = t7patch ] || return 1
  [ -s "$4/dsound.dll" ] && [ -s "$4/t7patch.dll" ] && [ -s "$4/t7patchloader.dll" ] || return 1
  steam_ready && ! steam_bo3_pids >/dev/null
}

# The Steam launcher's monitor owns the start marker, game command, focus
# helper and cleanup. Keep all three DLLs in place throughout both attempts.
steam_t7patch_begin() {
  t7_offset=$(stat -f %z "$t7_process_log" 2>/dev/null || echo 0)
  : > "$marker"
}
# Do not count time spent in Steam's first-time setup against the game.
steam_t7patch_started() {
  t7_started=$SECONDS
  t7_check_until=$((SECONDS + 90))
  t7_dump_at=
}
steam_t7patch_check_crash() {
  if steam_t7patch_crash "$dir" "$marker"; then
    # Let a crashing process exit on its own before reporting a stuck window.
    if [ "${1:-}" != exited ]; then
      [ -n "$t7_dump_at" ] || t7_dump_at=$SECONDS
      [ "$((SECONDS - t7_dump_at))" -ge 4 ] || return 0
    fi
    t7_check_until= t7_failed=1
    printf '%s\n' 'Siliconium: BO3 wrote a crash dump with T7 Patch selected.' >> "$log"
    printf '%s\n' 'ERROR: Black Ops III reported a crash with T7 Patch selected. If the screen stays black, quit BO3. To play without the patch, choose None in the fixes menu.' >&2
  fi
}
steam_t7patch_retry() {
  local n t7_code= elapsed
  [ -n "$t7_check_until" ] || return 1
  elapsed=$((SECONDS - t7_started))
  # Steam can write the exit several seconds after Wine drops its process.
  # Only wait during startup. A normal exit code ends the wait immediately.
  for ((n=0; n<20; n++)); do
    t7_code=$(steam_t7patch_exit "$t7_process_log" "$t7_offset") && break
    [ "$elapsed" -le 25 ] || break
    sleep 0.25
  done
  case "$t7_code" in
    -1073740791|-1073741819) ;;
    *) steam_t7patch_check_crash exited; return 1 ;;
  esac
  printf 'Siliconium: BO3 exited with Windows status %s with T7 Patch selected.\n' "$t7_code" >> "$log"
  if steam_t7patch_can_retry "$t7_code" "$elapsed" "$t7_attempt" "$dir"; then
    t7_attempt=2
    printf '%s\n' '==> Black Ops III stopped during startup. Retrying once with T7 Patch…' | tee -a "$log"
    steam_t7patch_begin
    steam_launch_via_client
    for ((n=0; n<120; n++)); do
      if game_pids "$s_exe" >/dev/null; then
        steam_t7patch_started
        focus_helper "$s_exe" 0
        return 0
      fi
      sleep 0.25
    done
  fi
  t7_failed=1
  printf 'ERROR: Black Ops III crashed with T7 Patch selected (Windows status %s). To play without the patch, choose None in the fixes menu.\n' "$t7_code" >&2
  return 1
}

# Clean Ops updates d3d11.dll in place at startup, exits BlackOps3.exe, and
# relaunches the game via Steam. If d3d11.dll changed (or a swap file exists
# beside it), keep Clean Ops files in place briefly while the restarted game
# comes back so steam_cleanup does not remove d3d11.dll mid-restart.
steam_cleanops_restarting() {
  [ "${m_mod:-}" = cleanops ] && [ "${cleanops_restart_waited:-0}" = 0 ] || return 1
  local cur_sha="" swap_found=0 f n ticks=${SIL_CLEANOPS_RESTART_TICKS:-100}
  if [ -f "$dir/d3d11.dll" ]; then
    cur_sha=$(shasum -a 256 "$dir/d3d11.dll" 2>/dev/null | cut -d' ' -f1)
  fi
  for f in "$dir"/d3d11.dll.*; do
    [ -e "$f" ] || continue
    local bn="${f#"$dir/"}"
    if [ -f "${m_record:-}" ] && LC_ALL=C grep -Fqx "k $bn" "$m_record" 2>/dev/null; then
      continue
    fi
    swap_found=1
    break
  done
  if [ -n "${cleanops_dll_sha:-}" ] && [ "$cur_sha" = "$cleanops_dll_sha" ] && [ "$swap_found" = 0 ]; then
    return 1
  fi
  if [ -z "${cleanops_dll_sha:-}" ] && [ "$swap_found" = 0 ]; then
    return 1
  fi
  cleanops_restart_waited=1
  printf 'Siliconium: Clean Ops updated d3d11.dll; waiting for Black Ops III to restart.\n' >> "${log:-/dev/null}"
  printf '==> %s\n' 'Clean Ops updated; waiting for Black Ops III to restart…'
  for ((n=0; n<ticks; n++)); do
    if game_pids "$s_exe" >/dev/null; then
      if [ -f "$dir/d3d11.dll" ]; then
        cleanops_dll_sha=$(shasum -a 256 "$dir/d3d11.dll" 2>/dev/null | cut -d' ' -f1)
      fi
      focus_helper "$s_exe" 0
      return 0
    fi
    sleep "${SIL_CLEANOPS_RESTART_SLEEP:-0.25}"
  done
  return 1
}

# T7 Patch reads and rewrites this file in the working directory. A manual
# config belongs to the player and is never claimed by our cleanup record.
steam_t7patch_config() {
  local conf="$m_store/t7patch/t7patch.conf" dst="$1/t7patch.conf" name
  [ ! -L "$dst" ] && [ ! -L "$conf" ] || return 1
  if [ -e "$dst" ]; then [ -f "$dst" ]; return; fi
  if [ ! -e "$conf" ]; then
    name=$(awk -F'"' '/"PersonaName"/ { n = $4 } /"MostRecent"/ && $4 == "1" { exit }
                      END { print n }' "$WINEPREFIX/drive_c/Program Files (x86)/Steam/config/loginusers.vdf" \
                      2>/dev/null | cut -c1-15) || name=
    (umask 077; printf 'playername=%s\nisfriendsonly=1\nautoinstallmods=0\nnetworkpassword=\n' "${name:-Player}" > "$conf") || return 1
  fi
  [ -f "$conf" ] && (umask 077; cp "$conf" "$dst") || return 1
  printf 'c t7patch.conf\n' >> "$m_record" || { rm -f "$dst"; return 1; }
}

# Into the game's folder: only names the game does not have (or ours, the same
# bytes); each file and each folder made is written down for steam_mod_remove
steam_mod_install() {   # <game folder> [file_mod]
  local dir=$1 fmod=${2:-$m_mod} sum size path src dst sub d kind n self_rc bundled upgraded tmp
  local list="$kit/payload/steam/mods/$fmod.files"
  [ "$fmod" != t7patch ] || list="$m_store/t7patch/files/t7patch.files"
  if [ "$fmod" = cleanops ] && [ -s "$m_store/cleanops/files/cleanops.files" ]; then
    list="$m_store/cleanops/files/cleanops.files"
  fi
  local dir_canon
  dir_canon=$(cd -P -- "$dir" 2>/dev/null && pwd -P) || dir_canon=$dir
  [ -s "$list" ] && mkdir -p "$(dirname "$m_record")" &&
    printf 'mod %s\ndir %s\n' "$m_mod" "$dir_canon" > "$m_record" || { m_error="Could not prepare the file list for $m_mod."; return 1; }
  [ "$fmod" != "$m_mod" ] && printf 'fmod %s\n' "$fmod" >> "$m_record"
  # the names starting like a file the fix updates itself that the folder
  # has already: steam_mod_remove leaves them
  for path in $md_self; do
    [ -n "${path%.*}" ] || continue
    for n in "$dir/${path%.*}"*; do [ -e "$n" ] && printf 'k %s\n' "${n#"$dir/"}" >> "$m_record"; done
  done
  while read -r sum size path; do
    case "$sum" in ''|\#*) continue ;; esac
    # IW-Pad's classic/ UI + glyph packs are copied into each classic game's
    # own data subfolder below (Main/, uo/, main/), never into a classic/ dir.
    case "$fmod:$path" in iwpad:classic/*) continue ;; esac
    src="$m_store/$fmod/files/$path" dst="$dir/$path" kind=f
    # Always substitute Siliconium's bundled universal GPL-3.0 IW-Pad payloads
    # when present (iw-pad32-auto.dll, iw-pad64-auto.dll, iw-pad-auto.exe) so
    # unpatched upstream binaries are never deployed. Keep upstream cache fallback
    # only if a bundled payload is absent in a synthetic test stub.
    if [ "$fmod" = iwpad ] && bundled=$(steam_mod_iwpad_bundled_src "$path"); then
      src=$bundled
      kind=x
    fi
    # a settings file: the player's own copy once there is one
    case " $md_conf " in
      *" $path "*) kind=c; [ -f "$m_store/$fmod/${path##*/}" ] && src="$m_store/$fmod/${path##*/}" ;;
    esac
    # a file the fix updates itself: its newest copy once there is one (never
    # downgrade a newly pinned release with a stale self-updated older build)
    case " $md_self " in
      *" $path "*)
        kind=u
        self_rc=0
        steam_mod_self_newer "$m_store/$fmod/self/$path" "$m_store/$fmod/files/$path" "$md_selfid" || self_rc=$?
        if [ "$self_rc" = 0 ]; then
          src="$m_store/$fmod/self/$path"
        elif [ "$self_rc" = 2 ]; then
          rm -f "$m_store/$fmod/self/$path"
        fi ;;
    esac
    upgraded=0
    if [ -L "$dst" ]; then
      steam_mod_remove "$dir"
      m_error="The game's folder has a symbolic link at $path: Siliconium leaves symbolic links alone (choose None)."
      return 1
    fi
    if [ -e "$dst" ] && ! cmp -s "$src" "$dst"; then
      if [ "$fmod" = iwpad ] && [ ! -L "$dst" ] && [ -f "$dst" ] && steam_mod_iwpad_known_sha "$path" "$dst"; then
        upgraded=1
      else
        steam_mod_remove "$dir"
        m_error="The game's folder already has a $path that is not this fix's: Siliconium leaves the game's files alone (choose None)."
        return 1
      fi
    fi
    # the folders it needs, outermost first
    sub=${path%/*} d=
    [ "$sub" = "$path" ] && sub=
    while [ -n "$sub" ]; do
      d="${d:+$d/}${sub%%/*}"
      [ -d "$dir/$d" ] || { mkdir "$dir/$d" && printf 'd %s\n' "$d" >> "$m_record"; } || return 1
      [ "$sub" = "${sub#*/}" ] && break
      sub=${sub#*/}
    done
    if [ "$upgraded" = 1 ] || [ ! -e "$dst" ]; then
      tmp=$(mktemp "$dir/.sil-${path##*/}.XXXXXX") || {
        steam_mod_remove "$dir"
        m_error="Could not create temporary file for $path in the game's folder."
        return 1
      }
      if ! cp "$src" "$tmp" || ! mv -f "$tmp" "$dst"; then
        rm -f "$tmp"
        steam_mod_remove "$dir"
        m_error="Could not copy $path into the game's folder."
        return 1
      fi
    elif [ "$kind" = u ]; then
      # An identical pre-existing manual copy of a self-updating DLL (e.g. Clean Ops d3d11.dll)
      # was already in the game folder: preserve it on exit instead of claiming & deleting it.
      continue
    elif [ "$fmod" = iwpad ] && [ "$kind" != x ]; then
      continue
    fi
    printf '%s %s\n' "$kind" "$path" >> "$m_record"
  done < "$list"
  # Install IW-Pad's classic UI + button-glyph archive into the matching
  # subfolder (CoD1 -> Main/z_iwpad.pk3, UO -> uo/zz_iwpad.pk3, CoD2 -> main/zz_iwpad.iwd).
  if [ "$fmod" = iwpad ]; then
    local csrc= csub= cfile= cdir= crel=
    case "${s_id:-}" in
      cod1) csrc="classic/z_iwpad.pk3"  csub=Main cfile=z_iwpad.pk3 ;;
      uo)   csrc="classic/zz_iwpad.pk3" csub=uo   cfile=zz_iwpad.pk3 ;;
      cod2) csrc="classic/zz_iwpad.iwd" csub=main cfile=zz_iwpad.iwd ;;
    esac
    if [ -n "$csrc" ]; then
      src="$m_store/$fmod/files/$csrc"
      cdir=$(steam_subdir "$dir" "$csub")
      crel="${cdir#"$dir/"}/$cfile"
      dst="$cdir/$cfile"
      if [ -e "$dst" ] && ! cmp -s "$src" "$dst"; then
        steam_mod_remove "$dir"
        m_error="The game's folder already has a $crel that is not this fix's: Siliconium leaves the game's files alone (choose None)."
        return 1
      fi
      if [ ! -d "$cdir" ]; then
        mkdir -p "$cdir" && printf 'd %s\n' "${cdir#"$dir/"}" >> "$m_record" || { steam_mod_remove "$dir"; return 1; }
      fi
      if [ ! -e "$dst" ]; then
        cp "$src" "$dst" || { steam_mod_remove "$dir"; m_error="Could not copy $cfile into the game's folder."; return 1; }
        printf 'x %s\n' "$crel" >> "$m_record"
      fi
    fi
  fi
  for path in $md_extra; do [ -e "$dir/$path" ] || printf 'x %s\n' "$path" >> "$m_record"; done
  # its state (folders, files): the player's, from Siliconium's folder (one
  # the game's folder has already is the player's own: used, and left there)
  for path in $md_state; do
    [ -n "$path" ] && [ "${path#*/}" = "$path" ] && [ ! -e "$dir/$path" ] || continue
    printf 's %s\n' "$path" >> "$m_record"
    [ -e "$m_store/$m_mod/state/$path" ] && mv "$m_store/$m_mod/state/$path" "$dir/$path"
  done
  case "$m_mod" in
    t7patch)
      if ! steam_t7patch_config "$dir"; then
        steam_mod_remove "$dir"
        m_error="Could not prepare t7patch.conf. Check the permissions on your Black Ops III and T7 Patch folders."
        return 1
      fi ;;
    t4me)
      # its settings, our DXVK as its dxvk.dll (the engine's carries Wine's
      # builtin mark: a copy with the standard DOS-stub text, as for Black Ops
      # Multiplayer's renderer), and its "don't ask" flag; only names the
      # folder does not have
      local dxvk="$engine/lib/wine/i386-windows/d3d9.dll" n
      for n in d3d9.ini dxvk.dll dontaskagain.LAA; do
        if [ -e "$dir/$n" ]; then
          steam_mod_remove "$dir"
          m_error="The game's folder already has a $n that is not Siliconium's: Siliconium leaves the game's files alone (choose None)."
          return 1
        fi
      done
      [ -f "$dxvk" ] || { steam_mod_remove "$dir"; m_error="Siliconium's DXVK is missing: reinstall Siliconium."; return 1; }
      printf '[Fixes]\r\nUseFixedXAudio=0\r\n[Graphics]\r\nDXVK=1\r\n' > "$dir/d3d9.ini" && printf 'x d3d9.ini\n' >> "$m_record"
      cp "$dxvk" "$dir/dxvk.dll" && printf 'This program can' | dd of="$dir/dxvk.dll" bs=1 seek=64 conv=notrunc 2> /dev/null &&
        printf 'x dxvk.dll\n' >> "$m_record" || { steam_mod_remove "$dir"; m_error="Could not copy DXVK into the game's folder."; return 1; }
      : > "$dir/dontaskagain.LAA" && printf 'x dontaskagain.LAA\n' >> "$m_record" ;;
  esac
  return 0
}

# What steam_mod_install put into the game's folder goes: files still the
# fix's (same bytes as Siliconium's copy), then the folders it made, if empty
steam_mod_remove() {   # <game folder>
  local dir=$1 kind path mod= fmod= rec_dir= dir_canon= e_arch=x64 e_sha= e_d3dc_sha= has_m2e=0 dirs=() keep=() selfs=() i n k x id
  [ -f "$m_record" ] || return 0
  # A launcher interruption must leave the running game's files in place.
  if [ -n "${bo3_lock:-}" ] && steam_bo3_pids >/dev/null; then return 0; fi
  dir_canon=$(cd -P -- "$dir" 2>/dev/null && pwd -P) || dir_canon=$dir
  while read -r kind path; do
    if [ "$kind" = dir ]; then rec_dir=$path; break; fi
  done < "$m_record"
  if [ -n "$rec_dir" ] && [ "$rec_dir" != "$dir_canon" ]; then
    # Stale install record belongs to a different game directory; never touch $dir.
    return 0
  fi
  while read -r kind path; do
    case "$kind" in
      dir) ;;
      mod) mod=$path; [ -n "$fmod" ] || fmod=$path ;;
      fmod) fmod=$path ;;
      f) [ -n "$fmod" ] && [ ! -L "$dir/$path" ] && [ -f "$dir/$path" ] && cmp -s "$m_store/$fmod/files/$path" "$dir/$path" && rm -f "$dir/$path" ;;
      # a settings file the fix may have changed: kept in Siliconium's folder
      c) [ -n "$fmod" ] && [ ! -L "$dir/$path" ] && [ -f "$dir/$path" ] && cp "$dir/$path" "$m_store/$fmod/${path##*/}" && rm -f "$dir/$path" ;;
      e_arch) e_arch=$path ;;
      e_sha) e_sha=$path ;;
      e_d3dc_sha) e_d3dc_sha=$path ;;
      e_dll|e_dir|e_d3dc) has_m2e=1 ;;
      d) dirs+=("$path") ;;
      x) if [ "$path" = iw-pad.log ] && [ ! -L "$dir/$path" ] && [ -s "$dir/$path" ]; then
           mkdir -p "$home/logs" 2>/dev/null || true
           cp -f "$dir/$path" "$home/logs/iw-pad-${s_id:-game}.log" 2>/dev/null || true
         fi
         if [ "$fmod" = iwpad ] && steam_mod_iwpad_bundled_src "$path" >/dev/null 2>&1; then
           [ ! -L "$dir/$path" ] && [ -f "$dir/$path" ] && steam_mod_iwpad_known_sha "$path" "$dir/$path" && rm -f "$dir/$path"
         elif [ ! -L "$dir/$path" ]; then
           rm -f "$dir/$path"
         fi ;;   # made because of the fix (the folder had none)
      # a file the fix updates itself: out, whatever it holds (the folder had
      # none); a copy its updater changed is kept for the next start
      u) if [ -n "$mod" ] && [ -f "$dir/$path" ]; then
           id=$(steam_mod_def "$mod" && printf '%s' "$md_selfid")
           if ! cmp -s "$m_store/$mod/files/$path" "$dir/$path" && steam_mod_self_ok "$dir/$path" "$id"; then
             mkdir -p "$(dirname "$m_store/$mod/self/$path")" && mv -f "$dir/$path" "$m_store/$mod/self/$path"
           fi
           rm -f "$dir/$path"
         fi
         [ -n "${path%.*}" ] && selfs+=("$path") ;;
      k) keep+=("$path") ;;
      # the fix's state (a folder or a file): kept in Siliconium's folder until
      # the next game (a name in the game's folder, never the folder itself)
      s) if [ -n "$mod" ] && [ -n "$path" ] && [ "${path#*/}" = "$path" ] && [ "$path" != . ] && [ "$path" != .. ] &&
            [ -e "$dir/$path" ]; then
           mkdir -p "$m_store/$mod/state" && rm -rf "$m_store/$mod/state/$path" &&
             mv "$dir/$path" "$m_store/$mod/state/$path"
         fi ;;
    esac
  done < "$m_record"
  # what an updater left beside those files (an old copy, a disabled one):
  # names the folder did not have
  for path in ${selfs[@]+"${selfs[@]}"}; do
    for n in "$dir/${path%.*}"*; do
      [ -f "$n" ] || continue
      k=
      for x in ${keep[@]+"${keep[@]}"}; do [ "$x" = "${n#"$dir/"}" ] && k=1; done
      [ -n "$k" ] || rm -f "$n"
    done
  done
  for (( i=${#dirs[@]}-1; i>=0; i-- )); do rmdir "$dir/${dirs[$i]}" 2>/dev/null; done
  if [ "$has_m2e" = 1 ] && [ -f "$kit/tools/mw2enhanced.sh" ]; then
    . "$kit/tools/mw2enhanced.sh"
    sil_mw2enhanced_remove "$dir" "$e_arch" "$e_sha" "$e_d3dc_sha"
  fi
  rm -f "$m_record"
  return 0
}
