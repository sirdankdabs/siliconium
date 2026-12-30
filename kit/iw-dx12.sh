#!/bin/bash
# Siliconium: Own Files Direct3D 12 runtime foundation for Call of Duty:
#   - Modern Warfare II (mwii)
#   - Modern Warfare III (mwiii)
#   - Vanguard (vanguard)
#
#   iw-dx12.sh <mwii|mwiii|vanguard> launch [--mode auto|sp|mp]
#                                             launch from OWN_<P>_DIR via CrossArch (macOS 27+ + GPTK 4)
#                                             or Rosetta 2 + Wine 11.0 + GPTK 4 (macOS 15-26 / fallback)
#   iw-dx12.sh <mwii|mwiii|vanguard> stop     stop game, Ricochet driver, wineserver, Game Mode, restore HiDPI
#   iw-dx12.sh <mwii|mwiii|vanguard> reset    reset isolated prefixes, engines, caches, and logs (keeps game files)
#
# Built on the audited safe subset of Siliconium's DX12/CrossArch + Rosetta 2 stack:
#   - Generic DX12 shims ONLY: Direct Scanout (+ winemac Cmd+Tab dedup), Shader Cache Cap,
#     Metal 4 Optimizer (SIL_METAL4_OPT_EXE), Reflex Sleep (SIL_REFLEX_EXE + SIL_MIC_CAPTURE=0),
#     and msync wineserver shim (strictly on wineserver only).
#   - ZERO MW2019-binary-specific RVA/opcode/settings patches (never loads libmw19-*,
#     mw19-settings-guard.exe, wine-arm64ec-guest-context.bsdiff, or IW8 profile rewriters).
#   - Strictly isolated per-title prefixes, engines, caches, logs, and Metal shader caches.
set -uo pipefail

kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
[ -f "$kit/tools/migrate.sh" ] && . "$kit/tools/migrate.sh"
[ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
[ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
[ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"
if declare -F sil_dx12_load_settings >/dev/null 2>&1; then
  sil_dx12_load_settings "$home/settings.conf"
fi
[ -f "$kit/tools/dl-progress.sh" ] && . "$kit/tools/dl-progress.sh"
[ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

game_id=${1:-}
action=${2:-}
iw_cli_mode=""
if [ $# -ge 2 ]; then
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --mode)
        [ $# -ge 2 ] || die "Missing value for --mode (expected auto, sp, or mp)."
        iw_cli_mode=$2
        shift 2
        ;;
      --mode=*)
        iw_cli_mode=${1#--mode=}
        shift
        ;;
      *)
        die "Unknown argument: $1"
        ;;
    esac
  done
fi
case "$action" in
  launch-sp) action="launch"; iw_cli_mode="sp" ;;
  launch-mp) action="launch"; iw_cli_mode="mp" ;;
esac

# Helper to read per-title environment/settings variable <P>_<SUFFIX> with fallback.
iw_cfg() {   # <SUFFIX> [default]
  local var="${P}_$1"
  if [ "${!var+x}" = x ] && [ -n "${!var}" ]; then
    printf '%s' "${!var}"
  else
    printf '%s' "${2:-}"
  fi
}

iw_cfg_raw() {   # <FULL_VAR_NAME> [default]
  local var="$1"
  if [ "${!var+x}" = x ] && [ -n "${!var}" ]; then
    printf '%s' "${!var}"
  else
    printf '%s' "${2:-}"
  fi
}

inner_wrap_dirs=()
doc_folders=()
ca_nop_exes=""
rosetta_nop_exes=""
case "$game_id" in
  mwii)
    P="MWII"
    game_title="Call of Duty: Modern Warfare II"
    short_title="Modern Warfare II"
    link_name="mwii"
    doc_folder="Call of Duty MWII"
    doc_folders=("Call of Duty MWII" "Call of Duty")
    has_activision_local=1
    inner_wrap_dirs=("Call of Duty - Modern Warfare II" "Call of Duty Modern Warfare II")
    stepup_dirs="sp22 cod22 _retail_"
    lock_names=(__sp22-cod __cod22-cod __cod)
    default_drv_name="atvi-hrist_sr_offline"
    ca_nop_exes="sp22-cod.exe,cod22-cod.exe,cod.exe"
    reflex_exes="sp22-cod.exe,cod22-cod.exe,cod.exe"
    m4opt_exes="sp22-cod.exe,cod22-cod.exe,cod.exe"
    pkill_pat='(^|[[:space:]"])C:\\mwii\\([^"]*\\)?(sp22-cod|cod22-cod|cod)\.exe([[:space:]"]|$)'
    ;;
  mwiii)
    P="MWIII"
    game_title="Call of Duty: Modern Warfare III"
    short_title="Modern Warfare III"
    link_name="mwiii"
    doc_folder="Call of Duty MWIII"
    doc_folders=("Call of Duty MWIII")
    has_activision_local=1
    inner_wrap_dirs=("Call of Duty - Modern Warfare III" "Call of Duty Modern Warfare III")
    stepup_dirs="sp23 cod23 _retail_"
    lock_names=(__sp23-cod __cod23-cod __cod)
    default_drv_name="atvi-sigrun_sr_offline"
    ca_nop_exes="sp23-cod.exe,cod23-cod.exe,cod.exe"
    reflex_exes="sp23-cod.exe,cod23-cod.exe,cod.exe"
    m4opt_exes="sp23-cod.exe,cod23-cod.exe,cod.exe"
    pkill_pat='(^|[[:space:]"])C:\\mwiii\\([^"]*\\)?(sp23-cod|cod23-cod|cod)\.exe([[:space:]"]|$)'
    ;;
  vanguard)
    P="VANGUARD"
    game_title="Call of Duty: Vanguard"
    short_title="Vanguard"
    link_name="vanguard"
    doc_folder="Call of Duty Vanguard"
    doc_folders=("Call of Duty Vanguard")
    has_activision_local=0
    inner_wrap_dirs=("CODV" "Call of Duty - Vanguard" "Call of Duty Vanguard")
    exe_candidates=(
      "Vanguard.exe"
      "_retail_/Vanguard.exe"
      "Call of Duty/Vanguard.exe"
    )
    stepup_dirs="_retail_"
    bat_candidates=("!start_vanguard.bat" "startgame.bat" "_startgame.bat" "!start_cod.bat" "install.bat")
    lock_names=(__vanguard __cod)
    default_drv_name="atvi-geirdriful"
    ca_nop_exes="Vanguard.exe"
    rosetta_nop_exes="Vanguard.exe"
    reflex_exes="Vanguard.exe"
    m4opt_exes="Vanguard.exe"
    pkill_pat='(^|[[:space:]"])C:\\vanguard\\([^"]*\\)?Vanguard\.exe([[:space:]"]|$)'
    ;;
  *)
    die "usage: iw-dx12.sh <mwii|mwiii|vanguard> launch [--mode auto|sp|mp] | stop | reset"
    ;;
esac

iw_mode="${iw_cli_mode:-$(iw_cfg "MODE" "auto")}"
iw_mode=$(printf '%s' "$iw_mode" | tr '[:upper:]' '[:lower:]')
case "$iw_mode" in
  auto|sp|mp) ;;
  *) die "Invalid ${short_title} launch mode \"$iw_mode\" (expected auto, sp, or mp)." ;;
esac

if [ "$game_id" = "mwii" ]; then
  case "$iw_mode" in
    sp)
      exe_candidates=(
        "sp22/sp22-cod.exe"
        "sp22-cod.exe"
        "_retail_/sp22/sp22-cod.exe"
        "_retail_/sp22-cod.exe"
      )
      bat_candidates=("!start_sp22.bat" "!start_cod22.bat" "!start_cod.bat" "_startgame.bat")
      ;;
    mp)
      exe_candidates=(
        "cod22-cod.exe"
        "cod22/cod22-cod.exe"
        "_retail_/cod22-cod.exe"
        "_retail_/cod22/cod22-cod.exe"
        "cod.exe"
        "_retail_/cod.exe"
      )
      bat_candidates=("!start_cod22.bat" "!start_sp22.bat" "!start_cod.bat" "_startgame.bat")
      ;;
    auto)
      exe_candidates=(
        "sp22/sp22-cod.exe"
        "sp22-cod.exe"
        "cod22-cod.exe"
        "cod22/cod22-cod.exe"
        "cod.exe"
        "_retail_/sp22/sp22-cod.exe"
        "_retail_/sp22-cod.exe"
        "_retail_/cod22-cod.exe"
        "_retail_/cod22/cod22-cod.exe"
        "_retail_/cod.exe"
      )
      bat_candidates=("!start_sp22.bat" "!start_cod22.bat" "!start_cod.bat" "_startgame.bat")
      ;;
  esac
elif [ "$game_id" = "mwiii" ]; then
  case "$iw_mode" in
    sp)
      exe_candidates=(
        "sp23/sp23-cod.exe"
        "sp23-cod.exe"
        "_retail_/sp23/sp23-cod.exe"
        "_retail_/sp23-cod.exe"
      )
      bat_candidates=("!start_sp23.bat" "!start_cod23.bat" "!start_cod.bat" "_startgame.bat")
      ;;
    mp)
      exe_candidates=(
        "cod23-cod.exe"
        "cod23/cod23-cod.exe"
        "_retail_/cod23-cod.exe"
        "_retail_/cod23/cod23-cod.exe"
        "cod.exe"
        "_retail_/cod.exe"
      )
      bat_candidates=("!start_cod23.bat" "!start_sp23.bat" "!start_cod.bat" "_startgame.bat")
      ;;
    auto)
      exe_candidates=(
        "sp23/sp23-cod.exe"
        "sp23-cod.exe"
        "cod23-cod.exe"
        "cod23/cod23-cod.exe"
        "cod.exe"
        "_retail_/sp23/sp23-cod.exe"
        "_retail_/sp23-cod.exe"
        "_retail_/cod23-cod.exe"
        "_retail_/cod23/cod23-cod.exe"
        "_retail_/cod.exe"
      )
      bat_candidates=("!start_sp23.bat" "!start_cod23.bat" "!start_cod.bat" "_startgame.bat")
      ;;
  esac
fi

iw_ca_engine="$home/cache/${game_id}-crossarch-engine"
iw_ca_prefix="$home/prefix-${game_id}-crossarch"
iw_ca_cache="$home/cache/${game_id}-crossarch"
iw_native_engine="$home/cache/${game_id}-native-engine"
iw_native_prefix="$home/prefix-${game_id}-native"
iw_native_cache="$home/cache/${game_id}-native"
iw_logs="$home/logs/${game_id}"
iw_gptk4_dir="$home/cache/gptk4"
iw_gptk4_fw="$iw_gptk4_dir/D3DMetal.framework"
iw_gptk4_ca_fw="$iw_gptk4_dir/CrossArchitecture.framework"
iw_native_payload="$kit/payload/bo7/native-wine"
iw_ca_wine_version="${SIL_CA_WINE_VERSION:-wine-macfixes-11.23-build8-macos-arm64}"
iw_ca_wine_url="${SIL_CA_WINE_URL:-https://github.com/callumgare/wine-mac-builds/releases/download/${iw_ca_wine_version}/${iw_ca_wine_version}.tar.xz}"
iw_ca_wine_sha256="${SIL_CA_WINE_SHA256:-8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9}"
iw_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

iw_macos_version() {
  local v
  v=$(iw_cfg "OS_VERSION" "")
  if [ -n "$v" ]; then
    printf '%s\n' "$v"
  elif declare -F sil_ca_macos_version >/dev/null 2>&1; then
    sil_ca_macos_version "${P}_OS_VERSION"
  else
    SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion 2>/dev/null || echo "15.0"
  fi
}

iw_macos_major() {
  local v
  v=$(iw_macos_version)
  v=${v%%.*}
  case "$v" in ''|*[!0-9]*) v=15 ;; esac
  printf '%s\n' "$v"
}

iw_os_build() {
  local raw="" clean=""
  raw=$(iw_cfg "OS_BUILD" "")
  if [ -z "$raw" ]; then
    raw=$(sysctl -n kern.osversion 2>/dev/null || true)
  fi
  clean=$(printf '%s' "$raw" | LC_ALL=C tr -cd 'A-Za-z0-9')
  [ -n "$clean" ] && printf '%s\n' "$clean"
  return 0
}

iw_find_file_ci() {   # <dir> <filename>
  if declare -F sil_dx12_find_file_ci >/dev/null 2>&1; then
    sil_dx12_find_file_ci "$1" "$2"
    return $?
  fi
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  [ -f "$d/$want" ] && { printf '%s\n' "$d/$want"; return 0; }
  found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type f -iname "$want" -print -quit 2>/dev/null || true)
  [ -n "$found" ] && { printf '%s\n' "$found"; return 0; }
  return 1
}

iw_find_dir_ci() {   # <dir> <dirname>
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  [ -d "$d/$want" ] && { printf '%s\n' "$d/$want"; return 0; }
  found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type d -iname "$want" -print -quit 2>/dev/null || true)
  [ -n "$found" ] && { printf '%s\n' "$found"; return 0; }
  return 1
}

