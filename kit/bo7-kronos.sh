#!/bin/bash
# Siliconium: Call of Duty: Black Ops 7 (Kronos Depot Downloader + Kronos Launcher)
#
#   bo7-kronos.sh status                  key=value status (installed packs, folder, cached Steam user)
#   bo7-kronos.sh download <pack> <dir> [options...]
#                                         download a Kronos BO7 pack via native arm64 DepotDownloader
#   bo7-kronos.sh locate <dir>            link an existing Black Ops 7 / cod25 folder
#   bo7-kronos.sh clear-auth              clear saved DepotDownloader Steam login tokens
#   bo7-kronos.sh launch                  launch KronosLauncher.exe via Native Rosetta 2 + Wine 11.0 + Apple GPTK 4
#   bo7-kronos.sh stop                    stop Kronos Launcher / BO7 session
#   bo7-kronos.sh gptk-status             key=value status of user-imported Apple GPTK 4 (D3DMetal 4)
#   bo7-kronos.sh gptk-import <path>      import D3DMetal.framework from user's Apple GPTK 4 .dmg or .framework
#   bo7-kronos.sh gptk-remove             remove locally imported Apple GPTK 4 framework
#
# Isolated completely from MW2019, IW8-Mod, Steam, Battle.net, and Plutonium:
#   - DepotDownloader (shared): $home/cache/depotdownloader/ (SHA-256 verified)
#   - BO7 auth/work state:      $home/cache/bo7-depotdownloader/
#   - Native Wine engine:       $home/cache/bo7-native-engine/
#   - Native Wine prefix:       $home/prefix-bo7-native/
#   - Native cache & logs:      $home/cache/bo7-native/, $home/logs/bo7-kronos/
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
. "$kit/tools/dx12-common.sh"
. "$kit/tools/dx12-display.sh"
. "$kit/tools/crossarch-engine.sh"
sil_dx12_load_settings "$home/settings.conf"
mkdir -p "$home/logs" "$home/cache"
. "$kit/tools/dl-progress.sh"
. "$kit/tools/depotdownloader.sh"
[ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# On-demand DepotDownloader 3.4.0 (SHA-256 verified via kit/tools/depotdownloader.sh;
# BO7 retains its own work directory and isolated XDG_DATA_HOME for saved tokens)
bo7_dd_dir="$home/cache/bo7-depotdownloader"
bo7_dd_bin=""
bo7_dd_xdg="$bo7_dd_dir/xdg-data"

# Isolated BO7 prefixes, engines, caches, and logs
# - Native ARM64 CrossArchitecture + Wine 12 + Apple GPTK 4 (macOS 27+, default when imported)
# - Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (macOS 15/26 and fallback)
bo7_native_engine="$home/cache/bo7-native-engine"
bo7_native_prefix="$home/prefix-bo7-native"
bo7_native_cache="$home/cache/bo7-native"
bo7_crossarch_engine="$home/cache/bo7-crossarch-engine"
bo7_crossarch_prefix="$home/prefix-bo7-crossarch"
bo7_crossarch_cache="$home/cache/bo7-crossarch"
bo7_logs="$home/logs/bo7-kronos"

# On-demand signed ARM64 Wine runtime for Apple CrossArchitecture (macOS 27+ only; open source)
bo7_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build8-macos-arm64/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
bo7_ca_wine_sha256="8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
bo7_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

# User-imported Apple Game Porting Toolkit 4 (D3DMetal + CrossArchitecture, never bundled in Siliconium)
bo7_gptk4_dir="$home/cache/gptk4"
bo7_gptk4_fw="$bo7_gptk4_dir/D3DMetal.framework"
bo7_gptk4_ca_fw="$bo7_gptk4_dir/CrossArchitecture.framework"

bo7_macos_version() {
  declare -F sil_ca_macos_version >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_version BO7_OS_VERSION
}

bo7_macos_major() {
  declare -F sil_ca_macos_major >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_major "$(bo7_macos_version)"
}

bo7_macos_is_27_3_plus() {
  declare -F sil_ca_macos_is_27_3_plus >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_macos_is_27_3_plus "${1:-$(bo7_macos_version)}"
}

bo7_gptk4_is_older_than_4_0b4() {
  declare -F sil_ca_gptk4_compare_4_0b4 >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  [ "$(sil_ca_gptk4_compare_4_0b4 "${1:-}")" = "older" ]
}

bo7_gptk4_warn_if_old() {   # <gptk4_ver> [log_file] [os_ver]
  local ver=${1:-} logf=${2:-} os_ver=${3:-}
  [ -n "$os_ver" ] || os_ver=$(bo7_macos_version)
  if bo7_macos_is_27_3_plus "$os_ver" && bo7_gptk4_is_older_than_4_0b4 "$ver"; then
    step "Warning: Imported Apple GPTK 4 (${ver}) is older than 4.0b4 on macOS ${os_ver}. Re-import GPTK 4.0b4+ to avoid macOS 27.3+ Metal 4 and CrossArchitecture crashes."
    [ -n "$logf" ] && printf '%s Warning: imported Apple GPTK 4 (%s) is older than 4.0b4 on macOS %s; re-import GPTK 4.0b4+\n' \
      "$(date +%FT%T)" "$ver" "$os_ver" >> "$logf"
    return 0
  fi
  return 1
}

bo7_save_setting() {   # <KEY> <VALUE>
  local key=$1 val=$2 tmp
  mkdir -p "$home"
  tmp=$(mktemp "$home/.settings.XXXXXX") || return 1
  if [ -f "$home/settings.conf" ]; then
    awk -v k="$key" 'index($0, k "=") != 1' "$home/settings.conf" > "$tmp"
  fi
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  mv -f "$tmp" "$home/settings.conf"
}

bo7_default_install_dir() {
  local steam_common="$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common"
  if [ -d "$home/prefix-steam/drive_c/Program Files (x86)/Steam" ]; then
    printf '%s/Call of Duty Black Ops 7\n' "$steam_common"
  else
    printf '%s/games/Call of Duty Black Ops 7\n' "$home"
  fi
}

bo7_resolve_dir() {
  local cand
  if [ -n "${BO7_DIR:-}" ] && [ -d "$BO7_DIR" ]; then
    printf '%s\n' "$BO7_DIR"
    return 0
  fi
  for cand in \
    "$home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops 7" \
    "$home/games/Call of Duty Black Ops 7"
  do
    if [ -d "$cand" ] && { [ -f "$cand/.siliconium-bo7-packs.json" ] || [ -d "$cand/cod25" ] || [ -f "$cand/cod25-cod.exe" ]; }; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

bo7_detect_steam_login_user() {
  local vdf="$home/prefix-steam/drive_c/Program Files (x86)/Steam/config/loginusers.vdf"
  [ -f "$vdf" ] || return 0
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$vdf" <<'PERL' 2>/dev/null || true
  use strict;
  use warnings;
  my ($vdf) = @ARGV;
  open(my $fh, "<:raw", $vdf) or exit 0;
  local $/;
  my $txt = <$fh>;
  close($fh);
  exit 0 unless defined $txt;
  my $best = "";
  while ($txt =~ /"[0-9]+"\s*\{([^}]*)\}/gs) {
    my $b = $1;
    next unless $b =~ /"AccountName"\s+"([^"]+)"/;
    my $user = $1;
    $best = $user if $best eq "";
    if ($b =~ /"MostRecent"\s+"1"/) {
      $best = $user;
      last;
    }
  }
  print "$best\n" if $best ne "";
PERL
}

BO7_DD_CLEANUP_DONE=0
_bo7_dd_cleanup() {
  [ "$BO7_DD_CLEANUP_DONE" -eq 0 ] || return 0
  BO7_DD_CLEANUP_DONE=1
  if declare -F sil_dd_cleanup_prep >/dev/null 2>&1; then
    sil_dd_cleanup_prep
  elif declare -F sil_curl_progress_cleanup >/dev/null 2>&1; then
    sil_curl_progress_cleanup
  fi
}
_bo7_dd_on_signal() {
  local code=$1
  _bo7_dd_cleanup
  exit "$code"
}

bo7_ensure_depotdownloader() {
  declare -F sil_ensure_depotdownloader >/dev/null 2>&1 || . "$kit/tools/depotdownloader.sh"
  mkdir -p "$bo7_dd_dir" "$bo7_dd_xdg" || return 1
  chmod 700 "$bo7_dd_xdg" 2>/dev/null || true
  unset SIL_DEPOTDOWNLOADER_TEST_BIN
  local SIL_DD_ARCH="arm64"
  sil_ensure_depotdownloader || return 1
  [ -n "${SIL_DD_BIN:-}" ] || return 1
  bo7_dd_bin="$SIL_DD_BIN"
  return 0
}

bo7_start_crossarch_wineserver() {
  declare -F sil_ca_start_wineserver >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_start_wineserver "${WINESERVER:-}" -p60 "$kit/payload/mw4/libmw4-msync-vmmap.dylib" "${BO7_MSYNC_FIX:-1}" || true
}

bo7_stop_wineserver() {
  declare -F sil_ca_stop_wineserver >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_stop_wineserver "${1:-${WINESERVER:-}}"
}

bo7_stop() {
  local dm_bin gpctl
  if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ]; then
    pkill -TERM -f 'KronosLauncher\.exe' 2>/dev/null || true
    pkill -TERM -f 'cod25-cod\.exe' 2>/dev/null || true
  fi
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if sil_dx12_display_should_restore_on_stop "${home:-}"; then
    sil_dx12_display_quiesce "$dm_bin" "$gpctl" "${home:-}" "$kit"
    if [ -x "$dm_bin" ]; then
      if [ -d "$home/logs" ] && [ ! -L "$home/logs" ] && [ ! -L "$home/logs/displaymode.log" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      else
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
      fi
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  fi
  if [ -d "$bo7_crossarch_prefix" ] && [ -x "$bo7_crossarch_engine/bin/wineserver" ]; then
    if [ -x "$bo7_crossarch_engine/bin/wine" ] && pgrep -qf "$bo7_crossarch_engine/bin/wineserver" 2>/dev/null; then
      WINEPREFIX="$bo7_crossarch_prefix" WINESERVER="$bo7_crossarch_engine/bin/wineserver" \
        WINEDLLPATH="$bo7_crossarch_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$bo7_crossarch_engine/bin/wine" sc stop lumen_randgrid_sat </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    WINEPREFIX="$bo7_crossarch_prefix" bo7_stop_wineserver "$bo7_crossarch_engine/bin/wineserver"
  fi
  if [ -d "$bo7_native_prefix" ]; then
    if [ -x "$bo7_native_engine/bin/wineserver" ]; then
      WINEPREFIX="$bo7_native_prefix" bo7_stop_wineserver "$bo7_native_engine/bin/wineserver"
    elif [ -x "$home/engine/bin/wineserver" ]; then
      WINEPREFIX="$bo7_native_prefix" bo7_stop_wineserver "$home/engine/bin/wineserver"
    fi
  fi
}

