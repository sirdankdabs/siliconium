#!/bin/bash
# Isolated temp-directory unit tests for:
#   1. kit/tools/winpath.sh        (>80-char BO2 .ipak, BOIII Workshop, unsafe chars/trailing dots/spaces)
#   2. kit/tools/external-drives.sh (persistent drive letters, stale/unplugged drives, non-destructive VDF)
#   3. kit/tools/steam-copy.sh      (APFS clone/symlink staging, carry-over, release/tidy/recovery safety)
# Never touches real /Volumes, real Steam libraries, or real $HOME.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/path-and-drives.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

bash -n "$sourceKit/tools/winpath.sh" \
        "$sourceKit/tools/external-drives.sh" \
        "$sourceKit/tools/steam-copy.sh"

# ==============================================================================
# PART 1: kit/tools/winpath.sh
# ==============================================================================
(
  . "$sourceKit/tools/winpath.sh"

  pfx="$tmp/wp-prefix"
  mkdir -p "$pfx/dosdevices" \
           "$pfx/drive_c/Games/Plutonium" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium" \
           "$pfx/drive_c/users/crossover/AppData/Local/boiii/user"
  export WINEPREFIX="$pfx"

  # 1A. Component safety rules
  sil_component_unsafe "Games "
  sil_component_unsafe "User."
  sil_component_unsafe "Bad:Name"
  sil_component_unsafe "Bad?Name"
  sil_component_unsafe "Bad*Name"
  sil_component_unsafe 'Bad"Name'
  sil_component_unsafe "Bad<Name>"
  sil_component_unsafe "Bad|Name"
  ! sil_component_unsafe "Call of Duty Black Ops II"
  ! sil_component_unsafe "."
  ! sil_component_unsafe ".."
  ! sil_component_unsafe "steamapps"

  # 1B. Paths inside drive_c map directly to C:\ with zero extra drive links
  c_out=$(sil_winpath "$pfx/drive_c/Games/Plutonium")
  [ "$c_out" = 'C:\Games\Plutonium' ]
  [ -z "$(ls -A "$pfx/dosdevices")" ]

  # 1C. Short normal path outside drive_c maps to Z:\
  short_dir="$tmp/s"
  mkdir -p "$short_dir"
  if [ $(( ${#short_dir} + 2 )) -le 80 ]; then
    z_out=$(sil_winpath "$short_dir")
    [ "$z_out" = "Z:${short_dir//\//\\}" ]
  fi

  # 1D. Spaces & trailing dots/spaces in ancestor components
  trail_space="$tmp/My Games /Call of Duty WaW"
  trail_dot="$tmp/user./Games/Black Ops"
  mkdir -p "$trail_space" "$trail_dot"

  [ "$(sil_unsafe_root "$trail_space")" = "$tmp/My Games " ]
  [ "$(sil_unsafe_root "$trail_dot")" = "$tmp/user." ]

  ts_win=$(sil_winpath "$trail_space")
  td_win=$(sil_winpath "$trail_dot")
  [ "$ts_win" = 'P:\Call of Duty WaW' ]
  [ "$(readlink "$pfx/dosdevices/p:")" = "$tmp/My Games " ]
  [ "$td_win" = 'Q:\Games\Black Ops' ]
  [ "$(readlink "$pfx/dosdevices/q:")" = "$tmp/user." ]
  # Idempotent: calling again reuses existing drive letter without allocating r:
  [ "$(sil_winpath "$trail_space")" = 'P:\Call of Duty WaW' ]
  [ ! -L "$pfx/dosdevices/r:" ]

  # 1E. >80-char BO2 .ipak path AND BOIII Workshop steamapps layout
  deep_steamapps="$tmp/Library/Application Support/Siliconium/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps"
  bo2_dir="$deep_steamapps/common/Call of Duty Black Ops II"
  bo3_dir="$deep_steamapps/common/Call of Duty Black Ops III"
  mkdir -p "$bo2_dir" "$bo3_dir" "$deep_steamapps/workshop/content/311210"
  [ "${#bo2_dir}" -gt 80 ]

  bo2_win=$(sil_winpath "$bo2_dir")
  bo3_win=$(sil_winpath "$bo3_dir")
  [ "$bo2_win" = 'R:\common\Call of Duty Black Ops II' ]
  [ "$bo3_win" = 'R:\common\Call of Duty Black Ops III' ]
  [ "${#bo2_win}" -le 80 ]
  [ "${#bo3_win}" -le 80 ]
  # Drive root is steamapps/ so BOIII ../../workshop/content/311210 resolves!
  [ "$(readlink "$pfx/dosdevices/r:")" = "$deep_steamapps" ]
  [ -d "$pfx/dosdevices/r:/common/Call of Duty Black Ops III/../../workshop/content/311210" ]

  # 1F. >80-char non-steamapps directory maps parent (or itself if basename >77 chars)
  deep_plain="$tmp/very/long/nested/directory/tree/for/plutonium/games/outside/steamapps/Call of Duty Black Ops II"
  mkdir -p "$deep_plain"
  [ "${#deep_plain}" -gt 80 ]
  plain_win=$(sil_winpath "$deep_plain")
  [ "$plain_win" = 'S:\Call of Duty Black Ops II' ]
  [ "${#plain_win}" -le 80 ]
  [ "$(readlink "$pfx/dosdevices/s:")" = "$(dirname "$deep_plain")" ]

  very_long_base="$tmp/longbase/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  mkdir -p "$very_long_base"
  vlb_win=$(sil_winpath "$very_long_base")
  [ "$vlb_win" = 'T:\' ]
  [ "$(readlink "$pfx/dosdevices/t:")" = "$very_long_base" ]

  # 1G. Legacy v1.4.2-v1.4.5 steamapps/common drive upgrade + Plutonium & BOIII config rewrite
  pfx2="$tmp/wp-upgrade"
  mkdir -p "$pfx2/dosdevices" \
           "$pfx2/drive_c/users/crossover/AppData/Local/Plutonium" \
           "$pfx2/drive_c/users/crossover/AppData/Local/boiii/user"
  export WINEPREFIX="$pfx2"
  ln -s "$deep_steamapps/common" "$pfx2/dosdevices/p:"
  pl_cfg="$pfx2/drive_c/users/crossover/AppData/Local/Plutonium/config.json"
  bo3_txt="$pfx2/drive_c/users/crossover/AppData/Local/boiii/user/game_path.txt"
  cat > "$pl_cfg" <<'JSON'
{
  "t6Path": "P:\\Call of Duty Black Ops II",
  "t5Path": "P:/Call of Duty Black Ops",
  "otherPath": "C:\\Games\\Keep"
}
JSON
  printf 'P:\\Call of Duty Black Ops III' > "$bo3_txt"

  up_win=$(sil_winpath "$bo3_dir")
  [ "$up_win" = 'P:\common\Call of Duty Black Ops III' ]
  [ "$(readlink "$pfx2/dosdevices/p:")" = "$deep_steamapps" ]
  grep -Fq '"t6Path": "P:\\common\\Call of Duty Black Ops II"' "$pl_cfg"
  grep -Fq '"t5Path": "P:/common/Call of Duty Black Ops"' "$pl_cfg"
  grep -Fq '"otherPath": "C:\\Games\\Keep"' "$pl_cfg"
  [ "$(cat "$bo3_txt")" = 'P:\common\Call of Duty Black Ops III' ]

  # Second call must not double-prefix common\common\
  [ "$(sil_winpath "$bo2_dir")" = 'P:\common\Call of Duty Black Ops II' ]
  ! grep -Fq 'common\\common' "$pl_cfg"

  # Duplicate drive case: q: already maps steamapps/, legacy p: maps steamapps/common/
  rm -f "$pfx2/dosdevices/p:"
  ln -s "$deep_steamapps/common" "$pfx2/dosdevices/p:"
  ln -s "$deep_steamapps" "$pfx2/dosdevices/q:"
  printf '{"t6Path": "P:\\\\Call of Duty Black Ops II"}\n' > "$pl_cfg"
  printf 'P:/Call of Duty Black Ops III' > "$bo3_txt"
  [ "$(sil_winpath "$bo3_dir")" = 'Q:\common\Call of Duty Black Ops III' ]
  [ ! -L "$pfx2/dosdevices/p:" ]
  [ "$(readlink "$pfx2/dosdevices/q:")" = "$deep_steamapps" ]
  grep -Fq '"t6Path": "Q:\\common\\Call of Duty Black Ops II"' "$pl_cfg"
  [ "$(cat "$bo3_txt")" = 'Q:/common/Call of Duty Black Ops III' ]
)
echo "PASS Part 1: winpath.sh (>80-char BO2 .ipak, BOIII Workshop, legacy migration, spaces & trailing dots/spaces)"

# ==============================================================================
# PART 2: kit/tools/external-drives.sh
# ==============================================================================
(
  export SIL_HOME="$tmp/ext-home"
  home="$SIL_HOME"
  . "$sourceKit/tools/external-drives.sh"

  pfx_steam="$SIL_HOME/prefix-steam"
  pfx_bnet="$SIL_HOME/prefix-battlenet"
  vol_a="$tmp/fake-volumes/FastSSD"
  vol_b="$tmp/fake-volumes/Archive Drive"
  vol_unplugged="$tmp/fake-volumes/UnpluggedSSD"
  mkdir -p "$pfx_steam/dosdevices" "$pfx_steam/drive_c" \
           "$pfx_bnet/dosdevices" "$vol_a" "$vol_b"

  # 2A. Persistent drive letter allocation & order (d, e, f, h...)
  l1=$(sil_ext_letter_for "$vol_a" "$pfx_steam")
  l2=$(sil_ext_letter_for "$vol_b" "$pfx_steam")
  l1_again=$(sil_ext_letter_for "$vol_a/" "$pfx_steam")
  [ "$l1" = "d" ]
  [ "$l2" = "e" ]
  [ "$l1_again" = "d" ]
  [ "$(wc -l < "$SIL_HOME/external-drives.conf")" -eq 2 ]

  # Adopting an existing dosdevices symlink on a fresh letter without overwriting it
  vol_c="$tmp/fake-volumes/PreLinked"
  mkdir -p "$vol_c"
  ln -s "$vol_c" "$pfx_steam/dosdevices/h:"
  l3=$(sil_ext_letter_for "$vol_c" "$pfx_steam")
  [ "$l3" = "h" ]

  # Volume UUID rename persistence (pure helper test via stubbed sil_ext_vol_uuid; never touches /Volumes)
  (
    sil_ext_vol_uuid() { printf '11111111-2222-3333-4444-555555555555\n'; }
    printf 'f\t/Volumes/OldName\t11111111-2222-3333-4444-555555555555\n' >> "$SIL_HOME/external-drives.conf"
    renamed_l=$(sil_ext_letter_for "/Volumes/NewName" "$pfx_steam")
    [ "$renamed_l" = "f" ]
    grep -Fq $'f\t/Volumes/NewName\t11111111-2222-3333-4444-555555555555' "$SIL_HOME/external-drives.conf"
    ! grep -Fq '/Volumes/OldName' "$SIL_HOME/external-drives.conf"
  )

  # 2B. Stale symlink replacement, unplugged drive handling & Wine registry DRIVE_FIXED ("hd")
  stale_old="$tmp/fake-volumes/StaleOld"
  mkdir -p "$stale_old"
  printf 'do-not-delete\n' > "$stale_old/important.txt"
  ln -s "$stale_old" "$pfx_steam/dosdevices/d:"

  fake_wine="$tmp/fake-wine"
  cat > "$fake_wine" <<STUB
#!/bin/bash
printf '%s|%s\n' "\$WINEPREFIX" "\$*" >> "$tmp/wine-reg.log"
exit 0
STUB
  chmod 755 "$fake_wine"
  cat > "$pfx_steam/system.reg" <<'REG'
WINE REGISTRY Version 2

[Software\\Wine\\Drives] 1700000000
"e:"="hd"
REG

  # Replace stale d: -> vol_a (non-destructive to StaleOld), write HKLM hd for d: but skip e: (already present)
  sil_ext_link_drive "$pfx_steam" d "$vol_a" "$fake_wine"
  sil_ext_link_drive "$pfx_steam" e "$vol_b" "$fake_wine"
  [ "$(readlink "$pfx_steam/dosdevices/d:")" = "$vol_a" ]
  [ "$(cat "$stale_old/important.txt")" = "do-not-delete" ]
  [ "$(wc -l < "$tmp/wine-reg.log")" -eq 1 ]
  grep -Fq '/v d: /t REG_SZ /d hd' "$tmp/wine-reg.log"

  # Unplugged drive synced into prefix safely (dangling symlink resolves via sil_ext_win_to_mac)
  printf 'g\t%s\t-\n' "$vol_unplugged" >> "$SIL_HOME/external-drives.conf"
  (
    sil_ext_list_mounted_external() { :; }  # never inspect host /Volumes
    sil_ext_sync_prefix "$pfx_steam"
  )
  [ -L "$pfx_steam/dosdevices/g:" ]
  [ "$(readlink "$pfx_steam/dosdevices/g:")" = "$vol_unplugged" ]
  [ ! -e "$vol_unplugged" ]
  unplugged_mac=$(sil_ext_win_to_mac "$pfx_steam" 'G:\\SteamLibrary\\steamapps\\common\\Call of Duty')
  [ "$unplugged_mac" = "$vol_unplugged/SteamLibrary/steamapps/common/Call of Duty" ]

  # sil_ext_win_to_mac also works for C:, Z:, and conf fallback when symlink is absent
  rm -f "$pfx_steam/dosdevices/g:"
  [ "$(sil_ext_win_to_mac "$pfx_steam" 'G:\SteamLibrary\foo')" = "$vol_unplugged/SteamLibrary/foo" ]
  [ "$(sil_ext_win_to_mac "$pfx_steam" 'C:\Program Files (x86)\Steam')" = "$pfx_steam/drive_c/Program Files (x86)/Steam" ]
  [ "$(sil_ext_win_to_mac "$pfx_steam" 'Z:\tmp\example')" = "/tmp/example" ]

  # 2C. Non-destructive Steam folder normalization & libraryfolders.vdf management
  norm_empty="$tmp/norm-empty"
  norm_nonempty="$tmp/norm-nonempty"
  norm_has_sa="$tmp/norm-has-steamapps"
  norm_has_sl="$tmp/norm-has-steamlib"
  mkdir -p "$norm_empty" "$norm_nonempty" "$norm_has_sa/steamapps" "$norm_has_sl/SteamLibrary/steamapps"
  printf 'user-doc\n' > "$norm_nonempty/readme.txt"

  norm_empty_real=$(cd -P "$norm_empty" && pwd -P)
  norm_nonempty_real=$(cd -P "$norm_nonempty" && pwd -P)
  norm_has_sa_real=$(cd -P "$norm_has_sa" && pwd -P)
  norm_has_sl_real=$(cd -P "$norm_has_sl" && pwd -P)

  [ "$(sil_ext_normalize_steam_dir "$norm_empty")" = "$norm_empty_real" ]
  [ "$(sil_ext_normalize_steam_dir "$norm_nonempty")" = "$norm_nonempty_real/SteamLibrary" ]
  [ "$(sil_ext_normalize_steam_dir "$norm_has_sa")" = "$norm_has_sa_real" ]
  [ "$(sil_ext_normalize_steam_dir "$norm_has_sa/steamapps")" = "$norm_has_sa_real" ]
  [ "$(sil_ext_normalize_steam_dir "$norm_has_sl")" = "$norm_has_sl_real/SteamLibrary" ]

  # libraryfolder.vdf creation & contentid preservation + appmanifest scan
  lib1="$vol_a/SteamLibrary"
  cid1=$(sil_ext_ensure_libraryfolder_vdf "$lib1" "FastSSD")
  [ -n "$cid1" ] && [ "$cid1" != "0" ]
  [ -d "$lib1/steamapps/common" ]
  cid1_again=$(sil_ext_ensure_libraryfolder_vdf "$lib1" "ChangedLabelIgnored")
  [ "$cid1_again" = "$cid1" ]
  cat > "$lib1/steamapps/appmanifest_202970.acf" <<'ACF'
"AppState"
{
	"appid"		"202970"
	"SizeOnDisk"		"123456789"
}
ACF
  sil_ext_scan_library_apps "$lib1" > "$tmp/apps.tsv"
  grep -Fxq $'202970\t123456789' "$tmp/apps.tsv"

  # VDF add (new file -> creates 0 + 1), idempotent re-add, second add, protected index 0 remove, non-destructive remove
  steam_root="$tmp/fake-steam"
  vdf="$steam_root/config/libraryfolders.vdf"
  sil_ext_vdf_add "$vdf" 'D:\SteamLibrary' "FastSSD" "$cid1" "500000000000" "$tmp/apps.tsv"
  sil_ext_vdf_add "$vdf" 'd:/SteamLibrary/' "FastSSD" "$cid1" "500000000000" "$tmp/apps.tsv"
  sil_ext_vdf_add "$vdf" 'E:\Games\SteamLibrary' "Archive" "999999" "1000000000000" ""

  listed=$(sil_ext_vdf_list "$steam_root")
  [ "$(printf '%s\n' "$listed" | wc -l)" -eq 3 ]
  printf '%s\n' "$listed" | grep -Fxq '0|C:\Program Files (x86)\Steam||0'
  printf '%s\n' "$listed" | grep -Fxq "1|D:\\SteamLibrary|FastSSD|$cid1"
  printf '%s\n' "$listed" | grep -Fxq '2|E:\Games\SteamLibrary|Archive|999999'

  # Index 0 (C:\Program Files (x86)\Steam) must NEVER be removed
  sil_ext_vdf_remove "$vdf" 'C:\Program Files (x86)\Steam'
  [ "$(sil_ext_vdf_list "$steam_root" | wc -l)" -eq 3 ]

  # Removing index 1 re-indexes remaining entries (0, 1) and never touches files on disk
  sil_ext_vdf_remove "$vdf" 'D:\SteamLibrary'
  after_rm=$(sil_ext_vdf_list "$steam_root")
  [ "$(printf '%s\n' "$after_rm" | wc -l)" -eq 2 ]
  printf '%s\n' "$after_rm" | grep -Fxq '0|C:\Program Files (x86)\Steam||0'
  printf '%s\n' "$after_rm" | grep -Fxq '1|E:\Games\SteamLibrary|Archive|999999'
  [ -f "$lib1/steamapps/appmanifest_202970.acf" ]
  [ -f "$norm_nonempty/readme.txt" ]

  # 2D. Standalone CLI subcommands (win-to-mac & normalize-steam)
  cli_mac=$(SIL_HOME="$SIL_HOME" /bin/bash "$sourceKit/tools/external-drives.sh" win-to-mac "$pfx_steam" 'D:\SteamLibrary\steamapps')
  [ "$cli_mac" = "$vol_a/SteamLibrary/steamapps" ]
  cli_norm=$(SIL_HOME="$SIL_HOME" /bin/bash "$sourceKit/tools/external-drives.sh" normalize-steam "$norm_has_sa/steamapps")
  [ "$cli_norm" = "$norm_has_sa_real" ]
)
echo "PASS Part 2: external-drives.sh (persistent letters, stale/unplugged safety, non-destructive VDF)"

# ==============================================================================
# PART 3: kit/tools/steam-copy.sh
# ==============================================================================
(
  # Stub pgrep so host processes never interfere with sil_copy_busy.
  cbin="$tmp/copy-bin"
  mkdir -p "$cbin"
  printf '#!/bin/bash\nexit 1\n' > "$cbin/pgrep"
  chmod 755 "$cbin/pgrep"
  export PATH="$cbin:$PATH"

  export SIL_HOME="$tmp/copy-home"
  home="$SIL_HOME"
  mkdir -p "$SIL_HOME"
  . "$sourceKit/tools/steam-copy.sh"

  # 3A. Non-destructive destination path guard rejects unexpected directories
  src_cod4="$tmp/steam-src/Call of Duty 4"
  mkdir -p "$src_cod4/main" "$src_cod4/zone/english"
  printf 'steam-iw3mp\n' > "$src_cod4/iw3mp.exe"
  printf 'steam-mss32\n' > "$src_cod4/mss32.dll"
  printf 'iwd-v1\n' > "$src_cod4/main/iw_00.iwd"
  printf 'zone-v1\n' > "$src_cod4/zone/english/code_post_gfx_mp.ff"

  if sil_copy_make cod4x "$src_cod4" "$tmp/arbitrary-unsafe-dir"; then
    echo "FAIL: sil_copy_make accepted unsafe destination path" >&2
    exit 1
  fi
  [[ "$sil_copy_error" == unexpected\ copy\ folder:* ]]
  [ ! -e "$tmp/arbitrary-unsafe-dir" ]

  # 3B. APFS clone staging, manifest generation, Time Machine exclusion & source integrity
  dst_cod4="$SIL_HOME/cod4x/Call of Duty 4"
  sil_copy_make cod4x "$src_cod4" "$dst_cod4"
  [ "$sil_copy_dir" = "$dst_cod4" ]
  [ -n "$sil_copy_gen" ]
  [ -f "$dst_cod4/.siliconium-steam-files" ]
  [ "$(cat "$dst_cod4/.siliconium-in-use")" = "$$" ]
  grep -Fxq 'f main/iw_00.iwd' "$dst_cod4/.siliconium-steam-files"
  grep -Fxq 'f zone/english/code_post_gfx_mp.ff' "$dst_cod4/.siliconium-steam-files"
  ! grep -Fxq 'f iw3mp.exe' "$dst_cod4/.siliconium-steam-files"
  ! grep -Fxq 'f mss32.dll' "$dst_cod4/.siliconium-steam-files"
  xattr -p com.apple.metadata:com_apple_backup_excludeItem "$dst_cod4" >/dev/null 2>&1

  # Add client files & update Steam source; re-making copy must carry client files and pick up Steam updates
  mkdir -p "$dst_cod4/players/profiles/me" "$dst_cod4/mods/mp_bots" "$dst_cod4/demos"
  printf 'cod4x-patched-exe\n' > "$dst_cod4/iw3mp.exe"
  printf 'seta sensitivity "2.5"\n' > "$dst_cod4/players/profiles/me/config_mp.cfg"
  printf 'bot-mod\n' > "$dst_cod4/mods/mp_bots/bot.ff"
  printf 'user-extra\n' > "$dst_cod4/custom-mod.txt"

  printf 'iwd-v2-updated\n' > "$src_cod4/main/iw_00.iwd"
  printf 'iwd-new\n' > "$src_cod4/main/iw_01.iwd"

  sil_copy_make cod4x "$src_cod4" "$dst_cod4"
  [ "$(cat "$dst_cod4/main/iw_00.iwd")" = "iwd-v2-updated" ]
  [ "$(cat "$dst_cod4/main/iw_01.iwd")" = "iwd-new" ]
  [ "$(cat "$dst_cod4/iw3mp.exe")" = "cod4x-patched-exe" ]
  [ "$(cat "$dst_cod4/players/profiles/me/config_mp.cfg")" = 'seta sensitivity "2.5"' ]
  [ "$(cat "$dst_cod4/mods/mp_bots/bot.ff")" = "bot-mod" ]
  [ "$(cat "$dst_cod4/custom-mod.txt")" = "user-extra" ]
  [ -d "$dst_cod4/demos" ]
  # Original Steam folder untouched
  [ "$(cat "$src_cod4/iw3mp.exe")" = "steam-iw3mp" ]
  [ ! -e "$src_cod4/.siliconium-steam-files" ]

  # 3C. Release safety: wrong generation & active PID must abort; idle release strips Steam files & keeps client files
  if sil_copy_release cod4x "$dst_cod4" "999999999999"; then
    echo "FAIL: release should skip mismatched generation" >&2
    exit 1
  fi
  [ -f "$dst_cod4/main/iw_00.iwd" ]

  if sil_copy_release cod4x "$dst_cod4" "$sil_copy_gen"; then
    echo "FAIL: release should skip while current PID is recorded in .siliconium-in-use" >&2
    exit 1
  fi
  [ -f "$dst_cod4/main/iw_00.iwd" ]

  # Mark copy idle (no live PID) and release
  rm -f "$dst_cod4/.siliconium-in-use"
  sil_copy_release cod4x "$dst_cod4" "$sil_copy_gen"
  [ ! -e "$dst_cod4/main/iw_00.iwd" ]
  [ ! -e "$dst_cod4/main/iw_01.iwd" ]
  [ ! -e "$dst_cod4/zone" ]
  [ ! -s "$dst_cod4/.siliconium-steam-files" ]
  [ ! -e "$dst_cod4/.siliconium-in-use" ]
  ! xattr -p com.apple.metadata:com_apple_backup_excludeItem "$dst_cod4" >/dev/null 2>&1
  # Client files preserved, Steam source preserved
  [ "$(cat "$dst_cod4/iw3mp.exe")" = "cod4x-patched-exe" ]
  [ "$(cat "$dst_cod4/players/profiles/me/config_mp.cfg")" = 'seta sensitivity "2.5"' ]
  [ "$(cat "$dst_cod4/mods/mp_bots/bot.ff")" = "bot-mod" ]
  [ "$(cat "$dst_cod4/custom-mod.txt")" = "user-extra" ]
  [ "$(cat "$src_cod4/main/iw_00.iwd")" = "iwd-v2-updated" ]

  # 3D. Interrupted swap recovery (sil_copy_recover) & stale lock reclamation (sil_copy_lock)
  rec_dst="$SIL_HOME/cod4x/Interrupted"
  mkdir -p "$rec_dst.old" "$rec_dst.part/ro"
  printf 'good-previous\n' > "$rec_dst.old/client.cfg"
  printf 'partial\n' > "$rec_dst.part/ro/junk"
  chmod 444 "$rec_dst.part/ro/junk"
  chmod 555 "$rec_dst.part/ro"

  sil_copy_recover "$rec_dst"
  [ -d "$rec_dst" ]
  [ "$(cat "$rec_dst/client.cfg")" = "good-previous" ]
  [ ! -e "$rec_dst.old" ]
  [ ! -e "$rec_dst.part" ]

  # Stale lock held by dead PID is reclaimed cleanly
  mkdir -p "$rec_dst.lock"
  printf '999999\n' > "$rec_dst.lock/pid"
  sil_copy_lock "$rec_dst"
  [ "$(cat "$rec_dst.lock/pid")" = "$$" ]
  sil_copy_unlock "$rec_dst"
  [ ! -e "$rec_dst.lock" ]

  # 3E. Zero-space symlink staging (sil_copy_symlink_stage) skips .DS_Store and links files
  sym_src="$tmp/sym-src"
  sym_dst="$tmp/sym-dst"
  mkdir -p "$sym_src/sub"
  printf 'game-data\n' > "$sym_src/sub/pak.ff"
  printf 'ds\n' > "$sym_src/.DS_Store"
  sil_copy_symlink_stage "$sym_src" "$sym_dst"
  [ -d "$sym_dst/sub" ] && [ ! -L "$sym_dst/sub" ]
  [ -L "$sym_dst/sub/pak.ff" ]
  [ "$(readlink "$sym_dst/sub/pak.ff")" = "$sym_src/sub/pak.ff" ]
  [ ! -e "$sym_dst/.DS_Store" ]

  # 3F. Two-folder merge (bo3-modtools overlay) + sil_copy_keep_dirs + sil_copy_tidy
  bo3_base="$tmp/steam-src/Call of Duty Black Ops III"
  bo3_tools="$tmp/steam-src/Call of Duty Black Ops III Mod Tools"
  bo3_ws="$SIL_HOME/bo3-modtools/Call of Duty Black Ops III"
  mkdir -p "$bo3_base/zone" "$bo3_tools/zone" "$bo3_tools/bin"
  printf 'base-only\n' > "$bo3_base/BlackOps3.exe"
  printf 'base-shared\n' > "$bo3_base/zone/shared.ff"
  printf 'tools-override\n' > "$bo3_tools/zone/shared.ff"
  printf 'modlauncher\n' > "$bo3_tools/bin/ModLauncher.exe"

  sil_copy_make bo3-modtools "$bo3_base" "$bo3_ws" "$bo3_tools"
  [ "$(cat "$bo3_ws/BlackOps3.exe")" = "base-only" ]
  [ "$(cat "$bo3_ws/zone/shared.ff")" = "tools-override" ]
  [ "$(cat "$bo3_ws/bin/ModLauncher.exe")" = "modlauncher" ]
  mkdir -p "$bo3_ws/map_source"
  printf 'my-map\n' > "$bo3_ws/map_source/zm_test.map"

  # Track an external copy inside $tmp (using .siliconium/<client>/) and verify tidy cleans both!
  ext_copy="$tmp/ext-lib/.siliconium/horizonmw/Call of Duty Modern Warfare Remastered"
  src_hmw="$tmp/steam-src/Call of Duty Modern Warfare Remastered"
  mkdir -p "$src_hmw/zone"
  printf 'hmw-exe\n' > "$src_hmw/h1_mp64_ship.exe"
  printf 'hmw-zone\n' > "$src_hmw/zone/common.ff"
  sil_copy_make horizonmw "$src_hmw" "$ext_copy"
  mkdir -p "$ext_copy/players2"
  printf 'hmw-cfg\n' > "$ext_copy/players2/config_mp.cfg"
  grep -Fq "$ext_copy" "$SIL_HOME/cache/external-copies.list"

  rm -f "$bo3_ws/.siliconium-in-use" "$ext_copy/.siliconium-in-use"
  sil_copy_tidy
  # BO3 workspace cleaned of Steam files, kept user map and kept empty Mod Tools dirs
  [ ! -e "$bo3_ws/BlackOps3.exe" ]
  [ ! -e "$bo3_ws/bin/ModLauncher.exe" ]
  [ "$(cat "$bo3_ws/map_source/zm_test.map")" = "my-map" ]
  for kd in map_source usermaps mods model_export source_data texture_assets sound_assets; do
    [ -d "$bo3_ws/$kd" ]
  done
  # External tracked copy cleaned of Steam files while keeping client profile
  [ ! -e "$ext_copy/zone/common.ff" ]
  [ "$(cat "$ext_copy/players2/config_mp.cfg")" = "hmw-cfg" ]

  # 3G. Relative symlink source dereference fallback
  rel_target="$tmp/rel-target"
  rel_src="$tmp/rel-src"
  rel_dst="$SIL_HOME/cod4x/RelSymlinkGame"
  mkdir -p "$rel_target" "$rel_src"
  printf 'real-iw3mp\n' > "$rel_target/iw3mp.exe"
  ln -s "../rel-target/iw3mp.exe" "$rel_src/iw3mp.exe"
  sil_copy_make cod4x "$rel_src" "$rel_dst"
  [ -f "$rel_dst/iw3mp.exe" ] && [ ! -L "$rel_dst/iw3mp.exe" ]
  [ "$(cat "$rel_dst/iw3mp.exe")" = "real-iw3mp" ]

  # 3H. Legacy steamapps/common/.siliconium/<client> migration carries client profile & releases legacy files
  mig_lib="$tmp/mig-lib"
  mig_src="$mig_lib/steamapps/common/Call of Duty Infinite Warfare"
  mig_old="$mig_lib/steamapps/common/.siliconium/iw7mod/Call of Duty Infinite Warfare"
  mig_new="$mig_lib/.siliconium/iw7mod/Call of Duty Infinite Warfare"
  mkdir -p "$mig_src/main" "$mig_old/iw7-mod" "$mig_old/main"
  printf 'iw7-ship\n' > "$mig_src/iw7_ship.exe"
  printf 'common-ff\n' > "$mig_src/common.ff"
  printf 'main-pak\n' > "$mig_src/main/iw_00.iwd"
  printf 'legacy-steam-file\n' > "$mig_old/main/iw_00.iwd"
  printf 'f main/iw_00.iwd\nd main\n' > "$mig_old/.siliconium-steam-files"
  printf 'saved-progression\n' > "$mig_old/iw7-mod/profile.bin"

  sil_copy_make iw7mod "$mig_src" "$mig_new"
  [ "$(cat "$mig_new/iw7-mod/profile.bin")" = "saved-progression" ]
  [ "$(cat "$mig_new/main/iw_00.iwd")" = "main-pak" ]
  [ ! -e "$mig_old/main/iw_00.iwd" ]
  [ "$(cat "$mig_old/iw7-mod/profile.bin")" = "saved-progression" ]

  # 3I. Full-copy incremental sync & release semantics
  full_src="$tmp/full-src/Call of Duty 4"
  full_dst="$SIL_HOME/cod4x/FullCopyGame"
  mkdir -p "$full_src/main" "$full_dst/players"
  printf 'steam-iw3\n' > "$full_src/iw3mp.exe"
  printf 'pak-a-v1\n' > "$full_src/main/a.iwd"
  printf 'pak-b\n' > "$full_src/main/b.iwd"
  printf 'client-iw3\n' > "$full_dst/iw3mp.exe"
  printf 'client-cfg\n' > "$full_dst/players/config_mp.cfg"
  printf '%s\n' "$full_src" > "$full_dst/.siliconium-full-copy"
  xattr -wx com.apple.metadata:com_apple_backup_excludeItem "$sil_copy_tm" "$full_dst"

  sil_copy_sync_full cod4x "$full_src" "$full_dst"
  [ "$(cat "$full_dst/main/a.iwd")" = "pak-a-v1" ]
  [ "$(cat "$full_dst/main/b.iwd")" = "pak-b" ]
  [ "$(cat "$full_dst/iw3mp.exe")" = "client-iw3" ]

  # Steam updates a.iwd and removes b.iwd -> sync_full updates a.iwd and deletes b.iwd
  printf 'pak-a-v2-longer\n' > "$full_src/main/a.iwd"
  rm -f "$full_src/main/b.iwd"
  sil_copy_sync_full cod4x "$full_src" "$full_dst"
  [ "$(cat "$full_dst/main/a.iwd")" = "pak-a-v2-longer" ]
  [ ! -e "$full_dst/main/b.iwd" ]
  [ "$(cat "$full_dst/players/config_mp.cfg")" = "client-cfg" ]

  # Full copy stays populated on release while Steam game still exists, then releases once uninstalled
  sil_copy_release cod4x "$full_dst"
  [ -f "$full_dst/main/a.iwd" ]
  rm -f "$full_src/iw3mp.exe"
  sil_copy_release cod4x "$full_dst"
  [ ! -e "$full_dst/main/a.iwd" ]
  [ ! -e "$full_dst/.siliconium-full-copy" ]
  [ "$(cat "$full_dst/players/config_mp.cfg")" = "client-cfg" ]
)
echo "PASS Part 3: steam-copy.sh (APFS clone staging, carry-over, release/tidy/recovery, symlink stage & safety)"

echo "All path-and-drives tests passed"