iw_gptk4_bin() {
  if declare -F sil_ca_gptk4_bin >/dev/null 2>&1; then
    sil_ca_gptk4_bin "$iw_gptk4_fw"
    return $?
  fi
  if [ -f "$iw_gptk4_fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$iw_gptk4_fw/Versions/A/D3DMetal"
  elif [ -f "$iw_gptk4_fw/D3DMetal" ]; then
    printf '%s\n' "$iw_gptk4_fw/D3DMetal"
  fi
}

iw_gptk4_version() {
  [ -n "$(iw_gptk4_bin)" ] || return 0
  if declare -F sil_ca_gptk4_version >/dev/null 2>&1; then
    sil_ca_gptk4_version "$iw_gptk4_dir"
    return $?
  fi
  [ -f "$iw_gptk4_dir/VERSION" ] && tr -d '\r\n' < "$iw_gptk4_dir/VERSION" && printf '\n'
}

# Prune stale older macOS-build or GPTK-version Metal shader cache dirs for this
# title so OS/GPTK updates do not accumulate multi-GB orphaned caches on disk.
# Preserves active suffix and sibling caches on the same OS build & GPTK version.
iw_prune_stale_metal_caches() {   # <active_suffix> <cur_os_build> <cur_gptk_tag>
  [ "$(iw_cfg "PRUNE_METAL_CACHES" "${SIL_PRUNE_METAL_CACHES:-1}")" != "0" ] || return 0
  local active=${1:-} cur_os=${2:-} cur_g=${3:-} root p base entry_os entry_g stale
  [ -n "$active" ] || return 0
  if [ -n "${SIL_DARWIN_CACHE_DIR:-}" ]; then
    root="$SIL_DARWIN_CACHE_DIR"
  else
    root=$(env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || return 0
  fi
  root=${root%/}
  [[ "$root" = /* ]] && [ ! -L "$root" ] && [ -d "$root" ] || return 0
  case "$home" in
    "$HOME/Library/Application Support/Siliconium"|"/Users/Shared/Siliconium-$UID"|"$root/Siliconium") ;;
    *) [[ "$root" = "$home"/* ]] || return 0 ;;
  esac
  for p in "$root"/io.siliconium."${game_id}".crossarch.*; do
    [ ! -L "$p" ] && [ -d "$p" ] || continue
    base=${p##*/}
    [ "$base" = "$active" ] && continue
    stale=0
    entry_os=$(printf '%s\n' "$base" | sed -nE 's/.*\.os([A-Za-z0-9]+)(\.|$).*/\1/p')
    entry_g=$(printf '%s\n' "$base" | sed -nE 's/.*\.g([A-Za-z0-9]+)(\.|$).*/\1/p')
    if [ -n "$cur_os" ]; then
      if [ -z "$entry_os" ] || [ "$entry_os" != "$cur_os" ]; then
        stale=1
      fi
    fi
    if [ "$stale" = 0 ] && [ -n "$cur_g" ] && [ -n "$entry_g" ] && [ "$entry_g" != "$cur_g" ]; then
      stale=1
    fi
    if [ "$stale" = 1 ]; then
      /bin/rm -rf -- "$p" 2>/dev/null || true
    fi
  done
}

# Safely inspect the newest Activision crash report modified during this session
# (read-only, symlink-safe, bounded read, zero python3 dependency) so non-zero exits surface a cause.
iw_summarize_crash() {   # <prefix_dir> [since_epoch]
  local pfx=${1:-} since=${2:-0}
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  /usr/bin/perl - "$pfx" "$since" <<'IW_CRASH_PERL' 2>/dev/null || true
  use strict;
  use warnings;
  use Cwd qw(abs_path);
  use JSON::PP qw(decode_json);

  my $prefix = abs_path($ARGV[0] // '');
  exit 0 unless defined $prefix && -d $prefix;
  my $since = (defined $ARGV[1] && $ARGV[1] =~ /^\d+(?:\.\d+)?$/) ? $ARGV[1] + 0 : 0;
  my $cutoff = $since > 2 ? $since - 2 : 0;

  sub under_prefix {
    my ($p) = @_;
    return 0 unless defined $p && !-l $p;
    my $r = abs_path($p);
    return defined $r && ($r eq $prefix || index($r, "$prefix/") == 0);
  }

  sub safe_read {
    my ($path, $limit) = @_;
    $limit //= 524288;
    return undef unless defined $path && !-l $path && -f $path && under_prefix($path);
    open(my $fh, '<:raw', $path) or return undef;
    my $buf = '';
    read($fh, $buf, $limit);
    close($fh);
    return $buf;
  }

  my %candidates;
  my $users = "$prefix/drive_c/users";
  if (under_prefix($users) && -d $users) {
    if (opendir(my $udh, $users)) {
      for my $u (sort grep { $_ ne '.' && $_ ne '..' } readdir($udh)) {
        my $cur = "$users/$u";
        next unless under_prefix($cur) && -d $cur;
        my $ok = 1;
        for my $seg ('AppData', 'Local', 'Temp', 'Activision') {
          $cur .= "/$seg";
          if (-l $cur || !-d $cur) { $ok = 0; last; }
        }
        next unless $ok && under_prefix($cur);
        opendir(my $adh, $cur) or next;
        for my $cod_dir (sort grep { /^Call of Duty/i } readdir($adh)) {
          my $cod_path = "$cur/$cod_dir";
          next unless !-l $cod_path && -d $cod_path && under_prefix($cod_path);
          opendir(my $cdh, $cod_path) or next;
          for my $sub (sort grep { $_ ne '.' && $_ ne '..' } readdir($cdh)) {
            my $base = "$cod_path/$sub";
            next unless !-l $base && -d $base && under_prefix($base);
            my $newest = 0;
            for my $fname ('datafile.json', 'crashhandler.log') {
              my $p = "$base/$fname";
              next unless !-l $p && -f $p;
              my @st = stat($p);
              next unless @st;
              my $mt = $st[9];
              $newest = $mt if $mt >= $cutoff && $mt > $newest;
            }
            $candidates{$base} = $newest if $newest > 0;
          }
          closedir($cdh);
        }
        closedir($adh);
      }
      closedir($udh);
    }
  }

  exit 0 unless %candidates;
  my ($crash_dir) = sort { $candidates{$b} <=> $candidates{$a} || $a cmp $b } keys %candidates;
  my @parts;

  my $df_raw = safe_read("$crash_dir/datafile.json");
  if (defined $df_raw && length($df_raw)) {
    my $df = eval { decode_json($df_raw) };
    if (ref($df) eq 'HASH') {
      my $sys_err = $df->{sys_error};
      if (defined $sys_err && !ref($sys_err) && "$sys_err" ne '' && "$sys_err" ne '0') {
        push @parts, "sys_error=$sys_err";
      }
      my $exc = exists $df->{exception_code} ? $df->{exception_code} : $df->{ExceptionCode};
      if (defined $exc && !ref($exc)) {
        if ($exc =~ /^-?\d+$/ && $exc != 0) {
          push @parts, sprintf("ExceptionCode=0x%08X", $exc & 0xffffffff);
        } else {
          (my $es = "$exc") =~ s/^\s+|\s+$//g;
          if ($es ne '' && $es ne '0' && lc($es) ne '0x0' && lc($es) ne '0x00000000') {
            push @parts, "ExceptionCode=$es";
          }
        }
      }
      my $sig = $df->{crash_signature};
      if (!@parts && defined $sig && !ref($sig)) {
        (my $ss = "$sig") =~ s/^\s+|\s+$//g;
        push @parts, "signature=$ss" if $ss ne '';
      }
      for my $k ('popup_exception_message', 'error_message', 'sys_error_msg', 'message') {
        if (defined $df->{$k} && !ref($df->{$k}) && $df->{$k} =~ /\S/) {
          my $msg = $df->{$k};
          $msg =~ s/\r//g;
          $msg =~ s/\s+/ /g;
          $msg =~ s/^\s+|\s+$//g;
          $msg = substr($msg, 0, 220);
          push @parts, $msg if $msg ne '';
          last;
        }
      }
    }
  }

  if (!@parts) {
    my $log_raw = safe_read("$crash_dir/crashhandler.log");
    if (defined $log_raw && length($log_raw)) {
      $log_raw =~ s/\r//g;
      my @hits;
      for my $raw_line (split /\n/, $log_raw) {
        $raw_line =~ s/\s+/ /g;
        $raw_line =~ s/^\s+|\s+$//g;
        next if $raw_line eq '' || index($raw_line, '[ CMDLINE]') >= 0 || index($raw_line, 'CMDLINE]:') >= 0;
        if ($raw_line =~ /(\[\s*(?:ERROR|FATAL)\]|sys_error|ExceptionCode|exception_code|Error Code:|DEV ERROR|Fatal|DirectX)/i) {
          push @hits, $raw_line;
          last if @hits >= 2;
        }
      }
      push @parts, substr(join('; ', @hits), 0, 220) if @hits;
    }
  }

  print join(' | ', @parts), "\n" if @parts;
IW_CRASH_PERL
}

iw_startup_state() {   # <session_log>
  LC_ALL=C /usr/bin/awk '
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = NR }
    /^[[:space:]]*$/ { next }
    {
      if (/:err:virtual:virtual_setup_exception stack overflow / ||
          /:err:seh:NtRaiseException Unhandled exception code c0000409([[:space:]]|$)/) {
        fault = NR
      } else {
        fault = 0
      }
    }
    END {
      if (metal) print "metal"
      else if (ca_abort) print "abort:" ca_abort
      else if (fault) print "fault:" fault
    }
  ' "$1" 2>/dev/null
}

iw_child_cpu() {   # <pid>
  local parent cpu
  read -r parent cpu < <(/bin/ps -p "$1" -o ppid=,time= 2>/dev/null) || return 1
  [ "$parent" = "$$" ] && [ -n "$cpu" ] || return 1
  printf '%s' "$cpu"
}

# Pre-Metal startup stall/deadlock watcher (parity with bo6_watch_startup / mw4_watch_startup).
# Never times out a slow but healthy launch; returns 75 only on a confirmed pre-Metal fault hang.
iw_watch_startup() {   # <pid> <log> <metal_ver> [attempt]
  local pid=$1 log=$2 metal=$3 attempt=${4:-1}
  local started=$SECONDS elapsed=0 last_tick=0 fast_ticks=0
  local state="" cpu="" stamp="" last_stamp="" idle_since=0
  local fault_stamp="" fault_since=0 fsize=""
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$fast_ticks" -lt 20 ]; then
      sleep "${IW_WATCH_FAST_TICK:-0.05}"
      fast_ticks=$((fast_ticks + 1))
    elif [ "$fast_ticks" -lt 30 ]; then
      sleep 0.2
      fast_ticks=$((fast_ticks + 1))
    else
      sleep "${IW_WATCH_INTERVAL:-2}"
    fi
    kill -0 "$pid" 2>/dev/null || break
    elapsed=$((SECONDS - started))
    state=$(iw_startup_state "$log") || state=""
    if [ "$state" = "metal" ]; then
      step "Initializing Direct3D 12 & Apple Metal ${metal}…"
      return 0
    fi
    if [[ "$state" == abort:* ]] && [ "$attempt" = 1 ] && fsize=$(/usr/bin/stat -f '%z' "$log" 2>/dev/null); then
      if [ "$fault_stamp" != "$state-$fsize" ]; then
        fault_stamp="$state-$fsize"
        fault_since=$elapsed
      elif [ $((elapsed - fault_since)) -ge "${IW_WATCH_ABORT_GRACE:-6}" ]; then
        if [ "$(iw_startup_state "$log")" = "$state" ] &&
           [ "$(/usr/bin/stat -f '%z' "$log" 2>/dev/null || true)" = "$fsize" ] &&
           iw_child_cpu "$pid" >/dev/null &&
           kill -TERM "$pid" 2>/dev/null; then
          return 75
        fi
      fi
    elif [[ "$state" == fault:* ]] && cpu=$(iw_child_cpu "$pid"); then
      stamp="$state-$cpu"
      if [ "$last_stamp" != "$stamp" ]; then
        last_stamp=$stamp
        idle_since=$elapsed
      elif [ $((elapsed - idle_since)) -ge 12 ]; then
        if [ "$(iw_startup_state "$log")" = "$state" ] &&
           [ "$(iw_child_cpu "$pid" || true)" = "$cpu" ] &&
           kill -TERM "$pid" 2>/dev/null; then
          return 75
        fi
        step "${short_title} reported a startup error. If stuck, select Stop and try again."
        return 0
      fi
      if [ "$attempt" = 1 ] && fsize=$(/usr/bin/stat -f '%z' "$log" 2>/dev/null); then
        if [ "$fault_stamp" != "$state-$fsize" ]; then
          fault_stamp="$state-$fsize"
          fault_since=$elapsed
        elif [ $((elapsed - fault_since)) -ge 32 ]; then
          if [ "$(iw_startup_state "$log")" = "$state" ] &&
             [ "$(/usr/bin/stat -f '%z' "$log" 2>/dev/null || true)" = "$fsize" ] &&
             iw_child_cpu "$pid" >/dev/null &&
             kill -TERM "$pid" 2>/dev/null; then
            return 75
          fi
          step "${short_title} reported a startup error. If stuck, select Stop and try again."
          return 0
        fi
      fi
    else
      last_stamp=""
      fault_stamp=""
    fi
    if [ $((elapsed - last_tick)) -ge 15 ]; then
      last_tick=$elapsed
      if [ "$elapsed" -ge 180 ]; then
        step "$(printf 'Still waiting for %s (%d:%02d). If stuck, select Stop and try again.' "$short_title" "$((elapsed/60))" "$((elapsed%60))")"
      else
        step "$(printf 'Starting %s (%d:%02d)…' "$short_title" "$((elapsed/60))" "$((elapsed%60))")"
      fi
    fi
  done
  return 1
}

iw_has_gptk4_rosetta() {
  [ -n "$(iw_gptk4_bin)" ] &&
    [ -f "$iw_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$iw_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$iw_native_payload/x86_64-unix/ntdll.so" ]
}

iw_has_gptk4_crossarch() {
  local maj
  maj=$(iw_macos_major)
  [ "$maj" -ge 27 ] &&
    [ -n "$(iw_gptk4_bin)" ] &&
    { [ -s "$iw_gptk4_ca_fw/Versions/A/CrossArchitecture" ] || [ -s "$iw_gptk4_ca_fw/CrossArchitecture" ]; } &&
    [ -f "$iw_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$iw_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" ] &&
    [ -f "$iw_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" ] &&
    [ -f "$iw_gptk4_dir/wine/aarch64-windows/dxgi.dll" ] &&
    [ -f "$iw_gptk4_dir/wine/aarch64-windows/d3d12core.dll" ] &&
    [ -f "$iw_gptk4_dir/wine/aarch64-windows/d3d12.dll" ] &&
    [ -f "$iw_ca_overlay" ]
}

iw_resolve_engine() {
  local req
  req=$(iw_cfg "ENGINE" "auto")
  case "$req" in
    auto|crossarch|arm64|'') ;;
    *)
      if [ "${1:-}" != "--quiet" ]; then
        printf '==> Note: Ignoring deprecated %s_ENGINE=%s (%s is CrossArchitecture-only on macOS 27+).\n' \
          "$P" "$req" "$short_title" >&2
      fi
      ;;
  esac
  printf 'crossarch\n'
}

iw_check_platform() {
  local is_arm64 os_ver os_major
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "${game_title} requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(iw_macos_version)
  os_major=${os_ver%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=0 ;; esac
  if [ "$os_major" -lt 27 ]; then
    die "${game_title} requires macOS 27 or newer for Wine ARM64 CrossArchitecture (detected macOS ${os_ver})."
  fi
  if ! iw_has_gptk4_crossarch; then
    die "${game_title} requires macOS 27+ and Apple Game Porting Toolkit 4 (with CrossArchitecture). Import the full Apple Developer GPTK 4 .dmg in Settings and try again."
  fi
}

iw_check_runtime_symlinks() {
  local p
  for p in "$home/cache" "$iw_ca_cache" "$iw_ca_engine" "$iw_ca_engine.old" "$iw_ca_prefix" \
           "$iw_native_cache" "$iw_native_engine" "$iw_native_prefix" \
           "$home/logs" "$iw_logs" "$home/logs/${game_id}.log" "$home/logs/displaymode.log" \
           "$iw_ca_cache/launch.pid" "$iw_ca_cache/driver.name"; do
    [ ! -L "$p" ] || die "${short_title} needs its own isolated runtime folders (symlink rejected: $p)."
  done
}

iw_prefix_dirs_safe() {   # <prefix>
  local dir
  for dir in "$1" "$1/drive_c" "$1/drive_c/users" "$1/drive_c/windows" \
             "$1/drive_c/windows/system32" "$1/drive_c/windows/system32/drivers" \
             "$1/drive_c/windows/syswow64"; do
    [[ ! -L "$dir" && ( ! -e "$dir" || -d "$dir" ) ]] || return 1
  done
}

iw_sync_module() (   # <src> <dst>
  if declare -F sil_dx12_sync_module >/dev/null 2>&1; then
    sil_dx12_sync_module "$1" "$2" ".iw-module"
    exit $?
  fi
  local temp=""
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.iw-module.XXXXXX") || return 1
  trap 'rm -f "${temp:-}"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

iw_find_exe_in_dir() {   # <root_dir> -> sets iw_exe_* and returns 0 if found
  local root_dir=$1 cand rel_dir rel_base found_file
  iw_exe_path=""
  iw_exe_rel=""
  iw_exe_dir=""
  iw_exe_sub=""
  iw_exe_name=""
  for cand in "${exe_candidates[@]}"; do
    if [[ "$cand" == */* ]]; then
      rel_dir="${cand%/*}"
      rel_base="${cand##*/}"
      # Walk path components case-insensitively (up to 2 levels: _retail_/sp22)
      local cur_dir="$root_dir" rel_win="" part next_d ok=1
      IFS='/' read -r -a parts <<< "$rel_dir"
      for part in "${parts[@]}"; do
        next_d=$(iw_find_dir_ci "$cur_dir" "$part" 2>/dev/null || true)
        if [ -n "$next_d" ] && [ -d "$next_d" ]; then
          cur_dir="$next_d"
          rel_win="${rel_win:+${rel_win}\\}${next_d##*/}"
        else
          ok=0
          break
        fi
      done
      if [ "$ok" = 1 ]; then
        found_file=$(iw_find_file_ci "$cur_dir" "$rel_base" 2>/dev/null || true)
        if [ -n "$found_file" ] && [ -f "$found_file" ] && [ -s "$found_file" ]; then
          iw_exe_path="$found_file"
          iw_exe_dir="$cur_dir"
          iw_exe_sub="${cur_dir#"$root_dir"/}"
          iw_exe_name="${found_file##*/}"
          iw_exe_rel="${rel_win}\\${iw_exe_name}"
          return 0
        fi
      fi
    else
      found_file=$(iw_find_file_ci "$root_dir" "$cand" 2>/dev/null || true)
      if [ -n "$found_file" ] && [ -f "$found_file" ] && [ -s "$found_file" ]; then
        iw_exe_path="$found_file"
        iw_exe_dir="$root_dir"
        iw_exe_sub=""
        iw_exe_name="${found_file##*/}"
        iw_exe_rel="$iw_exe_name"
        return 0
      fi
    fi
  done
  return 1
}

# Resolve OWN_<P>_DIR, auto-step up from sp22/sp23/cod22/cod23/_retail_ when parent holds
# core game root markers, auto-step into known extracted wrapper dirs, reject .MacPacker-*
# temporary extraction dirs, and locate a PE32+ x86-64 exe.
iw_resolve_game_dir() {
  local own_var="OWN_${P}_DIR"
  iw_dir="${!own_var:-}"
  [ -n "$iw_dir" ] && [ -d "$iw_dir" ] ||
    die "Choose your ${game_title} folder in Your Own Game Files first."
  iw_dir=$(cd -P -- "$iw_dir" 2>/dev/null && pwd -P) ||
    die "Cannot open the ${game_title} folder."
  case "$iw_dir/" in
    */.MacPacker-*/*) die "Wait for extraction to finish and select the final ${game_title} folder." ;;
  esac

  local base_lower parent_dir step_d stepped_up=0
  base_lower=$(basename -- "$iw_dir" | tr '[:upper:]' '[:lower:]')
  parent_dir=$(dirname -- "$iw_dir")
  for step_d in $stepup_dirs; do
    if [ "$base_lower" = "$step_d" ] && {
      iw_find_file_ci "$parent_dir" "Randgrid.sys" >/dev/null 2>&1 ||
      iw_find_file_ci "$parent_dir" "geirdriful.sys" >/dev/null 2>&1 ||
      iw_find_file_ci "$parent_dir" "brynhildr.sys" >/dev/null 2>&1 ||
      iw_find_file_ci "$parent_dir" "cod.exe" >/dev/null 2>&1 ||
      iw_find_file_ci "$parent_dir" "cod22-cod.exe" >/dev/null 2>&1 ||
      iw_find_file_ci "$parent_dir" "cod23-cod.exe" >/dev/null 2>&1 ||
      iw_find_file_ci "$parent_dir" "bootstrapper.exe" >/dev/null 2>&1
    }; then
      iw_dir="$parent_dir"
      stepped_up=1
      case "$iw_dir/" in
        */.MacPacker-*/*) die "Wait for extraction to finish and select the final ${game_title} folder." ;;
      esac
      break
    fi
  done
  # Vanguard SteamRIP layout: CODV/config.ini sits in the parent of "Call of Duty/Vanguard.exe".
  # Stepping up to CODV/ ensures C:\vanguard maps to CODV/ so ..\config.ini resolves inside Wine.
  if [ "$stepped_up" = 0 ] && [ "$game_id" = "vanguard" ] && [ "$base_lower" = "call of duty" ] && {
    iw_find_file_ci "$parent_dir" "config.ini" >/dev/null 2>&1 ||
    iw_find_file_ci "$parent_dir" "StartGame.bat" >/dev/null 2>&1 ||
    iw_find_file_ci "$parent_dir" "install.bat" >/dev/null 2>&1
  }; then
    iw_dir="$parent_dir"
    case "$iw_dir/" in
      */.MacPacker-*/*) die "Wait for extraction to finish and select the final ${game_title} folder." ;;
    esac
  fi

  if ! iw_find_exe_in_dir "$iw_dir" && [ -n "${inner_wrap_dirs[0]:-}" ]; then
    local wrap_name wrap_sub=""
    for wrap_name in "${inner_wrap_dirs[@]}"; do
      wrap_sub=$(iw_find_dir_ci "$iw_dir" "$wrap_name" 2>/dev/null || true)
      if [ -n "$wrap_sub" ] && [ ! -L "$wrap_sub" ] && [ -d "$wrap_sub" ]; then
        if iw_find_exe_in_dir "$wrap_sub"; then
          iw_dir="$wrap_sub"
          break
        fi
      fi
    done
  fi

  if [ -z "$iw_exe_path" ] || [ ! -f "$iw_exe_path" ] || [ ! -s "$iw_exe_path" ]; then
    if [ "$game_id" = "mwii" ] && [ "$iw_mode" = "sp" ]; then
      die "${short_title} Campaign (sp22/sp22-cod.exe) was not found in \"$iw_dir\"."
    elif [ "$game_id" = "mwii" ] && [ "$iw_mode" = "mp" ]; then
      die "${short_title} Multiplayer / Spec Ops (cod22-cod.exe) was not found in \"$iw_dir\"."
    elif [ "$game_id" = "mwiii" ] && [ "$iw_mode" = "sp" ]; then
      die "${short_title} Campaign (sp23/sp23-cod.exe) was not found in \"$iw_dir\"."
    elif [ "$game_id" = "mwiii" ] && [ "$iw_mode" = "mp" ]; then
      die "${short_title} Multiplayer / Zombies (cod23-cod.exe) was not found in \"$iw_dir\"."
    fi
    die "${short_title} executable was not found in \"$iw_dir\"."
  fi
  /usr/bin/file -b "$iw_exe_path" | grep -q 'PE32+.*x86-64' ||
    die "Expected a 64-bit Windows (PE32+ x86-64) ${short_title} executable (${iw_exe_name})."
}

iw_select_driver() {   # <root_dir> [exe_dir]
  local root_dir=$1 sub_dir=${2:-$1} f=""
  for f in "Randgrid.sys" "geirdriful.sys" "brynhildr.sys"; do
    local p=""
    p=$(iw_find_file_ci "$root_dir" "$f" 2>/dev/null || true)
    if [ -z "$p" ] && [ "$sub_dir" != "$root_dir" ]; then
      p=$(iw_find_file_ci "$sub_dir" "$f" 2>/dev/null || true)
    fi
    if [ -n "$p" ] && [ -f "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

iw_detect_driver_name() {   # <root_dir> [exe_dir] [drv_file]
  local root_dir=$1 sub_dir=${2:-$1} drv_file=${3:-} name="" f="" bname=""
  for bname in "${bat_candidates[@]}"; do
    f=$(iw_find_file_ci "$root_dir" "$bname" 2>/dev/null || true)
    [ -z "$f" ] && [ "$sub_dir" != "$root_dir" ] && f=$(iw_find_file_ci "$sub_dir" "$bname" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(tr -d '\r' < "$f" 2>/dev/null |
        sed -nE 's/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+"?DRIVERNAME=([A-Za-z0-9_-]+)"?.*/\1/p' |
        head -1 || true)
      if [ -z "$name" ]; then
        name=$(tr -d '\r' < "$f" 2>/dev/null |
          sed -nE 's/^[[:space:]]*[Ss][Cc](\.[Ee][Xx][Ee])?[[:space:]]+[Cc][Rr][Ee][Aa][Tt][Ee][[:space:]]+(atvi-[A-Za-z0-9_-]+).*/\2/p' |
          head -1 || true)
      fi
      [ -n "$name" ] && break
    fi
  done
  if [ -z "$name" ]; then
    f=$(iw_find_file_ci "$sub_dir" "bootstrap.data.bin" 2>/dev/null || true)
    [ -z "$f" ] && [ "$sub_dir" != "$root_dir" ] && f=$(iw_find_file_ci "$root_dir" "bootstrap.data.bin" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-(randgrid|hrist|brynhildr|sigrun|geirdriful)[A-Za-z0-9_-]*' | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    for f in "$root_dir"/installscript_*.vdf "$root_dir"/InstallScript_*.vdf; do
      [ -f "$f" ] || continue
      name=$(grep -oE 'atvi-(randgrid|hrist|brynhildr|sigrun|geirdriful)[A-Za-z0-9_-]*' "$f" 2>/dev/null | head -1 || true)
      [ -n "$name" ] && break
    done
  fi
  if [ -z "$name" ]; then
    case "$drv_file" in
      [Rr]andgrid.[Ss][Yy][Ss]) name="$default_drv_name" ;;
      [Gg]eirdriful.[Ss][Yy][Ss]) name="atvi-geirdriful" ;;
      [Bb]rynhildr.[Ss][Yy][Ss]) name="atvi-brynhildr" ;;
      *) name="$default_drv_name" ;;
    esac
  fi
  printf '%s\n' "$name"
}