bo7_sync_module() (   # <src> <dst>
  if declare -F sil_dx12_sync_module >/dev/null 2>&1; then
    sil_dx12_sync_module "$1" "$2" ".bo7-module"
    exit $?
  fi
  local temp
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.bo7-module.XXXXXX") || return 1
  trap 'rm -f "$temp"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

bo7_sc_run() {   # <wine_bin> <verb> <service> [args...]
  local wbin=$1 verb=$2 svc=$3 out rc=0
  shift 3
  out=$(mktemp "${bo7_logs:-$home/logs}/.bo7-sc.XXXXXX") || return 1
  WINEDEBUG="-all,err+sc" "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  bo7_last_sc_out=$(tr -d '\r' < "$out" 2>/dev/null || true)
  rm -f "$out"
  return "$rc"
}

bo7_service_ready() {   # <wine_bin> <service> <win_binpath>
  local wbin=$1 svc=$2 binpath=$3 i=0
  bo7_last_sc_out=""
  if ! bo7_sc_run "$wbin" query "$svc"; then
    bo7_sc_run "$wbin" create "$svc" type= kernel start= demand binPath= "$binpath" || true
  elif printf '%s\n' "$bo7_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  else
    bo7_sc_run "$wbin" config "$svc" binPath= "$binpath" || true
  fi
  if bo7_sc_run "$wbin" start "$svc" && printf '%s\n' "$bo7_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  fi
  while [ "$i" -lt 10 ]; do
    if bo7_sc_run "$wbin" query "$svc" && printf '%s\n' "$bo7_last_sc_out" | grep -q 'RUNNING'; then
      return 0
    fi
    i=$((i + 1))
    [ "$i" -lt 10 ] && sleep 0.25
  done
  return 1
}

bo7_pre_metal_ca_abort() {   # <session_log>
  sil_dx12_pre_metal_ca_abort "$1"
}

bo7_snapshot_fresh_defaults() {   # <prefix> [game_pid]
  local pfx=$1 gpid=${2:-}
  [ -d "$pfx" ] || return 0
  [ ! -e "$pfx/.sil-bo7-native-preset-v5" ] && [ ! -e "$pfx/.sil-bo7-native-preset-v4" ] &&
    [ ! -e "$pfx/.sil-bo7-native-preset-v3" ] &&
    [ ! -e "$pfx/.sil-bo7-initial-v1.json" ] || return 0
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$pfx" "$gpid" <<'PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use Cwd qw(realpath);
  use File::Temp qw(tempfile);
  use JSON::PP ();

  my ($pfx_arg, $gpid_arg) = @ARGV;
  my $prefix = realpath($pfx_arg);
  exit 0 unless defined $prefix && -d $prefix;
  my $gpid = (defined($gpid_arg) && $gpid_arg =~ /\A\d+\z/) ? int($gpid_arg) : 0;
  my $snap_path = "$prefix/.sil-bo7-initial-v1.json";
  exit 0 if -e $snap_path || -l $snap_path;

  my $setting_re = qr/^(?:\xef\xbb\xbf)?[ \t]*(\w+)\@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*([^\r\n]*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/m;

  sub list_sorted {
    my ($dir) = @_;
    opendir(my $dh, $dir) or return ();
    my @entries = sort grep { $_ ne "." && $_ ne ".." } readdir($dh);
    closedir($dh);
    return @entries;
  }

  sub inside_prefix {
    my ($path) = @_;
    my $rp = realpath($path);
    return 0 unless defined $rp;
    return (index($rp, "$prefix/") == 0) ? 1 : 0;
  }

  sub read_raw {
    my ($path) = @_;
    open(my $fh, "<:raw", $path) or return undef;
    local $/;
    my $data = <$fh>;
    close($fh);
    return $data;
  }

  sub collect_kv {
    my (%gfx, %audio);
    my $users_dir = "$prefix/drive_c/users";
    return (\%gfx, \%audio) if -l $users_dir || !-d $users_dir;
    for my $u (list_sorted($users_dir)) {
      my $pdir = "$users_dir/$u/AppData/Local/Activision/Call of Duty/players";
      next if -l "$users_dir/$u" || -l $pdir || !-d $pdir || !inside_prefix($pdir);
      for my $fname (list_sorted($pdir)) {
        my $fpath = "$pdir/$fname";
        next if -l $fpath;
        if (-f $fpath && $fname =~ /\As\.1\.0\.cod25\.txt\d*\z/ && inside_prefix($fpath)) {
          my $raw = read_raw($fpath);
          next unless defined $raw;
          while ($raw =~ /$setting_re/g) {
            my ($name, $slot, $val) = ($1, $2, $3);
            $gfx{"$name\@$slot"} = $val;
            $gfx{$name} = $val unless exists $gfx{$name};
          }
        } elsif (-d $fpath && inside_prefix($fpath)) {
          for my $sname (list_sorted($fpath)) {
            next unless $sname =~ /\Ag\.cod25\.1\.0\.l\.txt\d*\z/;
            my $spath = "$fpath/$sname";
            next if -l $spath || !-f $spath || !inside_prefix($spath);
            my $raw = read_raw($spath);
            next unless defined $raw;
            while ($raw =~ /$setting_re/g) {
              my ($name, $slot, $val) = ($1, $2, $3);
              $audio{"$name\@$slot"} = $val;
              $audio{$name} = $val unless exists $audio{$name};
            }
          }
        }
      }
    }
    return (\%gfx, \%audio);
  }

  my ($gfx, $audio) = ({}, {});
  for (1 .. 30) {
    ($gfx, $audio) = collect_kv();
    last if %$gfx;
    if ($gpid) {
      last unless kill(0, $gpid);
    }
    sleep(1);
  }

  exit 0 if !%$gfx && !%$audio;

  my $payload = JSON::PP->new->utf8(1)->canonical(1)->encode({
    graphics => $gfx,
    audio    => $audio,
  });
  my ($fh, $tmp) = tempfile(".sil-bo7-snap-XXXXXX", DIR => $prefix, UNLINK => 0);
  eval {
    binmode($fh, ":raw");
    chmod(0600, $fh);
    print {$fh} $payload or die "write failed: $!";
    close($fh) or die "close failed: $!";
    rename($tmp, $snap_path) or die "rename failed: $!";
    1;
  } or do {
    close($fh) if defined $fh;
    unlink($tmp) if defined $tmp && -e $tmp;
    exit 0;
  };
PERL
}

bo7_expected_kronos_path() {
  printf '%s/kronos/KronosLauncher.exe\n' "$home"
}

bo7_is_regular_nonempty() {   # <path>
  local p=${1:-}
  [ -n "$p" ] && [ ! -L "$p" ] && [ -f "$p" ] && [ -s "$p" ]
}

# Locate user-supplied KronosLauncher.exe without ever following symlinks.
# Siliconium never bundles KronosLauncher.exe inside the app bundle.
# Search order:
#   1. <game_dir>/KronosLauncher.exe (user-placed directly in game folder, case-insensitive)
#   2. $home/kronos/KronosLauncher.exe (shared Application Support drop-in, case-insensitive)
bo7_find_launcher_exe() {   # [game_dir]
  local gdir=${1:-} found="" shared_dir="$home/kronos"
  if [ -n "$gdir" ] && [ -d "$gdir" ]; then
    found=$(sil_dx12_find_file_ci "$gdir" "KronosLauncher.exe" 2>/dev/null || true)
    if [ -n "$found" ] && bo7_is_regular_nonempty "$found"; then
      printf '%s\n' "$found"
      return 0
    fi
  fi
  if [ -d "$shared_dir" ] && [ ! -L "$shared_dir" ]; then
    found=$(sil_dx12_find_file_ci "$shared_dir" "KronosLauncher.exe" 2>/dev/null || true)
    if [ -n "$found" ] && bo7_is_regular_nonempty "$found"; then
      printf '%s\n' "$found"
      return 0
    fi
  fi
  return 1
}

bo7_kronos_missing_error() {
  printf '%s\n' \
    "KronosLauncher.exe is not installed yet. Download KronosLauncher.exe from the Kronos Discord server and place it inside your Black Ops 7 folder (or in ~/Library/Application Support/Siliconium/kronos/KronosLauncher.exe), then try again. More information is available in the Siliconium Discord: https://discord.gg/4hpEXFqvNR"
}

bo7_gptk4_bin() {
  declare -F sil_ca_gptk4_bin >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_gptk4_bin "${1:-$bo7_gptk4_fw}"
}

bo7_gptk4_ca_bin() {
  declare -F sil_ca_gptk4_ca_bin >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_gptk4_ca_bin "${1:-$bo7_gptk4_ca_fw}"
}

bo7_has_metalfx_dll() {   # <arch_subdir> [gptk4_dir] [sys32_dir]
  declare -F sil_ca_has_metalfx_dll >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  [ -n "${3:-}" ] && sil_ca_has_metalfx_dll "$1" "${2:-$bo7_gptk4_dir}" "$3"
}

bo7_gptk4_detect_version() {
  local bin=$1 ver=""
  [ -f "$bin" ] || return 0
  ver=$(/usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ && !found { sub(/.*PROJECT:/, ""); print; found=1 }')
  printf '%s\n' "$ver"
}

bo7_gptk4_installed_version() {
  declare -F sil_ca_gptk4_version >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  [ -n "$(bo7_gptk4_bin)" ] || return 0
  sil_ca_gptk4_version "$bo7_gptk4_dir"
}

bo7_attach_dmg_ro() {   # <dmg> <mountpoint>
  local dmg=$1 mnt=$2
  # Apple's inner GPTK DMG contains a software license agreement prompt ("Agree Y/N?").
  # Use diskutil image attach on macOS 26+ (with hdiutil fallback for macOS 15), avoiding
  # SIGPIPE under pipefail when feeding 'Y' to the SLA prompt.
  if diskutil image attach --help >/dev/null 2>&1; then
    (set +o pipefail; printf 'Y\nY\nY\n' | diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$mnt" "$dmg" >/dev/null 2>&1) && return 0
  fi
  (set +o pipefail; printf 'Y\nY\nY\n' | PAGER=cat hdiutil attach -readonly -nobrowse -mountpoint "$mnt" "$dmg" >/dev/null 2>&1) && return 0
  return 1
}

bo7_detach_dmg() {   # <mountpoint>
  local mnt=$1
  [ -n "$mnt" ] && [ -d "$mnt" ] || return 0
  diskutil unmount force "$mnt" >/dev/null 2>&1 || hdiutil detach -force "$mnt" >/dev/null 2>&1 || true
}

bo7_import_gptk4() {   # <dmg-or-framework-path>
  local src=${1:-}
  [ -n "$src" ] && [ -e "$src" ] || die "Choose a valid Apple Game Porting Toolkit 4 .dmg or D3DMetal.framework."
  # Script-scoped so Bash 3.2 EXIT traps still see mountpoints after die() unwinds locals.
  mnt_outer="" mnt_inner=""
  local fw_src="" inner_dmg="" bin="" ver="" stage=""
  cleanup_gptk_mounts() {
    if [ -n "${mnt_inner:-}" ]; then bo7_detach_dmg "$mnt_inner"; rmdir "$mnt_inner" 2>/dev/null || true; mnt_inner=""; fi
    if [ -n "${mnt_outer:-}" ]; then bo7_detach_dmg "$mnt_outer"; rmdir "$mnt_outer" 2>/dev/null || true; mnt_outer=""; fi
  }
  trap cleanup_gptk_mounts EXIT

  if [ -d "$src" ]; then
    if [ -n "$(bo7_gptk4_bin "$src")" ]; then
      fw_src="$src"
    else
      fw_src=$(find "$src" -maxdepth 4 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    fi
    [ -n "$fw_src" ] || die "Could not find D3DMetal.framework inside \"$src\"."
  else
    step "Mounting Apple Game Porting Toolkit disk image…"
    mnt_outer=$(mktemp -d "${TMPDIR:-/tmp}/sil-gptk-outer.XXXXXX") || die "Could not create temporary mount folder."
    bo7_attach_dmg_ro "$src" "$mnt_outer" || die "Could not mount \"$(basename "$src")\". Make sure the download completed and is a valid Apple GPTK .dmg."

    fw_src=$(find "$mnt_outer" -maxdepth 4 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    if [ -z "$fw_src" ]; then
      inner_dmg=$(find "$mnt_outer" -maxdepth 2 -name "*.dmg" -type f -print -quit 2>/dev/null || true)
      [ -n "$inner_dmg" ] || die "That .dmg does not contain Apple's Game Porting Toolkit (D3DMetal.framework or Evaluation environment .dmg not found)."
      step "Mounting $(basename "$inner_dmg")…"
      mnt_inner=$(mktemp -d "${TMPDIR:-/tmp}/sil-gptk-inner.XXXXXX") || die "Could not create inner temporary mount folder."
      bo7_attach_dmg_ro "$inner_dmg" "$mnt_inner" || die "Could not mount \"$(basename "$inner_dmg")\"."
      fw_src=$(find "$mnt_inner" -maxdepth 5 -name "D3DMetal.framework" -type d -print -quit 2>/dev/null || true)
    fi
    [ -n "$fw_src" ] || die "D3DMetal.framework was not found inside the disk image."
  fi

  bin=$(bo7_gptk4_bin "$fw_src")
  [ -n "$bin" ] && [ -f "$bin" ] || die "D3DMetal binary is missing inside D3DMetal.framework."
  if ! /usr/bin/lipo -archs "$bin" 2>/dev/null | grep -qE '\b(x86_64|arm64)\b'; then
    die "D3DMetal.framework does not contain an Apple Silicon or x86_64 binary."
  fi
  ver=$(bo7_gptk4_detect_version "$bin")
  case "$ver" in
    D3DMetal-4.*) ;;
    D3DMetal-*)
      die "Detected $ver, but Black Ops 7 requires Apple Game Porting Toolkit 4.0 (D3DMetal 4.x)."
      ;;
    *)
      die "Unrecognized D3DMetal.framework binary (missing D3DMetal version signature)."
      ;;
  esac

  step "Importing Apple $ver into Siliconium…"
  mkdir -p "$bo7_gptk4_dir" || die "Could not create $bo7_gptk4_dir."
  stage="$bo7_gptk4_dir/D3DMetal.framework.tmp.$$"
  rm -rf "$stage"
  /usr/bin/ditto "$fw_src" "$stage" || { rm -rf "$stage"; die "Failed to copy D3DMetal.framework."; }
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  rm -rf "$bo7_gptk4_fw"
  mv -f "$stage" "$bo7_gptk4_fw" || { rm -rf "$stage"; die "Failed to finalize D3DMetal.framework install."; }

  # Also stage Apple's sibling CrossArchitecture.framework, libd3dshared.dylib, and GPTK 4 Wine DLLs
  local fw_parent lib_root shared_src="" ca_src="" wine_src="" stage_ext="" stage_ca="" stage_wine=""
  fw_parent=$(dirname "$fw_src")
  lib_root=$(dirname "$fw_parent")
  [ -d "$fw_parent/CrossArchitecture.framework" ] && ca_src="$fw_parent/CrossArchitecture.framework"
  if [ -z "$ca_src" ] && [ -n "${mnt_inner:-}" ]; then
    ca_src=$(find "$mnt_inner" -maxdepth 5 -name "CrossArchitecture.framework" -type d -print -quit 2>/dev/null || true)
  fi
  if [ -z "$ca_src" ] && [ -n "${mnt_outer:-}" ]; then
    ca_src=$(find "$mnt_outer" -maxdepth 5 -name "CrossArchitecture.framework" -type d -print -quit 2>/dev/null || true)
  fi
  if [ -n "$ca_src" ] && [ -d "$ca_src" ]; then
    stage_ca="$bo7_gptk4_dir/CrossArchitecture.framework.tmp.$$"
    rm -rf "$stage_ca"
    if /usr/bin/ditto "$ca_src" "$stage_ca"; then
      xattr -dr com.apple.quarantine "$stage_ca" 2>/dev/null || true
      rm -rf "$bo7_gptk4_ca_fw"
      mv -f "$stage_ca" "$bo7_gptk4_ca_fw" || rm -rf "$stage_ca"
    else
      rm -rf "$stage_ca"
    fi
  fi
  [ -f "$fw_parent/libd3dshared.dylib" ] && shared_src="$fw_parent/libd3dshared.dylib"
  if [ -z "$shared_src" ] && [ -n "${mnt_inner:-}" ]; then
    shared_src=$(find "$mnt_inner" -maxdepth 5 -name "libd3dshared.dylib" -type f -print -quit 2>/dev/null || true)
  fi
  if [ -z "$shared_src" ] && [ -n "${mnt_outer:-}" ]; then
    shared_src=$(find "$mnt_outer" -maxdepth 5 -name "libd3dshared.dylib" -type f -print -quit 2>/dev/null || true)
  fi
  if [ -n "$shared_src" ] && [ -f "$shared_src" ]; then
    stage_ext="$bo7_gptk4_dir/external.tmp.$$"
    rm -rf "$stage_ext" && mkdir -p "$stage_ext"
    if /usr/bin/ditto "$shared_src" "$stage_ext/libd3dshared.dylib"; then
      ln -sfn "../D3DMetal.framework" "$stage_ext/D3DMetal.framework"
      [ -d "$bo7_gptk4_ca_fw" ] && ln -sfn "../CrossArchitecture.framework" "$stage_ext/CrossArchitecture.framework"
      xattr -dr com.apple.quarantine "$stage_ext" 2>/dev/null || true
      rm -rf "$bo7_gptk4_dir/external"
      mv -f "$stage_ext" "$bo7_gptk4_dir/external" || rm -rf "$stage_ext"
    else
      rm -rf "$stage_ext"
    fi
  fi
  [ -d "$lib_root/wine/x86_64-windows" ] && wine_src="$lib_root/wine"
  if [ -z "$wine_src" ] && [ -n "${mnt_inner:-}" ]; then
    wine_src=$(find "$mnt_inner" -maxdepth 5 -path '*/wine/x86_64-windows' -type d -print -quit 2>/dev/null || true)
    [ -n "$wine_src" ] && wine_src=$(dirname "$wine_src")
  fi
  if [ -z "$wine_src" ] && [ -n "${mnt_outer:-}" ]; then
    wine_src=$(find "$mnt_outer" -maxdepth 5 -path '*/wine/x86_64-windows' -type d -print -quit 2>/dev/null || true)
    [ -n "$wine_src" ] && wine_src=$(dirname "$wine_src")
  fi
  if [ -n "$wine_src" ] && [ -d "$wine_src/x86_64-windows" ]; then
    stage_wine="$bo7_gptk4_dir/wine.tmp.$$"
    rm -rf "$stage_wine"
    if /usr/bin/ditto "$wine_src" "$stage_wine"; then
      xattr -dr com.apple.quarantine "$stage_wine" 2>/dev/null || true
      rm -rf "$bo7_gptk4_dir/wine"
      mv -f "$stage_wine" "$bo7_gptk4_dir/wine" || rm -rf "$stage_wine"
    else
      rm -rf "$stage_wine"
    fi
  fi

  printf '%s\n' "$ver" > "$bo7_gptk4_dir/VERSION"

  cleanup_gptk_mounts
  trap - EXIT
  step "Apple GPTK 4 ready ($ver)"
  bo7_gptk4_warn_if_old "$ver" "$home/logs/bo7-kronos.log" || true
}

bo7_has_gptk4_native() {
  [ -n "$(bo7_gptk4_bin)" ] &&
    [ -f "$bo7_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$bo7_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$kit/payload/bo7/native-wine/x86_64-unix/ntdll.so" ]
}

bo7_has_gptk4_crossarch() {
  declare -F sil_ca_has_gptk4_crossarch >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  sil_ca_has_gptk4_crossarch "$bo7_gptk4_dir" "$bo7_ca_overlay" "$(bo7_macos_version)" 1
}

bo7_resolve_engine() {
  local req="${BO7_ENGINE:-auto}"
  case "$req" in
    auto|crossarch|arm64|'') ;;
    *)
      if [ "${1:-}" != "--quiet" ]; then
        printf '==> Note: Ignoring deprecated BO7_ENGINE=%s (Black Ops 7 is CrossArchitecture-only on macOS 27+).\n' "$req" >&2
      fi
      ;;
  esac
  printf 'crossarch\n'
}

bo7_crossarch_engine_sig() {
  declare -F sil_ca_engine_sig >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/crossarch-engine.sh" ] || . "$kit/tools/crossarch-engine.sh"
  local gptk_ver ca_bin header
  gptk_ver=$(bo7_gptk4_installed_version)
  ca_bin=$(bo7_gptk4_ca_bin)
  header="bo7-ca-v4"$'\n'"${bo7_ca_wine_sha256}"$'\n'"${gptk_ver}"$'\n'
  sil_ca_engine_sig "$header" "$bo7_ca_overlay" "$ca_bin" \
    "$bo7_gptk4_dir/external/libd3dshared.dylib" \
    "$bo7_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" \
    "$bo7_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/d3d12.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/d3d12core.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/nvapi64.dll" \
    "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
}

bo7_ensure_crossarch_engine() {
  local sig_expected sig_cur dl_cache tar_file stage top
  [ -f "$bo7_ca_overlay" ] || die "Missing Siliconium CrossArchitecture Wine overlay."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  declare -F sil_ca_winebus_has_sdl >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  sil_ca_recover_engine "$bo7_crossarch_engine" || true
  sig_expected=$(bo7_crossarch_engine_sig)
  sig_cur=$(cat "$bo7_crossarch_engine/.sil-ca-sig" 2>/dev/null || true)

  if [ "$sig_cur" = "$sig_expected" ] &&
     [ -x "$bo7_crossarch_engine/bin/wineserver" ] &&
     [ -d "$bo7_crossarch_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ -e "$bo7_crossarch_engine/lib/external/CrossArchitecture.framework" ] &&
     [ -e "$bo7_crossarch_engine/lib/external/D3DMetal.framework" ] &&
     [ -f "$bo7_crossarch_engine/lib/wine/aarch64-windows/dxgi.dll" ] &&
     [ -f "$bo7_crossarch_engine/lib/wine/aarch64-windows/d3d12core.dll" ] &&
     { [ ! -f "$bo7_crossarch_engine/lib/wine/aarch64-unix/winebus.so" ] || sil_ca_winebus_has_sdl "$bo7_crossarch_engine"; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$bo7_crossarch_engine" "$home" "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$bo7_ca_wine_sha256" "$bo7_ca_overlay"; }; then
    return 0
  fi

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
  mkdir -p "$dl_cache" "$home/cache"
  stage=$(mktemp -d "$home/cache/bo7-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  trap 'rm -rf "${stage:-}"' RETURN
  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine"
    top=$(sil_ca_stage_shared_engine "$home" "$tar_file" "" "$bo7_ca_wine_url" \
      "${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}" "$bo7_ca_wine_sha256" \
      "$bo7_ca_overlay" "$stage" "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or stage shared ARM64 Wine runtime."
  else
    tar_file=$(sil_ca_ensure_wine_archive "$tar_file" "" "$bo7_ca_wine_url" "$bo7_ca_wine_sha256" "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or verify signed ARM64 Wine runtime."

    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine"
    /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
    top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

    # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules, preserving stock SDL2 winebus.so when needed.
    cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$bo7_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
    sil_ca_restore_sdl_winebus "$top" "$top/lib/wine/aarch64-unix/winebus.so.stock"
  fi

  # Link user-imported Apple GPTK 4 frameworks & ARM64 Wine modules (never bundled in Siliconium)
  sil_ca_link_gptk4_runtime "$top" "$bo7_gptk4_dir" || die "Could not stage Apple GPTK 4 CrossArchitecture modules."
  printf '%s\n' "$sig_expected" > "$top/.sil-ca-sig"
  sil_ca_swap_engine "$bo7_crossarch_engine" "$top" ".sil-ca-sig" "bin/wineserver" || {
    rm -rf "$stage"
    die "Could not finalize CrossArchitecture engine."
  }
  rm -rf "$stage"
  trap - RETURN
}

bo7_sync_own_engine_module() {   # <base_engine> <module_name>
  local base=$1 mod=$2
  local driver="$base/lib/wine/x86_64-unix/$mod"
  local patched="$kit/payload/x86_64-unix/$mod" allow digest staged
  [ -f "$kit/launch.sh" ] && [ -f "$patched" ] && [ -f "$driver" ] &&
    grep -Fxq 'base=own 0.2.3' "$base/siliconium.version" 2>/dev/null || return 0
  cmp -s "$driver" "$patched" && return 0
  allow=$(awk -v m="$mod" '
    $1 == "install_own_engine_module" && $2 == m { in_blk = 1 }
    in_blk {
      for (i = 1; i <= NF; i++) {
        if (length($i) == 64 && $i ~ /^[0-9a-f]+$/) printf "%s ", $i
      }
      if ($0 ~ /\|\|/) exit
    }
  ' "$kit/launch.sh" 2>/dev/null)
  [ -n "$allow" ] || return 0
  digest=$(/usr/bin/shasum -a 256 < "$driver" 2>/dev/null) || return 1
  case " $allow " in
    *" ${digest%% *} "*) ;;
    *) return 0 ;;
  esac
  staged=$(mktemp "$driver.XXXXXX") || return 1
  if ! cp -p "$patched" "$staged" ||
     { ! codesign -v "$staged" 2>/dev/null && ! codesign -fs - "$staged" 2>/dev/null; } ||
     { [ ! -e "$driver.sil-original" ] && ! ln "$driver" "$driver.sil-original"; } ||
     ! mv -f "$staged" "$driver"; then
    rm -f "$staged"
    return 1
  fi
}

bo7_ensure_native_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi
  bo7_sync_own_engine_module "$base" winemac.so || true
  bo7_sync_own_engine_module "$base" ntdll.so || true

  local native_payload="$kit/payload/bo7/native-wine"
  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  sil_native_prepare "$base" "$native_payload" "$bo7_gptk4_dir" "$bo7_native_engine" \
    ".sil-native-sig" "Black Ops 7" || die "Could not prepare the Black Ops 7 engine."
}

bo7_sync_shadercache_dir() {   # <cod25_root> <gfx_backend>
  local cod25_root=$1 gfx_backend=$2
  local bo7_sc="$cod25_root/shadercache"
  local bo7_sc_marker="$bo7_sc/.sil-backend"
  local bo7_sc_cur
  bo7_sc_cur=$(cat "$bo7_sc_marker" 2>/dev/null || true)
  if [ "$bo7_sc_cur" != "$gfx_backend" ]; then
    if [ -d "$bo7_sc" ]; then
      if [ -n "$bo7_sc_cur" ] && [ ! -e "${bo7_sc}.${bo7_sc_cur}" ]; then
        mv "$bo7_sc" "${bo7_sc}.${bo7_sc_cur}" 2>/dev/null || true
      elif [ -z "$bo7_sc_cur" ] && [ ! -e "${bo7_sc}.legacy" ]; then
        mv "$bo7_sc" "${bo7_sc}.legacy" 2>/dev/null || true
      else
        # Never delete BO7's own PSO cache (.psolib / ppsod.dat): set it aside.
        mv "$bo7_sc" "${bo7_sc}.preserved-$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
      fi
    fi
    if [ -d "${bo7_sc}.${gfx_backend}" ] && [ ! -e "$bo7_sc" ]; then
      mv "${bo7_sc}.${gfx_backend}" "$bo7_sc" 2>/dev/null || true
    fi
    mkdir -p "$bo7_sc"
    printf '%s\n' "$gfx_backend" > "$bo7_sc_marker" 2>/dev/null || true
  fi
}

# Keep cod25/shadercache/ppsod.dat synchronized with the active Metal 4
# shaders.cache directory so OS/GPTK/IR-flag updates or cache clears never leave
# a stale ppsod.dat that skips Main Menu shader preloading and causes cold
# mid-match shader compile hitches.
# CRITICAL: NEVER deletes or moves shipped cod25/shadercache/*.psolib files;
# rotates ONLY ppsod.dat -> ppsod.dat.sil-prev.
bo7_sync_shadercache() {   # <cod25_root> [log_file]
  [ "${BO7_SYNC_SHADERCACHE:-${SIL_SYNC_SHADERCACHE:-1}}" != "0" ] || return 0
  local croot=${1:-${cod25_root:-}} log_file=${2:-}
  local sc_dir="" ppsod="" prev_ppsod="" marker="" prev_suffix=""
  local cache_root="" mtl_sc="" d stage_bin="" ver_bin="" stage_sz=0 ver_mt=0 ppsod_mt=0 reason=""
  [ -n "$croot" ] && [ -d "$croot" ] && [ ! -L "$croot" ] || return 0
  [ -n "${DIRHELPER_USER_DIR_SUFFIX:-}" ] || return 0

  sc_dir="$croot/shadercache"
  ppsod="$sc_dir/ppsod.dat"
  prev_ppsod="$sc_dir/ppsod.dat.sil-prev"
  marker="$sc_dir/.sil-metal-cache-suffix"

  [ ! -L "$sc_dir" ] && [ ! -L "$ppsod" ] && [ ! -L "$prev_ppsod" ] && [ ! -L "$marker" ] || return 0
  [ -d "$sc_dir" ] || return 0

  if [ ! -f "$ppsod" ]; then
    if [ -w "$sc_dir" ]; then
      printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    fi
    return 0
  fi

  if [ -n "${SIL_DARWIN_CACHE_DIR:-}" ]; then
    cache_root="$SIL_DARWIN_CACHE_DIR"
  else
    cache_root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  fi
  cache_root=${cache_root%/}
  [[ "$cache_root" = /* ]] && [ ! -L "$cache_root" ] && [ -d "$cache_root" ] || return 0

  if [ -f "$marker" ]; then
    prev_suffix=$(tr -d '\r\n' < "$marker" 2>/dev/null || true)
  fi

  if [ "${D3DM_MTL4:-1}" = "1" ]; then
    mtl_sc="$cache_root/$DIRHELPER_USER_DIR_SUFFIX/d3dm/cod25-cod.exe/shaders.cache"
    if [ -d "$mtl_sc" ] && [ ! -L "$mtl_sc" ]; then
      for d in "$mtl_sc"/MTLGPUFamily* "$mtl_sc"; do
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        if [ -z "$stage_bin" ] && [ -f "$d/stage_cache.bin" ] && [ ! -L "$d/stage_cache.bin" ]; then
          stage_bin="$d/stage_cache.bin"
        fi
        if [ -z "$ver_bin" ] && [ -f "$d/version.bin" ] && [ ! -L "$d/version.bin" ]; then
          ver_bin="$d/version.bin"
        fi
      done
    fi
  fi

  if [ -n "$prev_suffix" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
    reason="Metal cache profile changed"
  elif [ "${D3DM_MTL4:-1}" = "1" ]; then
    if [ -z "$stage_bin" ]; then
      reason="Metal 4 shader cache is empty"
    else
      stage_sz=$(/usr/bin/stat -f '%z' "$stage_bin" 2>/dev/null || echo 0)
      case "$stage_sz" in ''|*[!0-9]*) stage_sz=0 ;; esac
      if [ "$stage_sz" -lt 1048576 ]; then
        reason="Metal 4 shader cache is incomplete"
      elif [ -n "$ver_bin" ]; then
        ver_mt=$(/usr/bin/stat -f '%m' "$ver_bin" 2>/dev/null || echo 0)
        ppsod_mt=$(/usr/bin/stat -f '%m' "$ppsod" 2>/dev/null || echo 0)
        case "$ver_mt" in ''|*[!0-9]*) ver_mt=0 ;; esac
        case "$ppsod_mt" in ''|*[!0-9]*) ppsod_mt=0 ;; esac
        if [ "$ver_mt" -gt "$ppsod_mt" ] && [ "$ppsod_mt" -gt 0 ]; then
          reason="Metal 4 shader cache was recreated after ppsod.dat"
        fi
      fi
    fi
  fi

  if [ -z "$reason" ]; then
    if [ -w "$sc_dir" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
      printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    fi
    return 0
  fi

  [ -w "$sc_dir" ] || return 0
  if [ -e "$prev_ppsod" ] && [ ! -f "$prev_ppsod" ]; then
    return 0
  fi
  if /bin/mv -f "$ppsod" "$prev_ppsod" 2>/dev/null; then
    printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    step "Synced Black Ops 7 shader cache (${reason}) - allow Main Menu shader preloading to reach 100% for smooth match transitions."
    if [ -n "$log_file" ] && [ ! -L "$log_file" ]; then
      printf '%s NOTE: Synced BO7 shadercache (%s -> %s); stashed stale ppsod.dat in ppsod.dat.sil-prev (preserved *.psolib)\n' \
        "$(date +%FT%T)" "$reason" "$DIRHELPER_USER_DIR_SUFFIX" >> "$log_file" 2>/dev/null || true
    fi
  fi
}

# Apply each engine's initial preset once. On a different Mac, update only
# hardware-dependent values that still match the previous Mac's defaults.
bo7_tune_profiles() {
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$@" <<'PERL'
  use strict;
  use warnings;
  use Cwd qw(realpath);
  use File::Basename qw(dirname);
  use File::Temp qw(tempfile);
  use JSON::PP ();

  my ($pfx, $cfg_w_s, $cfg_h_s,
      $mem_gb_s, $gpu_cores_s, $pcores_s, $gpu_tier_s, $chip_gen_s,
      $engine_arg, $arg10, $arg11, $arg12) = @ARGV;

  my ($cfg_w, $cfg_h) = (int($cfg_w_s), int($cfg_h_s));
  my ($mem_gb, $gpu_cores, $pcores, $gpu_tier, $chip_gen) =
    (int($mem_gb_s), int($gpu_cores_s), int($pcores_s), int($gpu_tier_s), int($chip_gen_s));
  my $crossarch = (defined($engine_arg) && $engine_arg eq "crossarch") ? 1 : 0;

  my ($ca_mtl4, $ca_mfx, $ca_dlss_fg);
  if ($crossarch) {
    ($ca_mtl4, $ca_mfx, $ca_dlss_fg) = ($arg10 // "0", $arg11 // "1", $arg12 // "auto");
  } else {
    ($ca_mtl4, $ca_mfx, $ca_dlss_fg) = ("0", defined($arg10) ? $arg10 : "1", "0");
  }
  my $mfx_on = ($ca_mfx ne "0") ? 1 : 0;
  my $native_dlss_fg_avail = ($crossarch && $ca_mtl4 eq "1" && $ca_mfx eq "1") ? 1 : 0;
  my $perf_tune = (defined($ENV{BO7_PERF_TUNE}) && $ENV{BO7_PERF_TUNE} eq "0") ? 0 : 1;

  my $explicit_vram = "";
  if (defined($ENV{BO7_VRAM_SCALE}) && $ENV{BO7_VRAM_SCALE} =~ /\A[ \t]*([0-9]+(?:\.[0-9]+)?)[ \t]*\z/) {
    my $v = $1 + 0;
    if ($v >= 0.25 && $v <= 1.00) {
      $explicit_vram = sprintf("%.6f", $v);
    }
  }
  my $explicit_workers = "";
  if (defined($ENV{BO7_WORKERS}) && $ENV{BO7_WORKERS} =~ /\A[ \t]*([1-9]|1[0-6])[ \t]*\z/) {
    $explicit_workers = "$1";
  }

  my $preset_stamp = "$pfx/.sil-bo7-native-preset-v5";
  my $legacy_v4    = "$pfx/.sil-bo7-native-preset-v4";
  my $legacy_v3    = "$pfx/.sil-bo7-native-preset-v3";
  my $v2_stamp     = "$pfx/.sil-bo7-native-preset-v2";
  my $had_v2       = (!$crossarch && -f $v2_stamp) ? 1 : 0;
  my $had_v4       = (-f $legacy_v4 && !-l $legacy_v4) ? 1 : 0;
  my $had_v3       = (-f $legacy_v3 && !-l $legacy_v3) ? 1 : 0;
  my $v5_lexists   = (-l $preset_stamp || -e $preset_stamp) ? 1 : 0;
  my $first        = (!$v5_lexists && !$had_v4 && !$had_v3) ? 1 : 0;
  my $upgrading_v4 = (!$v5_lexists && $had_v4) ? 1 : 0;
  my $upgrading_v3 = (!$v5_lexists && !$had_v4 && $had_v3) ? 1 : 0;

  my $old;
  my $stamp_src = (-f $preset_stamp && !-l $preset_stamp) ? $preset_stamp
                : ($had_v4 ? $legacy_v4 : ($had_v3 ? $legacy_v3 : undef));
  my $legacy_empty = 0;
  if (defined $stamp_src) {
    # An empty stamp marks a migrated profile. Unknown stamps are also left alone.
    if (open(my $sfh, "<:raw", $stamp_src)) {
      local $/;
      my $stamp_txt = <$sfh>;
      close($sfh);
      $stamp_txt = "" unless defined $stamp_txt;
      $stamp_txt =~ s/\A\s+|\s+\z//g;
      if (($stamp_src eq $legacy_v4 || $stamp_src eq $legacy_v3) && $stamp_txt eq "") {
        $legacy_empty = 1;
      }
      if ($stamp_txt =~ /\Ares=\d+x\d+ mem_gb=(\d+) gpu_cores=(\d+) pcores=(\d+)(?: engine=crossarch)?(?: chip_gen=(\d+) gpu_tier=(\d+))?\z/) {
        $old = [int($1), int($2), int($3), defined($4) ? int($4) : undef, defined($5) ? int($5) : undef];
      }
    }
  }

  sub compute_workers {
    my ($cores) = @_;
    return "10" if $cores >= 16;
    return "8"  if $cores >= 12;
    return "7"  if $cores >= 10;
    return "6"  if $cores >= 8;
    return "4"  if $cores >= 5;
    return "3"  if $cores >= 4;
    return "2";
  }

  sub hardware_defaults {
    my ($memory, $cores, $tier) = @_;
    my ($texture, $scale, $world, $st_lod_skip, $tex_filter);
    if ($memory <= 12) {
      # 8-12 GB unified RAM safety tier: protect low-RAM Macs from swap/OOM cliffs.
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) = ("3", "0.350000", "Low", "1", "aniso 8x");
    } elsif ($memory <= 16) {
      # 16 GB unified RAM tier: keep BO7 GPU working set below the ~10 GB wired/swap cliff.
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) =
        ("2", $crossarch ? "0.400000" : "0.380000", "Low", "0", "aniso 8x");
    } elsif ($memory <= 20) {
      # 18-20 GB unified RAM tier (e.g. M3 Pro 18 GB).
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) =
        ("1", $crossarch ? "0.500000" : "0.450000", "High", "0", "aniso 16x");
    } elsif ($memory <= 28) {
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) = ("1", "0.600000", "High", "0", "aniso 16x");
    } elsif ($memory <= 40) {
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) = ("0", "0.680000", "High", "0", "aniso 16x");
    } elsif ($memory <= 56) {
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) = ("0", "0.750000", "High", "0", "aniso 16x");
    } else {
      ($texture, $scale, $world, $st_lod_skip, $tex_filter) = ("0", "0.800000", "High", "0", "aniso 16x");
    }
    my @keys = qw(TextureQuality VideoMemoryScaleMP WorldStreamingQuality STLodSkip TextureFilter RendererWorkerCount);
    my %values = (
      TextureQuality        => $texture,
      VideoMemoryScaleMP    => $scale,
      WorldStreamingQuality => $world,
      STLodSkip             => $st_lod_skip,
      TextureFilter         => $tex_filter,
      RendererWorkerCount   => compute_workers($cores),
    );
    # Legacy stamps lacking generation/tier: do not guess GPU-tier-bound keys.
    if (!defined $tier) {
      return (\%values, \@keys);
    }
    my ($dlss, $model, $terrain, $shadow, $vol, $ao, $particles);
    if ($tier >= 3) {
      ($dlss, $model, $terrain) = ("Maximum Quality", "High Quality", "High");
      ($shadow, $vol, $ao, $particles) = ("Medium", "QUALITY_MEDIUM", "Low", "medium");
    } elsif ($tier == 2) {
      ($dlss, $model, $terrain) = ("Balanced", "Medium Quality", "Medium");
      ($shadow, $vol, $ao, $particles) = ("Low", "QUALITY_LOW", "Off", "low");
    } else {
      ($dlss, $model, $terrain) = ("Maximum Performance", "Low Quality", $crossarch ? "Very Low" : "Low");
      ($shadow, $vol, $ao, $particles) = ("Very_Low", "QUALITY_LOW", "Off", "very low");
    }
    if ($memory <= 20) {
      $vol = "QUALITY_LOW";
    }
    push @keys, qw(DLSSPerfModeMP ModelQuality TerrainQuality ShadowQuality VolumetricQuality AmbientLightingQuality ParticleQuality);
    $values{DLSSPerfModeMP}         = $dlss;
    $values{ModelQuality}           = $model;
    $values{TerrainQuality}         = $terrain;
    $values{ShadowQuality}          = $shadow;
    $values{VolumetricQuality}      = $vol;
    $values{AmbientLightingQuality} = $ao;
    $values{ParticleQuality}        = $particles;
    if ($crossarch) {
      # Auto-enable Metal 4 Frame Generation only on Tier 2+ Macs with >=24 GB RAM
      # (18-20 GB Macs stay off by default to avoid FG optical-flow VRAM swap cliffs).
      my $fg = ($native_dlss_fg_avail && ($ca_dlss_fg eq "1" || ($ca_dlss_fg eq "auto" && $tier >= 2 && $memory >= 24))) ? 1 : 0;
      push @keys, qw(DLSSFrameGeneration StaticSunshadowClipmapResolution ReflectionProbeHalfResolution PersistentDamageLayer CorpseLimit);
      $values{DLSSFrameGeneration}              = $fg ? "true" : "false";
      $values{StaticSunshadowClipmapResolution} = ($tier < 2) ? "512" : "1024";
      $values{ReflectionProbeHalfResolution}    = ($tier < 2 || $memory <= 20) ? "true" : "false";
      $values{PersistentDamageLayer}            = ($tier < 2) ? "false" : "true";
      $values{CorpseLimit}                      = ($tier < 2) ? "5" : "28";
    }
    return (\%values, \@keys);
  }

  sub v4_hardware_defaults {
    my ($memory, $cores, $tier) = @_;
    my ($texture, $scale, $world);
    if ($memory > 36) {
      ($texture, $scale, $world) = ("0", "0.750000", "High");
    } elsif ($memory > 20) {
      ($texture, $scale, $world) = ("1", "0.600000", "High");
    } elsif ($memory <= 12) {
      ($texture, $scale, $world) = ("2", $crossarch ? "0.450000" : "0.350000", "Low");
    } else {
      ($texture, $scale, $world) = ("2", $crossarch ? "0.480000" : "0.380000", "Low");
    }
    my @keys = qw(TextureQuality VideoMemoryScaleMP WorldStreamingQuality STLodSkip TextureFilter RendererWorkerCount);
    my %values = (
      TextureQuality        => $texture,
      VideoMemoryScaleMP    => $scale,
      WorldStreamingQuality => $world,
      STLodSkip             => "0",
      TextureFilter         => "aniso 16x",
      RendererWorkerCount   => ($cores >= 12) ? "8" : (($cores >= 8) ? "6" : "4"),
    );
    if (!defined $tier) {
      return (\%values, \@keys);
    }
    my ($dlss, $model, $terrain, $shadow, $vol, $ao, $particles);
    if ($tier >= 3) {
      ($dlss, $model, $terrain) = ("Maximum Quality", "High Quality", "High");
      ($shadow, $vol, $ao, $particles) = ("Medium", "QUALITY_MEDIUM", "Low", "medium");
    } elsif ($tier == 2) {
      ($dlss, $model, $terrain) = ("Balanced", "Medium Quality", "Medium");
      ($shadow, $vol, $ao, $particles) = ("Low", "QUALITY_LOW", "Off", "low");
    } else {
      ($dlss, $model, $terrain) = ("Maximum Performance", "Low Quality", $crossarch ? "Very Low" : "Low");
      ($shadow, $vol, $ao, $particles) = ("Very_Low", "QUALITY_LOW", "Off", "very low");
    }
    push @keys, qw(DLSSPerfModeMP ModelQuality TerrainQuality ShadowQuality VolumetricQuality AmbientLightingQuality ParticleQuality);
    $values{DLSSPerfModeMP}         = $dlss;
    $values{ModelQuality}           = $model;
    $values{TerrainQuality}         = $terrain;
    $values{ShadowQuality}          = $shadow;
    $values{VolumetricQuality}      = $vol;
    $values{AmbientLightingQuality} = $ao;
    $values{ParticleQuality}        = $particles;
    if ($crossarch) {
      my $fg = ($native_dlss_fg_avail && ($ca_dlss_fg eq "1" || ($ca_dlss_fg eq "auto" && $tier >= 2))) ? 1 : 0;
      push @keys, qw(DLSSFrameGeneration StaticSunshadowClipmapResolution ReflectionProbeHalfResolution PersistentDamageLayer CorpseLimit);
      $values{DLSSFrameGeneration}              = $fg ? "true" : "false";
      $values{StaticSunshadowClipmapResolution} = ($tier < 2) ? "512" : "1024";
      $values{ReflectionProbeHalfResolution}    = ($tier < 2) ? "true" : "false";
      $values{PersistentDamageLayer}            = ($tier < 2) ? "false" : "true";
      $values{CorpseLimit}                      = ($tier < 2) ? "5" : "28";
    }
    return (\%values, \@keys);
  }

  my ($defaults, $default_keys) = hardware_defaults($mem_gb, $pcores, $gpu_tier);
  my ($previous, $prev_keys) = ({}, []);
  my $write_stamp = ($perf_tune && ($first || $upgrading_v4 || $upgrading_v3)) ? 1 : 0;
  if ($perf_tune && defined $old) {
    my @cur_t = ($mem_gb, $gpu_cores, $pcores, $chip_gen, $gpu_tier);
    # Monitor changes never trigger a graphics reset. Upgrade legacy metadata
    # even on the same machine, so future generation-only changes are detectable.
    my $hw_changed = 0;
    for my $idx (0 .. 4) {
      if (!defined($old->[$idx]) || $old->[$idx] != $cur_t[$idx]) {
        $hw_changed = 1;
        last;
      }
    }
    $write_stamp = 1 if $hw_changed;
    if ($upgrading_v4 || $upgrading_v3) {
      ($previous, $prev_keys) = v4_hardware_defaults($old->[0], $old->[2], $old->[4]);
    } elsif ($hw_changed) {
      ($previous, $prev_keys) = hardware_defaults($old->[0], $old->[2], $old->[4]);
    }
  }

  my @changes;
  for my $k (@$prev_keys) {
    if (exists $defaults->{$k} && $defaults->{$k} ne $previous->{$k}) {
      push @changes, [$k, $defaults->{$k}];
    }
  }
  my %expected_map = %$previous;
  if ($perf_tune && ($upgrading_v4 || $upgrading_v3)) {
    # Non-destructive v4/v3 -> v5 upgrade: lower exact old CrossArch DLSSSharpnessMP default
    # 0.800000 -> 0.000000 while preserving custom user sharpness (e.g. 0.300000) and all other edits.
    if ($crossarch && !exists $expected_map{DLSSSharpnessMP}) {
      $expected_map{DLSSSharpnessMP} = "0.800000";
      push @changes, ["DLSSSharpnessMP", "0.000000"];
    }
    if ($upgrading_v3) {
      # Cumulative v3 -> v5 upgrades (disable GPUUploadHeaps + thermal menu/OOF caps ONLY
      # when still at raw IW9 stock defaults; never alter MaxFpsInGame or custom user values).
      for my $row (
        ["GPUUploadHeaps",   "true",  "false"],
        ["CapFps",           "false", "true"],
        ["MaxFpsInMenu",     "120",   "60"],
        ["MaxFpsOutOfFocus", "30",    "5"],
      ) {
        my ($k, $old_v, $new_v) = @$row;
        if (!exists $expected_map{$k}) {
          $expected_map{$k} = $old_v;
          push @changes, [$k, $new_v];
        }
      }
    }
  }

  my $aa_pref = $mfx_on ? "DLSS" : "SMAA";
  my @preset_kv = (
    ["Resolution",               "${cfg_w}x${cfg_h}"],
    ["WindowWidth",              "$cfg_w"],
    ["WindowHeight",             "$cfg_h"],
    ["ResolutionMultiplier",     "100"],
    ["DisplayMode",              "Fullscreen borderless window"],
    ["PreferredDisplayMode",     "Fullscreen borderless window"],
    ["VSync",                    "disabled"],
    ["AATechniquePreferredMP",   $aa_pref],
    ["DLSSModeMP",               "DLSS"],
    ["DLSSSharpnessMP",          $crossarch ? "0.000000" : "0.700000"],
    ["NvidiaReflex",             $crossarch ? "Enabled + boost" : "Enabled"],
    ["CapFps",                   "true"],
    ["MaxFpsInMenu",             "60"],
    ["MaxFpsOutOfFocus",         "5"],
    ["TextureFilter",            $defaults->{TextureFilter}],
    ["SSRQuality",               "Off"],
    ["ScreenSpaceShadowQuality", "Off"],
    ["WeatherGridVolumesQuality","Off"],
    ["WaterCausticsMode",        "Off"],
    ["DepthOfField\@0",          "false"],
    ["DepthOfField\@1",          "Off"],
    ["BloodLimit",               "true"],
    ["ShowBrass",                "false"],
    ["GPUUploadHeaps",           "false"],
  );
  if ($crossarch) {
    push @preset_kv, (
      ["VSyncInMenu",                       "disabled"],
      ["DLSSFrameGenerationmulti",          "1"],
      ["FSRFrameInterpolation",             "false"],
      ["SustainabilityMenuSceneResolution", "full"],
      ["EnableVelocityBasedBlur",           "false"],
    );
  }

  # Enforce the Metal lighting, crash, pacing and audio guards on every launch
  # (including migrated profiles, BO7_PERF_TUNE=0, and Tier 2/3 Macs: ShaderQuality
  # above Low can produce black operator/character shading under GPTK 4.0b4 Metal 4).
  my @always_kv = (
    ["ShaderQuality",             "Low"],
    ["Tessellation",              "0_Off"],
    ["DxrMode\@0",                "Off"],
    ["DxrMode\@1",                "Off"],
    ["DisableHWChangeDetection",  "true"],
    ["DynamicSceneResolution",    "false"],
    ["VRS",                       "false"],
    ["HDR",                       "Off"],
    ["WindowsSonicEnable",        "false"],
    ["AudioWantedChannelsNumber", "2"],
  );
  if (!$mfx_on) {
    push @always_kv, ["AATechniquePreferredMP", "SMAA"];
  }
  if (!$crossarch) {
    push @always_kv, (
      ["DLSSFrameGeneration",   "false"],
      ["FSRFrameInterpolation", "false"],
      ["VSyncInMenu",           "100%"],
    );
  } elsif (!$native_dlss_fg_avail || $ca_dlss_fg eq "0") {
    push @always_kv, ["DLSSFrameGeneration", "false"];
  } elsif ($ca_dlss_fg eq "1") {
    push @always_kv, (
      ["DLSSFrameGeneration",      "true"],
      ["DLSSFrameGenerationmulti", "1"],
      ["FSRFrameInterpolation",    "false"],
    );
  }
  if ($explicit_vram ne "") {
    push @always_kv, ["VideoMemoryScaleMP", $explicit_vram];
  }
  if ($explicit_workers ne "") {
    push @always_kv, ["RendererWorkerCount", $explicit_workers];
  }

  my $http_stream_mb = ($mem_gb <= 16) ? "1024" : (($mem_gb <= 28) ? "2048" : "4096");
  # Profile audio & HTTP stream preset (applied once on fresh installs so Treyarch Mix / flat_cer
  # doesn't bury 3D Zombies/explosion cues and HTTP texture cache stays bounded).
  my @profile_preset_kv = (
    ["AudioMixPreset",        "headphones"],
    ["ImmerseSpatialAudio",   "false"],
    ["MonoSound",             "false"],
    ["EffectsVolume",         "1.000000"],
    ["VoiceVolume",           "1.000000"],
    ["Volume",                "1.000000"],
    ["HTTPStreamUsageLimit",  "true"],
    ["HTTPStreamLimitMBytes", $http_stream_mb],
  );
  my @profile_upgrade_kv = (
    ["ImmerseSpatialAudio",   "false"],
    ["MonoSound",             "false"],
    ["HTTPStreamUsageLimit",  "true"],
    ["HTTPStreamLimitMBytes", $http_stream_mb],
  );
  my %http_v3_upgrade_expected = (
    HTTPStreamUsageLimit  => "false",
    HTTPStreamLimitMBytes => "0",
  );
  my @http_v3_upgrade_kv = (
    ["HTTPStreamUsageLimit",  "true"],
    ["HTTPStreamLimitMBytes", $http_stream_mb],
  );
  my %http_v4_16g_expected = (
    HTTPStreamLimitMBytes => "2048",
  );
  my @http_v4_16g_kv = (
    ["HTTPStreamLimitMBytes", "1024"],
  );

  # First-boot snapshot preserves Session 1 user edits while upgrading untouched stock defaults.
  my $snap_path = "$pfx/.sil-bo7-initial-v1.json";
  my $snap_data = {};
  if ($perf_tune && $first && -f $snap_path && !-l $snap_path) {
    if (open(my $sfh, "<:raw", $snap_path)) {
      local $/;
      my $raw = <$sfh>;
      close($sfh);
      if (defined $raw) {
        my $decoded = eval { JSON::PP->new->utf8(1)->decode($raw) };
        $snap_data = $decoded if ref($decoded) eq "HASH";
      }
    }
  }

  sub atomic_write {
    my ($path, $data) = @_;
    my @st = stat($path);
    my $mode = @st ? ($st[2] & 07777) : 0600;
    my ($fh, $tmp) = tempfile(".sil-bo7-XXXXXX", DIR => dirname($path), UNLINK => 0);
    my $ok = eval {
      binmode($fh, ":raw");
      chmod($mode, $fh);
      print {$fh} $data or die "write failed: $!";
      close($fh) or die "close failed: $!";
      $fh = undef;
      rename($tmp, $path) or die "rename failed: $!";
      1;
    };
    if (!$ok) {
      my $err = $@;
      close($fh) if defined $fh;
      unlink($tmp) if defined $tmp && -e $tmp;
      die $err;
    }
  }

  sub apply_pairs {
    my ($text, $pairs, $expected) = @_;
    for my $pair (@$pairs) {
      my ($k, $v) = @$pair;
      my $re = (index($k, '@') >= 0)
        ? qr/^((?:\xef\xbb\xbf)?[ \t]*\Q$k\E(?:;[^=\r\n]*)?[ \t]*=[ \t]*)([^\/\r\n]*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/m
        : qr/^((?:\xef\xbb\xbf)?[ \t]*\Q$k\E\@\d+(?:;[^=\r\n]*)?[ \t]*=[ \t]*)([^\/\r\n]*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/m;
      $text =~ s{$re}{
        my ($pre, $cur) = ($1, $2);
        if (defined $expected) {
          my $exp_val = $expected->{$k};
          (defined($exp_val) && $cur eq $exp_val) ? "${pre}${v}" : "${pre}${cur}";
        } else {
          "${pre}${v}";
        }
      }ge;
    }
    return $text;
  }

  my $vram_cap_str;
  if ($perf_tune && $explicit_vram eq "") {
    if ($mem_gb <= 12) {
      $vram_cap_str = "0.350000";
    } elsif ($mem_gb <= 16) {
      $vram_cap_str = $crossarch ? "0.400000" : "0.380000";
    } elsif ($mem_gb <= 20) {
      $vram_cap_str = "0.550000";
    }
  }
  my $vram_cap_val = defined($vram_cap_str) ? ($vram_cap_str + 0) : undef;
  my $vram_re = qr/^((?:\xef\xbb\xbf)?[ \t]*VideoMemoryScaleMP\@\d+(?:;[^=\r\n]*)?[ \t]*=[ \t]*)([0-9]+(?:\.[0-9]+)?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/m;

  sub clamp_low_mem_vram {
    my ($text) = @_;
    return $text unless defined $vram_cap_val;
    $text =~ s{$vram_re}{
      (($2 + 0) > $vram_cap_val + 1e-6) ? "$1$vram_cap_str" : "$1$2"
    }ge;
    return $text;
  }

  sub list_dir_sorted {
    my ($dir) = @_;
    opendir(my $dh, $dir) or return ();
    my @entries = sort grep { $_ ne "." && $_ ne ".." } readdir($dh);
    closedir($dh);
    return @entries;
  }

  my $pfx_real = realpath($pfx);
  my (@cfg_files, @profile_files);
  my $users_dir = "$pfx/drive_c/users";
  if (defined($pfx_real) && !-l $users_dir && -d $users_dir) {
    for my $u (list_dir_sorted($users_dir)) {
      my $pdir = "$users_dir/$u/AppData/Local/Activision/Call of Duty/players";
      next if -l "$users_dir/$u" || -l $pdir || !-d $pdir;
      my $rp = realpath($pdir);
      next unless defined($rp) && index($rp, "$pfx_real/") == 0;
      for my $fname (list_dir_sorted($pdir)) {
        my $fpath = "$pdir/$fname";
        next if -l $fpath;
        if (-f $fpath && $fname =~ /\As\.1\.0\.cod25\.txt\d*\z/) {
          push @cfg_files, $fpath;
        } elsif (-d $fpath) {
          for my $sname (list_dir_sorted($fpath)) {
            next unless $sname =~ /\Ag\.cod25\.1\.0\.l\.txt\d*\z/;
            my $spath = "$fpath/$sname";
            next if -l $spath || !-f $spath;
            push @profile_files, $spath;
          }
        }
      }
    }
  }

  my $touched_any = 0;
  my $snap_gfx = (ref($snap_data->{graphics}) eq "HASH" && %{$snap_data->{graphics}}) ? $snap_data->{graphics} : undef;
  for my $path (@cfg_files) {
    open(my $rfh, "<:raw", $path) or next;
    local $/;
    my $orig = <$rfh>;
    close($rfh);
    next unless defined $orig;
    my $txt = $orig;
    if ($perf_tune) {
      if ($first) {
        my @first_pairs = (@preset_kv, map { [$_, $defaults->{$_}] } @$default_keys);
        $txt = defined($snap_gfx)
          ? apply_pairs($txt, \@first_pairs, $snap_gfx)
          : apply_pairs($txt, \@first_pairs);
      } elsif (@changes) {
        $txt = apply_pairs($txt, \@changes, \%expected_map);
      }
    }
    $txt = apply_pairs($txt, \@always_kv);
    if ($crossarch && $native_dlss_fg_avail && $ca_dlss_fg ne "0" &&
        $txt =~ /^(?:\xef\xbb\xbf)?[ \t]*DLSSFrameGeneration\@0(?:;[^=\r\n]*)?[ \t]*=[ \t]*true(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/mi) {
      $txt = apply_pairs($txt, [["DLSSFrameGenerationmulti", "1"]]);
    }
    $txt = clamp_low_mem_vram($txt);
    if ($txt ne $orig) {
      atomic_write($path, $txt);
    }
    $touched_any = 1;
  }

  if ($perf_tune && ($first || $upgrading_v4 || $upgrading_v3)) {
    my $snap_audio = (ref($snap_data->{audio}) eq "HASH" && %{$snap_data->{audio}}) ? $snap_data->{audio} : undef;
    for my $path (@profile_files) {
      open(my $rfh, "<:raw", $path) or next;
      local $/;
      my $orig = <$rfh>;
      close($rfh);
      next unless defined $orig;
      my $txt = $orig;
      if ($first) {
        my $p_kv = $had_v2 ? \@profile_upgrade_kv : \@profile_preset_kv;
        $txt = defined($snap_audio)
          ? apply_pairs($txt, $p_kv, $snap_audio)
          : apply_pairs($txt, $p_kv);
      } else {
        if ($upgrading_v3) {
          $txt = apply_pairs($txt, \@http_v3_upgrade_kv, \%http_v3_upgrade_expected);
        }
        if ($mem_gb <= 16) {
          $txt = apply_pairs($txt, \@http_v4_16g_kv, \%http_v4_16g_expected);
        }
      }
      if ($txt ne $orig) {
        atomic_write($path, $txt);
      }
    }
  }

  if ($perf_tune && $write_stamp && $touched_any && !-l $preset_stamp) {
    if (($upgrading_v4 || $upgrading_v3) && $legacy_empty) {
      atomic_write($preset_stamp, "");
    } else {
      my $engine = $crossarch ? " engine=crossarch" : "";
      atomic_write(
        $preset_stamp,
        "res=${cfg_w}x${cfg_h} mem_gb=${mem_gb} gpu_cores=${gpu_cores} pcores=${pcores}" .
        "${engine} chip_gen=${chip_gen} gpu_tier=${gpu_tier}\n"
      );
    }
    if (-f $snap_path && !-l $snap_path) {
      unlink($snap_path);
    }
    for my $old_stamp ($legacy_v4, $legacy_v3) {
      if (-f $old_stamp && !-l $old_stamp) {
        unlink($old_stamp);
      }
    }
  }
PERL
}

bo7_launch_native() {   # <bo7_dir> <cod25_root>
  local bo7_dir=$1 cod25_root=$2
  bo7_ensure_native_engine || die "Could not prepare Native Rosetta 2 + GPTK 4 engine."
  mkdir -p "$bo7_native_prefix" "$bo7_native_cache" "$bo7_logs"
  bo7_gptk4_warn_if_old "$(bo7_gptk4_installed_version)" "$home/logs/bo7-kronos.log" || true

  # Never leak Bridgeplay DYLD_INSERT_LIBRARIES or base engine CX_ROOT into BO7 native
  unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN CX_ROOT

  export WINEPREFIX="$bo7_native_prefix"
  export WINELOADER="$bo7_native_engine/lib/wine/x86_64-unix/wine"
  export WINESERVER="$bo7_native_engine/bin/wineserver"
  export WINEDLLPATH="$bo7_native_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export ROSETTA_ADVERTISE_AVX=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$bo7_native_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$bo7_native_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;xinput9_1_0=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"
  sil_ca_setup_controller_env
  [ "${SDL_STICKS:-1}" != 0 ] && export SIL_BATCH_SDL_STICKS=1

  # 1. Initialize isolated Native Rosetta 2 Wine 11.0 prefix (first launch only)
  if [ ! -f "$bo7_native_prefix/system.reg" ] || [ ! -d "$bo7_native_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Native Rosetta 2 prefix for Black Ops 7 (one-time setup)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/bo7-native-wineboot.log" 2>&1 ||
      die "Failed to initialize Black Ops 7 native Wine prefix (see logs/bo7-native-wineboot.log)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks BO7 configs
  local udir
  for udir in "$bo7_native_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty/players"
    fi
  done

  # 2. Install ci.dll + bcrypt.dll (SymCrypt NIST P-224/ECC curves) + GPTK 4 Windows DLLs into system32
  local sys32="$bo7_native_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll; do
    mod_src="$kit/payload/bo7/native-wine/x86_64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    cmp -s "$mod_src" "$sys32/$mod_name" 2>/dev/null || cp -f "$mod_src" "$sys32/$mod_name"
  done
  local dll bn
  for dll in "$bo7_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    cmp -s "$dll" "$sys32/$bn" 2>/dev/null || cp -f "$dll" "$sys32/$bn"
  done
  if [ -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    cmp -s "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" 2>/dev/null ||
      cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
    cmp -s "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" 2>/dev/null ||
      cp -f "$bo7_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"
  fi
  printf 'Echo is OFF\n' > "$bo7_native_prefix/drive_c/bo7-poke.on"

  # 3. Configure Wine Mac Driver (no RetinaMode / no CaptureDisplays / no gamma hijack),
  #    DllOverrides, Kronos GameDir, and 30 s TDR delay (cached by SHA-256).
  local win_cod25="Z:${cod25_root//\//\\}"
  local win_cod25_reg="${win_cod25//\\/\\\\}"
  local reg_file="$bo7_native_prefix/drive_c/bo7-native-setup.reg"
  cat > "$reg_file" <<REG
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"

[HKEY_CURRENT_USER\Software\Kronos\Launcher]
"GameDir"="$win_cod25_reg"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local native_reg_stamp="$bo7_native_prefix/.sil-bo7-native-reg-sig"
  local native_reg_prev
  native_reg_prev=$(cat "$native_reg_stamp" 2>/dev/null || true)
  sil_native_registry "$reg_file" "$native_reg_stamp" "bo7-native-wineboot.log"
  if [ "$(cat "$native_reg_stamp" 2>/dev/null || true)" != "$native_reg_prev" ]; then
    "$WINESERVER" -k 2>/dev/null || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # 4. Hardware detection (Apple Silicon gen + GPU cores + RAM + P-cores) + display policy
  #    (NEVER 1280x720; ALWAYS auto-restore exact original display/HiDPI mode on exit!)
  local mem_gb ram_gb gpu_cores pcores cpu_brand chip_gen gpu_weight gpu_score gpu_tier hw_detected
  sil_dx12_detect_hw 0

  # Script-scoped so Bash 3.2 EXIT traps still see cleanup state after die() unwinds locals.
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" always
  local cur_w=1920 cur_h=1080 cur_hz=60
  sil_dx12_display_current "$dm_bin"

  local eff_display_mode="${STEAM_BO7_DISPLAY_MODE:-${BO7_DISPLAY_MODE:-${DISPLAY_MODE:-1}}}"
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${BO7_RES:-}" ]; then
    target_res="$BO7_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    # Keep user's exact logical resolution at 1x (never downscale to 720p; cap >1080p logical
    # displays to 1920x1080 on Tier 1 Macs and 2560x1440 on Tier 2/3 Macs: M3/M4/M5 Pro, Max, Ultra).
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -ge 2 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # 5. Apply the shared hardware preset and per-engine stability guards.
  local nat_pre_mfx="${BO7_METALFX:-1}"
  if [ "$nat_pre_mfx" != "0" ] && ! bo7_has_metalfx_dll "x86_64-windows" "$bo7_gptk4_dir" "$sys32"; then
    nat_pre_mfx="0"
  fi
  bo7_tune_profiles "$bo7_native_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" native "$nat_pre_mfx" 2>/dev/null || true

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI auto-restore on exit (normal quit, Cmd+Q, Stop, or crash).
  local randgrid_sys=""
  if [ -f "$bo7_dir/Randgrid.sys" ]; then
    randgrid_sys="$bo7_dir/Randgrid.sys"
  elif [ -f "$cod25_root/Randgrid.sys" ]; then
    randgrid_sys="$cod25_root/Randgrid.sys"
  fi

  local use_launcher=0
  if [ "${BO7_USE_LAUNCHER:-1}" = 1 ] || [ ! -f "$cod25_root/cod25-cod.exe" ] || [ ! -f "$cod25_root/XINPUT9_1_0.dll" ] || [ -z "$randgrid_sys" ]; then
    use_launcher=1
  fi

  find_cod25_pid() {
    ps -axo pid=,command= 2>/dev/null | awk '
      {
        low = tolower($0)
        if (low ~ /cod25-cod\.exe/ && low !~ /cmd\.exe|start\.exe|codcrashhandler|kronoslauncher|awk/) {
          print $1
          exit
        }
      }'
  }

  # Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  dm_pid="" dm_switched=0 dm_watch_pid="" party_pid="" _bo7_nat_cleaned=0 _bo7_nat_ws_started=0
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  cleanup_native_display() {
    [ "${_bo7_nat_cleaned:-0}" = 1 ] && return 0
    _bo7_nat_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    if [ -n "${party_pid:-}" ]; then
      kill -TERM "$party_pid" 2>/dev/null || true
      wait "$party_pid" 2>/dev/null || true
      party_pid=""
    fi
    if [ -n "${dm_watch_pid:-}" ] && kill -0 "$dm_watch_pid" 2>/dev/null; then
      kill -TERM "$dm_watch_pid" 2>/dev/null || true
      wait "$dm_watch_pid" 2>/dev/null || true
    fi
    if declare -F sil_dx12_display_restore >/dev/null 2>&1; then
      sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "$home" "$kit" "${dm_pid:-}" 1
    elif [ -x "${gpctl:-}" ]; then
      "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    fi
    if [ "${_bo7_nat_ws_started:-0}" = 1 ]; then
      if [ -n "${WINELOADER:-}" ] && [ -x "${WINELOADER:-}" ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n" \
          "$WINELOADER" sc stop lumen_randgrid_sat </dev/null >/dev/null 2>&1 || true
        sleep 0.2
      fi
      [ -n "${WINESERVER:-}" ] && "$WINESERVER" -k 2>/dev/null || true
    fi
  }
  trap cleanup_native_display EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ "$use_launcher" = 0 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    local _tw _th
    read -r _tw _th <<< "$target_res"
    sil_dx12_display_hold "$dm_bin" "$_tw" "$_th" "$home/logs/displaymode.log" "" $$ 1x
  elif [ "$use_launcher" = 1 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    # Keep desktop crisp HiDPI while Kronos Launcher UI is open, then switch to 1x target_res
    # once cod25-cod.exe appears and hold a SINGLE displaymode instance across any transient
    # bootstrapper/child cod25-cod.exe PIDs until ALL cod25-cod.exe processes have exited.
    (
      _dm_child=""
      _dm_sentinel=""
      _dm_stop_children() {
        [ -n "${_dm_sentinel:-}" ] && kill -TERM "$_dm_sentinel" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && kill -TERM "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && wait "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_sentinel:-}" ] && wait "$_dm_sentinel" 2>/dev/null || true
        exit 0
      }
      trap _dm_stop_children TERM INT
      while true; do
        _cod_pid=$(find_cod25_pid)
        if [ -n "$_cod_pid" ]; then
          # Sentinel stays alive while any cod25-cod.exe is running (5 consecutive empty polls = 1.5s grace
          # so bootstrapper -> game handoffs never trigger a premature restore/re-switch).
          (
            _gone=0
            while [ "$_gone" -lt 5 ]; do
              if [ -n "$(find_cod25_pid)" ]; then
                _gone=0
              else
                _gone=$((_gone + 1))
              fi
              sleep 0.3
            done
          ) &
          _dm_sentinel=$!
          env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res "$_dm_sentinel" >> "$home/logs/displaymode.log" 2>&1 &
          _dm_child=$!
          wait "$_dm_sentinel" 2>/dev/null || true
          _dm_sentinel=""
          wait "$_dm_child" 2>/dev/null || true
          _dm_child=""
          env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
        fi
        sleep 0.25
      done
    ) &
    dm_watch_pid=$!
  fi

  # 7. Start persistent wineserver & Randgrid kernel driver service (clean env, BEFORE FrameGen)
  # Wine parses a separate number as a positional argument, leaving -p unlimited.
  _bo7_nat_ws_started=1
  "$WINESERVER" -p60 2>/dev/null || true
  if [ -n "$randgrid_sys" ]; then
    local win_randgrid="Z:${randgrid_sys//\//\\}"
    if ! "$WINELOADER" sc query lumen_randgrid_sat >/dev/null 2>&1; then
      "$WINELOADER" sc create lumen_randgrid_sat type= kernel start= demand binPath= "$win_randgrid" >/dev/null 2>&1 || true
    else
      "$WINELOADER" sc config lumen_randgrid_sat binPath= "$win_randgrid" >/dev/null 2>&1 || true
    fi
    if ! "$WINELOADER" sc query lumen_randgrid_sat 2>/dev/null | grep -q "RUNNING"; then
      "$WINELOADER" sc start lumen_randgrid_sat >/dev/null 2>&1 || true
      sleep 1
    fi
  fi

  # 8. Export Apple GPTK 4 (Metal 4 on macOS 27+, Metal 3 on macOS 15-26 + MetalFX Temporal)
  #    + D3DMetal IR safety defaults + persistent per-config Metal shader cache.
  local mtl4_default="0"
  [ "$(bo7_macos_major)" -ge 27 ] && mtl4_default="1"
  local nat_mfx="${BO7_METALFX:-1}"
  if [ "$nat_mfx" != "0" ] && ! bo7_has_metalfx_dll "x86_64-windows" "$bo7_gptk4_dir" "$sys32"; then
    step "Warning: nvngx-on-metalfx.dll is missing from Apple GPTK 4 / system32; disabling MetalFX (D3DM_ENABLE_METALFX=0). Re-import GPTK 4.0b4+ to restore MetalFX."
    printf '%s Warning: nvngx-on-metalfx.dll missing from GPTK 4 (x86_64) / system32; degrading D3DM_ENABLE_METALFX=0\n' \
      "$(date +%FT%T)" >> "$home/logs/bo7-kronos.log"
    nat_mfx="0"
  fi
  local nan_default="0"
  [ "$chip_gen" -ge 2 ] && nan_default="1"
  # Default D3DM_EXE_OVERRIDE=gotg.exe on Rosetta so Rosetta users also get
  # IRCompilerFlushFragmentColorNanToZero=1 (water/bloom NaN protection; Rosetta
  # does not load arm64 libdx12-metal4-opt-arm64.dylib). Opt out via
  # BO7_D3DM_EXE_OVERRIDE=KronosBO7-native-poc or BO7_IR_FLUSH_FRAG_NAN=0.
  local ros_ov_default="gotg.exe"
  [ "${BO7_IR_FLUSH_FRAG_NAN:-1}" = "0" ] && ros_ov_default="KronosBO7-native-poc"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$bo7_gptk4_dir/external/libd3dshared.dylib"
  export D3DM_EXE_OVERRIDE="${BO7_D3DM_EXE_OVERRIDE:-$ros_ov_default}"
  export D3DM_MTL4="${BO7_D3DM_MTL4:-$mtl4_default}"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="$nat_mfx"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  export D3DM_BOUNDS_CHECK="${BO7_D3DM_BOUNDS_CHECK:-1}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${BO7_D3DM_SAMPLE_NAN_TO_ZERO:-$nan_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${BO7_D3DM_FLUSH_POS_INF_TO_NAN:-$nan_default}"
  export D3DM_POSITION_INVARIANCE="${BO7_D3DM_POSITION_INVARIANCE:-0}"
  local bo7_rgb32="${BO7_D3DM_RGB32_TYPED_BUFFERS:-${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}}"
  case "$bo7_rgb32" in
    0|1) export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$bo7_rgb32" ;;
    *)   unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS ;;
  esac
  if [ "${BO7_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$BO7_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${BO7_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$BO7_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${BO7_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$BO7_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local nat_cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$D3DM_SAMPLE_NAN_TO_ZERO" != "0" ]; then
    nat_cache_tag="${nat_cache_tag}.snan1"
  fi
  if [ "$D3DM_FLUSH_POS_INF_TO_NAN" != "0" ]; then
    nat_cache_tag="${nat_cache_tag}.fnan1"
  fi
  if [ "$D3DM_POSITION_INVARIANCE" != "0" ]; then
    nat_cache_tag="${nat_cache_tag}.pi1"
  fi
  if [ "$D3DM_EXE_OVERRIDE" != "KronosBO7-native-poc" ]; then
    local nat_ov_tag="" nat_ov_hash=""
    nat_ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    nat_ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    nat_cache_tag="${nat_cache_tag}.ov${nat_ov_tag:-custom}_${nat_ov_hash}"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && nat_cache_tag="${nat_cache_tag}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && nat_cache_tag="${nat_cache_tag}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && nat_cache_tag="${nat_cache_tag}.hoist1"
  if [ -n "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" ]; then
    nat_cache_tag="${nat_cache_tag}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}"
  fi
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) nat_cache_tag="${nat_cache_tag}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) nat_cache_tag="${nat_cache_tag}.ldb${D3DM_LOD_BIAS}" ;; esac
  local bo7_os_build=""
  if [ "${BO7_OS_BUILD+x}" = x ]; then
    bo7_os_build="$BO7_OS_BUILD"
  else
    bo7_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  bo7_os_build=$(printf '%s' "$bo7_os_build" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  if [ -n "$bo7_os_build" ]; then
    nat_cache_tag="${nat_cache_tag}.os${bo7_os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${BO7_CACHE_SUFFIX:-io.siliconium.bo7.rosetta.${nat_cache_tag}}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${BO7_HUD:-0}}"
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  # Default Bridgeplay 2x FrameGen OFF on Tier 1 Macs (M1/M2 base/Pro where sub-30 FPS
  # adds +50 ms latency & fast-motion skips); ON on Tier 2/3 Macs (M3/M4/M5 Pro, Max, Ultra).
  local fg_default="0"
  [ "$gpu_tier" -ge 2 ] && fg_default="2"
  local fg_mode="${BO7_FRAMEGEN:-$fg_default}"
  local fg_dylib="$kit/payload/bo7/libbo7-framegen-x86_64.dylib"
  local audio_dylib="$kit/payload/bo7/libbo7-rosetta-audio-x86_64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib"
  local audio_insert=""
  if [ "${BO7_ROSETTA_AUDIO_FIX:-1}" != "0" ] && [ -f "$audio_dylib" ]; then
    audio_insert="$audio_dylib"
  fi
  local fg_label="OFF"
  if [ "$fg_mode" != "0" ] && [ "$fg_mode" != "off" ] && [ -f "$fg_dylib" ]; then
    unset D3DM_MAX_FPS SIL_REFLEX_EXE
    export DYLD_INSERT_LIBRARIES="${fg_dylib}${audio_insert:+:$audio_insert}"
    export NOTPROTON_FRAMEGEN="$fg_mode"
    export NOTPROTON_FRAMEGEN_EXE="cod25-cod.exe"
    export NOTPROTON_FRAMEGEN_ENGINE="${BO7_FG_ENGINE:-own}"
    local fg_default_quality="performance"
    [ "$gpu_tier" -ge 2 ] && fg_default_quality="balanced"
    export NOTPROTON_FRAMEGEN_QUALITY="${BO7_FG_QUALITY:-$fg_default_quality}"
    export NOTPROTON_FRAMEGEN_UI="${BO7_FG_UI:-1}"
    export NOTPROTON_FRAMEGEN_FALLBACK="${BO7_FG_FALLBACK:-1}"
    fg_label="${fg_mode}x/${NOTPROTON_FRAMEGEN_ENGINE}/${NOTPROTON_FRAMEGEN_QUALITY}"
  else
    local bo7_dyld="$audio_insert"
    if [ "${BO7_REFLEX_SLEEP:-1}" != "0" ] && [ "${SIL_REFLEX_SLEEP:-1}" != "0" ] && [ -f "$reflex_dylib" ]; then
      bo7_dyld="${bo7_dyld:+${bo7_dyld}:}$reflex_dylib"
      export SIL_REFLEX_EXE="cod25-cod.exe"
    else
      unset SIL_REFLEX_EXE
    fi
    if [ -n "$bo7_dyld" ]; then
      export DYLD_INSERT_LIBRARIES="$bo7_dyld"
    else
      unset DYLD_INSERT_LIBRARIES
    fi
    unset NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    sil_dx12_apply_maxfps "${STEAM_BO7_MAXFPS:-${BO7_MAX_FPS:-${MAXFPS:-}}}"
  fi

  local session_log="$bo7_logs/$(date +%Y%m%dT%H%M%S)-native-$$.log"
  local bo7_log="$home/logs/bo7-kronos.log"
  local gptk4_ver ctrl_summary=""
  gptk4_ver=$(bo7_gptk4_installed_version)
  if declare -F sil_ca_controller_log_summary >/dev/null 2>&1; then
    ctrl_summary=$(sil_ca_controller_log_summary "${bo7_native_engine:-}")
  fi
  printf '%s\n' "--- $(date) Black Ops 7 [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Bridgeplay FG=${fg_label}] dir=$bo7_dir cod25=$cod25_root res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p metalfx=${D3DM_ENABLE_METALFX}${ctrl_summary:+ ${ctrl_summary}} launcher=${use_launcher}" >> "$bo7_log"
  printf 'session log: %s\n' "$session_log" >> "$bo7_log"
  case "${BO7_ENGINE:-auto}" in
    auto|crossarch|arm64|'') ;;
    *) printf '%s NOTE: Ignoring deprecated BO7_ENGINE=%s (Black Ops 7 is CrossArchitecture-only on macOS 27+).\n' "$(date +%FT%T)" "$BO7_ENGINE" >> "$bo7_log" ;;
  esac

  local rc=0
  if [ "$use_launcher" = 1 ]; then
    step "Opening Kronos Launcher (Native Rosetta 2 + GPTK 4 + Bridgeplay ${fg_label})…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$bo7_dir" || exit 1
    # Observe only normal Kronos Play. The helper is optional, read-only and
    # outside the updater's game tree. Never pass the game overlays to it.
    local monitor="$kit/payload/bo7/party-check"
    if [ "${BO7_PARTY_LOG:-1}" = 1 ] && [ ! -e "$home/bo7-party.off" ] && [ -x "$monitor" ]; then
      env -u DYLD_INSERT_LIBRARIES -u SIL_REFLEX_EXE -u NOTPROTON_FRAMEGEN -u DIRHELPER_USER_DIR_SUFFIX "$monitor" \
        -game "$cod25_root" -parent "$$" -wine-log "$session_log" \
        -out "$bo7_logs/party" -gptk "$gptk4_ver" </dev/null >>"$bo7_log" 2>&1 &
      party_pid=$!
    fi
    # Keep DIRHELPER_USER_DIR_SUFFIX intact on KronosLauncher.exe: it spawns cod25-cod.exe
    # via CreateProcessW, so cod25-cod.exe inherits the isolated Metal shader cache suffix
    # (and D3DMetal scopes shaders.cache under d3dm/<exe>/ separately from the launcher).
    "$WINELOADER" "Z:${bo7_dir//\//\\}\\${bo7_launcher_exe_name:-KronosLauncher.exe}" > "$session_log" 2>&1 || rc=$?
    # If Kronos Launcher exits while cod25-cod.exe is still launching or running, keep
    # Randgrid, wineserver, and the displaymode watcher alive until the game finishes.
    local _wait_i=0 _live_cod=""
    while true; do
      _live_cod=$(ps -axo pid=,command= 2>/dev/null | awk '
        {
          low = tolower($0)
          if (low ~ /cod25-cod\.exe/ && low !~ /codcrashhandler|kronoslauncher|awk/) {
            print $1
            exit
          }
        }')
      if [ -n "$_live_cod" ]; then
        _wait_i=1
        sleep 1
      elif [ "$_wait_i" = 0 ]; then
        _wait_i=1
        sleep 0.5
      else
        break
      fi
    done
  else
    step "Launching Black Ops 7 (Native Rosetta 2 + GPTK 4 + Bridgeplay ${fg_mode}x)…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$cod25_root" || exit 1
    "$WINELOADER" "Z:${cod25_root//\//\\}\\cod25-cod.exe" hdeyguxs3zaumvlgvybm2vyc > "$session_log" 2>&1 || rc=$?
  fi

  # 9. Restore HiDPI display & Game Mode BEFORE stopping Randgrid & persistent wineserver
  cleanup_native_display
  trap - EXIT INT TERM

  # Exit codes 0, 137 (Command-Q SIGKILL), and 143 (Siliconium Stop SIGTERM) are clean exits
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Black Ops 7 exited unexpectedly (code $rc). See logs/bo7-kronos/$(basename "$session_log")."
  fi
  return 0
}

bo7_launch_crossarch() {   # <bo7_dir> <cod25_root>
  local bo7_dir=$1 cod25_root=$2
  bo7_ensure_crossarch_engine || die "Could not prepare Native ARM64 CrossArchitecture + GPTK 4 engine."
  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  mkdir -p "$bo7_crossarch_prefix" "$bo7_crossarch_cache" "$bo7_logs"
  bo7_gptk4_warn_if_old "$(bo7_gptk4_installed_version)" "$home/logs/bo7-kronos.log" || true

  # Never leak Rosetta FrameGen, Rosetta audio shim, or base engine CX_ROOT into ARM64 CrossArch
  unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX

  # Script-scoped so Bash 3.2 EXIT traps still see wine_bin after die() or signals unwind locals.
  wine_bin="$bo7_crossarch_engine/bin/wine"
  export PATH="$bo7_crossarch_engine/bin:$PATH"
  export WINEPREFIX="$bo7_crossarch_prefix"
  export WINESERVER="$bo7_crossarch_engine/bin/wineserver"
  export WINEDLLPATH="$bo7_crossarch_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$bo7_crossarch_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;xinput9_1_0=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"
  sil_ca_setup_controller_env

  # 1. Initialize isolated Native ARM64 CrossArchitecture prefix (first launch only).
  #    Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
  #    doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
  #    PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local prefix_fresh=0
  if [ ! -f "$bo7_crossarch_prefix/system.reg" ] || [ ! -d "$bo7_crossarch_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for Black Ops 7 (one-time setup)"
    bo7_stop_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null > "$home/logs/bo7-crossarch-wineboot.log" 2>&1 || {
      bo7_stop_wineserver "$WINESERVER"
      die "Failed to initialize Black Ops 7 CrossArchitecture Wine prefix (see logs/bo7-crossarch-wineboot.log)."
    }
    "$WINESERVER" -w < /dev/null >> "$home/logs/bo7-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks BO7 configs, and seamlessly migrate
  # any existing BO7 players/ settings from prefix-bo7-native on first CrossArch launch.
  local udir ubase src_players dst_players
  for udir in "$bo7_crossarch_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    ubase="${udir##*/}"
    case "$ubase" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty/players"
    fi
    src_players="$bo7_native_prefix/drive_c/users/$ubase/AppData/Local/Activision/Call of Duty/players"
    dst_players="$udir/AppData/Local/Activision/Call of Duty/players"
    if [ -d "$src_players" ] && [ ! -f "$dst_players/s.1.0.cod25.txt0" ]; then
      mkdir -p "$dst_players"
      /usr/bin/ditto "$src_players" "$dst_players" 2>/dev/null || true
      # Preserve migrated user graphics settings verbatim (mark preset as already applied)
      [ -f "$dst_players/s.1.0.cod25.txt0" ] && touch "$bo7_crossarch_prefix/.sil-bo7-native-preset-v3" 2>/dev/null || true
    fi
  done

  # 2. Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs
  #    synchronized atomically in system32 (symlink-safe).
  local sys32="$bo7_crossarch_prefix/drive_c/windows/system32"
  local syswow64="$bo7_crossarch_prefix/drive_c/windows/syswow64"
  [ ! -L "$bo7_crossarch_prefix/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe Black Ops 7 Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$bo7_crossarch_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (bo7_sync_module "$mod_src" "$sys32/$mod_name") ||
      die "Could not synchronize $mod_name in Black Ops 7's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$bo7_crossarch_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (bo7_sync_module "$mod_src" "$sys32/drivers/$mod_name") ||
      die "Could not synchronize drivers/$mod_name in Black Ops 7's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ ! -L "$syswow64" ] && [ -f "$bo7_crossarch_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    (bo7_sync_module "$bo7_crossarch_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll") ||
      die "Could not synchronize 32-bit bcrypt.dll in Black Ops 7's ARM64 prefix."
  fi
  local dll bn
  for dll in "$bo7_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    (bo7_sync_module "$dll" "$sys32/$bn") ||
      die "Could not synchronize $bn in Black Ops 7's ARM64 prefix."
  done
  if [ -f "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      (bo7_sync_module "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn") ||
        die "Could not synchronize $bn in Black Ops 7's ARM64 prefix."
    done
  fi
  printf 'Echo is OFF\n' > "$bo7_crossarch_prefix/drive_c/bo7-poke.on"

  # 3. Configure CrossArchitecture translator registration (Wow64\amd64 -> libcrossarchitecture.dll),
  #    Windows 10 22H2 build, Wine Mac Driver, DllOverrides, Kronos GameDir, and 30 s TDR delay (cached by SHA-256).
  local win_cod25="Z:${cod25_root//\//\\}"
  local win_cod25_reg="${win_cod25//\\/\\\\}"
  local reg_file="$bo7_crossarch_prefix/drive_c/bo7-crossarch-setup.reg"
  cat > "$reg_file" <<REG
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\Software\Microsoft\Wow64\amd64]
@="libcrossarchitecture.dll"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"

[HKEY_CURRENT_USER\Software\Kronos\Launcher]
"GameDir"="$win_cod25_reg"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local ca_reg_sig ca_reg_stamp="$bo7_crossarch_prefix/.sil-bo7-ca-reg-sig" ca_reg_rc
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$bo7_crossarch_prefix"; then
    step "Repairing Black Ops 7 Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$bo7_crossarch_prefix" "$wine_bin" "$WINESERVER" "$home/logs/bo7-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair Black Ops 7 Wine controller services (see logs/bo7-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$bo7_crossarch_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    bo7_stop_wineserver "$WINESERVER"
    bo7_start_crossarch_wineserver
    WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/bo7-crossarch-wineboot.log" 2>&1 || {
      ca_reg_rc=$?
      rm -f "$reg_file"
      bo7_stop_wineserver "$WINESERVER"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/bo7-crossarch-wineboot.log."
    }
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    bo7_stop_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  # 4. Hardware detection (Apple Silicon gen + GPU cores + RAM + P-cores) + display policy
  local mem_gb ram_gb gpu_cores pcores cpu_brand chip_gen gpu_weight gpu_score gpu_tier hw_detected
  sil_dx12_detect_hw 0

  # Script-scoped so Bash 3.2 EXIT traps still see cleanup state after die() unwinds locals.
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" always
  local cur_w=1920 cur_h=1080 cur_hz=60
  sil_dx12_display_current "$dm_bin"

  local eff_display_mode="${STEAM_BO7_DISPLAY_MODE:-${BO7_DISPLAY_MODE:-${DISPLAY_MODE:-1}}}"
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${BO7_RES:-}" ]; then
    target_res="$BO7_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -ge 2 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # 5. Apply the shared hardware preset and per-engine stability guards.
  local ca_mtl4="${BO7_D3DM_MTL4:-1}" ca_mfx="${BO7_METALFX:-1}" ca_dlss_fg="${BO7_DLSS_FG:-auto}"
  if [ "$ca_mfx" != "0" ] && ! bo7_has_metalfx_dll "aarch64-windows" "$bo7_gptk4_dir" "$sys32"; then
    step "Warning: nvngx-on-metalfx.dll is missing from Apple GPTK 4 / system32; disabling MetalFX (D3DM_ENABLE_METALFX=0). Re-import GPTK 4.0b4+ to restore MetalFX."
    printf '%s Warning: nvngx-on-metalfx.dll missing from GPTK 4 (aarch64) / system32; degrading D3DM_ENABLE_METALFX=0\n' \
      "$(date +%FT%T)" >> "$home/logs/bo7-kronos.log"
    ca_mfx="0"
  fi
  bo7_tune_profiles "$bo7_crossarch_prefix" "$cfg_w" "$cfg_h" "$mem_gb" "$gpu_cores" "$pcores" "$gpu_tier" "$chip_gen" crossarch \
    "$ca_mtl4" "$ca_mfx" "$ca_dlss_fg" 2>/dev/null || true

  # 6. Display mode hold + HiDPI & Game Mode guaranteed restore on exit
  local randgrid_sys=""
  if [ -f "$bo7_dir/Randgrid.sys" ]; then
    randgrid_sys="$bo7_dir/Randgrid.sys"
  elif [ -f "$cod25_root/Randgrid.sys" ]; then
    randgrid_sys="$cod25_root/Randgrid.sys"
  fi

  local use_launcher=0
  if [ "${BO7_USE_LAUNCHER:-1}" = 1 ] || [ ! -f "$cod25_root/cod25-cod.exe" ] || [ ! -f "$cod25_root/XINPUT9_1_0.dll" ] || [ -z "$randgrid_sys" ]; then
    use_launcher=1
  fi

  find_cod25_pid() {
    ps -axo pid=,command= 2>/dev/null | awk '
      {
        low = tolower($0)
        if (low ~ /cod25-cod\.exe/ && low !~ /cmd\.exe|start\.exe|codcrashhandler|kronoslauncher|awk/) {
          print $1
          exit
        }
      }'
  }

  # Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  dm_pid="" dm_switched=0 dm_watch_pid="" party_pid="" _bo7_ca_cleaned=0 _bo7_ca_ws_started=0
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  cleanup_ca_display() {
    [ "${_bo7_ca_cleaned:-0}" = 1 ] && return 0
    _bo7_ca_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES SIL_REFLEX_EXE NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    if [ -n "${party_pid:-}" ]; then
      kill -TERM "$party_pid" 2>/dev/null || true
      wait "$party_pid" 2>/dev/null || true
      party_pid=""
    fi
    if [ -n "${dm_watch_pid:-}" ] && kill -0 "$dm_watch_pid" 2>/dev/null; then
      kill -TERM "$dm_watch_pid" 2>/dev/null || true
      wait "$dm_watch_pid" 2>/dev/null || true
    fi
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "$home" "$kit" "${dm_pid:-}" 1
    if [ "${_bo7_ca_ws_started:-0}" = 1 ]; then
      if [ -n "${wine_bin:-}" ] && [ -x "${wine_bin:-}" ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$wine_bin" sc stop lumen_randgrid_sat </dev/null >/dev/null 2>&1 || true
        sleep 0.2
      fi
      [ -n "${WINESERVER:-}" ] && bo7_stop_wineserver "$WINESERVER"
    fi
  }
  trap cleanup_ca_display EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ "$use_launcher" = 0 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    local _tw _th
    read -r _tw _th <<< "$target_res"
    sil_dx12_display_hold "$dm_bin" "$_tw" "$_th" "$home/logs/displaymode.log" "" $$ 1x
  elif [ "$use_launcher" = 1 ] && [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    (
      _dm_child=""
      _dm_sentinel=""
      _dm_stop_children() {
        [ -n "${_dm_sentinel:-}" ] && kill -TERM "$_dm_sentinel" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && kill -TERM "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_child:-}" ] && wait "$_dm_child" 2>/dev/null || true
        [ -n "${_dm_sentinel:-}" ] && wait "$_dm_sentinel" 2>/dev/null || true
        exit 0
      }
      trap _dm_stop_children TERM INT
      while true; do
        _cod_pid=$(find_cod25_pid)
        if [ -n "$_cod_pid" ]; then
          (
            _live_pid="$_cod_pid"
            _gone=0
            while [ "$_gone" -lt 5 ]; do
              if [ -n "$_live_pid" ] && kill -0 "$_live_pid" 2>/dev/null; then
                _gone=0
                sleep 1
              else
                _live_pid=$(find_cod25_pid)
                if [ -n "$_live_pid" ]; then
                  _gone=0
                  sleep 1
                else
                  _gone=$((_gone + 1))
                  sleep 0.3
                fi
              fi
            done
          ) &
          _dm_sentinel=$!
          env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res "$_dm_sentinel" >> "$home/logs/displaymode.log" 2>&1 &
          _dm_child=$!
          wait "$_dm_sentinel" 2>/dev/null || true
          _dm_sentinel=""
          wait "$_dm_child" 2>/dev/null || true
          _dm_child=""
          env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
        fi
        sleep 0.5
      done
    ) &
    dm_watch_pid=$!
  fi

  # 7. Start persistent ARM64 wineserver with the msync mach_vm_map recovery shim
  #    & Randgrid kernel driver service (hosted via winedevice-ec.exe)
  bo7_stop_wineserver "$WINESERVER"
  _bo7_ca_ws_started=1
  bo7_start_crossarch_wineserver
  if [ -n "$randgrid_sys" ]; then
    local win_randgrid="Z:${randgrid_sys//\//\\}"
    if ! bo7_service_ready "$wine_bin" lumen_randgrid_sat "$win_randgrid"; then
      printf '%s WARNING: Black Ops 7 Randgrid service lumen_randgrid_sat did not confirm RUNNING before launch.\n' \
        "$(date +%FT%T)" >> "$home/logs/bo7-kronos.log" 2>/dev/null || true
    fi
  fi

  # 8. Export Apple GPTK 4 (Metal 4 + MetalFX Temporal) + D3DMetal IR safety defaults
  #    + persistent per-config Metal shader cache + macOS Game Mode.
  #    - D3DM_BOUNDS_CHECK=1 (CS-only SIL_BC_STAGE_MASK=0x100) avoids OOB Compute GPU
  #      corruption/faults while avoiding Graphics stage bounds-check overhead.
  #    - Universal M1-M5+ HDR/water/fire NaN safety triad:
  #      * D3DM_FORCE_RTZ_TEXWRITE=1 (HW RTZ on Apple7/8 M1-M2, SW F16 clamp on
  #        Apple9/10 M3-M5+; stops FP16/R11G11B10F +Inf -> NaN bloom/water/fire
  #        explosions; override via BO7_D3DM_FORCE_RTZ_TEXWRITE=0|1|off or
  #        D3DM_FORCE_RTZ_TEXWRITE=0|1 with .rtz0/.rtz1 cache isolation).
  #      * D3DM_SAMPLE_NAN_TO_ZERO=1 + D3DM_FLUSH_POS_INF_TO_NAN=1 on ALL M1-M5+,
  #        preserving Apple's mandatory full-stage sample-NaN zeroing on M1-M4
  #        and M5+ HW guard (SIL_SAMPLE_NAN_STAGE_MASK unset by default; opt-in
  #        override via BO7_SAMPLE_NAN_STAGE_MASK / SIL_SAMPLE_NAN_STAGE_MASK
  #        with .snm<hex> cache isolation).
  #      * D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1 (prevents 1/3-stride typed-buffer
  #        corruption; override via BO7_D3DM_RGB32_TYPED_BUFFERS=0|1 with
  #        .rgb0/.rgb1 cache isolation).
  #    - Keep the three experimental LLVM/AIR overrides unset by default (opt-in via BO7_*=1)
  #      because AGX3 hoisting/reassociation can miscompile lighting shaders on newer GPUs.
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$bo7_crossarch_engine/lib/external/libd3dshared.dylib"
  export D3DM_EXE_OVERRIDE="${BO7_D3DM_EXE_OVERRIDE:-KronosBO7-native-poc}"
  export D3DM_MTL4="$ca_mtl4"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="$ca_mfx"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  export D3DM_BOUNDS_CHECK="${BO7_D3DM_BOUNDS_CHECK:-1}"
  local nan_default="1"
  case "${BO7_D3DM_SAMPLE_NAN_TO_ZERO:-}" in
    0|1) export D3DM_SAMPLE_NAN_TO_ZERO="$BO7_D3DM_SAMPLE_NAN_TO_ZERO" ;;
    *)   export D3DM_SAMPLE_NAN_TO_ZERO="$nan_default" ;;
  esac
  case "${BO7_D3DM_FLUSH_POS_INF_TO_NAN:-}" in
    0|1) export D3DM_FLUSH_POS_INF_TO_NAN="$BO7_D3DM_FLUSH_POS_INF_TO_NAN" ;;
    *)   export D3DM_FLUSH_POS_INF_TO_NAN="$nan_default" ;;
  esac
  export D3DM_POSITION_INVARIANCE="${BO7_D3DM_POSITION_INVARIANCE:-0}"
  local bo7_rgb32="${BO7_D3DM_RGB32_TYPED_BUFFERS:-${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-1}}"
  case "$bo7_rgb32" in
    0|1) export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$bo7_rgb32" ;;
    *)   export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="1" ;;
  esac
  local bo7_rtz="${BO7_D3DM_FORCE_RTZ_TEXWRITE:-${D3DM_FORCE_RTZ_TEXWRITE:-1}}"
  case "$bo7_rtz" in
    0|1) export D3DM_FORCE_RTZ_TEXWRITE="$bo7_rtz" ;;
    off|OFF|unset|UNSET) unset D3DM_FORCE_RTZ_TEXWRITE ;;
    *)   export D3DM_FORCE_RTZ_TEXWRITE="1" ;;
  esac
  # Keep Apple IR defaults (MIN_LOD_CLAMP=1, UNALIGNED_TYPED=1, REDUCE_SINCOS=1) unset by
  # default to avoid unclamped mip-0 water/SSR/caustics sampling and typed-buffer/trig corruption;
  # opt-in overrides remain supported via BO7_*/D3DM_*/SIL_IR_* with .mlc/.uat/.rsc isolation.
  local bo7_mlc="${BO7_D3DM_MIN_LOD_CLAMP:-${D3DM_MIN_LOD_CLAMP:-}}"
  case "$bo7_mlc" in
    0|1) export D3DM_MIN_LOD_CLAMP="$bo7_mlc" ;;
    *)   unset D3DM_MIN_LOD_CLAMP ;;
  esac
  local m4_opt_dylib="${kit:+${kit}/payload/dx12/libdx12-metal4-opt-arm64.dylib}"
  local eff_m4_opt=0 eff_stage_bc=0 eff_sbm_tag="" eff_snm_tag="" eff_rm="" eff_vram_cap=""
  if [ "${BO7_METAL4_OPT:-1}" != "0" ] && [ "${SIL_METAL4_OPT:-1}" != "0" ] &&
     [ -n "$m4_opt_dylib" ] && [ -f "$m4_opt_dylib" ]; then
    eff_m4_opt=1
    local bo7_uat="${BO7_IR_UNALIGNED_TYPED:-${SIL_IR_UNALIGNED_TYPED:-}}"
    case "$bo7_uat" in
      0|1) export SIL_IR_UNALIGNED_TYPED="$bo7_uat" ;;
      *)   unset SIL_IR_UNALIGNED_TYPED ;;
    esac
    local bo7_rsc="${BO7_IR_REDUCE_SINCOS:-${SIL_IR_REDUCE_SINCOS:-}}"
    case "$bo7_rsc" in
      0|1) export SIL_IR_REDUCE_SINCOS="$bo7_rsc" ;;
      *)   unset SIL_IR_REDUCE_SINCOS ;;
    esac
    # Enable IRCompilerFlushFragmentColorNanToZero(ir_compiler, true) directly via
    # libdx12-metal4-opt-arm64.dylib while keeping D3DM_EXE_OVERRIDE=KronosBO7-native-poc
    # (UnknownApp) so D3DMDevice::EnableWriteBufferImmediate=1 stays intact.
    local bo7_ffn="${BO7_IR_FLUSH_FRAG_NAN:-${SIL_IR_FLUSH_FRAG_NAN:-1}}"
    case "$bo7_ffn" in
      0|1) export SIL_IR_FLUSH_FRAG_NAN="$bo7_ffn" ;;
      off|OFF|default|DEFAULT) unset SIL_IR_FLUSH_FRAG_NAN ;;
      *)   export SIL_IR_FLUSH_FRAG_NAN="1" ;;
    esac
    declare -F sil_dx12_norm_mask >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    if [ "$D3DM_BOUNDS_CHECK" = "1" ] && [ "${BO7_STAGE_BC:-${SIL_STAGE_BC:-1}}" != "0" ]; then
      eff_stage_bc=1
      export SIL_BC_STAGE_MASK="${BO7_BC_STAGE_MASK:-${SIL_BC_STAGE_MASK:-0x100}}"
      if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
      else
        eff_sbm_tag=$(printf '%s' "${SIL_BC_STAGE_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z,+| ' 'a-z____' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9_' | /usr/bin/cut -c1-16)
      fi
      [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
    else
      unset SIL_BC_STAGE_MASK
    fi
    local raw_snm="${BO7_SAMPLE_NAN_STAGE_MASK:-${SIL_SAMPLE_NAN_STAGE_MASK:-}}"
    case "$raw_snm" in
      ""|off|OFF|unset|UNSET|auto|AUTO|disabled|DISABLED)
        unset SIL_SAMPLE_NAN_STAGE_MASK
        ;;
      *)
        export SIL_SAMPLE_NAN_STAGE_MASK="$raw_snm"
        if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
          eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
        else
          eff_snm_tag=$(printf '%s' "${SIL_SAMPLE_NAN_STAGE_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z,+| ' 'a-z____' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9_' | /usr/bin/cut -c1-16)
        fi
        ;;
    esac
    if [ "$D3DM_ENABLE_METALFX" = "1" ]; then
      local raw_rm="${BO7_MTLFX_REACTIVE_MODE:-${SIL_MTLFX_REACTIVE_MODE:-0}}"
      case "$raw_rm" in
        0|1)
          eff_rm="$raw_rm"
          export SIL_MTLFX_REACTIVE_MODE="$eff_rm"
          ;;
        auto|AUTO)
          eff_rm="0"
          export SIL_MTLFX_REACTIVE_MODE="0"
          ;;
        *)
          unset SIL_MTLFX_REACTIVE_MODE
          ;;
      esac
    else
      unset SIL_MTLFX_REACTIVE_MODE
    fi
    # Dynamic DXGI/NVAPI VRAM budget cap on <=20 GB unified-memory Macs
    # (prevents D3DMetal's 11.84 GiB+11.84 GiB reporting from triggering swap cliffs;
    # left completely unset/unarmed on >=24 GB Macs or when overridden to 0).
    local raw_vram_mb=""
    if [ -n "${BO7_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$BO7_VRAM_BUDGET_MB"
    elif [ -n "${SIL_VRAM_BUDGET_MB:-}" ]; then
      raw_vram_mb="$SIL_VRAM_BUDGET_MB"
    elif [ "${mem_gb:-16}" -le 12 ]; then
      raw_vram_mb="3584"
    elif [ "${mem_gb:-16}" -le 16 ]; then
      raw_vram_mb="6144"
    elif [ "${mem_gb:-16}" -le 20 ]; then
      raw_vram_mb="8192"
    fi
    case "$raw_vram_mb" in
      ''|0|off|OFF|*[!0-9]*)
        unset SIL_VRAM_BUDGET_MB
        ;;
      *)
        if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
          eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$eff_vram_cap"
        else
          unset SIL_VRAM_BUDGET_MB
        fi
        ;;
    esac
  else
    unset SIL_BC_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB SIL_IR_UNALIGNED_TYPED SIL_IR_REDUCE_SINCOS SIL_IR_FLUSH_FRAG_NAN
  fi
  local eff_cap_fix=0 eff_eft_w3d=0
  if [ -n "$m4_opt_dylib" ] && [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="${BO7_CAP_FIX:-${SIL_CAP_FIX:-1}}"
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) eff_cap_fix=0 ;;
      *)                           eff_cap_fix=1 ;;
    esac
    declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    local bo7_ir_root="${bo7_crossarch_engine:-}"
    if { [ -z "$bo7_ir_root" ] || [ ! -e "$bo7_ir_root/lib/external/D3DMetal.framework" ]; } &&
       [ -n "${bo7_gptk4_dir:-}" ] && [ -e "${bo7_gptk4_dir}/D3DMetal.framework" ]; then
      bo7_ir_root="$bo7_gptk4_dir"
    fi
    if declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 &&
       sil_dx12_ir_converter_uuid_matches "$bo7_ir_root"; then
      local raw_eft_w3d="${BO7_EFT_W3D_FIX:-${SIL_EFT_W3D_FIX:-1}}"
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) eff_eft_w3d=0 ;;
        *)                           eff_eft_w3d=1 ;;
      esac
    fi
  fi
  export SIL_CAP_FIX="$eff_cap_fix"
  export SIL_EFT_W3D_FIX="$eff_eft_w3d"
  if [ "${BO7_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$BO7_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${BO7_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$BO7_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${BO7_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$BO7_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local ca_cache_tag="mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}"
  if [ "$eff_stage_bc" = "1" ]; then
    ca_cache_tag="${ca_cache_tag}.sbm${eff_sbm_tag}"
  fi
  if [ "$D3DM_SAMPLE_NAN_TO_ZERO" != "0" ]; then
    ca_cache_tag="${ca_cache_tag}.snan1"
  fi
  if [ "$D3DM_FLUSH_POS_INF_TO_NAN" != "0" ]; then
    ca_cache_tag="${ca_cache_tag}.fnan1"
  fi
  if [ -n "$eff_snm_tag" ]; then
    ca_cache_tag="${ca_cache_tag}.snm${eff_snm_tag}"
  fi
  if [ "$D3DM_POSITION_INVARIANCE" != "0" ]; then
    ca_cache_tag="${ca_cache_tag}.pi1"
  fi
  if [ "$D3DM_EXE_OVERRIDE" != "KronosBO7-native-poc" ]; then
    local ca_ov_tag="" ca_ov_hash=""
    ca_ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ca_ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    ca_cache_tag="${ca_cache_tag}.ov${ca_ov_tag:-custom}_${ca_ov_hash}"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && ca_cache_tag="${ca_cache_tag}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && ca_cache_tag="${ca_cache_tag}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && ca_cache_tag="${ca_cache_tag}.hoist1"
  if [ -n "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" ]; then
    ca_cache_tag="${ca_cache_tag}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}"
  fi
  case "${D3DM_FORCE_RTZ_TEXWRITE:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.rtz${D3DM_FORCE_RTZ_TEXWRITE}" ;; esac
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "$eff_m4_opt" = "1" ]; then
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    case "${SIL_IR_FLUSH_FRAG_NAN:-}" in 0|1) ca_cache_tag="${ca_cache_tag}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;; esac
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      else
        eff_coh_tag=$(printf '%s' "${SIL_IR_COHERENT_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
      fi
      [ -n "$eff_coh_tag" ] && ca_cache_tag="${ca_cache_tag}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_cm_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      else
        eff_cm_tag=$(printf '%s' "${SIL_IR_COMPAT_CLEAR_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
      fi
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        ca_cache_tag="${ca_cache_tag}.cm${eff_cm_tag}"
        if [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
          local eff_cms_tag=""
          if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
            eff_cms_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
          else
            eff_cms_tag=$(printf '%s' "${SIL_IR_COMPAT_STAGE_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
          fi
          case "$eff_cms_tag" in
            ""|all|1fe|1ff|01fe|01ff) ;;
            *) ca_cache_tag="${ca_cache_tag}.cms${eff_cms_tag}" ;;
          esac
        fi
      fi
    fi
  fi
  if [ "$eff_eft_w3d" = "1" ]; then
    ca_cache_tag="${ca_cache_tag}.eft1"
  fi
  local bo7_os_build=""
  if [ "${BO7_OS_BUILD+x}" = x ]; then
    bo7_os_build="$BO7_OS_BUILD"
  else
    bo7_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  bo7_os_build=$(printf '%s' "$bo7_os_build" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  if [ -n "$bo7_os_build" ]; then
    ca_cache_tag="${ca_cache_tag}.os${bo7_os_build}"
  fi
  export DIRHELPER_USER_DIR_SUFFIX="${BO7_CACHE_SUFFIX:-io.siliconium.bo7.crossarch.${ca_cache_tag}}"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${BO7_HUD:-0}}"
  # Triple-buffering (3) on >=16 GB Macs ensures Metal 4 Frame Generation never
  # stalls on CAMetalLayer.nextDrawable when Direct Scanout is active; keep 2
  # drawables only on <=12 GB Macs when Frame Generation is not active.
  if [ "${mem_gb:-16}" -ge 16 ] || { [ "$ca_dlss_fg" = "1" ] && [ "$D3DM_MTL4" = "1" ] && [ "$D3DM_ENABLE_METALFX" = "1" ]; }; then
    export WINE_METAL_MAX_DRAWABLES="${BO7_MAX_DRAWABLES:-3}"
  else
    export WINE_METAL_MAX_DRAWABLES="${BO7_MAX_DRAWABLES:-2}"
  fi
  [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true

  # Bind BO7's bundled x86_64 MSVC CRT DLLs for KronosLauncher/cod25-cod under ARM64EC CrossArch
  local crt_ov="${win_cod25}\\vcruntime140,${win_cod25}\\vcruntime140_1,${win_cod25}\\msvcp140,${win_cod25}\\concrt140=n,b"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};${crt_ov}"

  # CrossArch uses Apple's native Metal 4 MTL4FXFrameInterpolator (BO7_DLSS_FG)
  # instead of the Rosetta Bridgeplay optical-flow overlay (BO7_FRAMEGEN), avoiding
  # framebufferOnly=NO copy overhead and double frame generation. Keep Bridgeplay
  # opt-in only via BO7_CROSSARCH_BRIDGEPLAY for explicit testing.
  local fg_mode="${BO7_CROSSARCH_BRIDGEPLAY:-0}"
  local fg_dylib="$kit/payload/bo7/libbo7-framegen-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local bo7_ca_dyld="" use_ds=0 use_sc=0 use_m4opt=0
  local eff_sc_cap="${BO7_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local fg_label="OFF"
  if [ "$fg_mode" != "0" ] && [ "$fg_mode" != "off" ] && [ -f "$fg_dylib" ]; then
    unset D3DM_MAX_FPS SIL_REFLEX_EXE
    bo7_ca_dyld="$fg_dylib"
    export NOTPROTON_FRAMEGEN="$fg_mode"
    export NOTPROTON_FRAMEGEN_EXE="cod25-cod.exe"
    export NOTPROTON_FRAMEGEN_ENGINE="${BO7_FG_ENGINE:-own}"
    local fg_default_quality="performance"
    [ "$gpu_tier" -ge 2 ] && fg_default_quality="balanced"
    export NOTPROTON_FRAMEGEN_QUALITY="${BO7_FG_QUALITY:-$fg_default_quality}"
    export NOTPROTON_FRAMEGEN_UI="${BO7_FG_UI:-1}"
    export NOTPROTON_FRAMEGEN_FALLBACK="${BO7_FG_FALLBACK:-1}"
    fg_label="${fg_mode}x/${NOTPROTON_FRAMEGEN_ENGINE}/${NOTPROTON_FRAMEGEN_QUALITY}"
  else
    if [ "${BO7_REFLEX_SLEEP:-1}" != "0" ] && [ "${SIL_REFLEX_SLEEP:-1}" != "0" ] && [ -f "$reflex_dylib" ]; then
      bo7_ca_dyld="$reflex_dylib"
      export SIL_REFLEX_EXE="cod25-cod.exe"
    else
      unset SIL_REFLEX_EXE
    fi
    if [ "${BO7_DIRECT_SCANOUT:-1}" != "0" ] && [ "${SIL_DIRECT_SCANOUT:-1}" != "0" ] && [ -f "$ds_dylib" ]; then
      use_ds=1
      bo7_ca_dyld="${bo7_ca_dyld:+${bo7_ca_dyld}:}$ds_dylib"
    fi
    unset NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    sil_dx12_apply_maxfps "${STEAM_BO7_MAXFPS:-${BO7_MAX_FPS:-${MAXFPS:-}}}"
  fi
  if [ "$eff_sc_cap" != "0" ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != "0" ] && [ -f "$sc_dylib" ]; then
    use_sc=1
    bo7_ca_dyld="${bo7_ca_dyld:+${bo7_ca_dyld}:}$sc_dylib"
  fi
  if { [ "$eff_m4_opt" = "1" ] || [ "$eff_cap_fix" = "1" ] || [ "$eff_eft_w3d" = "1" ]; } && [ -f "$m4_opt_dylib" ]; then
    use_m4opt=1
    bo7_ca_dyld="${bo7_ca_dyld:+${bo7_ca_dyld}:}$m4_opt_dylib"
  fi
  unset DYLD_INSERT_LIBRARIES

  local session_log="$bo7_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local bo7_log="$home/logs/bo7-kronos.log"
  local gptk4_ver ctrl_summary=""
  gptk4_ver=$(bo7_gptk4_installed_version)
  if declare -F sil_ca_controller_log_summary >/dev/null 2>&1; then
    ctrl_summary=$(sil_ca_controller_log_summary "${bo7_crossarch_engine:-}")
  fi
  local mtl_ver=3
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  printf '%s\n' "--- $(date) Black Ops 7 [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver} + DLSS_FG=${ca_dlss_fg} + Bridgeplay=${fg_label}] dir=$bo7_dir cod25=$cod25_root res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sbm=${SIL_BC_STAGE_MASK:-off} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} snm=${SIL_SAMPLE_NAN_STAGE_MASK:-off} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-1} rtz=${D3DM_FORCE_RTZ_TEXWRITE:-def} mlc=${D3DM_MIN_LOD_CLAMP:-def} ir=${SIL_IR_UNALIGNED_TYPED:-def},${SIL_IR_REDUCE_SINCOS:-def} ffn=${SIL_IR_FLUSH_FRAG_NAN:-def} ov=${D3DM_EXE_OVERRIDE} llvm=${AIR_DISCARD_FRAGMENT_NORETURN:-0},${METALFE_EARLY_REASSOCIATE:-0},${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-0} drawables=${WINE_METAL_MAX_DRAWABLES} ds=${use_ds} sc=${use_sc} m4opt=${use_m4opt} cap=${eff_cap_fix:-0} eft=${eff_eft_w3d:-0} rm=${eff_rm:-off} vram_cap=${eff_vram_cap:-off}${ctrl_summary:+ ${ctrl_summary}} cache=${DIRHELPER_USER_DIR_SUFFIX} launcher=${use_launcher}" >> "$bo7_log"
  printf 'session log: %s\n' "$session_log" >> "$bo7_log"
  case "${BO7_ENGINE:-auto}" in
    auto|crossarch|arm64|'') ;;
    *) printf '%s NOTE: Ignoring deprecated BO7_ENGINE=%s (Black Ops 7 is CrossArchitecture-only on macOS 27+).\n' "$(date +%FT%T)" "$BO7_ENGINE" >> "$bo7_log" ;;
  esac

  bo7_sync_shadercache "$cod25_root" "$bo7_log"
  bo7_snapshot_fresh_defaults "$bo7_crossarch_prefix" "$$" &
  local rc=0 bo7_attempt=1
  : > "$session_log"
  if [ "$use_launcher" = 1 ]; then
    step "Opening Kronos Launcher (Native ARM64 CrossArchitecture + GPTK 4 Metal ${mtl_ver} + FG=${fg_label})…"
    rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
    cd "$bo7_dir" || exit 1
    local monitor="$kit/payload/bo7/party-check"
    if [ "${BO7_PARTY_LOG:-1}" = 1 ] && [ ! -e "$home/bo7-party.off" ] && [ -x "$monitor" ]; then
      env -u DYLD_INSERT_LIBRARIES -u SIL_REFLEX_EXE -u NOTPROTON_FRAMEGEN -u DIRHELPER_USER_DIR_SUFFIX "$monitor" \
        -game "$cod25_root" -parent "$$" -wine-log "$session_log" \
        -out "$bo7_logs/party" -gptk "$gptk4_ver" </dev/null >>"$bo7_log" 2>&1 &
      party_pid=$!
    fi
    # Keep DIRHELPER_USER_DIR_SUFFIX intact on KronosLauncher.exe: it spawns cod25-cod.exe
    # via CreateProcessW, so cod25-cod.exe inherits the isolated Metal shader cache suffix
    # (and D3DMetal scopes shaders.cache under d3dm/<exe>/ separately from the launcher).
    while :; do
      rc=0
      rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
      if [ -n "$bo7_ca_dyld" ]; then
        SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" DYLD_INSERT_LIBRARIES="$bo7_ca_dyld" "$wine_bin" "Z:${bo7_dir//\//\\}\\${bo7_launcher_exe_name:-KronosLauncher.exe}" >> "$session_log" 2>&1 || rc=$?
      else
        "$wine_bin" "Z:${bo7_dir//\//\\}\\${bo7_launcher_exe_name:-KronosLauncher.exe}" >> "$session_log" 2>&1 || rc=$?
      fi
      local _wait_i=0 _live_cod=""
      while true; do
        if [ -n "$_live_cod" ] && kill -0 "$_live_cod" 2>/dev/null; then
          _wait_i=1
          sleep 1
          continue
        fi
        _live_cod=$(find_cod25_pid)
        if [ -n "$_live_cod" ]; then
          _wait_i=1
          sleep 1
        elif [ "$_wait_i" = 0 ]; then
          _wait_i=1
          sleep 0.5
        else
          break
        fi
      done
      # In launcher mode KronosLauncher.exe may exit 0 while its child cod25-cod.exe hits a
      # pre-Metal CrossArch rc=134 abort; bo7_pre_metal_ca_abort requires ca_abort && !metal.
      if [ "$bo7_attempt" = 1 ] && [ "$rc" != 137 ] && [ "$rc" != 143 ] && bo7_pre_metal_ca_abort "$session_log"; then
        step "Black Ops 7 hit a pre-Metal CrossArchitecture abort (exit ${rc}). Retrying once…"
        printf 'pre-Metal CrossArchitecture abort (launcher rc=%s); retrying once\n' "$rc" >> "$bo7_log"
        printf '\n--- retry attempt 2 ---\n' >> "$session_log"
        bo7_attempt=2
        sleep 1
        continue
      fi
      break
    done
  else
    step "Launching Black Ops 7 (Native ARM64 CrossArchitecture + GPTK 4 Metal ${mtl_ver})…"
    cd "$cod25_root" || exit 1
    while :; do
      rc=0
      rm -f "$cod25_root/__cod25-cod" "$bo7_dir/__cod25-cod"
      if [ -n "$bo7_ca_dyld" ]; then
        SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" DYLD_INSERT_LIBRARIES="$bo7_ca_dyld" "$wine_bin" "Z:${cod25_root//\//\\}\\cod25-cod.exe" hdeyguxs3zaumvlgvybm2vyc >> "$session_log" 2>&1 || rc=$?
      else
        "$wine_bin" "Z:${cod25_root//\//\\}\\cod25-cod.exe" hdeyguxs3zaumvlgvybm2vyc >> "$session_log" 2>&1 || rc=$?
      fi
      if [ "$bo7_attempt" = 1 ] && [ "$rc" = 134 ] && bo7_pre_metal_ca_abort "$session_log"; then
        step "Black Ops 7 hit a pre-Metal CrossArchitecture abort (exit 134). Retrying once…"
        printf 'pre-Metal CrossArchitecture abort (exit 134); retrying once\n' >> "$bo7_log"
        printf '\n--- retry attempt 2 ---\n' >> "$session_log"
        bo7_attempt=2
        sleep 1
        continue
      fi
      break
    done
  fi

  # 9. Restore HiDPI & Game Mode BEFORE stopping Randgrid & persistent ARM64 wineserver
  cleanup_ca_display
  trap - EXIT INT TERM

  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Black Ops 7 exited unexpectedly (code $rc). See logs/bo7-kronos/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
status)
  dir=$(bo7_resolve_dir 2>/dev/null || true)
  def_dir=$(bo7_default_install_dir)
  cached_user=$(PERL5LIB= PERL5OPT= /usr/bin/perl - "$bo7_dd_xdg" <<'PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use File::Find qw(find);
  use IO::Uncompress::RawInflate qw(rawinflate);
  my ($xdg) = @ARGV;
  exit 0 unless defined($xdg) && $xdg ne "" && -d $xdg;
  my @cands;
  find({ no_chdir => 1, wanted => sub {
    return unless !-l $_ && -f $_ && /\/account\.config\z/;
    my @st = stat($_);
    push @cands, [$_, $st[9] // 0] if @st;
  }}, $xdg);
  for my $row (sort { $b->[1] <=> $a->[1] } @cands) {
    open(my $fh, "<:raw", $row->[0]) or next;
    local $/;
    my $raw = <$fh>;
    close($fh);
    next unless defined($raw) && length($raw);
    my $blob = "";
    if (!rawinflate(\$raw => \$blob)) {
      $blob = $raw;
    }
    if ($blob =~ /([a-zA-Z0-9_.-]{3,64})[^\x20-\x7e]{1,8}eyJ[A-Za-z0-9_-]{10,}/) {
      print "$1\n";
      exit 0;
    }
  }
PERL
)
  has_token=no
  [ -n "$cached_user" ] && has_token=yes
  if [ -z "$cached_user" ]; then
    cached_user=$(bo7_detect_steam_login_user)
  fi

  gptk4_state=missing
  gptk4_ver=""
  if [ -n "$(bo7_gptk4_bin)" ]; then
    gptk4_state=installed
    gptk4_ver=$(bo7_gptk4_installed_version)
  fi
  ca_state=missing
  if bo7_has_gptk4_crossarch; then
    ca_state=installed
  fi
  bo7_active_engine=$(bo7_resolve_engine --quiet)
  bo7_dd_state=missing
  if ( unset SIL_DEPOTDOWNLOADER_TEST_BIN; SIL_DD_ARCH="arm64" sil_dd_is_installed ); then
    bo7_dd_state=installed
  fi
  kronos_launcher_state=missing
  kronos_launcher_path=$(bo7_expected_kronos_path)
  kronos_found=$(bo7_find_launcher_exe "$dir" 2>/dev/null || true)
  if [ -n "$kronos_found" ]; then
    kronos_launcher_state=installed
    kronos_launcher_path="$kronos_found"
  fi

  PERL5LIB= PERL5OPT= /usr/bin/perl - "$dir" "$def_dir" "$cached_user" "$has_token" "$bo7_dd_state" "$gptk4_state" "$gptk4_ver" "$ca_state" "$bo7_active_engine" "$kronos_launcher_state" "$kronos_launcher_path" <<'PERL'
  use strict;
  use warnings;
  use JSON::PP ();

  my ($install_dir, $def_dir, $cached_user, $has_token, $dd_state,
      $gptk4_state, $gptk4_ver, $ca_state, $bo7_active_engine,
      $kronos_launcher_state, $kronos_launcher_path) = @ARGV;

  my %packs_done;
  my @langs_done;
  my $installed = 0;
  my $gamedir = "";

  if (defined($install_dir) && $install_dir ne "" && -d $install_dir) {
    my $pack_file = "$install_dir/.siliconium-bo7-packs.json";
    if (-f $pack_file) {
      if (open(my $fh, "<:raw", $pack_file)) {
        local $/;
        my $raw = <$fh>;
        close($fh);
        my $st = eval { defined($raw) ? JSON::PP->new->utf8(1)->decode($raw) : undef };
        if (ref($st) eq "HASH") {
          if (ref($st->{packs}) eq "ARRAY") {
            $packs_done{$_} = 1 for @{$st->{packs}};
          }
          if (ref($st->{languages}) eq "ARRAY") {
            @langs_done = @{$st->{languages}};
          }
          if (%packs_done || (ref($st->{depots}) eq "HASH" && %{$st->{depots}})) {
            $installed = 1;
          }
        }
      }
    }
    my $cod25 = "$install_dir/cod25";
    if (-d $cod25) {
      $gamedir = $cod25;
      if (opendir(my $dh, $cod25)) {
        my @entries = grep { !/\A\./ } readdir($dh);
        closedir($dh);
        $installed = 1 if @entries;
      }
    } elsif (-f "$install_dir/cod25-cod.exe") {
      $gamedir = $install_dir;
      $installed = 1;
    } elsif (-d "$install_dir/main" && -d "$install_dir/Data") {
      $gamedir = $install_dir;
      $installed = 1;
    }
  }

  my @core_order = (
    ["Campaign",    "campaign"],
    ["Multiplayer", "multiplayer"],
    ["Zombies",     "zombies"],
    ["Warzone",     "warzone"],
  );
  my $all_core = 1;
  for my $c (@core_order) {
    $all_core = 0 unless $packs_done{$c->[1]};
  }
  my $everything = ($packs_done{everything} || $all_core) ? 1 : 0;
  my $parts_str = join(",", map {
    $_->[0] . ":" . ($packs_done{$_->[1]} ? "installed" : "missing")
  } @core_order);

  print "state=" . ($installed ? "installed" : "missing") . "\n";
  print "folder=$install_dir\n";
  print "gamedir=$gamedir\n";
  print "everything=" . ($everything ? "yes" : "no") . "\n";
  print "packs=$parts_str\n";
  print "langs=" . join(",", @langs_done) . "\n";
  print "cached_user=$cached_user\n";
  print "has_saved_token=$has_token\n";
  print "depot_downloader=$dd_state\n";
  print "kronos_wine=missing\n";
  print "kronos_launcher=$kronos_launcher_state\n";
  print "kronos_launcher_path=$kronos_launcher_path\n";
  print "gptk4=$gptk4_state\n";
  print "gptk4_version=$gptk4_ver\n";
  print "crossarch=$ca_state\n";
  print "engine=$bo7_active_engine\n";
  print "graphics=d3dmetal\n";
  print "default_dir=$def_dir\n";
PERL
  ;;

gptk-status)
  if [ -n "$(bo7_gptk4_bin)" ]; then
    printf 'gptk4=installed\n'
    printf 'gptk4_version=%s\n' "$(bo7_gptk4_installed_version)"
    printf 'gptk4_path=%s\n' "$bo7_gptk4_fw"
    if bo7_has_gptk4_crossarch; then printf 'crossarch=installed\n'; else printf 'crossarch=missing\n'; fi
    printf 'engine=%s\n' "$(bo7_resolve_engine --quiet)"
  else
    printf 'gptk4=missing\n'
    printf 'gptk4_version=\n'
    printf 'gptk4_path=%s\n' "$bo7_gptk4_fw"
    printf 'crossarch=missing\n'
    printf 'engine=%s\n' "$(bo7_resolve_engine --quiet)"
  fi
  ;;

gptk-import)
  bo7_import_gptk4 "${2:-}"
  ;;