iw_parse_bat_args() {   # <bat_file> <exe_name> -> newline-separated args
  /usr/bin/perl - "$1" "$2" <<'PERL' 2>/dev/null || true
use strict;
use warnings;

my ($bat_path, $exe_name) = @ARGV;
exit 0 unless defined $bat_path && defined $exe_name && $exe_name ne "";
my $exe_q = quotemeta($exe_name);

my %NON_LAUNCH = map { $_ => 1 } qw(
    rem echo set if for goto taskkill taskkill.exe
    del erase copy xcopy robocopy move ren rename
    dir sc sc.exe where where.exe find findstr attrib
    icacls rd rmdir md mkdir cd pushd popd title
    pause timeout exit fsutil reg reg.exe net net.exe
    schtasks bootstrapper bootstrapper.exe
);

open(my $fh, "<:raw", $bat_path) or exit 0;
local $/;
my $txt = <$fh>;
close($fh);
exit 0 unless defined $txt;

for my $line (split(/\r\n|\r|\n/, $txt)) {
    my $s = $line;
    $s =~ s/^\s+|\s+$//g;
    $s =~ s/^\@+//;
    $s =~ s/^\s+|\s+$//g;
    next if $s eq "" || $s =~ /^:/;
    my ($first) = split(/\s+/, $s, 2);
    $first = lc($first // "");
    $first =~ s/^["']+|["']+$//g;
    next if $NON_LAUNCH{$first} || $first =~ /^(?:echo[.\/:]|rem\.)/;
    $s =~ s/[&|].*$//;
    $s =~ s/\d*[<>]+.*$//;
    if ($s =~ /(?:^|[\\\/\s"'])(?:$exe_q|%EXENAME%)["']?\s+(.*)$/i) {
        my $arg_str = $1;
        $arg_str =~ s/^\s+|\s+$//g;
        my @tokens;
        for my $tok (split(/\s+/, $arg_str)) {
            $tok =~ s/^["']+|["']+$//g;
            next if $tok eq "" || $tok =~ /^%/;
            push @tokens, $tok;
        }
        if (@tokens) {
            print join("\n", @tokens), "\n";
            last;
        }
    }
}
PERL
}

iw_detect_launch_args() {   # <root_dir> <exe_dir> <exe_name>
  local root_dir=$1 sub_dir=$2 exe_name=$3 bname="" bat="" parsed=""
  for bname in "${bat_candidates[@]}"; do
    bat=$(iw_find_file_ci "$root_dir" "$bname" 2>/dev/null || true)
    [ -z "$bat" ] && [ "$sub_dir" != "$root_dir" ] && bat=$(iw_find_file_ci "$sub_dir" "$bname" 2>/dev/null || true)
    if [ -n "$bat" ] && [ -f "$bat" ]; then
      parsed=$(iw_parse_bat_args "$bat" "$exe_name")
      [ -n "$parsed" ] && break
    fi
  done
  if [ -n "$parsed" ]; then
    printf '%s\n' "$parsed"
  elif [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ] || [ "$game_id" = "vanguard" ]; then
    case "$exe_name" in
      sp22-cod.exe|cod22-cod.exe|sp23-cod.exe|cod23-cod.exe|Vanguard.exe|vanguard.exe)
        printf '%s\n' "hdeyguxs3zaumvlgvybm2vyc"
        ;;
    esac
  fi
}

iw_clear_locks() {
  local dir name marker
  for dir in "$@"; do
    [ -n "$dir" ] && [ ! -L "$dir" ] && [ -d "$dir" ] || continue
    for name in "${lock_names[@]}"; do
      marker="$dir/$name"
      [ ! -L "$marker" ] && [ -f "$marker" ] &&
        [ "$(/usr/bin/stat -f '%z' "$marker" 2>/dev/null || true)" = "4" ] || continue
      rm -f -- "$marker" 2>/dev/null || true
    done
  done
}

# Shared pure-AWK (zero python3) UMA/Apple-Silicon tuner & safety-guard engine for IW9 .cst files
# (MWII options.{3,4}.cod22.cst and MWIII options.4.cod23.cst).
#   - Preserves every key's exact :X.Y version tag and trailing // comment
#   - Deduplicates stale duplicate AATechniquePreferred lines (e.g. :0.2 after :0.3)
#   - 7-tier UMA VideoMemoryScale curve (0.45..0.80) + <=16 GB always-enforced ceiling
#   - MWIII safety-guard architecture (parity with BO6/MW4): always-enforced stability guards
#     (ShaderQuality=Low, Tessellation=0_Off, SubdivisionLevel=0, DxrMode=Off, VRS=false,
#     HDR=Off, GPUUploadHeaps=false, WindowsSonicEnable=false, <=16 GB VRAM ceiling) even when
#     hw_sig matches or MWIII_PERF_TUNE=0 (override only via MWIII_SAFETY_GUARDS=0)
#   - MWII/MWIII one-time IW9 water/SSR/weather/DoF safety guards (SSRMode=Off,
#     WaterCausticsMode=Off, WeatherGridVolumesQuality=Off, ScreenSpaceShadowQuality=Off,
#     DepthOfField=false) applied on preseed and v5->v6 / v7->v8 upgrade without clobbering
#     subsequent user edits
#   - MWIII 16 GB UMA memory relief: VirtualTexturingMemoryMode=Small (256 slots vs 529 Medium),
#     NvidiaReflex="Enabled + boost", DLSSSharpness=0.000000, VSync=disabled,
#     ConfigCloudStorageEnabled=false, SkipSeasonIntroVideo=true, env-overridable
#     MWIII_RENDERER_WORKERS (default 5 on 8P-core M1 Pro so MainThrd + D3DMetal + wineserver
#     do not oversubscribe 8 P-cores)
iw_compute_iw9_hw_profile() {
  local ov_vram="" ov_workers=""
  iw9_low_gpu=0
  iw9_low_mem=0
  iw9_dlss_mode="Maximum Quality"
  iw9_vt_mode=""
  iw9_vmem_ceiling=""

  if [ "${gpu_tier:-1}" -le 1 ] || [ "${mem_gb:-16}" -le 16 ]; then
    iw9_low_gpu=1
    iw9_dlss_mode="Maximum Performance"
  fi

  # 7-tier UMA VideoMemoryScale curve (matching BO6/MW4/BO7).
  if [ "${mem_gb:-16}" -le 12 ]; then
    iw9_low_mem=1
    iw9_vmem_scale="0.450000"
    iw9_vmem_ceiling="0.450000"
    iw9_vt_mode="Small"
    iw9_dlss_mode="Maximum Performance"
  elif [ "${mem_gb:-16}" -le 16 ]; then
    iw9_low_mem=1
    if [ "$game_id" = "mwii" ]; then
      # MWII SP total App footprint is ~5.7 GB on 16 GB UMA and DXGI DedicatedVideoMemory
      # is already pressure-adaptively capped to 6144 MiB (5222 MiB WARN / 4608 MiB CRIT).
      # 0.65 * 6144 = 3.90 GiB (3.31 GiB WARN) avoids VRAM eviction/re-streaming micro-stutters
      # when entering new zones (vs double-clamped 0.48 * 6144 = 2.88 GiB / 2.45 GiB WARN).
      iw9_vmem_scale="0.650000"
      iw9_vmem_ceiling="0.700000"
      iw9_vt_mode="Small"
    else
      iw9_vmem_scale="0.480000"
      iw9_vmem_ceiling="0.550000"
      if [ "$game_id" = "mwiii" ]; then
        iw9_vt_mode="Small"
      else
        iw9_vt_mode="Medium"
      fi
    fi
  elif [ "${mem_gb:-16}" -le 20 ]; then
    iw9_vmem_scale="0.550000"
    { [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ]; } && iw9_vt_mode="Medium"
  elif [ "${mem_gb:-16}" -le 24 ]; then
    iw9_vmem_scale="0.600000"
    { [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ]; } && iw9_vt_mode="Medium"
  elif [ "${mem_gb:-16}" -le 36 ]; then
    iw9_vmem_scale="0.680000"
  elif [ "${mem_gb:-16}" -le 48 ]; then
    iw9_vmem_scale="0.750000"
  else
    iw9_vmem_scale="0.800000"
  fi
  ov_vram=$(iw_cfg "VRAM_SCALE" "")
  if [ -n "$ov_vram" ] && LC_ALL=C /usr/bin/awk -v v="$ov_vram" 'BEGIN { exit !(v ~ /^[0-9]+(\.[0-9]+)?$/ && (v+0) >= 0.25 && (v+0) <= 0.95) }'; then
    iw9_vmem_scale=$(LC_ALL=C /usr/bin/awk -v v="$ov_vram" 'BEGIN { printf "%.6f", v+0 }')
  fi

  # RendererWorkerCount: on 8P-core Apple Silicon (M1 Pro), MWII & MWIII default to 5 workers so
  # 5 workers + MainThrd + D3DMetal/MetalFX + wineserver/CoreAudio fit cleanly on 8 P-cores
  # without oversubscription (overridable via <P>_RENDERER_WORKERS=<1..16>).
  if [ "${pcores:-8}" -ge 12 ]; then iw9_workers="8"
  elif [ "${pcores:-8}" -ge 10 ]; then iw9_workers="7"
  elif [ "${pcores:-8}" -ge 8 ]; then
    if [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ]; then iw9_workers="5"; else iw9_workers="6"; fi
  elif [ "${pcores:-8}" -ge 5 ]; then iw9_workers="4"
  else iw9_workers="3"; fi
  ov_workers=$(iw_cfg "RENDERER_WORKERS" "")
  case "$ov_workers" in
    ''|*[!0-9]*) ;;
    *)
      if [ "$ov_workers" -ge 1 ] && [ "$ov_workers" -le 16 ]; then
        iw9_workers="$ov_workers"
      fi
      ;;
  esac

  iw9_dlss_fg_bool="false"
  [ "${iw_eff_dlss_fg:-0}" = "1" ] && iw9_dlss_fg_bool="true"
  iw9_hw_sig="v8:t${gpu_tier:-1}:m${mem_gb:-16}:p${pcores:-8}:w${iw9_workers}:v${iw9_vmem_scale}:vt${iw9_vt_mode:-auto}:fg${iw9_dlss_fg_bool}"
}

iw_tune_iw9_cst_file() {   # <cfg_file> [full|water|safety]
  local cfg=$1 mode=${2:-full} tmp_cfg awk_rc=0 is_mwiii=0 is_mwii=0
  [ -f "$cfg" ] && [ ! -L "$cfg" ] || return 1
  if [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ]; then
    is_mwiii=1
  fi
  [ "$game_id" = "mwii" ] && is_mwii=1
  iw_compute_iw9_hw_profile
  tmp_cfg=$(mktemp "${cfg%/*}/.options.iw9.XXXXXX") || return 1
  LC_ALL=C /usr/bin/awk \
    -v mode="$mode" \
    -v is_mwiii="$is_mwiii" \
    -v is_mwii="$is_mwii" \
    -v vmem="$iw9_vmem_scale" \
    -v vceil="$iw9_vmem_ceiling" \
    -v dlss_m="$iw9_dlss_mode" \
    -v dlss_fg="$iw9_dlss_fg_bool" \
    -v wrk="$iw9_workers" \
    -v vt="$iw9_vt_mode" \
    -v low_mem="$iw9_low_mem" \
    -v low_gpu="$iw9_low_gpu" \
    -v use_dlss="${D3DM_ENABLE_METALFX:-1}" '
    BEGIN { changed = 0; skip_blank = 0 }
    function set_val(line, new_val,    prefix, rest, comment, eq_pos, c_pos, out) {
      eq_pos = index(line, "=")
      if (eq_pos == 0) return line
      prefix = substr(line, 1, eq_pos - 1)
      sub(/[[:space:]]+$/, "", prefix)
      rest = substr(line, eq_pos + 1)
      comment = ""
      c_pos = index(rest, "//")
      if (c_pos > 0) {
        comment = " " substr(rest, c_pos)
      }
      out = prefix " = \"" new_val "\"" comment
      if (out != line) changed = 1
      return out
    }
    function extract_val(line,    eq_pos, rest, c_pos, v) {
      eq_pos = index(line, "=")
      if (eq_pos == 0) return ""
      rest = substr(line, eq_pos + 1)
      c_pos = index(rest, "//")
      v = (c_pos > 0 ? substr(rest, 1, c_pos - 1) : rest)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      gsub(/^"|"$/, "", v)
      return v
    }
    NR == FNR {
      line0 = $0
      sub(/\r$/, "", line0)
      if (line0 ~ /^[A-Za-z0-9_]+:0\.0[[:space:]]*=/) {
        k0 = line0
        sub(/:0\.0[[:space:]]*=.*$/, "", k0)
        has_v00[k0] = 1
      }
      next
    }
    {
      sub(/\r$/, "")
      if (skip_blank) {
        skip_blank = 0
        if ($0 == "") next
      }
      if (is_mwii == "1") {
        if (($0 ~ /^VideoMemoryScale:1\.0[[:space:]]*=/ && has_v00["VideoMemoryScale"]) ||
            ($0 ~ /^RendererWorkerCount:1\.0[[:space:]]*=/ && has_v00["RendererWorkerCount"]) ||
            ($0 ~ /^VSync:0\.1[[:space:]]*=/ && has_v00["VSync"]) ||
            ($0 ~ /^VSyncInMenu:1\.1[[:space:]]*=/ && has_v00["VSyncInMenu"]) ||
            ($0 ~ /^AATechniquePreferred:0\.2[[:space:]]*=/ && has_v00["AATechniquePreferred"]) ||
            ($0 ~ /^DLSSSharpness:2\.0[[:space:]]*=/ && has_v00["DLSSSharpness"]) ||
            ($0 ~ /^VirtualTexturingMemoryMode:0\.1[[:space:]]*=/ &&
             (has_v00["VirtualTexturingMemoryMode"] || has_v00["VirtualTexturingLargeMemory"]))) {
          changed = 1
          skip_blank = 1
          next
        }
      }
      # Always-enforced stability guards on MWII/MWIII (run in both full and safety modes).
      if (is_mwii == "1" && $0 ~ /^AsyncCompute:/) {
        print set_val($0, "false")
      } else if (is_mwiii == "1" && $0 ~ /^ShaderQuality:/) {
        print set_val($0, "Low")
      } else if (is_mwiii == "1" && $0 ~ /^Tessellation:/) {
        print set_val($0, "0_Off")
      } else if (is_mwiii == "1" && $0 ~ /^SubdivisionLevel:/) {
        print set_val($0, "0")
      } else if (is_mwiii == "1" && $0 ~ /^DxrMode:/) {
        print set_val($0, "Off")
      } else if (is_mwiii == "1" && $0 ~ /^VRS:/) {
        print set_val($0, "false")
      } else if (is_mwiii == "1" && $0 ~ /^WindowsSonicEnable:/) {
        print set_val($0, "false")
      } else if ($0 ~ /^HDR:/ && (is_mwiii == "1" || mode == "full")) {
        print set_val($0, "Off")
      } else if ($0 ~ /^GPUUploadHeaps:/ && (is_mwiii == "1" || mode == "full")) {
        print set_val($0, "false")
      } else if (mode == "safety" || mode == "water") {
        if (mode == "water" && is_mwiii == "1" && $0 ~ /^SSRMode:/) {
          print set_val($0, "Off")
        } else if (mode == "water" && is_mwiii == "1" && $0 ~ /^WaterCausticsMode:/) {
          print set_val($0, "Off")
        } else if (mode == "water" && is_mwiii == "1" && $0 ~ /^WeatherGridVolumesQuality:/) {
          print set_val($0, "Off")
        } else if (mode == "water" && is_mwiii == "1" && $0 ~ /^ScreenSpaceShadowQuality:/) {
          print set_val($0, "Off")
        } else if (mode == "water" && is_mwiii == "1" && $0 ~ /^DepthOfField:/) {
          print set_val($0, "false")
        } else if (is_mwiii == "1" && vceil != "" && $0 ~ /^VideoMemoryScale:/) {
          cur_v = extract_val($0)
          if (cur_v ~ /^[0-9]+(\.[0-9]+)?$/ && (cur_v + 0) > (vceil + 0) + 1e-6) {
            print set_val($0, vceil)
          } else {
            print $0
          }
        } else if (is_mwii == "1" && $0 ~ /^MaxFpsOutOfFocus:/) {
          cur_oof = extract_val($0)
          if (cur_oof ~ /^[0-9]+$/ && (cur_oof + 0) < 30) {
            print set_val($0, "60")
          } else {
            print $0
          }
        } else {
          print $0
        }
      } else if ($0 ~ /^DisplayMode:/) {
        print set_val($0, "Fullscreen borderless window")
      } else if ($0 ~ /^PreferredDisplayMode:/) {
        print set_val($0, "Fullscreen borderless window")
      } else if ($0 ~ /^RendererWorkerCount:/) {
        print set_val($0, wrk)
      } else if ($0 ~ /^AATechniquePreferred:/) {
        aa_key = $0
        sub(/[[:space:]]*=.*$/, "", aa_key)
        if (seen_aa[aa_key]) { changed = 1; next }
        seen_aa[aa_key] = 1
        if (use_dlss != "0") print set_val($0, "DLSS")
        else print $0
      } else if (use_dlss != "0" && $0 ~ /^DLSSPerfMode:/) {
        print set_val($0, dlss_m)
      } else if (is_mwiii == "1" && use_dlss != "0" && $0 ~ /^DLSSSharpness:/) {
        print set_val($0, "0.000000")
      } else if (is_mwiii == "1" && $0 ~ /^DLSSFrameGeneration:/) {
        print set_val($0, dlss_fg)
      } else if (use_dlss != "0" && $0 ~ /^ResolutionMultiplier:/) {
        print set_val($0, "100")
      } else if ($0 ~ /^VideoMemoryScale:/) {
        print set_val($0, vmem)
      } else if (vt != "" && $0 ~ /^VirtualTexturingMemoryMode:/) {
        print set_val($0, vt)
      } else if (low_mem == "1" && $0 ~ /^VirtualTexturingLargeMemory:/) {
        print set_val($0, "false")
      } else if ((is_mwii == "1" || low_mem == "1") && $0 ~ /^WorldStreamingQuality:/) {
        print set_val($0, "Low")
      } else if ((low_gpu == "1" || low_mem == "1") && $0 ~ /^ReflectionProbeHalfResolution:/) {
        print set_val($0, "true")
      } else if ((low_gpu == "1" || low_mem == "1") && $0 ~ /^StaticSunshadowClipmapResolution:/) {
        print set_val($0, "512")
      } else if (is_mwii == "1" && (low_gpu == "1" || low_mem == "1") && $0 ~ /^SpotShadowCacheSize:/) {
        print set_val($0, "1")
      } else if ((low_gpu == "1" || low_mem == "1") && $0 ~ /^CorpseLimit:/) {
        print set_val($0, "8")
      } else if ($0 ~ /^DisableHWChangeDetection:/) {
        print set_val($0, "true")
      } else if (is_mwiii == "1" && $0 ~ /^ConfigCloudStorageEnabled:/) {
        print set_val($0, "false")
      } else if (is_mwiii == "1" && $0 ~ /^NvidiaReflex:/) {
        print set_val($0, "Enabled + boost")
      } else if (is_mwiii == "1" && $0 ~ /^VSync:/) {
        if ($0 ~ /^VSync:0\.1/ || index($0, "disabled") > 0) {
          print set_val($0, "disabled")
        } else {
          print set_val($0, "0")
        }
      } else if ($0 ~ /^VSyncInMenu:/) {
        if ($0 ~ /^VSyncInMenu:1\./ || index($0, "disabled") > 0) {
          print set_val($0, "disabled")
        } else {
          print set_val($0, "false")
        }
      } else if ($0 ~ /^CapFps:/) {
        print set_val($0, "true")
      } else if ($0 ~ /^MaxFpsInMenu:/) {
        print set_val($0, "60")
      } else if ($0 ~ /^MaxFpsOutOfFocus:/) {
        if (is_mwii == "1") {
          print set_val($0, "60")
        } else {
          print set_val($0, "5")
        }
      } else if ($0 ~ /^SustainabilityMenuSceneResolution:/) {
        print set_val($0, "full")
      } else if (is_mwiii == "1" && $0 ~ /^SSRMode:/) {
        print set_val($0, "Off")
      } else if (is_mwiii == "1" && $0 ~ /^WaterCausticsMode:/) {
        print set_val($0, "Off")
      } else if (is_mwiii == "1" && $0 ~ /^WeatherGridVolumesQuality:/) {
        print set_val($0, "Off")
      } else if (is_mwiii == "1" && $0 ~ /^ScreenSpaceShadowQuality:/) {
        print set_val($0, "Off")
      } else if (is_mwiii == "1" && $0 ~ /^DepthOfField:/) {
        print set_val($0, "false")
      } else if ($0 ~ /^EnableVelocityBasedBlur:/) {
        print set_val($0, "false")
      } else if ($0 ~ /^SkipIntro:/) {
        print set_val($0, "true")
      } else if (is_mwiii == "1" && $0 ~ /^SkipSeasonIntroVideo:/) {
        print set_val($0, "true")
      } else {
        print $0
      }
    }
    END { exit(changed ? 0 : 2) }
  ' "$cfg" "$cfg" > "$tmp_cfg" || awk_rc=$?
  if [ "$awk_rc" -eq 0 ] && [ -s "$tmp_cfg" ]; then
    mv -f "$tmp_cfg" "$cfg"
    return 0
  elif [ "$awk_rc" -eq 2 ]; then
    rm -f "$tmp_cfg"
    return 0
  fi
  rm -f "$tmp_cfg"
  return 1
}

# Launch-1 minimal pre-seed for MWIII options.4.cod23.cst before the game creates its first config.
iw_preseed_mwiii_config() {   # <cfg_file>
  local cfg=$1 tmp_cfg
  [ ! -e "$cfg" ] && [ ! -L "$cfg" ] || return 1
  iw_compute_iw9_hw_profile
  tmp_cfg=$(mktemp "${cfg%/*}/.options.mwiii.preseed.XXXXXX") || return 1
  {
    printf '0\n\n'
    printf 'VideoMemoryScale:1.0 = "%s"\n' "$iw9_vmem_scale"
    printf 'RendererWorkerCount:1.0 = "%s"\n' "$iw9_workers"
    printf 'ConfigCloudStorageEnabled:1.0 = "false"\n'
    printf 'DisableHWChangeDetection:0.0 = "true"\n'
    printf 'WindowsSonicEnable:0.0 = "false"\n'
    printf 'CapFps:0.0 = "true"\n'
    printf 'MaxFpsInMenu:1.0 = "60"\n'
    printf 'MaxFpsOutOfFocus:0.0 = "5"\n'
    printf 'DisplayMode:0.0 = "Fullscreen borderless window"\n'
    printf 'PreferredDisplayMode:0.0 = "Fullscreen borderless window"\n'
    printf 'Monitor:0.0 = ""\n'
    printf 'VSync:0.1 = "disabled"\n'
    printf 'VSyncInMenu:1.1 = "disabled"\n'
    printf 'ResolutionMultiplier:0.0 = "100"\n'
    printf 'NvidiaReflex:0.0 = "Enabled + boost"\n'
    if [ "${D3DM_ENABLE_METALFX:-1}" != "0" ]; then
      printf 'AATechniquePreferred:0.3 = "DLSS"\n'
      printf 'AATechniquePreferred:0.2 = "DLSS"\n'
      printf 'DLSSPerfMode:0.0 = "%s"\n' "$iw9_dlss_mode"
      printf 'DLSSSharpness:2.0 = "0.000000"\n'
      printf 'DLSSFrameGeneration:0.0 = "%s"\n' "$iw9_dlss_fg_bool"
    fi
    [ -n "$iw9_vt_mode" ] && printf 'VirtualTexturingMemoryMode:0.1 = "%s"\n' "$iw9_vt_mode"
    [ "$iw9_low_mem" = "1" ] && printf 'WorldStreamingQuality:0.0 = "Low"\n'
    if [ "$iw9_low_gpu" = "1" ] || [ "$iw9_low_mem" = "1" ]; then
      printf 'ReflectionProbeHalfResolution:0.0 = "true"\n'
      printf 'StaticSunshadowClipmapResolution:0.0 = "512"\n'
      printf 'SpotShadowCacheSize:0.0 = "1"\n'
      printf 'CorpseLimit:0.0 = "8"\n'
    fi
    printf 'ShaderQuality:0.0 = "Low"\n'
    printf 'Tessellation:0.0 = "0_Off"\n'
    printf 'SubdivisionLevel:0.0 = "0"\n'
    printf 'DxrMode:0.0 = "Off"\n'
    printf 'VRS:0.0 = "false"\n'
    printf 'HDR:0.0 = "Off"\n'
    printf 'GPUUploadHeaps:0.0 = "false"\n'
    printf 'SSRMode:0.0 = "Off"\n'
    printf 'WaterCausticsMode:0.0 = "Off"\n'
    printf 'WeatherGridVolumesQuality:0.0 = "Off"\n'
    printf 'ScreenSpaceShadowQuality:0.0 = "Off"\n'
    printf 'DepthOfField:0.0 = "false"\n'
    printf 'EnableVelocityBasedBlur:0.0 = "false"\n'
    printf 'SustainabilityMenuSceneResolution:0.0 = "full"\n'
    printf 'SkipIntro:0.0 = "true"\n'
    printf 'SkipSeasonIntroVideo:0.0 = "true"\n'
  } > "$tmp_cfg"
  if [ -s "$tmp_cfg" ]; then
    mv -f "$tmp_cfg" "$cfg"
    return 0
  fi
  rm -f "$tmp_cfg"
  return 1
}

# Launch-1 minimal pre-seed for MWII options.3.cod22.cst before the game creates its first config.
# Uses genuine MWII IW9.0 :0.0 schema (VideoMemoryScale:0.0, RendererWorkerCount:0.0, AsyncCompute:0.0,
# MaxFpsOutOfFocus:0.0 = "60", VSync:0.0 = "0", VSyncInMenu:0.0 = "false", AATechniquePreferred:0.0,
# DLSSSharpness:0.0, WorldStreamingQuality:0.0 = "Low") and omits DLSSFrameGeneration (no sl.*.dll).
iw_preseed_mwii_config() {   # <cfg_file>
  local cfg=$1 tmp_cfg
  [ ! -e "$cfg" ] && [ ! -L "$cfg" ] || return 1
  iw_compute_iw9_hw_profile
  tmp_cfg=$(mktemp "${cfg%/*}/.options.mwii.preseed.XXXXXX") || return 1
  {
    printf '0\n\n'
    printf 'VideoMemoryScale:0.0 = "%s"\n' "$iw9_vmem_scale"
    printf 'RendererWorkerCount:0.0 = "%s"\n' "$iw9_workers"
    printf 'AsyncCompute:0.0 = "false"\n'
    printf 'ConfigCloudStorageEnabled:1.0 = "false"\n'
    printf 'DisableHWChangeDetection:0.0 = "true"\n'
    printf 'WindowsSonicEnable:0.0 = "false"\n'
    printf 'CapFps:0.0 = "true"\n'
    printf 'MaxFpsInMenu:1.0 = "60"\n'
    printf 'MaxFpsOutOfFocus:0.0 = "60"\n'
    printf 'DisplayMode:0.0 = "Fullscreen borderless window"\n'
    printf 'PreferredDisplayMode:0.0 = "Fullscreen borderless window"\n'
    printf 'Monitor:0.0 = ""\n'
    printf 'VSync:0.0 = "0"\n'
    printf 'VSyncInMenu:0.0 = "false"\n'
    printf 'ResolutionMultiplier:0.0 = "100"\n'
    printf 'NvidiaReflex:0.0 = "Enabled + boost"\n'
    if [ "${D3DM_ENABLE_METALFX:-1}" != "0" ]; then
      printf 'AATechniquePreferred:0.0 = "DLSS"\n'
      printf 'DLSSPerfMode:0.0 = "%s"\n' "$iw9_dlss_mode"
      printf 'DLSSSharpness:0.0 = "0.000000"\n'
    fi
    [ "$iw9_low_mem" = "1" ] && printf 'VirtualTexturingLargeMemory:0.0 = "false"\n'
    printf 'WorldStreamingQuality:0.0 = "Low"\n'
    if [ "$iw9_low_gpu" = "1" ] || [ "$iw9_low_mem" = "1" ]; then
      printf 'ReflectionProbeHalfResolution:0.0 = "true"\n'
      printf 'StaticSunshadowClipmapResolution:0.0 = "512"\n'
      printf 'SpotShadowCacheSize:0.0 = "1"\n'
      printf 'CorpseLimit:0.0 = "8"\n'
    fi
    printf 'ShaderQuality:0.0 = "Low"\n'
    printf 'Tessellation:0.0 = "0_Off"\n'
    printf 'SubdivisionLevel:0.0 = "0"\n'
    printf 'DxrMode:0.0 = "Off"\n'
    printf 'VRS:0.0 = "false"\n'
    printf 'HDR:0.0 = "Off"\n'
    printf 'GPUUploadHeaps:0.0 = "false"\n'
    printf 'SSRMode:0.0 = "Off"\n'
    printf 'WaterCausticsMode:0.0 = "Off"\n'
    printf 'WeatherGridVolumesQuality:0.0 = "Off"\n'
    printf 'ScreenSpaceShadowQuality:0.0 = "Off"\n'
    printf 'DepthOfField:0.0 = "false"\n'
    printf 'EnableVelocityBasedBlur:0.0 = "false"\n'
    printf 'SustainabilityMenuSceneResolution:0.0 = "full"\n'
    printf 'SkipIntro:0.0 = "true"\n'
    printf 'SkipSeasonIntroVideo:0.0 = "true"\n'
  } > "$tmp_cfg"
  if [ -s "$tmp_cfg" ]; then
    mv -f "$tmp_cfg" "$cfg"
    return 0
  fi
  rm -f "$tmp_cfg"
  return 1
}

# BO6/MW4/MWIII safety-guard architecture for MWII's options.{3,4}.cod22.cst across both
# standalone July 2025 Documents/Call of Duty MWII/players and legacy Documents/Call of Duty/players:
#   - Launch-1 pre-seed of options.3.cod22.cst when neither options.{3,4}.cod22.cst exists (MWII_PERF_TUNE=1)
#   - First-boot backup snapshot (.sil-mwii-firstboot.bak) before first mutation of an expanded file
#   - Hardware-signature migration (.sil-mwii-tune-v6): only written once Version: exists in the .cst
#     (so tuning re-applies cleanly after sp22 expands our preseed); upgrades from .sil-mwii-tune-v5 on
#     the same hardware non-destructively (applying only the IW9 water/SSR/weather/DoF guards + safety
#     guards while preserving existing user edits), and preserves subsequent user edits
#   - Always-enforced stability guards (AsyncCompute=false, ShaderQuality=Low, Tessellation=0_Off,
#     SubdivisionLevel=0, DxrMode=Off, VRS=false, HDR=Off, GPUUploadHeaps=false, WindowsSonicEnable=false,
#     MaxFpsOutOfFocus>=30, <=16 GB VideoMemoryScale ceiling) on every launch even when MWII_PERF_TUNE=0
#     (opt-out only via MWII_SAFETY_GUARDS=0)
iw_tune_mwii_config() {   # <prefix>
  [ "$game_id" = "mwii" ] || return 0
  local perf_tune safety_guards pfx=$1 user df players cfg_name cfg stamp old_stamp preseed_mark bak has_existing tuned all_expanded prev_sig tune_mode
  perf_tune=$(iw_cfg "PERF_TUNE" "1")
  safety_guards=$(iw_cfg "SAFETY_GUARDS" "1")
  [ -n "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  iw_compute_iw9_hw_profile
  for user in "$pfx/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] || continue
    case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    [ ! -L "$user/Documents" ] || continue
    for df in "${doc_folders[@]}"; do
      [ ! -L "$user/Documents/$df" ] && [ ! -L "$user/Documents/$df/players" ] || continue
      players="$user/Documents/$df/players"
      [ -d "$players" ] || continue
      stamp="$players/.sil-mwii-tune-v6"
      old_stamp="$players/.sil-mwii-tune-v5"
      preseed_mark="$players/.sil-mwii-preseeded"
      bak="$players/.sil-mwii-firstboot.bak"

      has_existing=0
      for cfg_name in options.4.cod22.cst options.3.cod22.cst; do
        if [ -e "$players/$cfg_name" ] || [ -L "$players/$cfg_name" ]; then
          has_existing=1
          break
        fi
      done
      if [ "$has_existing" = 0 ]; then
        if [ "$perf_tune" != "0" ]; then
          if iw_preseed_mwii_config "$players/options.3.cod22.cst"; then
            printf '%s\n' "$iw9_hw_sig" > "$preseed_mark" 2>/dev/null || true
          fi
        fi
        continue
      fi

      if [ "$perf_tune" = "0" ]; then
        if [ "$safety_guards" != "0" ]; then
          for cfg_name in options.4.cod22.cst options.3.cod22.cst; do
            cfg="$players/$cfg_name"
            [ -f "$cfg" ] && [ ! -L "$cfg" ] || continue
            iw_tune_iw9_cst_file "$cfg" safety || true
          done
        fi
        continue
      fi

      if [ "$(cat "$stamp" 2>/dev/null || true)" != "$iw9_hw_sig" ]; then
        tune_mode="full"
        if [ -f "$old_stamp" ] && [ ! -L "$old_stamp" ]; then
          prev_sig=$(cat "$old_stamp" 2>/dev/null || true)
          if [ -n "$prev_sig" ] && [ "${prev_sig#v*:}" = "${iw9_hw_sig#v*:}" ]; then
            tune_mode="water"
          fi
        fi
        tuned=0
        all_expanded=1
        for cfg_name in options.4.cod22.cst options.3.cod22.cst; do
          cfg="$players/$cfg_name"
          [ -f "$cfg" ] && [ ! -L "$cfg" ] || continue
          if ! LC_ALL=C grep -q '^Version:' "$cfg" 2>/dev/null; then
            all_expanded=0
          elif [ ! -e "$bak" ] && [ ! -L "$bak" ] && [ ! -f "$preseed_mark" ]; then
            cp -p "$cfg" "$bak" 2>/dev/null || true
          fi
          if iw_tune_iw9_cst_file "$cfg" "$tune_mode"; then
            tuned=1
          fi
        done
        if [ "$tuned" = 1 ] && [ "$all_expanded" = 1 ]; then
          rm -f "$preseed_mark" "$old_stamp" "$players/.sil-mwii-tune-v4" 2>/dev/null || true
          printf '%s\n' "$iw9_hw_sig" > "$stamp" 2>/dev/null || true
        fi
      elif [ "$safety_guards" != "0" ]; then
        for cfg_name in options.4.cod22.cst options.3.cod22.cst; do
          cfg="$players/$cfg_name"
          [ -f "$cfg" ] && [ ! -L "$cfg" ] || continue
          iw_tune_iw9_cst_file "$cfg" safety || true
        done
      fi
    done
  done
}

# BO6/MW4 safety-guard architecture for MWIII's options.4.cod23.cst (pure awk, zero python3):
#   - Launch-1 pre-seed when options.4.cod23.cst does not yet exist (MWIII_PERF_TUNE=1)
#   - First-boot backup snapshot (.sil-mwiii-firstboot.bak) before first mutation of an existing file
#   - Hardware-signature migration (.sil-mwiii-tune-v8): upgrades from .sil-mwiii-tune-v7 on the same
#     hardware non-destructively (applying only the IW9 water/SSR/weather/DoF guards + safety guards
#     while preserving existing user edits), re-tunes fully only when hw_sig changes, and preserves
#     subsequent user edits while hw_sig matches
#   - Always-enforced stability guards (ShaderQuality=Low, Tessellation=0_Off, SubdivisionLevel=0,
#     DxrMode=Off, VRS=false, HDR=Off, GPUUploadHeaps=false, WindowsSonicEnable=false, <=16 GB
#     VideoMemoryScale ceiling) on every launch even when MWIII_PERF_TUNE=0 (opt-out only via
#     MWIII_SAFETY_GUARDS=0)
iw_tune_mwiii_config() {   # <prefix>
  [ "$game_id" = "mwiii" ] || return 0
  local perf_tune safety_guards pfx=$1 user players cfg stamp old_stamp preseed_mark bak prev_sig tune_mode
  perf_tune=$(iw_cfg "PERF_TUNE" "1")
  safety_guards=$(iw_cfg "SAFETY_GUARDS" "1")
  [ -n "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  iw_compute_iw9_hw_profile
  for user in "$pfx/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] || continue
    case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    [ ! -L "$user/Documents" ] && [ ! -L "$user/Documents/$doc_folder" ] && [ ! -L "$user/Documents/$doc_folder/players" ] || continue
    players="$user/Documents/$doc_folder/players"
    [ -d "$players" ] || continue
    cfg="$players/options.4.cod23.cst"
    stamp="$players/.sil-mwiii-tune-v8"
    old_stamp="$players/.sil-mwiii-tune-v7"
    preseed_mark="$players/.sil-mwiii-preseeded"
    bak="$players/.sil-mwiii-firstboot.bak"

    if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then
      if [ "$perf_tune" != "0" ]; then
        if iw_preseed_mwiii_config "$cfg"; then
          printf '%s\n' "$iw9_hw_sig" > "$preseed_mark" 2>/dev/null || true
        fi
      fi
      continue
    fi
    [ -f "$cfg" ] && [ ! -L "$cfg" ] || continue

    if [ "$perf_tune" = "0" ]; then
      if [ "$safety_guards" != "0" ]; then
        iw_tune_iw9_cst_file "$cfg" safety || true
      fi
      continue
    fi

    if [ "$(cat "$stamp" 2>/dev/null || true)" != "$iw9_hw_sig" ]; then
      tune_mode="full"
      if [ -f "$old_stamp" ] && [ ! -L "$old_stamp" ]; then
        prev_sig=$(cat "$old_stamp" 2>/dev/null || true)
        if [ -n "$prev_sig" ] && [ "${prev_sig#v*:}" = "${iw9_hw_sig#v*:}" ]; then
          tune_mode="water"
        fi
      fi
      if [ ! -e "$bak" ] && [ ! -L "$bak" ] && [ ! -f "$preseed_mark" ]; then
        cp -p "$cfg" "$bak" 2>/dev/null || true
      fi
      if iw_tune_iw9_cst_file "$cfg" "$tune_mode"; then
        rm -f "$preseed_mark" "$old_stamp" "$players/.sil-mwiii-tune-v6" 2>/dev/null || true
        printf '%s\n' "$iw9_hw_sig" > "$stamp" 2>/dev/null || true
      fi
    elif [ "$safety_guards" != "0" ]; then
      iw_tune_iw9_cst_file "$cfg" safety || true
    fi
  done
}

# Sync primary display name (from displaymode name / CGMainDisplayID) into IW8/IW9
# Monitor setting so fullscreen borderless always opens on the active primary display
# (e.g., external XB273K V6 instead of secondary built-in Retina). Pure AWK, zero python3.
# Opt-out via SIL_SYNC_PRIMARY_MONITOR=0.
iw_sync_primary_monitor() {   # <prefix>
  [ "${SIL_SYNC_PRIMARY_MONITOR:-1}" != "0" ] || return 0
  local pfx=$1 dm_bin mon_name user players cfg_name cfg tmp_cfg
  [ -n "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  [ -x "$dm_bin" ] || return 0
  mon_name=$(env -u DYLD_INSERT_LIBRARIES "$dm_bin" name 2>/dev/null | tr -d '\r\n') || return 0
  case "$mon_name" in
    ''|*\"*|*\\*) return 0 ;;
  esac
  for user in "$pfx/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] || continue
    case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    [ ! -L "$user/Documents" ] || continue
    local df
    for df in "${doc_folders[@]}"; do
      [ ! -L "$user/Documents/$df" ] && [ ! -L "$user/Documents/$df/players" ] || continue
      players="$user/Documents/$df/players"
      [ -d "$players" ] || continue
      for cfg_name in options.4.cod23.cst options.4.cod22.cst options.3.cod22.cst options.Vanguard; do
        cfg="$players/$cfg_name"
        [ -f "$cfg" ] && [ ! -L "$cfg" ] || continue
        tmp_cfg=$(mktemp "$players/.monitor.sync.XXXXXX") || continue
        local awk_rc=0
        LC_ALL=C /usr/bin/awk -v mon="$mon_name" '
          BEGIN { changed = 0 }
          {
            sub(/\r$/, "")
            if ($0 ~ /^Monitor(:[0-9.]+)?[[:space:]]*=/) {
              eq = index($0, "=")
              pref = substr($0, 1, eq - 1)
              sub(/[[:space:]]+$/, "", pref)
              rest = substr($0, eq + 1)
              c = index(rest, "//")
              val = (c > 0 ? substr(rest, 1, c - 1) : rest)
              gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
              cmt = (c > 0 ? " " substr(rest, c) : "")
              if (val != "\"" mon "\"") {
                changed = 1
                print pref " = \"" mon "\"" cmt
              } else {
                print $0
              }
            } else {
              print $0
            }
          }
          END { exit(changed ? 0 : 2) }
        ' "$cfg" > "$tmp_cfg" || awk_rc=$?
        if [ "$awk_rc" -eq 0 ] && [ -s "$tmp_cfg" ]; then
          mv -f "$tmp_cfg" "$cfg" || rm -f "$tmp_cfg"
        else
          rm -f "$tmp_cfg"
        fi
      done
    done
  done
}

# Ensure MWII/MWIII Goldberg gbe_fork steam_settings/configs.user.ini is safe:
#   - On MWIII: defaults to English (repacks such as SteamRIP ship sp23/steam_settings/configs.user.ini
#     with language=japanese while local_save_path=./local_saves ignores global GSE Saves); override
#     via MWIII_LANGUAGE=<code|keep>.
#   - On MWII: defense-in-depth repairs missing/empty language= or repack language=japanese to English
#     while preserving any existing non-japanese user language (e.g. spanish, french) unless
#     MWII_LANGUAGE=<code|keep> is explicitly set.
# Pure AWK (zero python3), symlink-safe, preserves CRLF and all other INI keys.
iw_ensure_mwiii_language() {
  [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ] || return 0
  local raw_lang want_lang explicit_lang=0 repair_only=0
  raw_lang=$(iw_cfg "LANGUAGE" "")
  if [ -n "$raw_lang" ]; then
    explicit_lang=1
    want_lang=$(printf '%s' "$raw_lang" | tr '[:upper:]' '[:lower:]')
  else
    want_lang="english"
    [ "$game_id" = "mwii" ] && repair_only=1
  fi
  case "$want_lang" in
    ''|keep) return 0 ;;
    *[!a-z0-9_-]*) return 0 ;;
  esac
  local cand seen="" d ss_dir supp cfg fl cur_fl tmp_cfg has_cr
  for cand in "$iw_dir" "$iw_exe_dir" "$iw_dir/sp22" "$iw_dir/cod22" "$iw_dir/sp23" "$iw_dir/cod23" "$iw_dir/_retail_" "$iw_dir/_retail_/sp22" "$iw_dir/_retail_/cod22" "$iw_dir/_retail_/sp23" "$iw_dir/_retail_/cod23"; do
    [ -n "$cand" ] && [ -d "$cand" ] && [ ! -L "$cand" ] || continue
    d=$(cd -- "$cand" 2>/dev/null && pwd -P) || continue
    case "$seen" in
      *"|$d|"*) continue ;;
    esac
    seen="${seen}|$d|"
    ss_dir=$(iw_find_dir_ci "$d" "steam_settings" 2>/dev/null || true)
    [ -n "$ss_dir" ] && [ -d "$ss_dir" ] && [ ! -L "$ss_dir" ] || continue
    supp=$(iw_find_file_ci "$ss_dir" "supported_languages.txt" 2>/dev/null || true)
    if [ -n "$supp" ] && [ -f "$supp" ] && [ ! -L "$supp" ]; then
      LC_ALL=C /usr/bin/awk -v want="$want_lang" '
        {
          sub(/\r$/, "")
          gsub(/^[[:space:]]+|[[:space:]]+$/, "")
          if (tolower($0) == want) { found = 1; exit 0 }
        }
        END { exit(found ? 0 : 1) }
      ' "$supp" || continue
    fi
    cfg=$(iw_find_file_ci "$ss_dir" "configs.user.ini" 2>/dev/null || true)
    if [ -n "$cfg" ] && [ -f "$cfg" ] && [ ! -L "$cfg" ] && [ -w "$cfg" ] && [ -w "$ss_dir" ]; then
      if ! LC_ALL=C /usr/bin/awk -v want="$want_lang" -v repair_only="$repair_only" '
        {
          sub(/\r$/, "")
          low = tolower($0)
          if ($0 ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/) {
            sec = low
            gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", sec)
            next
          }
          if (sec == "user::general" && low ~ /^[[:space:]]*language[[:space:]]*=/) {
            val = low
            sub(/^[[:space:]]*language[[:space:]]*=[[:space:]]*/, "", val)
            gsub(/[[:space:]]+$/, "", val)
            seen_lang++
            if (repair_only == "1") {
              if (val == "" || val == "japanese") mismatch = 1
            } else {
              if (val != want) mismatch = 1
            }
          }
        }
        END { exit((seen_lang == 1 && !mismatch) ? 0 : 1) }
      ' "$cfg"; then
        has_cr=0
        LC_ALL=C grep -q $'\r' "$cfg" 2>/dev/null && has_cr=1
        tmp_cfg=$(mktemp "$ss_dir/.configs.user.ini.XXXXXX") || continue
        cp -p "$cfg" "$tmp_cfg" 2>/dev/null || true
        if LC_ALL=C /usr/bin/awk -v want="$want_lang" -v cr="$has_cr" -v repair_only="$repair_only" '
          BEGIN { eol = (cr == "1" ? "\r" : "") }
          {
            sub(/\r$/, "")
            low = tolower($0)
            if ($0 ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/) {
              if (in_gen && !wrote_lang) {
                print "language=" want eol
                wrote_lang = 1
              }
              sec = low
              gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", sec)
              in_gen = (sec == "user::general")
              if (in_gen) saw_gen = 1
              print $0 eol
              next
            }
            if (in_gen && low ~ /^[[:space:]]*language[[:space:]]*=/) {
              if (!wrote_lang) {
                val = low
                sub(/^[[:space:]]*language[[:space:]]*=[[:space:]]*/, "", val)
                gsub(/[[:space:]]+$/, "", val)
                if (repair_only == "1" && val != "" && val != "japanese") {
                  print $0 eol
                } else {
                  print "language=" want eol
                }
                wrote_lang = 1
              }
              next
            }
            print $0 eol
          }
          END {
            if (!saw_gen) {
              print "" eol
              print "[user::general]" eol
              print "language=" want eol
            } else if (in_gen && !wrote_lang) {
              print "language=" want eol
            }
          }
        ' "$cfg" > "$tmp_cfg" && [ -s "$tmp_cfg" ]; then
          mv -f "$tmp_cfg" "$cfg" || rm -f "$tmp_cfg"
        else
          rm -f "$tmp_cfg"
        fi
      fi
    fi
    fl=$(iw_find_file_ci "$ss_dir" "force_language.txt" 2>/dev/null || true)
    if [ -n "$fl" ] && [ -f "$fl" ] && [ ! -L "$fl" ] && [ -w "$fl" ] && [ -w "$ss_dir" ]; then
      cur_fl=$(tr -d '\r\n ' < "$fl" 2>/dev/null | tr '[:upper:]' '[:lower:]')
      if { [ "$explicit_lang" = 1 ] && [ "$cur_fl" != "$want_lang" ]; } ||
         { [ "$explicit_lang" = 0 ] && [ "$repair_only" = 0 ] && [ "$cur_fl" != "$want_lang" ]; } ||
         { [ "$repair_only" = 1 ] && { [ -z "$cur_fl" ] || [ "$cur_fl" = "japanese" ]; }; }; then
        tmp_cfg=$(mktemp "$ss_dir/.force_language.XXXXXX") || continue
        cp -p "$fl" "$tmp_cfg" 2>/dev/null || true
        if printf '%s\n' "$want_lang" > "$tmp_cfg" && [ -s "$tmp_cfg" ]; then
          mv -f "$tmp_cfg" "$fl" || rm -f "$tmp_cfg"
        else
          rm -f "$tmp_cfg"
        fi
      fi
    fi
  done
}

# One-time safe tuning of Call of Duty: Vanguard options.Vanguard (pure AWK, zero python3):
#   - Fullscreen borderless window + PreferredDisplayMode=2 (avoids macOS SW_MINIMIZE black-screen)
#   - MetalFX Temporal (DLSS Balanced on Tier 1/<=16 GB, Maximum Quality on Tier 2+/24+ GB) + 100% render scale
#   - Tessellation=0_Off + SubdivisionLevel=0 (prevents Metal 3 tessellation bottleneck/stalls)
#   - Tier-1 GPU tuning (low volumetrics, low particles/shadows) + UMA-safe VideoMemoryScale (0.55 on 16 GB,
#     0.48 on <=12 GB), VirtualTexturingLargeMemoryMode=0, SpotCacheSize=1, NvidiaReflex=Disabled,
#     ElevatedPriority=0, RendererWorkerCount capped below P-cores, SkipIntro=1
# Opt-out via VANGUARD_PERF_TUNE=0; preserves subsequent user edits via .sil-vanguard-tune-v3 stamp.
iw_tune_vanguard_config() {   # <prefix>
  [ "$game_id" = "vanguard" ] || return 0
  [ "$(iw_cfg "PERF_TUNE" "1")" != "0" ] || return 0
  local pfx=$1 user cfg stamp tmp_cfg vmem_scale="0.65" dlss_mode="Maximum Quality" workers="6" low_gpu=0
  [ -n "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
  if [ "${gpu_tier:-1}" -le 1 ] || [ "${mem_gb:-16}" -le 16 ]; then
    low_gpu=1
    dlss_mode="Balanced"
  fi
  if [ "${mem_gb:-16}" -le 12 ]; then
    vmem_scale="0.48"
    dlss_mode="Maximum Performance"
  elif [ "${mem_gb:-16}" -le 16 ]; then
    vmem_scale="0.55"
  fi
  if [ "${pcores:-8}" -ge 12 ]; then workers="8"
  elif [ "${pcores:-8}" -ge 10 ]; then workers="7"
  elif [ "${pcores:-8}" -ge 8 ]; then workers="6"
  elif [ "${pcores:-8}" -ge 5 ]; then workers="4"
  else workers="3"; fi
  for user in "$pfx/drive_c/users/"*; do
    [ -d "$user" ] && [ ! -L "$user" ] || continue
    case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
    [ ! -L "$user/Documents" ] && [ ! -L "$user/Documents/$doc_folder" ] && [ ! -L "$user/Documents/$doc_folder/players" ] || continue
    cfg="$user/Documents/$doc_folder/players/options.Vanguard"
    stamp="$user/Documents/$doc_folder/players/.sil-vanguard-tune-v3"
    [ -f "$cfg" ] && [ ! -L "$cfg" ] || continue
    [ ! -f "$stamp" ] || continue
    tmp_cfg=$(mktemp "${cfg%/*}/.options.vanguard.XXXXXX") || continue
    if LC_ALL=C /usr/bin/awk \
      -v vmem="$vmem_scale" \
      -v dlss_m="$dlss_mode" \
      -v wrk="$workers" \
      -v use_dlss="${D3DM_ENABLE_METALFX:-1}" \
      -v low_mem="$( [ "${mem_gb:-16}" -le 16 ] && echo 1 || echo 0 )" \
      -v low_gpu="$low_gpu" '
      {
        sub(/\r$/, "")
        if ($0 ~ /^DisplayMode[[:space:]]*=/) {
          print "DisplayMode = \"Fullscreen borderless window\" //  Windowed, Fullscreen, Fullscreen borderless window, or Fullscreen borderless extended window"
        } else if ($0 ~ /^PreferredDisplayMode[[:space:]]*=/) {
          print "PreferredDisplayMode = \"2\" // 1 to 3"
        } else if ($0 ~ /^CapFps[[:space:]]*=/) {
          print "CapFps = \"1\" // 0 or 1"
        } else if ($0 ~ /^MaxFpsInMenu[[:space:]]*=/) {
          print "MaxFpsInMenu = \"60\" // 30 to 335"
        } else if ($0 ~ /^MaxFpsOutOfFocus[[:space:]]*=/) {
          print "MaxFpsOutOfFocus = \"5\" // 5 to 335"
        } else if ($0 ~ /^RendererWorkerCount[[:space:]]*=/) {
          print "RendererWorkerCount = \"" wrk "\" // -1 to 16"
        } else if ($0 ~ /^ElevatedPriority[[:space:]]*=/) {
          print "ElevatedPriority = \"0\" // 0 or 1"
        } else if ($0 ~ /^NvidiaReflex[[:space:]]*=/) {
          print "NvidiaReflex = \"Disabled\" //  Disabled, Enabled, or Enabled + boost"
        } else if ($0 ~ /^Tessellation[[:space:]]*=/) {
          print "Tessellation = \"0_Off\" //  0_Off, 1_Near, or 2_All"
        } else if ($0 ~ /^SubdivisionLevel[[:space:]]*=/) {
          print "SubdivisionLevel = \"0\" // 0 to 8"
        } else if (low_gpu == "1" && $0 ~ /^VolumetricQuality[[:space:]]*=/) {
          print "VolumetricQuality = \"QUALITY_LOW\" //  QUALITY_LOW, QUALITY_MEDIUM, or QUALITY_HIGH"
        } else if (low_gpu == "1" && $0 ~ /^ParticleQualityLevel[[:space:]]*=/) {
          print "ParticleQualityLevel = \"low\" //  very low, low, medium, or high"
        } else if (low_gpu == "1" && $0 ~ /^ParticleLighting[[:space:]]*=/) {
          print "ParticleLighting = \"2\" // 0 to 5"
        } else if (low_gpu == "1" && $0 ~ /^ScreenSpaceShadowQuality[[:space:]]*=/) {
          print "ScreenSpaceShadowQuality = \"Off\" //  Off, Low, or High"
        } else if (low_gpu == "1" && $0 ~ /^ShadowMapResolution[[:space:]]*=/) {
          print "ShadowMapResolution = \"Low       (384 / 1024)\" //  Very Low  (384 / 768), Low       (384 / 1024), Normal    (512 / 1024), High      (768 / 1536), Extra     (1024 / 2048), or Ultra     (2048 / 2048)"
        } else if (low_mem == "1" && $0 ~ /^VirtualTexturingLargeMemoryMode[[:space:]]*=/) {
          print "VirtualTexturingLargeMemoryMode = \"0\" // 0 or 1"
        } else if (low_mem == "1" && $0 ~ /^SpotCacheSize[[:space:]]*=/) {
          print "SpotCacheSize = \"1\" // 0 to 3"
        } else if (use_dlss != "0" && $0 ~ /^AATechniquePreferred[[:space:]]*=/) {
          print "AATechniquePreferred = \"DLSS\" //  SMAA T2x, Filmic SMAA T2x, or DLSS"
        } else if (use_dlss != "0" && $0 ~ /^DLSSPerfMode[[:space:]]*=/) {
          print "DLSSPerfMode = \"" dlss_m "\" //  Ultra Performance, Maximum Performance, Balanced, or Maximum Quality"
        } else if (use_dlss != "0" && $0 ~ /^ResolutionMultiplier[[:space:]]*=/) {
          print "ResolutionMultiplier = \"100\" // 0 to 200"
        } else if ($0 ~ /^VideoMemoryScale[[:space:]]*=/) {
          print "VideoMemoryScale = \"" vmem "\" // 0 to 2"
        } else if ($0 ~ /^SkipIntro[[:space:]]*=/) {
          print "SkipIntro = \"1\" // 0 or 1"
        } else {
          print $0
        }
      }
    ' "$cfg" > "$tmp_cfg" && [ -s "$tmp_cfg" ]; then
      mv -f "$tmp_cfg" "$cfg" && printf 'v3\n' > "$stamp" 2>/dev/null || rm -f "$tmp_cfg"
    else
      rm -f "$tmp_cfg"
    fi
  done
}

# Isolate Wine user Documents (prevent macOS TCC prompts) and clean r4v3n_steam_files without following symlinks.
iw_documents_and_cleanup() {   # <prefix> <prepare|cleanup>
  local pfx=$1 mode=$2
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  if [ "$mode" = "prepare" ]; then
    local user docs target
    [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ] || return 0
    for user in "$pfx/drive_c/users/"*; do
      [ -d "$user" ] && [ ! -L "$user" ] || continue
      case "${user##*/}" in Public|Default|"All Users"|"Default User") continue ;; esac
      docs="$user/Documents"
      if [ -L "$docs" ]; then
        target=$(readlink "$docs" 2>/dev/null || true)
        if [ "$docs" -ef "$HOME/Documents" ] || [ "$target" = "$HOME/Documents" ] || [ "$target" = "$HOME/Documents/" ]; then
          unlink "$docs"
        else
          die "${short_title} Documents symlink points outside the private prefix ($docs)."
        fi
      fi
      local df
      for df in "${doc_folders[@]}"; do
        [ ! -L "$docs/$df" ] && [ ! -L "$docs/$df/players" ] || die "${short_title} Documents/$df symlink is unsafe ($docs/$df)."
        mkdir -p "$docs/$df/players"
      done
      if [ "$has_activision_local" = 1 ]; then
        mkdir -p "$user/AppData/Local/Activision/Call of Duty/players"
        for df in "${doc_folders[@]}"; do
          mkdir -p "$user/AppData/Local/Activision/$df/players"
        done
      fi
    done
    return 0
  fi

  # Cleanup mode: safely remove AppData/Roaming/r4v3n_steam_files and ~crash without following symlinks.
  /usr/bin/perl - "$pfx" "${doc_folders[@]}" <<'PERL' 2>/dev/null || true
use strict;
use warnings;
use Fcntl qw(O_RDONLY O_DIRECTORY O_NOFOLLOW);

my ($prefix, @doc_folders) = @ARGV;
exit 0 if !defined($prefix) || $prefix !~ m{^/} || grep { $_ eq ".." } split(m{/}, $prefix);
$prefix = "/private$prefix" if $^O eq "darwin" && $prefix =~ m{^/(?:tmp|var)/};

sub open_dir_step {
  my (@parts) = @_;
  my $fd;
  for my $name (@parts) {
    sysopen(my $next, $name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or do {
      close($fd) if defined $fd;
      return undef;
    };
    if (!chdir($next)) {
      close($next);
      close($fd) if defined $fd;
      return undef;
    }
    close($fd) if defined $fd;
    $fd = $next;
  }
  return $fd;
}

sub rmtree_cwd {
  my ($parent_fd, $name) = @_;
  sysopen(my $dfd, $name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or return;
  if (!chdir($dfd)) {
    close($dfd);
    return;
  }
  if (opendir(my $dh, ".")) {
    my @kids = grep { $_ ne "." && $_ ne ".." } readdir($dh);
    closedir($dh);
    for my $kid (@kids) {
      my @kst = lstat($kid);
      next unless @kst;
      if (-l _) { unlink($kid); }
      elsif (-d _) { rmtree_cwd($dfd, $kid); }
      else { unlink($kid); }
    }
  }
  chdir($parent_fd);
  close($dfd);
  rmdir($name);
}

my @parts = grep { $_ ne "" && $_ ne "." } split(m{/}, $prefix);
my $users_fd = open_dir_step("/", @parts, "drive_c", "users");
exit 0 unless defined $users_fd;
opendir(my $udh, ".") or do { close($users_fd); exit 0; };
my @unames = readdir($udh);
closedir($udh);
my %SKIP = map { $_ => 1 } ("public", "default", "all users", "default user");

for my $u (@unames) {
  next if $u =~ /^\./ || $SKIP{lc($u)};
  chdir($users_fd) or last;
  my @ust = lstat($u);
  next unless @ust && !-l _ && -d _;
  my $roam = open_dir_step($u, "AppData", "Roaming");
  if (defined $roam) {
    my @rst = lstat("r4v3n_steam_files");
    if (@rst && !-l _) {
      if (-d _) { rmtree_cwd($roam, "r4v3n_steam_files"); }
      elsif (-f _) { unlink("r4v3n_steam_files"); }
    }
    close($roam);
  }
  for my $df (@doc_folders) {
    next unless defined $df && $df ne "";
    chdir($users_fd) or last;
    my $rep = open_dir_step($u, "Documents", $df, "report");
    if (defined $rep) {
      my @cst = lstat("~crash");
      unlink("~crash") if @cst && !-l _ && -f _;
      close($rep);
    }
  }
}
close($users_fd);
PERL
}

iw_start_ca_wineserver() {
  local ws=${1:-"${WINESERVER:-}"}
  local shim="$kit/payload/mw4/libmw4-msync-vmmap.dylib"
  local msync_fix
  msync_fix=$(iw_cfg "MSYNC_FIX" "1")
  if declare -F sil_ca_start_wineserver >/dev/null 2>&1; then
    sil_ca_start_wineserver "$ws" -p60 "$shim" "$msync_fix" /dev/null || true
    return 0
  fi
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
  if [ "$msync_fix" != "0" ] && [ -f "$shim" ]; then
    DYLD_INSERT_LIBRARIES="$shim" "$ws" -p60 </dev/null >/dev/null 2>&1 || true
  else
    "$ws" -p60 </dev/null >/dev/null 2>&1 || true
  fi
}

iw_prefix_wineserver_alive() {   # <prefix_dir> [ws_bin]
  local pfx=${1:-"${WINEPREFIX:-}"} ws=${2:-"${WINESERVER:-}"} dev_ino="" sock=""
  if [ "${TEST_WINESERVER_ALIVE:-0}" = "1" ]; then
    return 0
  fi
  if [ -n "$pfx" ] && [ -d "$pfx" ]; then
    dev_ino=$(/usr/bin/stat -f '%Xd-%Xi' "$pfx" 2>/dev/null || true)
    if [ -n "$dev_ino" ]; then
      sock="/tmp/.wine-$(/usr/bin/id -u)/server-${dev_ino}/socket"
      [ -S "$sock" ] && return 0
    fi
  fi
  if [ -n "$ws" ]; then
    /usr/bin/pgrep -f -- "$ws" >/dev/null 2>&1 && return 0
  fi
  return 1
}

iw_stop_wineserver() {
  local ws=${1:-"${WINESERVER:-}"}
  if declare -F sil_ca_stop_wineserver >/dev/null 2>&1; then
    sil_ca_stop_wineserver "$ws" 25
    return 0
  fi
  [ -n "$ws" ] && [ -x "$ws" ] || return 0
  "$ws" -k 2>/dev/null || true
  "$ws" -w 2>/dev/null || true
}

iw_sc_run() {   # <wine_bin> <verb> <service> [args...]
  local wbin=$1 verb=$2 svc=$3 out rc=0
  shift 3
  mkdir -p "$iw_logs"
  out=$(mktemp "$iw_logs/.${game_id}-sc.XXXXXX") || return 1
  if [ "${iw_sc_drv_host:-0}" = 1 ] && [ -n "${iw_sc_ca_dylib:-}" ] && [ -f "${iw_sc_ca_dylib:-}" ]; then
    WINEDEBUG="-all,err+sc" \
    BO6_CROSSARCH_NOP=1 \
    SIL_CROSSARCH_DRV_HOST=1 \
    SIL_CROSSARCH_ABI="${iw_sc_ca_abi:-}" \
    SIL_BO6_CA_ABI="${iw_sc_ca_abi:-}" \
    BO6_CA_DEBUG="${iw_sc_ca_dbg:-0}" \
    DYLD_INSERT_LIBRARIES="$iw_sc_ca_dylib" \
      "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  else
    WINEDEBUG="-all,err+sc" "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  fi
  iw_last_sc_out=$(tr -d '\r' < "$out" 2>/dev/null || true)
  rm -f "$out"
  return "$rc"
}

iw_service_ready() {   # <wine_bin> <service> <win_driver_path> [fresh_server:0|1]
  local wbin=$1 svc=$2 win_path=$3 fresh_server=${4:-0}
  local i=0 fast_poll_delay poll_delay cur_delay stamp_dir path_stamp prev_entry="" want_entry start_rc=0
  stamp_dir="${WINEPREFIX:-$iw_ca_cache}"
  path_stamp="$stamp_dir/.sil-driver-path"
  want_entry="${svc}|${win_path}"
  poll_delay=$(iw_cfg "SC_POLL_DELAY" "0.15")
  fast_poll_delay=$(iw_cfg "SC_POLL_DELAY" "0.05")
  iw_last_sc_out=""
  if [ -f "$path_stamp" ] && [ ! -L "$path_stamp" ]; then
    prev_entry=$(tr -d '\r\n' < "$path_stamp" 2>/dev/null || true)
  fi
  if [ "$fresh_server" = "1" ] && [ "$prev_entry" = "$want_entry" ]; then
    # Cold-started wineserver + demand-start kernel driver with verified svc|binPath:
    # skip the guaranteed-STOPPED initial sc.exe query and jump straight to sc.exe start.
    iw_sc_run "$wbin" start "$svc" || start_rc=$?
    if [ "$start_rc" -ne 0 ] && printf '%s\n' "$iw_last_sc_out" | grep -q '1060'; then
      if iw_sc_run "$wbin" create "$svc" type= kernel start= demand binPath= "$win_path"; then
        if [ -d "$stamp_dir" ] && [ ! -L "$stamp_dir" ] && [ ! -L "$path_stamp" ]; then
          printf '%s\n' "$want_entry" > "$path_stamp" 2>/dev/null || true
        fi
      fi
      iw_sc_run "$wbin" start "$svc" || true
    fi
  else
    if iw_sc_run "$wbin" query "$svc"; then
      # Fast-path: skip redundant sc config/start when already RUNNING.
      if printf '%s\n' "$iw_last_sc_out" | grep -q 'RUNNING'; then
        if [ ! -f "$path_stamp" ] && [ -d "$stamp_dir" ] && [ ! -L "$stamp_dir" ] && [ ! -L "$path_stamp" ]; then
          printf '%s\n' "$want_entry" > "$path_stamp" 2>/dev/null || true
        fi
        return 0
      fi
      # Only re-run sc config when service|binPath changed in this prefix.
      if [ "$prev_entry" != "$want_entry" ]; then
        if iw_sc_run "$wbin" config "$svc" binPath= "$win_path"; then
          if [ -d "$stamp_dir" ] && [ ! -L "$stamp_dir" ] && [ ! -L "$path_stamp" ]; then
            printf '%s\n' "$want_entry" > "$path_stamp" 2>/dev/null || true
          fi
        fi
      fi
    else
      if iw_sc_run "$wbin" create "$svc" type= kernel start= demand binPath= "$win_path"; then
        if [ -d "$stamp_dir" ] && [ ! -L "$stamp_dir" ] && [ ! -L "$path_stamp" ]; then
          printf '%s\n' "$want_entry" > "$path_stamp" 2>/dev/null || true
        fi
      fi
    fi
    iw_sc_run "$wbin" start "$svc" || true
  fi
  while [ "$i" -lt 25 ]; do
    if iw_sc_run "$wbin" query "$svc" && printf '%s\n' "$iw_last_sc_out" | grep -q 'RUNNING'; then
      return 0
    fi
    i=$((i + 1))
    if [ "$i" -le 10 ]; then
      cur_delay="$fast_poll_delay"
    else
      cur_delay="$poll_delay"
    fi
    [ "$i" -lt 25 ] && sleep "$cur_delay"
  done
  return 1
}

iw_crossarch_engine_sig() {
  [ -f "$kit/tools/digest.sh" ] && . "$kit/tools/digest.sh"
  local ca_bin="" opt_dll sig_files=()
  if [ -s "$iw_gptk4_ca_fw/Versions/A/CrossArchitecture" ]; then
    ca_bin="$iw_gptk4_ca_fw/Versions/A/CrossArchitecture"
  elif [ -s "$iw_gptk4_ca_fw/CrossArchitecture" ]; then
    ca_bin="$iw_gptk4_ca_fw/CrossArchitecture"
  fi
  sig_files=(
    "$iw_ca_overlay"
    "$iw_gptk4_dir/external/libd3dshared.dylib"
    "$iw_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
    "$iw_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll"
    "$iw_gptk4_dir/wine/aarch64-windows/dxgi.dll"
    "$iw_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
    "$iw_gptk4_dir/wine/aarch64-windows/d3d12.dll"
  )
  [ -n "$ca_bin" ] && sig_files+=("$ca_bin")
  for opt_dll in nvapi64.dll nvngx-on-metalfx.dll; do
    [ -f "$iw_gptk4_dir/wine/aarch64-windows/$opt_dll" ] && sig_files+=("$iw_gptk4_dir/wine/aarch64-windows/$opt_dll")
  done
  {
    printf '%s-ca-v1\n%s\n' "$game_id" "$iw_ca_wine_sha256"
    cat "$iw_gptk4_dir/VERSION" 2>/dev/null || true
    if declare -F sil_digest_files >/dev/null 2>&1; then
      sil_digest_files "${sig_files[@]}"
    else
      /usr/bin/shasum -a 256 "${sig_files[@]}"
    fi
  } | /usr/bin/openssl dgst -sha256 -r | awk '{print $1}'
}

iw_ensure_crossarch_engine() (
  set -euo pipefail
  iw_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  [ -f "$kit/tools/engine-swap.sh" ] && . "$kit/tools/engine-swap.sh"
  [ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh"
  declare -F sil_recover_engine >/dev/null 2>&1 && sil_recover_engine "$iw_ca_engine" || true

  local sig_expected stage="" top unix tar_file dl_cache="$home/cache/bo7-crossarch-downloads"
  local archive="${iw_ca_wine_version}.tar.xz"
  sig_expected=$(iw_crossarch_engine_sig)
  [[ "$sig_expected" =~ ^[0-9a-f]{64}$ ]] || die "Could not compute ${short_title} engine integrity signature."

  if [ -x "$iw_ca_engine/bin/wine" ] &&
     [ -x "$iw_ca_engine/bin/wineserver" ] &&
     [ -f "$iw_ca_engine/.sil-${game_id}-ca-sig" ] &&
     [ "$(cat "$iw_ca_engine/.sil-${game_id}-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     [ -d "$iw_ca_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ "$iw_ca_engine/lib/external/CrossArchitecture.framework" -ef "$iw_gptk4_ca_fw" ] &&
     [ "$iw_ca_engine/lib/external/D3DMetal.framework" -ef "$iw_gptk4_fw" ] &&
     [ "$iw_ca_engine/lib/wine/aarch64-unix/d3d12.so" -ef "$iw_gptk4_dir/external/libd3dshared.dylib" ] &&
     { [ ! -f "$iw_ca_engine/lib/wine/aarch64-unix/winebus.so" ] || ! declare -F sil_ca_winebus_has_sdl >/dev/null 2>&1 || sil_ca_winebus_has_sdl "$iw_ca_engine"; } &&
     { ! declare -F sil_ca_engine_layout_ok >/dev/null 2>&1 ||
       sil_ca_engine_layout_ok "$iw_ca_engine" "$home" "$iw_ca_wine_version" "$iw_ca_wine_sha256" "$iw_ca_overlay"; }; then
    return 0
  fi

  mkdir -p "$home/cache" "$iw_ca_cache"
  stage=$(mktemp -d "$iw_ca_engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  trap 'if [[ -n "${stage:-}" && "$stage" == "$iw_ca_engine".tmp.?????? ]]; then /bin/rm -rf "$stage"; fi' EXIT

  if declare -F sil_ca_stage_shared_engine >/dev/null 2>&1; then
    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for ${short_title}"
    top=$(sil_ca_stage_shared_engine "$home" "$dl_cache/$archive" "$iw_ca_cache/$archive" \
      "$iw_ca_wine_url" "$iw_ca_wine_version" "$iw_ca_wine_sha256" "$iw_ca_overlay" "$stage" \
      "Downloading Native ARM64 Wine Runtime") ||
      die "Failed to download or stage shared ARM64 Wine runtime for ${short_title}."
    unix="$top/lib/wine/aarch64-unix"
  else
    tar_file=$(sil_ca_ensure_wine_archive "$dl_cache/$archive" "$iw_ca_cache/$archive" \
      "$iw_ca_wine_url" "$iw_ca_wine_sha256" "Downloading Native ARM64 Wine Runtime" "$stage") ||
      die "Failed to download or verify signed ARM64 Wine runtime."

    step "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for ${short_title}"
    /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
    top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d -print -quit)
    [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

    unix="$top/lib/wine/aarch64-unix"
    cp -f "$unix/winebus.so" "$stage/winebus.so.stock" 2>/dev/null || true
    /bin/bash "$kit/tools/crossarch-overlay.sh" "$iw_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
    sil_ca_restore_sdl_winebus "$top" "$stage/winebus.so.stock"
  fi
  sil_ca_link_gptk4_runtime "$top" "$iw_gptk4_dir" || die "Could not stage GPTK 4 modules for ${short_title}."
  [ -x "$top/bin/wine" ] && [ -x "$top/bin/wineserver" ] && [ -s "$unix/d3d12.so" ] ||
    die "Incomplete ${short_title} CrossArchitecture runtime."
  printf '%s\n' "$sig_expected" > "$top/.sil-${game_id}-ca-sig"
  sil_ca_swap_engine "$iw_ca_engine" "$top" ".sil-${game_id}-ca-sig" bin/wine ||
    die "Could not finalize CrossArchitecture engine for ${short_title}."
)

iw_ensure_rosetta_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi
  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  sil_native_prepare "$base" "$iw_native_payload" "$iw_gptk4_dir" "$iw_native_engine" \
    ".sil-${game_id}-sig" "$short_title" || die "Could not prepare the ${short_title} Rosetta 2 engine."
}

iw_plan_display() {
  mem_gb=16; gpu_cores=16; pcores=8; chip_gen=1; gpu_tier=1
  if declare -F sil_dx12_detect_hw >/dev/null 2>&1; then
    sil_dx12_detect_hw 650
  fi
  cur_w=1920; cur_h=1080; cur_hz=60
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if declare -F sil_dx12_display_clear_stale >/dev/null 2>&1; then
    sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" if_killed
  fi
  if declare -F sil_dx12_display_current >/dev/null 2>&1; then
    sil_dx12_display_current "$dm_bin"
  fi
  local eff_dm custom_res
  eff_dm=$(iw_cfg_raw "STEAM_${P}_DISPLAY_MODE" "$(iw_cfg "DISPLAY_MODE" "${DISPLAY_MODE:-1}")")
  custom_res=$(iw_cfg "RES" "")
  target_res="none"; cfg_w="$cur_w"; cfg_h="$cur_h"
  if [ -n "$custom_res" ]; then
    target_res="$custom_res"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_dm" = "0" ]; then
    target_res="none"
  elif [ -x "$dm_bin" ]; then
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -lt 4 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    elif [ "$cur_w" -gt 3840 ]; then
      cfg_w=3840; cfg_h=2160
    fi
    target_res="$cfg_w $cfg_h"
  fi
  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ] && declare -F sil_dx12_display_plan >/dev/null 2>&1; then
    local plan_rc=0
    sil_dx12_display_plan "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "$short_title" "$cur_w" "$cur_h" || plan_rc=$?
    if [ "$plan_rc" -eq 2 ]; then
      target_res="none"; cfg_w="$cur_w"; cfg_h="$cur_h"
    elif [ "$plan_rc" -eq 0 ]; then
      case "${sil_plan_w:-}" in [1-9]*) cfg_w="$sil_plan_w" ;; esac
      case "${sil_plan_h:-}" in [1-9]*) cfg_h="$sil_plan_h" ;; esac
      target_res="$cfg_w $cfg_h"
    fi
  fi
}

iw_crossarch_metal() {
  local fast_ir m4opt_def=1 bounds_def=1 nan_def=0 drawables=3 raw_m4opt has_m4opt=0 raw_stage_bc raw_rm raw_vram_mb="" os_build
  local gptk_ver="" gptk_tag="" default_exe_ov="gotg.exe" ffn_def="" coh_def="" rgb32_def="" rtz_def=""
  local raw_fg="" m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  fast_ir=$(iw_cfg "D3DM_FAST_IR" "0")
  if [ "$fast_ir" != "0" ]; then
    bounds_def=0
  fi
  iw_eff_skip_tess=$(iw_cfg "SKIP_TESS" "0")
  raw_m4opt=$(iw_cfg "METAL4_OPT" "${SIL_METAL4_OPT:-$m4opt_def}")
  if [ "$raw_m4opt" != "0" ] && [ "${SIL_METAL4_OPT:-1}" != "0" ] && [ -f "$m4_opt_dylib" ]; then
    has_m4opt=1
  fi

  export D3DM_MTL4="$(iw_cfg "D3DM_MTL4" "1")"
  export D3DM_ENABLE_METALFX="$(iw_cfg "METALFX" "1")"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && [ -d "$iw_gptk4_dir/wine/aarch64-windows" ] &&
     [ ! -s "$iw_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    export D3DM_ENABLE_METALFX=0
    step "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX for this session."
  fi
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_NVNGX_PATH='C:\windows\system32'

  iw_eff_dlss_fg=0
  if [ "$D3DM_MTL4" = "1" ] && [ "$D3DM_ENABLE_METALFX" = "1" ]; then
    raw_fg=$(iw_cfg "DLSS_FG" "auto")
    case "$raw_fg" in
      1) iw_eff_dlss_fg=1 ;;
      0) iw_eff_dlss_fg=0 ;;
      *)
        if [ "${gpu_tier:-1}" -ge 3 ] && [ "${mem_gb:-16}" -ge 24 ]; then
          iw_eff_dlss_fg=1
        fi
        ;;
    esac
  fi

  if [ "${mem_gb:-16}" -le 12 ] && [ "$iw_eff_dlss_fg" != "1" ]; then drawables=2; else drawables=3; fi
  case "$(iw_cfg "CA_DRAWABLES" "$(iw_cfg "MAX_DRAWABLES" "")")" in
    2|3) drawables="$(iw_cfg "CA_DRAWABLES" "$(iw_cfg "MAX_DRAWABLES" "")")" ;;
  esac

  if [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ]; then
    # Universal M1-M5+ IW9 HDR/water/compute safety triad on MWII & MWIII:
    # - D3DM_FORCE_RTZ_TEXWRITE=1 (stops Wetwork FP16/R11G11B10F +Inf -> NaN bloom/water explosions;
    #   <0.5 ms HW RTZ on Apple7/8 M1-M2, SW F16 clamp on Apple9/10 M3-M5+; .rtz0/.rtz1 cache isolated).
    # - D3DM_SAMPLE_NAN_TO_ZERO=1 + D3DM_FLUSH_POS_INF_TO_NAN=1 across ALL M1-M5+ (never nan=0,0 on M1),
    #   preserving Apple's mandatory full-stage sample-NaN zeroing on M1-M4 (Apple7/8/9) and M5+ HW guard
    #   (SIL_SAMPLE_NAN_STAGE_MASK unset by default; explicit opt-in via <P>_SAMPLE_NAN_STAGE_MASK=<mask>
    #   with .snm<hex> cache isolation).
    # - D3DM_SUPPORT_RGB32_TYPED_BUFFERS=1 (prevents silent 1/3-stride R32G32B32 corruption;
    #   .rgb0/.rgb1 cache isolated).
    # - When has_m4opt=1: UnknownApp ${P}-native-opt + SIL_IR_FLUSH_FRAG_NAN=1 + CS-only
    #   SIL_IR_COHERENT_MASK=0x100 + CS-only SIL_BC_STAGE_MASK=0x100.
    # - When has_m4opt=0 (opt-out or dylib absent): fail closed to gotg.exe + full-stage bc=1/nan=1,1
    #   + rgb32=1 + rtz=1 (unless FAST_IR=1), cleanly unsetting all SIL_* m4opt vars.
    if [ "$fast_ir" = "0" ]; then
      nan_def=1
      rgb32_def="1"
      rtz_def="1"
    else
      nan_def=0
      rgb32_def="0"
      rtz_def="0"
    fi
    if [ "$has_m4opt" = "1" ]; then
      default_exe_ov="${P}-native-opt"
      ffn_def="1"
      coh_def="0x100"
    fi
  else
    if [ "$fast_ir" = "0" ]; then
      nan_def=1
    fi
  fi

  export D3DM_BOUNDS_CHECK="$(iw_cfg "D3DM_BOUNDS_CHECK" "$bounds_def")"
  export D3DM_SAMPLE_NAN_TO_ZERO="$(iw_cfg "D3DM_SAMPLE_NAN_TO_ZERO" "$nan_def")"
  export D3DM_FLUSH_POS_INF_TO_NAN="$(iw_cfg "D3DM_FLUSH_POS_INF_TO_NAN" "$nan_def")"
  export D3DM_POSITION_INVARIANCE="$(iw_cfg "D3DM_POSITION_INVARIANCE" "0")"
  local raw_rgb32 raw_rtz
  raw_rgb32=$(iw_cfg "D3DM_RGB32_TYPED_BUFFERS" "$(iw_cfg "D3DM_SUPPORT_RGB32_TYPED_BUFFERS" "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-$rgb32_def}")")
  case "$raw_rgb32" in
    0|1) export D3DM_SUPPORT_RGB32_TYPED_BUFFERS="$raw_rgb32" ;;
    *)   unset D3DM_SUPPORT_RGB32_TYPED_BUFFERS ;;
  esac
  raw_rtz=$(iw_cfg "D3DM_FORCE_RTZ_TEXWRITE" "${D3DM_FORCE_RTZ_TEXWRITE:-$rtz_def}")
  case "$raw_rtz" in
    0|1) export D3DM_FORCE_RTZ_TEXWRITE="$raw_rtz" ;;
    *)   unset D3DM_FORCE_RTZ_TEXWRITE ;;
  esac
  export D3DM_EXE_OVERRIDE="$(iw_cfg "D3DM_EXE_OVERRIDE" "$default_exe_ov")"
  export WINE_METAL_MAX_DRAWABLES="$drawables"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$iw_ca_engine/lib/external/libd3dshared.dylib"

  iw_eff_stage_bc=0
  iw_eff_rm=""
  iw_eff_vram_cap=""
  if [ -n "${iw_auto_cap_fix:-}" ] && [ "${SIL_CAP_FIX:-}" = "$iw_auto_cap_fix" ]; then
    unset SIL_CAP_FIX
  fi
  if [ -n "${iw_auto_eft_w3d:-}" ] && [ "${SIL_EFT_W3D_FIX:-}" = "$iw_auto_eft_w3d" ]; then
    unset SIL_EFT_W3D_FIX
  fi
  iw_eff_cap_fix=0
  iw_eff_eft_w3d=0
  iw_auto_cap_fix=""
  iw_auto_eft_w3d=""
  local had_sil_cap=0 had_sil_eft=0
  [ -n "${SIL_CAP_FIX+x}" ] && had_sil_cap=1
  [ -n "${SIL_EFT_W3D_FIX+x}" ] && had_sil_eft=1
  if [ -f "$m4_opt_dylib" ]; then
    local raw_cap_fix="" raw_eft_w3d="" ir_root="${iw_ca_engine:-}"
    raw_cap_fix=$(iw_cfg "CAP_FIX" "${SIL_CAP_FIX:-1}")
    case "$raw_cap_fix" in
      0|off|OFF|disabled|DISABLED) iw_eff_cap_fix=0 ;;
      *)                           iw_eff_cap_fix=1 ;;
    esac
    export SIL_CAP_FIX="$iw_eff_cap_fix"
    [ "$had_sil_cap" = "0" ] && iw_auto_cap_fix="$iw_eff_cap_fix"

    if { [ -z "$ir_root" ] || [ ! -e "$ir_root/lib/external/D3DMetal.framework" ]; } &&
       [ -n "${iw_gptk4_dir:-}" ] && [ -e "${iw_gptk4_dir}/D3DMetal.framework" ]; then
      ir_root="$iw_gptk4_dir"
    fi
    if declare -F sil_dx12_ir_converter_uuid_matches >/dev/null 2>&1 &&
       sil_dx12_ir_converter_uuid_matches "$ir_root"; then
      raw_eft_w3d=$(iw_cfg "EFT_W3D_FIX" "${SIL_EFT_W3D_FIX:-1}")
      case "$raw_eft_w3d" in
        0|off|OFF|disabled|DISABLED) iw_eff_eft_w3d=0 ;;
        *)                           iw_eff_eft_w3d=1 ;;
      esac
      export SIL_EFT_W3D_FIX="$iw_eff_eft_w3d"
      [ "$had_sil_eft" = "0" ] && iw_auto_eft_w3d="$iw_eff_eft_w3d"
    else
      iw_eff_eft_w3d=0
      [ "$had_sil_eft" = "0" ] && iw_auto_eft_w3d="0"
      export SIL_EFT_W3D_FIX=0
    fi
  else
    [ "$had_sil_cap" = "0" ] && iw_auto_cap_fix="0"
    [ "$had_sil_eft" = "0" ] && iw_auto_eft_w3d="0"
    export SIL_CAP_FIX=0
    export SIL_EFT_W3D_FIX=0
  fi
  if [ "$has_m4opt" = "1" ]; then
    raw_stage_bc=$(iw_cfg "STAGE_BC" "${SIL_STAGE_BC:-1}")
    if [ "$D3DM_BOUNDS_CHECK" != "0" ] && [ "$raw_stage_bc" != "0" ]; then
      iw_eff_stage_bc=1
      export SIL_STAGE_BC=1
      export SIL_BC_STAGE_MASK="$(iw_cfg "BC_STAGE_MASK" "${SIL_BC_STAGE_MASK:-0x100}")"
    else
      export SIL_STAGE_BC=0
      unset SIL_BC_STAGE_MASK
    fi
    local raw_ffn raw_coh raw_uat raw_rsc raw_snm
    raw_ffn=$(iw_cfg "IR_FLUSH_FRAG_NAN" "${SIL_IR_FLUSH_FRAG_NAN:-$ffn_def}")
    case "$raw_ffn" in
      0|1) export SIL_IR_FLUSH_FRAG_NAN="$raw_ffn" ;;
      *)   unset SIL_IR_FLUSH_FRAG_NAN ;;
    esac
    raw_coh=$(iw_cfg "IR_COHERENT_MASK" "${SIL_IR_COHERENT_MASK:-$coh_def}")
    case "$raw_coh" in
      ''|off|OFF|default|DEFAULT|all|ALL)
        unset SIL_IR_COHERENT_MASK
        ;;
      *)
        export SIL_IR_COHERENT_MASK="$raw_coh"
        ;;
    esac
    raw_uat=$(iw_cfg "IR_UNALIGNED_TYPED" "${SIL_IR_UNALIGNED_TYPED:-}")
    case "$raw_uat" in
      0|1) export SIL_IR_UNALIGNED_TYPED="$raw_uat" ;;
      *)   unset SIL_IR_UNALIGNED_TYPED ;;
    esac
    raw_rsc=$(iw_cfg "IR_REDUCE_SINCOS" "${SIL_IR_REDUCE_SINCOS:-}")
    case "$raw_rsc" in
      0|1) export SIL_IR_REDUCE_SINCOS="$raw_rsc" ;;
      *)   unset SIL_IR_REDUCE_SINCOS ;;
    esac
    raw_snm=$(iw_cfg "SAMPLE_NAN_STAGE_MASK" "${SIL_SAMPLE_NAN_STAGE_MASK:-}")
    case "$raw_snm" in
      ''|off|OFF|unset|UNSET|auto|AUTO|disabled|DISABLED)
        unset SIL_SAMPLE_NAN_STAGE_MASK
        ;;
      *)
        export SIL_SAMPLE_NAN_STAGE_MASK="$raw_snm"
        ;;
    esac
    if [ "$D3DM_ENABLE_METALFX" != "0" ]; then
      raw_rm=$(iw_cfg "MTLFX_REACTIVE_MODE" "${SIL_MTLFX_REACTIVE_MODE:-0}")
      case "$raw_rm" in
        0|1|2) iw_eff_rm="$raw_rm"; export SIL_MTLFX_REACTIVE_MODE="$raw_rm" ;;
        auto|AUTO) iw_eff_rm="0"; export SIL_MTLFX_REACTIVE_MODE="0" ;;
        *) unset SIL_MTLFX_REACTIVE_MODE ;;
      esac
    else
      unset SIL_MTLFX_REACTIVE_MODE
    fi
    raw_vram_mb=$(iw_cfg "VRAM_BUDGET_MB" "${SIL_VRAM_BUDGET_MB:-}")
    if [ -z "$raw_vram_mb" ]; then
      if [ "${mem_gb:-16}" -le 12 ]; then raw_vram_mb="3584"
      elif [ "${mem_gb:-16}" -le 16 ]; then raw_vram_mb="6144"
      elif [ "${mem_gb:-16}" -le 20 ]; then raw_vram_mb="8192"
      fi
    fi
    case "$raw_vram_mb" in
      ''|0|off|OFF|*[!0-9]*) unset SIL_VRAM_BUDGET_MB DX12_FAKE_VRAM_MB ;;
      *)
        if [ "$raw_vram_mb" -ge 2048 ] && [ "$raw_vram_mb" -le 131072 ]; then
          iw_eff_vram_cap="$raw_vram_mb"
          export SIL_VRAM_BUDGET_MB="$raw_vram_mb"
          export DX12_FAKE_VRAM_MB="$raw_vram_mb"
        else
          unset SIL_VRAM_BUDGET_MB DX12_FAKE_VRAM_MB
        fi
        ;;
    esac
  else
    unset SIL_STAGE_BC SIL_BC_STAGE_MASK SIL_IR_FLUSH_FRAG_NAN SIL_IR_COHERENT_MASK \
          SIL_IR_UNALIGNED_TYPED SIL_IR_REDUCE_SINCOS SIL_SAMPLE_NAN_STAGE_MASK \
          SIL_MTLFX_REACTIVE_MODE SIL_VRAM_BUDGET_MB DX12_FAKE_VRAM_MB
  fi

  local cache_suffix="io.siliconium.${game_id}.crossarch.mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}.nan${D3DM_SAMPLE_NAN_TO_ZERO}${D3DM_FLUSH_POS_INF_TO_NAN}"
  if [ "$iw_eff_stage_bc" = 1 ]; then
    local eff_sbm_tag="100"
    if [ -n "${SIL_BC_STAGE_MASK:-}" ] && declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
      eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
      [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
    fi
    cache_suffix="${cache_suffix}.sbm${eff_sbm_tag}"
  fi
  if [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}" ]; then
    local eff_snm_tag=""
    if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
      eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
    fi
    [ -n "$eff_snm_tag" ] || eff_snm_tag=$(printf '%s' "${SIL_SAMPLE_NAN_STAGE_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
    [ -n "$eff_snm_tag" ] && cache_suffix="${cache_suffix}.snm${eff_snm_tag}"
  fi
  if [ "${D3DM_POSITION_INVARIANCE:-0}" != "0" ]; then
    cache_suffix="${cache_suffix}.pi${D3DM_POSITION_INVARIANCE}"
  fi
  if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
    local eff_coh_tag=""
    if declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
      eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
    fi
    [ -n "$eff_coh_tag" ] || eff_coh_tag=$(printf '%s' "${SIL_IR_COHERENT_MASK#0[xX]}" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z' | LC_ALL=C /usr/bin/tr -cd 'a-z0-9' | /usr/bin/cut -c1-16)
    [ -n "$eff_coh_tag" ] && cache_suffix="${cache_suffix}.coh${eff_coh_tag}"
  fi
  case "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-}" in
    0|1) cache_suffix="${cache_suffix}.rgb${D3DM_SUPPORT_RGB32_TYPED_BUFFERS}" ;;
  esac
  case "${D3DM_FORCE_RTZ_TEXWRITE:-}" in
    0|1) cache_suffix="${cache_suffix}.rtz${D3DM_FORCE_RTZ_TEXWRITE}" ;;
  esac
  case "${SIL_IR_FLUSH_FRAG_NAN:-}" in
    0|1) cache_suffix="${cache_suffix}.ffn${SIL_IR_FLUSH_FRAG_NAN}" ;;
  esac
  case "${SIL_IR_UNALIGNED_TYPED:-}" in
    0|1) cache_suffix="${cache_suffix}.ut${SIL_IR_UNALIGNED_TYPED}" ;;
  esac
  case "${SIL_IR_REDUCE_SINCOS:-}" in
    0|1) cache_suffix="${cache_suffix}.rs${SIL_IR_REDUCE_SINCOS}" ;;
  esac
  if [ "${iw_eff_eft_w3d:-0}" = "1" ]; then
    cache_suffix="${cache_suffix}.eft1"
  fi
  if [ "${iw_eff_skip_tess:-0}" = "1" ]; then
    cache_suffix="${cache_suffix}.stess1"
  fi
  if [ "$D3DM_EXE_OVERRIDE" != "gotg.exe" ]; then
    local ov_tag="" ov_hash=""
    ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    cache_suffix="${cache_suffix}.ov${ov_tag:-custom}_${ov_hash}"
  fi
  gptk_ver=$(iw_gptk4_version)
  if [ -n "$gptk_ver" ]; then
    gptk_tag=$(printf '%s' "${gptk_ver#D3DMetal-}" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-16)
    [ -n "$gptk_tag" ] && cache_suffix="${cache_suffix}.g${gptk_tag}"
  fi
  os_build=$(iw_os_build)
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$(iw_cfg "CACHE_SUFFIX" "$cache_suffix")"
  iw_prune_stale_metal_caches "$DIRHELPER_USER_DIR_SUFFIX" "$os_build" "$gptk_tag"
}

# Keep IW9 game-side shadercache/ppsod.dat synchronized with the active Metal 4
# shaders.cache directory so OS/GPTK/IR-flag updates or cache clears never leave
# a stale ppsod.dat that makes MWII/MWIII skip Main Menu shader preloading and
# suffer on-the-fly cold shader compilation micro-stutters on every new zone.
iw_sync_shadercache() {   # [iw_log]
  [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ] || return 0
  [ "$(iw_cfg "SYNC_SHADERCACHE" "${SIL_SYNC_SHADERCACHE:-1}")" != "0" ] || return 0
  local log_file=${1:-} sc_dir="" prev_dir="" ppsod="" marker="" prev_suffix=""
  local cache_root="" mtl_sc="" d stage_bin="" ver_bin="" stage_sz=0 ver_mt=0 ppsod_mt=0 reason=""
  [ -n "${iw_exe_dir:-}" ] && [ -d "$iw_exe_dir" ] && [ ! -L "$iw_exe_dir" ] || return 0
  [ -n "${iw_exe_name:-}" ] && [ -n "${DIRHELPER_USER_DIR_SUFFIX:-}" ] || return 0

  sc_dir="$iw_exe_dir/shadercache"
  prev_dir="${sc_dir}.sil-prev"
  ppsod="$sc_dir/ppsod.dat"
  marker="$sc_dir/.sil-metal-cache-suffix"

  [ ! -L "$sc_dir" ] && [ ! -L "$ppsod" ] && [ ! -L "$marker" ] && [ ! -L "$prev_dir" ] || return 0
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

  mtl_sc="$cache_root/$DIRHELPER_USER_DIR_SUFFIX/d3dm/$iw_exe_name/shaders.cache"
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

  if [ -n "$prev_suffix" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
    reason="Metal cache profile changed"
  elif [ -z "$stage_bin" ]; then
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

  if [ -z "$reason" ]; then
    if [ -w "$sc_dir" ] && [ "$prev_suffix" != "$DIRHELPER_USER_DIR_SUFFIX" ]; then
      printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    fi
    return 0
  fi

  [ -w "$iw_exe_dir" ] && [ -w "$sc_dir" ] || return 0
  if [ -d "$prev_dir" ] && [ ! -L "$prev_dir" ]; then
    /bin/rm -rf -- "$prev_dir" 2>/dev/null || return 0
  elif [ -e "$prev_dir" ]; then
    return 0
  fi
  if /bin/mv "$sc_dir" "$prev_dir" 2>/dev/null; then
    mkdir -p "$sc_dir" 2>/dev/null || true
    printf '%s\n' "$DIRHELPER_USER_DIR_SUFFIX" > "$marker" 2>/dev/null || true
    step "Synced ${short_title} shader cache (${reason}) — allow Main Menu shader preloading to reach 100% for smooth zone transitions."
    if [ -n "$log_file" ] && [ ! -L "$log_file" ]; then
      printf '%s NOTE: Synced %s shadercache (%s -> %s); stashed stale ppsod.dat in shadercache.sil-prev\n' \
        "$(date +%FT%T)" "$short_title" "$reason" "$DIRHELPER_USER_DIR_SUFFIX" >> "$log_file" 2>/dev/null || true
    fi
  fi
}

iw_rosetta_metal() {
  local mtl4_def=0 guard_def=0 fast_ir os_build
  [ "$(iw_macos_major)" -ge 27 ] && [ "${mem_gb:-16}" -gt 16 ] && mtl4_def=1
  [ "${chip_gen:-1}" -ge 2 ] && guard_def=1
  fast_ir=$(iw_cfg "D3DM_FAST_IR" "0")
  [ "$fast_ir" != "0" ] && guard_def=0
  export D3DM_MTL4="$(iw_cfg "D3DM_MTL4" "$mtl4_def")"
  export D3DM_BOUNDS_CHECK="$(iw_cfg "D3DM_BOUNDS_CHECK" "$guard_def")"
  export D3DM_SAMPLE_NAN_TO_ZERO="$(iw_cfg "D3DM_SAMPLE_NAN_TO_ZERO" "$guard_def")"
  export D3DM_FLUSH_POS_INF_TO_NAN="$(iw_cfg "D3DM_FLUSH_POS_INF_TO_NAN" "$guard_def")"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="$(iw_cfg "METALFX" "1")"
  export D3DM_NVNGX_PATH='C:\windows\system32'
  local drawables_def=2
  [ "$game_id" = "vanguard" ] && drawables_def=3
  export WINE_METAL_MAX_DRAWABLES="$(iw_cfg "MAX_DRAWABLES" "$drawables_def")"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$iw_gptk4_dir/external/libd3dshared.dylib"
  unset D3DM_EXE_OVERRIDE
  local cache_suffix="io.siliconium.${game_id}.rosetta.mtl${D3DM_MTL4}.bc${D3DM_BOUNDS_CHECK}.nan${D3DM_SAMPLE_NAN_TO_ZERO}${D3DM_FLUSH_POS_INF_TO_NAN}"
  os_build=$(iw_os_build)
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
}

iw_warn_mwii_repack_dll_mismatch() {   # [iw_log]
  [ "$game_id" = "mwii" ] || return 0
  case "$(printf '%s' "${iw_exe_name:-}" | tr '[:upper:]' '[:lower:]')" in
    cod22-cod.exe) ;;
    *) return 0 ;;
  esac
  local log_file=${1:-} d_dll="" gse_dll="" msg=""
  d_dll=$(iw_find_file_ci "${iw_exe_dir:-$iw_dir}" "discord_game_sdk.dll" 2>/dev/null || true)
  [ -z "$d_dll" ] && d_dll=$(iw_find_file_ci "$iw_dir" "discord_game_sdk.dll" 2>/dev/null || true)
  gse_dll=$(iw_find_file_ci "${iw_exe_dir:-$iw_dir}" "steam_api64_GSE.dll" 2>/dev/null || true)
  [ -z "$gse_dll" ] && gse_dll=$(iw_find_file_ci "$iw_dir" "steam_api64_GSE.dll" 2>/dev/null || true)
  [ -n "$d_dll" ] && [ -f "$d_dll" ] && [ ! -L "$d_dll" ] || return 0
  [ -n "$gse_dll" ] && [ -f "$gse_dll" ] && [ ! -L "$gse_dll" ] || return 0
  if LC_ALL=C grep -qa '\.themida' "$d_dll" 2>/dev/null &&
     ! LC_ALL=C grep -qa '\.r4v3n' "$d_dll" 2>/dev/null; then
    msg="Warning: discord_game_sdk.dll in your Modern Warfare II folder is a mismatched May 2025 Themida DLL (not the .r4v3n cod22-cod.exe patcher alongside steam_api64_GSE.dll); SteamAPI_Init() may exit unless replaced with the matching .r4v3n discord_game_sdk.dll."
    step "$msg"
    if [ -n "$log_file" ] && [ ! -L "$log_file" ]; then
      printf 'WARNING: %s\n' "$msg" >> "$log_file" 2>/dev/null || true
    fi
  fi
  return 0
}