gptk-remove)
  rm -rf "$bo7_gptk4_dir" "$home/cache/mw2e-dx12-engine"
  step "Removed locally imported Apple GPTK 4 framework"
  ;;

download)
  pack=${2:-}
  target_dir=${3:-}
  [ -n "$pack" ] || die "missing pack name (everything|campaign|multiplayer|zombies|warzone|lang:<key>)"
  [ -n "$target_dir" ] || target_dir=$(bo7_default_install_dir)
  shift 3 || shift $#

  BO7_DD_CLEANUP_DONE=0
  trap '_bo7_dd_cleanup' EXIT
  trap '_bo7_dd_on_signal 143' TERM
  trap '_bo7_dd_on_signal 130' INT
  trap '_bo7_dd_on_signal 129' HUP

  mkdir -p "$target_dir" || die "Cannot create folder \"$target_dir\". Check permissions and try again."
  bo7_ensure_depotdownloader || die "Could not prepare Kronos Depot Downloader."
  bo7_save_setting "BO7_DIR" "$target_dir"

  trap - EXIT TERM INT HUP
  exec /usr/bin/python3 -I "$kit/tools/bo7-depot.py" \
    --dd "$bo7_dd_bin" \
    --pack "$pack" \
    --dir "$target_dir" \
    --work-dir "$bo7_dd_dir" \
    --xdg-data "$bo7_dd_xdg" \
    "$@"
  ;;