iw_write_reg() {   # <reg_file> <is_crossarch:0|1>
  local reg_file=$1 is_ca=$2
  {
    printf 'Windows Registry Editor Version 5.00\n\n'
    if [ "$is_ca" = 1 ]; then
      printf '[HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Wow64\\amd64]\n'
      printf '@="libcrossarchitecture.dll"\n\n'
    fi
    if [ "$game_id" = "vanguard" ]; then
      # Isolate user32!GetSystemMetrics relay stub so winemac.drv internal calls
      # during GPTK 4 dxgi.dll DllMain do not prematurely trigger Themida-packed
      # offline DLL hooks (discord_game_sdk.dll) before the game unpacks.
      printf '[HKEY_CURRENT_USER\\Software\\Wine\\Debug]\n'
      printf '"RelayInclude"="user32.GetSystemMetrics"\n\n'
    fi
    if [ "$game_id" = "mwii" ]; then
      # Actively purge any persisted RelayInclude from prefix-mwii-crossarch/user.reg:
      # Wine's user32 relay thunk trips MWII sp22 Arxan integrity checks (~PEB poisoning).
      printf '[HKEY_CURRENT_USER\\Software\\Wine\\Debug]\n'
      printf '"RelayInclude"=-\n\n'
      printf '[-HKEY_CURRENT_USER\\Software\\Valve\\Steam\\ActiveProcess]\n\n'
    fi
    cat <<'REG'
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
"ucrtbase"="builtin"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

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
  } > "$reg_file"
}

iw_reap_crash_handlers() {
  local pids="" pid default_home=0
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  pids=$(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk \
    -v pfx="$iw_ca_prefix" -v npfx="$iw_native_prefix" \
    -v link="$link_name" -v gid="$game_id" -v def="$default_home" '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|iw-dx12\.sh/) next
      if (low !~ /(codcrashhandler|vanguardcrashhandler|bootstrappercrashhandler|crashlogsgenerator|reportcodbug|werfault)\.exe/) next
      if ((pfx != "" && index(low, tolower(pfx)) > 0) ||
          (npfx != "" && index(low, tolower(npfx)) > 0) ||
          (def == 1 && (index(low, "c:\\" link "\\") > 0 ||
                        index(low, "prefix-" gid "-crossarch") > 0 ||
                        index(low, "prefix-" gid "-native") > 0))) {
        print pid
      }
    }' || true)
  for pid in $pids; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] && kill -TERM "$pid" 2>/dev/null || true
  done
}

iw_stop() {
  local p dm_bin gpctl drv_name="" lock_pid="" child_pid default_home=0
  for p in "$iw_ca_prefix" "$iw_native_prefix" "$home/cache" "$iw_ca_cache" "$iw_native_cache" \
           "$iw_ca_engine" "$iw_ca_engine/bin" "$iw_ca_engine/bin/wineserver"; do
    [ ! -L "$p" ] || exit 1
  done
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1

  if [ -f "$iw_ca_cache/launch.pid" ] && [ ! -L "$iw_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$iw_ca_cache/launch.pid" 2>/dev/null || true)
    if [ -n "$lock_pid" ] && [ "$lock_pid" != "$$" ] && kill -0 "$lock_pid" 2>/dev/null; then
      for child_pid in $(/bin/ps -axo pid=,ppid= 2>/dev/null | LC_ALL=C awk -v root="$lock_pid" '
        { kids[$2] = kids[$2] " " $1 }
        END {
          q[1] = root; head = 1; tail = 1
          while (head <= tail) {
            cur = q[head++]
            n = split(kids[cur], arr, " ")
            for (i = 1; i <= n; i++) if (arr[i] != "") { print arr[i]; q[++tail] = arr[i] }
          }
        }' || true); do
        [ -n "$child_pid" ] && [ "$child_pid" != "$$" ] && kill -TERM "$child_pid" 2>/dev/null || true
      done
      kill -TERM "$lock_pid" 2>/dev/null || true
    fi
  fi

  if [ "$default_home" = 1 ]; then
    pkill -TERM -if "$pkill_pat" 2>/dev/null || true
  fi

  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if declare -F sil_dx12_display_restore >/dev/null 2>&1; then
    if sil_dx12_display_should_restore_on_stop "$home"; then
      sil_dx12_display_restore "$dm_bin" "$gpctl" "$home" "$kit" "" 1 1
    fi
  elif [ "$default_home" = 1 ] || [ -n "${SIL_DISPLAYMODE_BIN:-}" ] || [ -f "$home/logs/displaymode.log" ]; then
    [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
    if [ -x "$dm_bin" ]; then
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  fi

  iw_reap_crash_handlers

  if [ -f "$iw_ca_cache/driver.name" ] && [ ! -L "$iw_ca_cache/driver.name" ]; then
    drv_name=$(tr -d '\r\n' < "$iw_ca_cache/driver.name" 2>/dev/null || true)
  fi

  if [ -d "$iw_ca_prefix" ] && [ -x "$iw_ca_engine/bin/wineserver" ]; then
    if [ -n "$drv_name" ] && [ -x "$iw_ca_engine/bin/wine" ]; then
      WINEPREFIX="$iw_ca_prefix" WINESERVER="$iw_ca_engine/bin/wineserver" \
        WINEDLLPATH="$iw_ca_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$iw_ca_engine/bin/wine" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    WINEPREFIX="$iw_ca_prefix" iw_stop_wineserver "$iw_ca_engine/bin/wineserver"
    iw_documents_and_cleanup "$iw_ca_prefix" cleanup
  fi

  if [ -d "$iw_native_prefix" ]; then
    local n_ws=""
    if [ -x "$iw_native_engine/bin/wineserver" ]; then
      n_ws="$iw_native_engine/bin/wineserver"
    elif [ -x "$home/engine/bin/wineserver" ]; then
      n_ws="$home/engine/bin/wineserver"
    fi
    if [ -n "$drv_name" ] && [ -x "$iw_native_engine/lib/wine/x86_64-unix/wine" ] && [ -n "$n_ws" ]; then
      WINEPREFIX="$iw_native_prefix" WINESERVER="$n_ws" \
        WINEDLLPATH="$iw_native_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n" \
        "$iw_native_engine/lib/wine/x86_64-unix/wine" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    [ -n "$n_ws" ] && WINEPREFIX="$iw_native_prefix" iw_stop_wineserver "$n_ws"
    iw_documents_and_cleanup "$iw_native_prefix" cleanup
  fi
  rm -f "$iw_ca_cache/driver.name" 2>/dev/null || true

  local own_var="OWN_${P}_DIR"
  local gdir="${!own_var:-}"
  if [ -n "$gdir" ] && [ ! -L "$gdir" ] && [ -d "$gdir" ]; then
    iw_clear_locks "$gdir" "$gdir/sp22" "$gdir/sp23" "$gdir/_retail_" "$gdir/Call of Duty" "$gdir/CODV/Call of Duty"
  fi

  if [ -f "$iw_ca_cache/launch.pid" ] && [ ! -L "$iw_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$iw_ca_cache/launch.pid" 2>/dev/null || true)
    if [ -z "$lock_pid" ] || ! kill -0 "$lock_pid" 2>/dev/null; then
      rm -f "$iw_ca_cache/launch.pid" 2>/dev/null || true
    fi
  fi
}

iw_launch_crossarch() {
  iw_ensure_crossarch_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine."
  [ -f "$kit/tools/digest.sh" ] && . "$kit/tools/digest.sh"
  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  iw_prefix_dirs_safe "$iw_ca_prefix" || die "Unsafe ${short_title} CrossArchitecture prefix layout."
  mkdir -p "$iw_ca_prefix" "$iw_ca_cache" "$iw_logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS SteamAppId SteamGameId

  wine_bin="$iw_ca_engine/bin/wine"
  export PATH="$iw_ca_engine/bin:$PATH"
  export WINEPREFIX="$iw_ca_prefix"
  export WINESERVER="$iw_ca_engine/bin/wineserver"
  export WINEDLLPATH="$iw_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC="$(iw_cfg "ESYNC" "1")"
  export WINEMSYNC="$(iw_cfg "MSYNC" "1")"
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$iw_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  local boot_log="$home/logs/${game_id}-crossarch-wineboot.log"
  local prefix_fresh=0
  if [ ! -f "$iw_ca_prefix/system.reg" ] || [ ! -d "$iw_ca_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    step "Preparing isolated Native ARM64 CrossArchitecture prefix for ${game_title} (one-time setup)"
    : > "$boot_log"
    if iw_prefix_wineserver_alive "$iw_ca_prefix" "$WINESERVER"; then
      iw_stop_wineserver "$WINESERVER"
    fi
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init </dev/null >> "$boot_log" 2>&1 ||
      die "Failed to initialize ${short_title} CrossArchitecture Wine prefix (see logs/$(basename -- "$boot_log"))."
    "$WINESERVER" -w </dev/null >> "$boot_log" 2>&1 || true
  fi

  iw_prefix_dirs_safe "$iw_ca_prefix" || die "Unsafe ${short_title} CrossArchitecture prefix layout."
  iw_documents_and_cleanup "$iw_ca_prefix" prepare

  local game_link="$iw_ca_prefix/drive_c/${link_name}"
  [ ! -e "$game_link" ] || [ -L "$game_link" ] || die "The ${short_title} drive mapping (drive_c/${link_name}) is occupied."
  ln -sfn "$iw_dir" "$game_link"

  local sys32="$iw_ca_prefix/drive_c/windows/system32"
  local syswow64="$iw_ca_prefix/drive_c/windows/syswow64"
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src dll bn
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe \
                  ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$iw_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    iw_sync_module "$mod_src" "$sys32/$mod_name" || die "Could not synchronize $mod_name in ${short_title}'s ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$iw_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    iw_sync_module "$mod_src" "$sys32/drivers/$mod_name" || die "Could not synchronize drivers/$mod_name in ${short_title}'s ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ -f "$iw_ca_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    iw_sync_module "$iw_ca_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll" ||
      die "Could not synchronize 32-bit bcrypt.dll in ${short_title}'s ARM64 prefix."
  fi
  for dll in "$iw_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    iw_sync_module "$dll" "$sys32/$bn" || die "Could not synchronize $bn in ${short_title}'s ARM64 prefix."
  done
  if [ -f "$iw_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      iw_sync_module "$iw_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn" ||
        die "Could not synchronize $bn in ${short_title}'s ARM64 prefix."
    done
  fi

  local reg_file="$iw_ca_prefix/drive_c/${game_id}-crossarch.reg"
  local reg_stamp="$iw_ca_prefix/.sil-${game_id}-ca-reg-sig"
  iw_write_reg "$reg_file" 1
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$iw_ca_prefix"; then
    step "Repairing ${short_title} Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$iw_ca_prefix" "$wine_bin" "$WINESERVER" "$boot_log" "$reg_stamp" ||
      die "Failed to repair ${short_title} Wine controller services (see logs/$(basename -- "$boot_log"))."
  fi
  local reg_sig reg_rc=1 reg_try
  if declare -F sil_digest_files >/dev/null 2>&1 && [ -f "$iw_ca_engine/lib/wine/aarch64-unix/ntdll.so" ]; then
    reg_sig=$(sil_digest_files "$reg_file" "$iw_ca_engine/lib/wine/aarch64-unix/ntdll.so")
  else
    reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" | awk '{print $1}')
  fi
  if [ "$(cat "$reg_stamp" 2>/dev/null || true)" != "$reg_sig" ]; then
    for reg_try in 1 2 3; do
      reg_rc=0
      iw_start_ca_wineserver "$WINESERVER"
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >> "$boot_log" 2>&1 || reg_rc=$?
      [ "$reg_rc" -eq 0 ] && break
      iw_stop_wineserver "$WINESERVER"
      sleep 0.5
    done
    rm -f "$reg_file"
    [ "$reg_rc" -eq 0 ] || die "${short_title} CrossArchitecture registry setup failed (exit $reg_rc)."
    printf '%s\n' "$reg_sig" > "$reg_stamp" || true
    iw_stop_wineserver "$WINESERVER"
  else
    rm -f "$reg_file"
  fi

  iw_plan_display
  iw_crossarch_metal
  iw_tune_mwii_config "$iw_ca_prefix"
  iw_tune_mwiii_config "$iw_ca_prefix"
  iw_ensure_mwiii_language
  iw_tune_vanguard_config "$iw_ca_prefix"
  iw_sync_primary_monitor "$iw_ca_prefix"

  iw_clear_locks "$iw_dir" "$iw_exe_dir"

  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
    if declare -F sil_dx12_display_hold >/dev/null 2>&1; then
      sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "$short_title" "$$" wh
    else
      dm_switched=1
      env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" "$cfg_w" "$cfg_h" $$ >> "$home/logs/displaymode.log" 2>&1 &
      dm_pid=$!
    fi
  fi

  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 && sil_ca_setup_controller_env
  if iw_prefix_wineserver_alive "$iw_ca_prefix" "$WINESERVER"; then
    iw_stop_wineserver "$WINESERVER"
  fi
  iw_start_ca_wineserver "$WINESERVER"

  # Prepare CrossArch interposer ABI & optional driver-host mode BEFORE starting
  # the kernel anti-cheat service so services.exe -> winedevice-ec.exe inherits
  # SIL_CROSSARCH_DRV_HOST=1 (required by Vanguard's geirdriful.sys DR0..DR7 CFF).
  local ca_nop_dylib="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  local iw_dyld="" ca_abi="" use_ca_nop=0 use_reflex=0 use_ds=0 use_sc=0 use_m4opt=0
  local eff_sc_cap eff_mic eff_reflex_sleep eff_ca_ss eff_ca_dbg eff_bink eff_oodle eff_skip_tess
  local eff_rwx_elide eff_drv_host drv_host_def=0 eff_disable_overlay eff_reflex_jit_depth eff_reflex_jit
  local eff_perf_tune eff_dismiss_optimal eff_ntqit_fast eff_syscall_fast eff_async_key_guard eff_fs_promote
  local eff_arm64_crt eff_skip_vulkan eff_skip_xess eff_overlay_nodx12 eff_reflex_metal_tap=""
  local bink_def=0 oodle_def=0 fast_ca_def=0 syscall_fast_def=0 fs_promote_def=1 crt_def=0 vk_def=0 xess_def=0 ov_nodx12_def=0
  if [ "$game_id" = "vanguard" ] || [ "$game_id" = "mwii" ]; then
    drv_host_def=1
  fi
  if [ "$game_id" = "mwii" ] || [ "$game_id" = "mwiii" ]; then
    bink_def=1
    oodle_def=1
    syscall_fast_def=1
    if [ "$game_id" = "mwiii" ]; then
      crt_def=1
    fi
    fast_ca_def=1
    vk_def=1
    ov_nodx12_def=1
    [ "${D3DM_ENABLE_METALFX:-1}" != "0" ] && xess_def=1
  fi
  eff_sc_cap=$(iw_cfg "MTL_CACHE_CAP_GB" "${SIL_MTL_CACHE_CAP_GB:-4}")
  eff_mic=$(iw_cfg "MIC_CAPTURE" "0")
  eff_reflex_sleep=$(iw_cfg "REFLEX_SLEEP" "${SIL_REFLEX_SLEEP:-1}")
  eff_ca_ss=$(iw_cfg "CA_SINGLE_STEP" "1")
  eff_ca_dbg=$(iw_cfg "CA_DEBUG" "0")
  eff_bink=$(iw_cfg "BINK_FIX" "$bink_def")
  eff_oodle=$(iw_cfg "OODLE_ARM64" "${SIL_OODLE_ARM64:-$oodle_def}")
  eff_skip_tess="${iw_eff_skip_tess:-$(iw_cfg "SKIP_TESS" "0")}"
  eff_perf_tune=$(iw_cfg "PERF_TUNE" "1")
  eff_dismiss_optimal=$(iw_cfg "DISMISS_OPTIMAL" "1")
  eff_rwx_elide=$(iw_cfg "CROSSARCH_RWX_ELIDE" "${SIL_CROSSARCH_RWX_ELIDE:-1}")
  eff_ntqit_fast=$(iw_cfg "NTQIT_FAST" "${SIL_NTQIT_FAST:-$fast_ca_def}")
  eff_syscall_fast=$(iw_cfg "CROSSARCH_SYSCALL_FAST" "$(iw_cfg "SYSCALL_FAST" "${SIL_CROSSARCH_SYSCALL_FAST:-$syscall_fast_def}")")
  eff_async_key_guard=$(iw_cfg "ASYNC_KEY_GUARD" "${SIL_ASYNC_KEY_GUARD:-$fast_ca_def}")
  eff_fs_promote=$(iw_cfg "CA_FS_PROMOTE" "${BO6_CA_FS_PROMOTE:-$fs_promote_def}")
  eff_arm64_crt=$(iw_cfg "ARM64_CRT" "$crt_def")
  eff_skip_vulkan=$(iw_cfg "SKIP_VULKAN" "$vk_def")
  eff_skip_xess=$(iw_cfg "SKIP_XESS" "$xess_def")
  eff_overlay_nodx12=$(iw_cfg "STEAM_OVERLAY_DISABLE_DX12" "$ov_nodx12_def")
  eff_drv_host=$(iw_cfg "CROSSARCH_DRV_HOST" "${SIL_CROSSARCH_DRV_HOST:-$drv_host_def}")
  eff_disable_overlay=$(iw_cfg "DISABLE_OVERLAY" "0")
  eff_reflex_jit_depth=$(iw_cfg "REFLEX_JIT_DEPTH" "${SIL_REFLEX_JIT_DEPTH:-}")
  local reflex_jit_def=""
  case "$game_id" in
    mwii|mwiii) reflex_jit_def="0" ;;
  esac
  eff_reflex_jit=$(iw_cfg "REFLEX_JIT" "${SIL_REFLEX_JIT:-$reflex_jit_def}")
  if [ "$eff_reflex_jit" = "0" ]; then
    eff_reflex_metal_tap=$(iw_cfg "REFLEX_METAL_TAP" "${SIL_REFLEX_METAL_TAP:-0}")
  else
    eff_reflex_metal_tap=$(iw_cfg "REFLEX_METAL_TAP" "${SIL_REFLEX_METAL_TAP:-}")
  fi

  if [ -n "$ca_nop_exes" ] && [ "$(iw_cfg "CROSSARCH_NOP" "1")" != "0" ] && [ -f "$ca_nop_dylib" ]; then
    use_ca_nop=1
    iw_dyld="$ca_nop_dylib"
    if [ -f "$kit/tools/bo6-crossarch-abi.sh" ]; then
      . "$kit/tools/bo6-crossarch-abi.sh"
      if declare -F sil_bo6_crossarch_abi >/dev/null 2>&1; then
        ca_abi=$(sil_bo6_crossarch_abi "$iw_ca_engine" 2>/dev/null || true)
      fi
    fi
  fi

  iw_sc_drv_host=0
  iw_sc_ca_dylib=""
  iw_sc_ca_abi=""
  iw_sc_ca_dbg="$eff_ca_dbg"
  if [ "$eff_drv_host" != "0" ] && [ "$(iw_cfg "CROSSARCH_NOP" "1")" != "0" ] && [ -f "$ca_nop_dylib" ]; then
    if [ -z "$ca_abi" ] && [ -f "$kit/tools/bo6-crossarch-abi.sh" ]; then
      . "$kit/tools/bo6-crossarch-abi.sh"
      if declare -F sil_bo6_crossarch_abi >/dev/null 2>&1; then
        ca_abi=$(sil_bo6_crossarch_abi "$iw_ca_engine" 2>/dev/null || true)
      fi
    fi
    iw_sc_drv_host=1
    iw_sc_ca_dylib="$ca_nop_dylib"
    iw_sc_ca_abi="$ca_abi"
  fi

  local drv_path="" win_drv=""
  drv_path=$(iw_select_driver "$iw_dir" "$iw_exe_dir" 2>/dev/null || true)
  if [ -n "$drv_path" ] && [ -f "$drv_path" ]; then
    has_drv=1
    drv_name=$(iw_detect_driver_name "$iw_dir" "$iw_exe_dir" "${drv_path##*/}")
    printf '%s\n' "$drv_name" > "$iw_ca_cache/driver.name" 2>/dev/null || true
    local drv_rel="${drv_path#"$iw_dir"/}"
    win_drv="C:\\${link_name}\\${drv_rel//\//\\}"
    if ! iw_service_ready "$wine_bin" "$drv_name" "$win_drv" 1; then
      printf 'WARNING: %s driver service %s did not confirm RUNNING before launch.\n' \
        "$short_title" "$drv_name" >> "$home/logs/${game_id}.log" 2>/dev/null || true
    fi
  fi

  local crt_prefix="C:\\${link_name}"
  if [ -n "$iw_exe_sub" ]; then
    crt_prefix="C:\\${link_name}\\${iw_exe_sub//\//\\}"
  fi
  local crt_overrides
  if [ "$eff_arm64_crt" != "0" ]; then
    # Shift MSVC CRT & dbghelp to Wine ARM64X builtins while keeping vcruntime140_1 native.
    crt_overrides="vcruntime140,msvcp140,dbghelp=b,n;${crt_prefix}\\vcruntime140_1,${crt_prefix}\\concrt140=n,b"
  else
    crt_overrides="${crt_prefix}\\vcruntime140,${crt_prefix}\\vcruntime140_1,${crt_prefix}\\msvcp140,${crt_prefix}\\concrt140=n,b"
  fi
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;discord_game_sdk=n,b;steam_api64=n,b;steam_api64_GSE=n,b;amd_ags_x64=n,b;amd_fidelityfx_dx12=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b;${crt_overrides}"
  if [ "$eff_skip_vulkan" != "0" ]; then
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};vulkan-1=;winevulkan="
    export MVK_CONFIG_LOG_LEVEL=0
  else
    unset MVK_CONFIG_LOG_LEVEL
  fi
  if [ "$eff_skip_xess" != "0" ]; then
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};libxess="
  fi
  if [ "$eff_disable_overlay" != "0" ]; then
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};GameOverlayRenderer64="
  fi
  if [ "$eff_overlay_nodx12" != "0" ]; then
    # Official Valve toggle verified in GameOverlayRenderer64.dll: cleanly disables
    # D3D12/D3D11on12 detours without breaking offline launcher expectations.
    export SteamOverlayDisableDX12=1
  else
    unset SteamOverlayDisableDX12
  fi
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-$(iw_cfg "HUD" "0")}"
  local eff_maxfps
  eff_maxfps=$(iw_cfg_raw "STEAM_${P}_MAXFPS" "$(iw_cfg "MAX_FPS" "${MAXFPS:-}")")
  if declare -F sil_dx12_apply_maxfps >/dev/null 2>&1; then
    sil_dx12_apply_maxfps "$eff_maxfps"
  elif [[ "$eff_maxfps" =~ ^[1-9][0-9]*$ ]]; then
    export D3DM_MAX_FPS="$eff_maxfps"
  else
    unset D3DM_MAX_FPS
  fi
  if declare -F sil_dx12_gamemode >/dev/null 2>&1; then
    sil_dx12_gamemode on "$gpctl"
  else
    [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true
  fi

  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(iw_detect_launch_args "$iw_dir" "$iw_exe_dir" "$iw_exe_name")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  # Generic safe DX12 shims ONLY (ZERO MW2019-specific dylibs or settings guards).
  # MWII, MWIII, and Vanguard opt into the RVA-free ARM64 CrossArch VMProtect/Arxan
  # interposer via SIL_CROSSARCH_EXE and OMIT standalone libdx12-reflex-sleep-arm64.dylib
  # to preserve Invariant #13 (no double Reflex hook).
  if [ "$use_ca_nop" = 0 ] && [ "$eff_reflex_sleep" != "0" ] && [ "${SIL_REFLEX_SLEEP:-1}" != "0" ] && [ -f "$reflex_dylib" ]; then
    use_reflex=1
    iw_dyld="${iw_dyld:+${iw_dyld}:}$reflex_dylib"
  fi
  if [ "$(iw_cfg "DIRECT_SCANOUT" "${SIL_DIRECT_SCANOUT:-1}")" != "0" ] && [ "${SIL_DIRECT_SCANOUT:-1}" != "0" ] && [ -f "$ds_dylib" ]; then
    use_ds=1
    iw_dyld="${iw_dyld:+${iw_dyld}:}$ds_dylib"
  fi
  if [ "$eff_sc_cap" != "0" ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != "0" ] && [ -f "$sc_dylib" ]; then
    use_sc=1
    iw_dyld="${iw_dyld:+${iw_dyld}:}$sc_dylib"
  fi
  case "$eff_sc_cap" in
    [1-8])
      export MTL_SHADER_CACHE_SIZE="${MTL_SHADER_CACHE_SIZE:-$((eff_sc_cap * 1073741824))}"
      ;;
  esac
  local m4opt_def=1
  if [ -f "$m4_opt_dylib" ] && {
       { [ "$(iw_cfg "METAL4_OPT" "${SIL_METAL4_OPT:-$m4opt_def}")" != "0" ] && [ "${SIL_METAL4_OPT:-1}" != "0" ]; } ||
       [ "${iw_eff_cap_fix:-0}" = "1" ] || [ "${iw_eff_eft_w3d:-0}" = "1" ];
     }; then
    use_m4opt=1
    iw_dyld="${iw_dyld:+${iw_dyld}:}$m4_opt_dylib"
  fi
  [ -n "$eff_reflex_jit_depth" ] && export SIL_REFLEX_JIT_DEPTH="$eff_reflex_jit_depth"
  [ -n "$eff_reflex_jit" ] && export SIL_REFLEX_JIT="$eff_reflex_jit"
  if [ -n "$eff_reflex_metal_tap" ]; then
    export SIL_REFLEX_METAL_TAP="$eff_reflex_metal_tap"
  fi

  local session_log="$iw_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local iw_log="$home/logs/${game_id}.log"
  local gptk4_ver mtl_ver=3
  gptk4_ver=$(iw_gptk4_version)
  [ "$D3DM_MTL4" = "1" ] && mtl_ver=4
  printf '%s\n' "--- $(date) ${game_title} [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] mode=${iw_mode} dir=$iw_dir exe=${iw_exe_rel} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p driver=${drv_name:-none} msync=${WINEMSYNC} esync=${WINEESYNC} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} stage_bc=${iw_eff_stage_bc} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} snm=${SIL_SAMPLE_NAN_STAGE_MASK:-off} ffn=${SIL_IR_FLUSH_FRAG_NAN:-off} coh=${SIL_IR_COHERENT_MASK:-off} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-def} rtz=${D3DM_FORCE_RTZ_TEXWRITE:-def} ov=${D3DM_EXE_OVERRIDE} vram_cap=${iw_eff_vram_cap:-off} rm=${iw_eff_rm:-off} fg=${iw_eff_dlss_fg:-0} drawables=${WINE_METAL_MAX_DRAWABLES} ca_nop=${use_ca_nop} ca_abi=${ca_abi:-none} drv_host=${iw_sc_drv_host} rwx_elide=${eff_rwx_elide} ntqit=${eff_ntqit_fast} sysfast=${eff_syscall_fast} keyguard=${eff_async_key_guard} fsprom=${eff_fs_promote} crt=${eff_arm64_crt} novk=${eff_skip_vulkan} noxess=${eff_skip_xess} ov_nodx12=${eff_overlay_nodx12} ov_off=${eff_disable_overlay} bink=${eff_bink} oodle=${eff_oodle} stess=${eff_skip_tess} reflex=${use_reflex} tap=${eff_reflex_metal_tap:-def} ds=${use_ds} sc=${use_sc} m4opt=${use_m4opt} cap=${iw_eff_cap_fix:-0} eft=${iw_eff_eft_w3d:-0} mic=${eff_mic} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$iw_log"
  printf 'session log: %s\n' "$session_log" >> "$iw_log"
  local req_eng
  req_eng=$(iw_cfg "ENGINE" "auto")
  case "$req_eng" in
    auto|crossarch|arm64|'') ;;
    *)
      printf '%s NOTE: Ignoring deprecated %s_ENGINE=%s (%s is CrossArchitecture-only on macOS 27+).\n' \
        "$(date +%FT%T)" "$P" "$req_eng" "$game_title" >> "$iw_log"
      ;;
  esac
  iw_warn_mwii_repack_dll_mismatch "$iw_log"
  iw_sync_shadercache "$iw_log"

  step "Launching ${game_title} (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"

  local win_cwd_dir="$game_link"
  [ -n "$iw_exe_sub" ] && win_cwd_dir="$game_link/$iw_exe_sub"
  cd "$win_cwd_dir" || die "Could not enter ${short_title} game folder ($win_cwd_dir)."

  local eff_teb_16k=0
  [ "$game_id" = "mwii" ] && eff_teb_16k=1
  eff_teb_16k=$(iw_cfg "TEB_16K" "${SIL_TEB_16K:-$eff_teb_16k}")

  local rc=0 attempt=1 game_debug="$WINEDEBUG" game_pid="" watch_rc=0
  if [ "$game_debug" = "-all" ]; then
    if [ "$game_id" = "vanguard" ] || [ "${SIL_DEBUG:-0}" != "0" ] || [ "${IW_DEBUG:-0}" != "0" ] || [ "$(iw_cfg "DEBUG" "0")" != "0" ]; then
      game_debug="-all,err+virtual,err+seh"
    fi
  fi
  : > "$session_log"
  while :; do
    rc=0
    watch_rc=0
    game_pid=""
    if [ "$use_ca_nop" = 1 ]; then
      WINEDEBUG="$game_debug" \
      BO6_CROSSARCH_NOP=1 \
      SIL_CROSSARCH_EXE="$ca_nop_exes" \
      SIL_CROSSARCH_ABI="$ca_abi" \
      SIL_BO6_CA_ABI="$ca_abi" \
      SIL_CROSSARCH_RWX_ELIDE="$eff_rwx_elide" \
      SIL_CROSSARCH_ALIGN_FAST="${SIL_CROSSARCH_ALIGN_FAST:-1}" \
      SIL_CROSSARCH_ALIGN_JIT="${SIL_CROSSARCH_ALIGN_JIT:-1}" \
      SIL_NTQIT_FAST="$eff_ntqit_fast" \
      SIL_CROSSARCH_SYSCALL_FAST="$eff_syscall_fast" \
      SIL_ASYNC_KEY_GUARD="$eff_async_key_guard" \
      SIL_TEB_16K="$eff_teb_16k" \
      BO6_CA_FS_PROMOTE="$eff_fs_promote" \
      SIL_SURFACE_FLUSH_GUARD="${SIL_SURFACE_FLUSH_GUARD:-0}" \
      SIL_SIGUSR1_GUARD="${SIL_SIGUSR1_GUARD:-0}" \
      BO6_CA_SINGLE_STEP="$eff_ca_ss" \
      BO6_CA_DEBUG="$eff_ca_dbg" \
      BO6_PERF_TUNE="$eff_perf_tune" \
      BO6_DISMISS_OPTIMAL="$eff_dismiss_optimal" \
      BO6_SKIP_TESS="$eff_skip_tess" \
      BO6_BINK_FIX="$eff_bink" \
      SIL_OODLE_JIT="$eff_oodle" \
      BO6_REFLEX_SLEEP="$eff_reflex_sleep" \
      SIL_REFLEX_SLEEP="$eff_reflex_sleep" \
      SIL_REFLEX_APP="$game_id" \
      SIL_REFLEX_BOOST_ON_LL="$(iw_cfg "REFLEX_BOOST_ON_LL" "${SIL_REFLEX_BOOST_ON_LL:-1}")" \
      BO6_MIC_CAPTURE="$eff_mic" \
      SIL_MIC_CAPTURE="$eff_mic" \
      SIL_DIRECT_SCANOUT_EXE="${SIL_DIRECT_SCANOUT_EXE:-$m4opt_exes}" \
      SIL_MTL_CACHE_EXE="${SIL_MTL_CACHE_EXE:-$m4opt_exes}" \
      SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-$m4opt_exes}" \
      SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
      DYLD_INSERT_LIBRARIES="$iw_dyld" \
        "$wine_bin" "C:\\${link_name}\\${iw_exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >> "$session_log" 2>&1 &
      game_pid=$!
    elif [ -n "$iw_dyld" ]; then
      WINEDEBUG="$game_debug" \
      SIL_REFLEX_APP="$game_id" \
      SIL_REFLEX_EXE="$reflex_exes" \
      SIL_REFLEX_BOOST_ON_LL="$(iw_cfg "REFLEX_BOOST_ON_LL" "${SIL_REFLEX_BOOST_ON_LL:-1}")" \
      SIL_MIC_CAPTURE="$eff_mic" \
      SIL_DIRECT_SCANOUT_EXE="${SIL_DIRECT_SCANOUT_EXE:-$m4opt_exes}" \
      SIL_MTL_CACHE_EXE="${SIL_MTL_CACHE_EXE:-$m4opt_exes}" \
      SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-$m4opt_exes}" \
      SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
      DYLD_INSERT_LIBRARIES="$iw_dyld" \
        "$wine_bin" "C:\\${link_name}\\${iw_exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >> "$session_log" 2>&1 &
      game_pid=$!
    else
      WINEDEBUG="$game_debug" \
        "$wine_bin" "C:\\${link_name}\\${iw_exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null >> "$session_log" 2>&1 &
      game_pid=$!
    fi
    iw_watch_startup "$game_pid" "$session_log" "$mtl_ver" "$attempt" || watch_rc=$?
    if [ "$watch_rc" -eq 75 ]; then
      local wi=0
      while [ "$wi" -lt 25 ]; do
        kill -0 "$game_pid" 2>/dev/null || break
        sleep 0.2
        wi=$((wi + 1))
      done
      if kill -0 "$game_pid" 2>/dev/null; then
        kill -KILL "$game_pid" 2>/dev/null || true
      fi
      wait "$game_pid" 2>/dev/null || rc=$?
      rc=75
    else
      wait "$game_pid" || rc=$?
    fi
    if [ "$attempt" = 1 ] && {
         [ "$rc" = 75 ] ||
         { [ "$rc" = 134 ] && declare -F sil_dx12_pre_metal_ca_abort >/dev/null 2>&1 &&
           sil_dx12_pre_metal_ca_abort "$session_log"; }
       }; then
      step "${short_title} hit a pre-Metal CrossArchitecture startup fault (exit ${rc}). Retrying once…"
      printf 'pre-Metal CrossArchitecture abort/stall (exit %s); retrying once\n' "$rc" >> "$iw_log"
      printf '\n--- retry attempt 2 ---\n' >> "$session_log"
      attempt=2
      sleep 1
      iw_clear_locks "$iw_dir" "$iw_exe_dir"
      iw_stop_wineserver "$WINESERVER"
      iw_start_ca_wineserver "$WINESERVER"
      if [ "$has_drv" = 1 ] && [ -n "$drv_name" ] && [ -n "$win_drv" ]; then
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          iw_service_ready "$wine_bin" "$drv_name" "$win_drv" 1 || true
      fi
      continue
    fi
    break
  done

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$iw_log"
  return "$rc"
}