locate)
  target_dir=${2:-}
  [ -n "$target_dir" ] && [ -d "$target_dir" ] || die "Choose an existing Black Ops 7 folder."
  target_dir=$(cd -P -- "$target_dir" 2>/dev/null && pwd -P) || target_dir=${target_dir%/}
  # If the user selected the inner cod25/ folder directly and its parent looks like the BO7 root, link parent
  if [ "$(basename -- "$target_dir")" = "cod25" ] && sil_dx12_find_file_ci "$(dirname -- "$target_dir")" "KronosLauncher.exe" >/dev/null 2>&1; then
    target_dir=$(dirname -- "$target_dir")
  fi
  if [ ! -d "$target_dir/cod25" ] && [ ! -f "$target_dir/cod25-cod.exe" ] && ! sil_dx12_find_file_ci "$target_dir" "KronosLauncher.exe" >/dev/null 2>&1 && [ ! -f "$target_dir/.siliconium-bo7-packs.json" ]; then
    die "That folder does not look like a Black Ops 7 installation (expected a cod25/ subfolder or cod25-cod.exe)."
  fi
  bo7_save_setting "BO7_DIR" "$target_dir"
  step "Linked Black Ops 7 folder: $target_dir"
  ;;

clear-auth)
  rm -rf "$bo7_dd_xdg"
  mkdir -p "$bo7_dd_xdg" && chmod 700 "$bo7_dd_xdg"
  step "Cleared saved Depot Downloader Steam login"
  ;;