iw_launch_rosetta() {
  iw_ensure_rosetta_engine || die "Could not prepare Native Rosetta 2 + Apple GPTK 4 engine."
  iw_prefix_dirs_safe "$iw_native_prefix" || die "Unsafe ${short_title} Rosetta 2 prefix layout."
  mkdir -p "$iw_native_prefix" "$iw_native_cache" "$iw_logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT D3DM_MAX_FPS SteamAppId SteamGameId
  iw_sc_drv_host=0
  iw_sc_ca_dylib=""
  iw_sc_ca_abi=""
  iw_sc_ca_dbg=0

  wine_bin="$iw_native_engine/lib/wine/x86_64-unix/wine"
  export WINEPREFIX="$iw_native_prefix"
  export WINELOADER="$wine_bin"
  export WINESERVER="$iw_native_engine/bin/wineserver"
  export WINEDLLPATH="$iw_native_engine/lib/wine"
  export WINEARCH=win64
  # On Wine 11.0 Rosetta, WINEMSYNC=1 causes a missed-wakeup deadlock across Vanguard's
  # IW8.5 job-queue worker threads ~15-30s into Campaign (Phoenix) while WINEMSYNC=0
  # runs cleanly (override via VANGUARD_MSYNC=1).
  local ros_msync_def=1
  [ "$game_id" = "vanguard" ] && ros_msync_def=0
  export WINEESYNC="$(iw_cfg "ESYNC" "1")"
  export WINEMSYNC="$(iw_cfg "MSYNC" "$ros_msync_def")"
  export ROSETTA_ADVERTISE_AVX=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$iw_native_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$iw_native_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  local boot_log_name="${game_id}-wineboot.log"
  if [ ! -f "$iw_native_prefix/system.reg" ] || [ ! -d "$iw_native_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Wine prefix for ${game_title} (one-time setup)"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init </dev/null > "$home/logs/$boot_log_name" 2>&1 ||
      die "Failed to initialize ${short_title} Wine prefix (see logs/$boot_log_name)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  iw_documents_and_cleanup "$iw_native_prefix" prepare
  local game_link="$iw_native_prefix/drive_c/${link_name}"
  [ ! -e "$game_link" ] || [ -L "$game_link" ] || die "The ${short_title} drive mapping (drive_c/${link_name}) is occupied."
  ln -sfn "$iw_dir" "$game_link"

  local sys32="$iw_native_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  local mod_name mod_src dll bn
  for mod_name in ci.dll bcrypt.dll; do
    mod_src="$iw_native_payload/x86_64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    iw_sync_module "$mod_src" "$sys32/$mod_name" || true
  done
  for dll in "$iw_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    iw_sync_module "$dll" "$sys32/$bn" || true
  done
  if [ -f "$iw_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    iw_sync_module "$iw_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" || true
    iw_sync_module "$iw_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" || true
  fi

  local reg_file="$iw_native_prefix/drive_c/${game_id}-rosetta.reg"
  local reg_stamp="$iw_native_prefix/.sil-${game_id}-reg-sig"
  iw_write_reg "$reg_file" 0
  local pre_sig=""
  pre_sig=$(cat "$reg_stamp" 2>/dev/null || true)
  if declare -F sil_native_registry >/dev/null 2>&1; then
    sil_native_registry "$reg_file" "$reg_stamp" "$boot_log_name"
  else
    local reg_sig
    reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" | awk '{print $1}')
    if [ "$pre_sig" != "$reg_sig" ]; then
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >> "$home/logs/$boot_log_name" 2>&1 || true
      printf '%s\n' "$reg_sig" > "$reg_stamp" || true
    fi
    rm -f "$reg_file"
  fi
  if [ "$(cat "$reg_stamp" 2>/dev/null || true)" != "$pre_sig" ]; then
    "$WINESERVER" -k 2>/dev/null || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  iw_plan_display
  iw_rosetta_metal
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && [ -d "$iw_gptk4_dir/wine/x86_64-windows" ] &&
     [ ! -s "$iw_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    export D3DM_ENABLE_METALFX=0
    step "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX for this session."
  fi
  iw_tune_mwii_config "$iw_native_prefix"
  iw_tune_mwiii_config "$iw_native_prefix"
  iw_ensure_mwiii_language
  iw_tune_vanguard_config "$iw_native_prefix"
  iw_sync_primary_monitor "$iw_native_prefix"

  iw_clear_locks "$iw_dir" "$iw_exe_dir"

  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
    if declare -F sil_dx12_display_hold >/dev/null 2>&1; then
      sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "$short_title" "$$" wh
    else
      dm_switched=1
      env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" "$cfg_w" "$cfg_h" $$ >> "$home/logs/displaymode.log" 2>&1 &
      dm_pid=$!
    fi
  fi

  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 && sil_ca_setup_controller_env
  [ "${SDL_STICKS:-1}" != "0" ] && export SIL_BATCH_SDL_STICKS=1
  "$WINESERVER" -p60 2>/dev/null || true

  local drv_path="" win_drv=""
  drv_path=$(iw_select_driver "$iw_dir" "$iw_exe_dir" 2>/dev/null || true)
  if [ -n "$drv_path" ] && [ -f "$drv_path" ]; then
    has_drv=1
    drv_name=$(iw_detect_driver_name "$iw_dir" "$iw_exe_dir" "${drv_path##*/}")
    printf '%s\n' "$drv_name" > "$iw_ca_cache/driver.name" 2>/dev/null || true
    local drv_rel="${drv_path#"$iw_dir"/}"
    win_drv="C:\\${link_name}\\${drv_rel//\//\\}"
    iw_service_ready "$wine_bin" "$drv_name" "$win_drv" || true
  fi

  local crt_prefix="C:\\${link_name}"
  if [ -n "$iw_exe_sub" ]; then
    crt_prefix="C:\\${link_name}\\${iw_exe_sub//\//\\}"
  fi
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;winedbg.exe=d;ci=n;discord_game_sdk=n,b;steam_api64=n,b;steam_api64_GSE=n,b;amd_ags_x64=n,b;amd_fidelityfx_dx12=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b;${crt_prefix}\\vcruntime140,${crt_prefix}\\vcruntime140_1,${crt_prefix}\\msvcp140,${crt_prefix}\\concrt140=n,b"
  if [ "$(iw_cfg "DISABLE_OVERLAY" "0")" != "0" ]; then
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};GameOverlayRenderer64="
  fi
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-$(iw_cfg "HUD" "0")}"
  local eff_maxfps
  eff_maxfps=$(iw_cfg_raw "STEAM_${P}_MAXFPS" "$(iw_cfg "MAX_FPS" "${MAXFPS:-}")")
  if declare -F sil_dx12_apply_maxfps >/dev/null 2>&1; then
    sil_dx12_apply_maxfps "$eff_maxfps"
  elif [[ "$eff_maxfps" =~ ^[1-9][0-9]*$ ]]; then
    export D3DM_MAX_FPS="$eff_maxfps"
  else
    unset D3DM_MAX_FPS
  fi
  if declare -F sil_dx12_gamemode >/dev/null 2>&1; then
    sil_dx12_gamemode on "$gpctl"
  else
    [ -x "$gpctl" ] && "$gpctl" game-mode set on >/dev/null 2>&1 || true
  fi

  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(iw_detect_launch_args "$iw_dir" "$iw_exe_dir" "$iw_exe_name")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib"
  local rosetta_nop_dylib="$kit/payload/dx12/libdx12-rosetta-nop-x86_64.dylib"
  local iw_dyld="" use_reflex=0 use_ros_nop=0 eff_mic game_winedebug="$WINEDEBUG"
  eff_mic=$(iw_cfg "MIC_CAPTURE" "0")
  if [ -n "${rosetta_nop_exes:-}" ] && [ "$(iw_cfg "ROSETTA_NOP" "1")" != "0" ] && [ -f "$rosetta_nop_dylib" ]; then
    use_ros_nop=1
    iw_dyld="$rosetta_nop_dylib"
  fi
  local reflex_def=1
  [ "$game_id" = "vanguard" ] && reflex_def=0
  if [ "$(iw_cfg "REFLEX_SLEEP" "${SIL_REFLEX_SLEEP:-$reflex_def}")" != "0" ] && [ "${SIL_REFLEX_SLEEP:-1}" != "0" ] && [ -f "$reflex_dylib" ]; then
    use_reflex=1
    iw_dyld="${iw_dyld:+${iw_dyld}:}$reflex_dylib"
  fi
  if [ "$game_id" = "vanguard" ] && [ "$game_winedebug" = "-all" ]; then
    game_winedebug="-all,+relay"
  fi

  local session_log="$iw_logs/$(date +%Y%m%dT%H%M%S)-rosetta-$$.log"
  local iw_log="$home/logs/${game_id}.log"
  local gptk4_ver mtl_ver=3
  gptk4_ver=$(iw_gptk4_version)
  [ "$D3DM_MTL4" = "1" ] && mtl_ver=4
  printf '%s\n' "--- $(date) ${game_title} [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] mode=${iw_mode} dir=$iw_dir exe=${iw_exe_rel} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p driver=${drv_name:-none} msync=${WINEMSYNC} esync=${WINEESYNC} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} drawables=${WINE_METAL_MAX_DRAWABLES} ros_nop=${use_ros_nop} reflex=${use_reflex} mic=${eff_mic} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$iw_log"
  printf 'session log: %s\n' "$session_log" >> "$iw_log"
  local req_eng
  req_eng=$(iw_cfg "ENGINE" "auto")
  case "$req_eng" in
    auto|crossarch|arm64|'') ;;
    *)
      printf '%s NOTE: Ignoring deprecated %s_ENGINE=%s (%s is CrossArchitecture-only on macOS 27+).\n' \
        "$(date +%FT%T)" "$P" "$req_eng" "$game_title" >> "$iw_log"
      ;;
  esac
  iw_warn_mwii_repack_dll_mismatch "$iw_log"

  step "Launching ${game_title} (Native Rosetta 2 + Apple GPTK 4 Metal ${mtl_ver})…"

  local win_cwd_dir="$game_link"
  [ -n "$iw_exe_sub" ] && win_cwd_dir="$game_link/$iw_exe_sub"
  cd "$win_cwd_dir" || die "Could not enter ${short_title} game folder ($win_cwd_dir)."

  local rc=0
  if [ -n "$iw_dyld" ]; then
    WINEDEBUG="$game_winedebug" \
    SIL_ROSETTA_NOP_EXE="${rosetta_nop_exes:-}" \
    SIL_REFLEX_APP="$game_id" \
    SIL_REFLEX_EXE="$reflex_exes" \
    SIL_MIC_CAPTURE="$eff_mic" \
    DYLD_INSERT_LIBRARIES="$iw_dyld" \
      "$wine_bin" "C:\\${link_name}\\${iw_exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 || rc=$?
  else
    WINEDEBUG="$game_winedebug" \
      "$wine_bin" "C:\\${link_name}\\${iw_exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 || rc=$?
  fi
  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$iw_log"
  return "$rc"
}

iw_launch() {
  # Script-scoped cleanup variables for Bash 3.2 EXIT trap safety.
  iw_dir="" iw_exe_path="" iw_exe_rel="" iw_exe_dir="" iw_exe_sub="" iw_exe_name=""
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_pid="" dm_switched=0 wine_bin="" drv_name="" has_drv=0
  iw_sc_drv_host=0 iw_sc_ca_dylib="" iw_sc_ca_abi="" iw_sc_ca_dbg=0
  iw_lock_held=0 iw_cleaned=0 iw_active_prefix=""

  iw_check_runtime_symlinks
  iw_resolve_game_dir
  iw_check_platform

  iw_resolve_engine >/dev/null
  iw_active_prefix="$iw_ca_prefix"

  mkdir -p "$home/logs" "$home/cache" "$iw_ca_cache" "$iw_logs"
  /usr/bin/shlock -p $$ -f "$iw_ca_cache/launch.pid" ||
    die "${game_title} is already starting or running."
  iw_lock_held=1

  cleanup_iw() {
    [ "$iw_cleaned" = 1 ] && return 0
    iw_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE

    if declare -F sil_dx12_display_restore >/dev/null 2>&1; then
      sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "${home:-}" "$kit" "${dm_pid:-}" "${dm_switched:-0}" 0
    else
      [ -x "${gpctl:-}" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
      if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
        kill -TERM "$dm_pid" 2>/dev/null || true
        wait "$dm_pid" 2>/dev/null || true
      fi
      if [ "${dm_switched:-0}" = 1 ] && [ -x "${dm_bin:-}" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
      fi
    fi

    iw_reap_crash_handlers

    if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -n "${wine_bin:-}" ] && [ -x "$wine_bin" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    rm -f "$iw_ca_cache/driver.name" 2>/dev/null || true

    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      iw_stop_wineserver "$WINESERVER"
    fi

    iw_clear_locks "${iw_dir:-}" "${iw_exe_dir:-}"
    [ -n "${iw_active_prefix:-}" ] && iw_documents_and_cleanup "$iw_active_prefix" cleanup

    if [ "$iw_lock_held" = 1 ]; then
      rm -f "$iw_ca_cache/launch.pid" 2>/dev/null || true
      iw_lock_held=0
    fi
  }
  trap cleanup_iw EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  local rc=0 launch_epoch crash_summary=""
  launch_epoch=$(date +%s 2>/dev/null || echo 0)
  iw_launch_crossarch || rc=$?

  cleanup_iw
  trap - EXIT INT TERM

  case "$rc" in
    0|130|137|143) return 0 ;;
  esac
  crash_summary=$(iw_summarize_crash "$iw_active_prefix" "$launch_epoch" 2>/dev/null || true)
  if [ -n "$crash_summary" ]; then
    printf 'crash report: %s\n' "$crash_summary" >> "$home/logs/${game_id}.log" 2>/dev/null || true
    die "${game_title} exited unexpectedly (code $rc): ${crash_summary}. See logs/${game_id}/."
  fi
  die "${game_title} exited unexpectedly (code $rc). See logs/${game_id}/."
}

case "$action" in
  launch)
    iw_launch
    ;;
  stop)
    iw_stop
    ;;
  reset)
    iw_stop
    if [ -f "$kit/uninstall.sh" ]; then
      /bin/bash "$kit/uninstall.sh" "$game_id"
    else
      die "Missing kit/uninstall.sh for reset."
    fi
    ;;
  *)
    die "usage: iw-dx12.sh <mwii|mwiii|vanguard> launch | stop | reset"
    ;;
esac