stop)
  bo7_stop
  ;;

launch)
  bo7_dir=$(bo7_resolve_dir 2>/dev/null || true)
  [ -n "$bo7_dir" ] && [ -d "$bo7_dir" ] ||
    die "Black Ops 7 is not downloaded yet. Click Download on Black Ops 7 in Steam Library first."

  cod25_root="$bo7_dir"
  [ -d "$bo7_dir/cod25" ] && cod25_root="$bo7_dir/cod25"

  # Validate user-supplied KronosLauncher.exe BEFORE touching display mode, Game Mode, or Wine.
  bo7_launcher_exe_name="KronosLauncher.exe"
  bo7_kronos_src=""
  bo7_needs_launcher=0
  bo7_pre_randgrid=""
  if [ -f "$bo7_dir/Randgrid.sys" ]; then
    bo7_pre_randgrid="$bo7_dir/Randgrid.sys"
  elif [ -f "$cod25_root/Randgrid.sys" ]; then
    bo7_pre_randgrid="$cod25_root/Randgrid.sys"
  fi
  if [ "${BO7_USE_LAUNCHER:-1}" = 1 ] || [ ! -f "$cod25_root/cod25-cod.exe" ] || [ ! -f "$cod25_root/XINPUT9_1_0.dll" ] || [ -z "$bo7_pre_randgrid" ]; then
    bo7_needs_launcher=1
  fi
  if [ "$bo7_needs_launcher" = 1 ]; then
    local_kronos_link=$(/usr/bin/find "$bo7_dir" -mindepth 1 -maxdepth 1 -type l -iname 'KronosLauncher.exe' -print -quit 2>/dev/null || true)
    if [ -n "$local_kronos_link" ] || [ -L "$bo7_dir/KronosLauncher.exe" ]; then
      die "Refusing to overwrite symlinked KronosLauncher.exe in \"$bo7_dir\"."
    fi
    bo7_kronos_src=$(bo7_find_launcher_exe "$bo7_dir" 2>/dev/null || true)
    if [ -z "$bo7_kronos_src" ]; then
      die "$(bo7_kronos_missing_error)"
    fi
  fi

  # Shared pre-launch checks (sparse cleanup, Carry-Forward guard, shader cache)
  # Run via stock macOS /usr/bin/perl so launching BO7 never requires Xcode CLT.
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$bo7_dir" <<'PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use Fcntl qw(:DEFAULT :mode O_NOFOLLOW);
  use File::Find qw(find);
  use File::Temp qw(tempfile);
  use JSON::PP ();

  my ($bo7_dir) = @ARGV;
  exit 0 unless defined($bo7_dir) && $bo7_dir ne "" && -d $bo7_dir;

  # 1. Remove orphan 0-block sparse files left by cancelled DepotDownloader runs
  my $removed = 0;
  my $cod25_sub = "$bo7_dir/cod25";
  if (-d $cod25_sub && !-l $cod25_sub) {
    find({ no_chdir => 1, wanted => sub {
      my $p = $File::Find::name;
      my @st = lstat($p);
      return unless @st && S_ISREG($st[2]);
      return unless $st[7] >= 4096 && $st[12] == 0;
      if (sysopen(my $fh, $p, O_RDONLY | O_NOFOLLOW)) {
        binmode($fh, ":raw");
        my $head = "";
        my $n = sysread($fh, $head, 64);
        close($fh);
        if (defined($n) && $n > 0 && $head eq ("\0" x $n)) {
          $removed++ if unlink($p);
        }
      }
    }}, $cod25_sub);
  }
  my $pack_file = "$bo7_dir/.siliconium-bo7-packs.json";
  my $done_depots;
  if (-f $pack_file && !-l $pack_file && open(my $pfh, "<:raw", $pack_file)) {
    local $/;
    my $raw = <$pfh>;
    close($pfh);
    my $st = eval { defined($raw) ? JSON::PP->new->utf8(1)->decode($raw) : undef };
    $done_depots = $st->{depots} if ref($st) eq "HASH" && ref($st->{depots}) eq "HASH";
  }
  my $dd_dir = "$bo7_dir/.DepotDownloader";
  if (defined($done_depots) && -d $dd_dir && !-l $dd_dir && opendir(my $ddh, $dd_dir)) {
    for my $name (readdir($ddh)) {
      next unless $name =~ /\A(\d+)_(\d+)\.manifest(?:\.sha)?\z/;
      my ($dep_id, $man_id) = ($1, $2);
      if (!defined($done_depots->{$dep_id}) || $done_depots->{$dep_id} ne $man_id) {
        my $mp = "$dd_dir/$name";
        unlink($mp) unless -l $mp;
      }
    }
    closedir($ddh);
  }
  if ($removed > 0) {
    print "==> Cleaned up $removed incomplete pre-allocated file(s) from a cancelled download\n";
  }

  # 2. If Warzone (wz25.xpak) is not installed, KronosLauncher greys out the Carry-Forward
  # toggle in its UI but leaves stale "carryForward": true in cod25/kronos/settings.json,
  # causing XINPUT9_1_0.dll to force-load global_stream_cfwd_mp and crash Zombies with
  # DEV ERROR 0x4456CDC6. Only touch it when wz25.xpak is absent; Warzone/Everything
  # installs keep full user control of Carry-Forward.
  my $cod25 = (-d $cod25_sub) ? $cod25_sub : $bo7_dir;
  my @wz_st = stat("$cod25/wz25.xpak");
  my $has_wz = (@wz_st && $wz_st[7] > 0 && $wz_st[12] > 0) ? 1 : 0;
  my $cfg_dir = "$cod25/kronos";
  my $cfg_path = "$cfg_dir/settings.json";
  if (!$has_wz && -f $cfg_path && !-l $cfg_path) {
    open(my $cfh, "<:raw", $cfg_path) or exit 0;
    local $/;
    my $raw = <$cfh>;
    close($cfh);
    my $data = eval { defined($raw) ? JSON::PP->new->utf8(1)->decode($raw) : undef };
    exit 0 unless ref($data) eq "HASH";
    $data->{game} = {} unless ref($data->{game}) eq "HASH";
    my $game = $data->{game};
    my $changed = 0;
    if (!defined($game->{carryForward}) || !JSON::PP::is_bool($game->{carryForward}) || $game->{carryForward}) {
      $game->{carryForward} = JSON::PP::false;
      $changed = 1;
    }
    if (defined($game->{bo6Operators}) && JSON::PP::is_bool($game->{bo6Operators}) && $game->{bo6Operators}) {
      $game->{bo6Operators} = JSON::PP::false;
      $changed = 1;
    }
    if ($changed) {
      my $out = JSON::PP->new->utf8(1)->pretty(1)->indent_length(4)->space_before(0)->canonical(1)->encode($data);
      $out .= "\n" unless $out =~ /\n\z/;
      my ($tfh, $tmp) = tempfile(".settings-XXXXXX", DIR => $cfg_dir, UNLINK => 0);
      eval {
        binmode($tfh, ":raw");
        print {$tfh} $out or die "write failed: $!";
        close($tfh) or die "close failed: $!";
        rename($tmp, $cfg_path) or die "rename failed: $!";
        1;
      } or do {
        close($tfh) if defined $tfh;
        unlink($tmp) if defined $tmp && -e $tmp;
      };
    }
  }
PERL

  # Black Ops 7 runs exclusively on Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (macOS 27+).
  bo7_resolve_engine >/dev/null
  bo7_os_ver=$(bo7_macos_version)
  bo7_os_maj=$(bo7_macos_major)
  case "$bo7_os_maj" in ''|*[!0-9]*) bo7_os_maj=0 ;; esac
  if [ "$bo7_os_maj" -lt 27 ] || ! bo7_has_gptk4_crossarch; then
    die "Black Ops 7 requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture). Click Setup GPTK 4 on the Black Ops 7 row or in Settings to import the full Apple Developer GPTK 4 .dmg."
  fi

  # Stage user-supplied KronosLauncher.exe atomically into the game folder when loaded from shared drop-in.
  if [ "$bo7_needs_launcher" = 1 ]; then
    existing_kronos=$(sil_dx12_find_file_ci "$bo7_dir" "KronosLauncher.exe" 2>/dev/null || true)
    if [ -n "$existing_kronos" ] && bo7_is_regular_nonempty "$existing_kronos"; then
      bo7_launcher_exe_name="${existing_kronos##*/}"
    else
      [ ! -L "$bo7_dir" ] || die "Black Ops 7 game folder cannot be a symlink when staging KronosLauncher.exe."
      [ ! -L "$bo7_dir/KronosLauncher.exe" ] || die "Refusing to overwrite symlinked KronosLauncher.exe in \"$bo7_dir\"."
      bo7_sync_module "$bo7_kronos_src" "$bo7_dir/KronosLauncher.exe" ||
        die "Could not stage KronosLauncher.exe into \"$bo7_dir\". Check folder permissions and try again."
      bo7_launcher_exe_name="KronosLauncher.exe"
    fi
  fi

  bo7_sync_shadercache_dir "$cod25_root" "d3dmetal-crossarch"
  bo7_launch_crossarch "$bo7_dir" "$cod25_root"
  exit $?
  ;;

*)
  die "usage: bo7-kronos.sh status | download <pack> <dir> [...] | locate <dir> | clear-auth | gptk-status | gptk-import <path> | gptk-remove | launch | stop"
  ;;
esac
