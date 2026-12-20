#!/bin/bash
# Siliconium: Call of Duty: Black Ops 6 Campaign (sp24-cod.exe) under Your Own Game Files
#
#   bo6.sh launch    launch sp24-cod.exe via Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (Metal 4)
#   bo6.sh stop      stop BO6, restore HiDPI display & Game Mode, stop Randgrid driver & wineserver, clean locks
#   bo6.sh reset     reset BO6's isolated Wine prefix & staged engine (keeps game files)
#
# Strictly isolated from Cold War, MW4, BO7, MW2019, IW8-Mod, Steam, Battle.net, and Plutonium:
#   - Isolated engine staging: $home/cache/bo6-crossarch-engine/
#   - Isolated Wine prefix:    $home/prefix-bo6-crossarch/
#   - Isolated cache & logs:   $home/cache/bo6-crossarch/, $home/logs/bo6/
#   - Isolated Metal cache:    DIRHELPER_USER_DIR_SUFFIX=io.siliconium.bo6.crossarch.mtl*.bc*[.nan1][.opt1]
#   - Read-only reuse of kit/payload/bo7/crossarch-overlay.tar.xz, cached ARM64 Wine archive,
#     and user-imported Apple GPTK 4 ($home/cache/gptk4/{D3DMetal,CrossArchitecture}.framework).
#   - Launches directly from OWN_BO6_DIR via prefix symlink (C:\bo6) with zero file
#     duplication and zero modification of the player's game files.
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

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

bo6_ca_engine="$home/cache/bo6-crossarch-engine"
bo6_ca_prefix="$home/prefix-bo6-crossarch"
bo6_ca_cache="$home/cache/bo6-crossarch"
bo6_logs="$home/logs/bo6"
bo6_gptk4_dir="$home/cache/gptk4"
bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

. "$kit/tools/bo6-crossarch.sh"
. "$kit/tools/bo6-profile.sh"

bo6_find_file_ci() {   # <dir> <filename> -> prints matching path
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

bo6_find_dir_ci() {   # <dir> <dirname> -> prints matching path
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  if [ -d "$d/$want" ]; then
    printf '%s\n' "$d/$want"
    return 0
  fi
  found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type d -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

bo6_check_runtime_symlinks() {
  local p
  for p in "$home/cache" "$bo6_ca_cache" "$bo6_ca_engine" "$bo6_ca_engine.old" \
           "$bo6_ca_prefix" "$home/logs" "$bo6_logs" \
           "$home/logs/bo6.log" "$home/logs/displaymode.log" \
           "$bo6_ca_cache/launch.pid" "$bo6_ca_cache/driver.name"; do
    [ ! -L "$p" ] || die "Black Ops 6 needs its own isolated runtime folders (symlink rejected: $p)."
  done
}

# Resolve OWN_BO6_DIR, auto-step up from sp24/ when parent holds Randgrid.sys or
# codhq24_shared.xpak, reject .MacPacker-* temporary extraction dirs, and verify
# PE32+ x86-64 sp24/sp24-cod.exe + corroborating BO6 Campaign data files.
bo6_resolve_game_dir() {
  bo6_dir="${OWN_BO6_DIR:-}"
  [ -n "$bo6_dir" ] && [ -d "$bo6_dir" ] ||
    die "Choose your Call of Duty: Black Ops 6 Campaign folder in Your Own Game Files first."
  bo6_dir=$(cd -P -- "$bo6_dir" 2>/dev/null && pwd -P) ||
    die "Cannot open the Call of Duty: Black Ops 6 Campaign folder."
  case "$bo6_dir/" in
    */.MacPacker-*/*) die "Wait for extraction to finish and select the final Black Ops 6 Campaign folder." ;;
  esac

  sp24_dir=""
  sp24_sub=""
  bo6_exe_path=""
  exe_rel=""
  local found_sp24="" parent_dir="" base_lower=""

  found_sp24=$(bo6_find_dir_ci "$bo6_dir" "sp24" 2>/dev/null || true)
  if [ -n "$found_sp24" ] && [ -d "$found_sp24" ]; then
    sp24_dir="$found_sp24"
    sp24_sub="${found_sp24##*/}"
    bo6_exe_path=$(bo6_find_file_ci "$sp24_dir" "sp24-cod.exe" 2>/dev/null || true)
    [ -n "$bo6_exe_path" ] && exe_rel="${sp24_sub}\\${bo6_exe_path##*/}"
  else
    base_lower=$(basename -- "$bo6_dir" | tr '[:upper:]' '[:lower:]')
    parent_dir=$(dirname -- "$bo6_dir")
    if [ "$base_lower" = "sp24" ] && {
      bo6_find_file_ci "$parent_dir" "Randgrid.sys" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "codhq24_shared.xpak" >/dev/null 2>&1
    }; then
      sp24_sub="$(basename -- "$bo6_dir")"
      bo6_dir="$parent_dir"
      case "$bo6_dir/" in
        */.MacPacker-*/*) die "Wait for extraction to finish and select the final Black Ops 6 Campaign folder." ;;
      esac
      sp24_dir="$bo6_dir/$sp24_sub"
      bo6_exe_path=$(bo6_find_file_ci "$sp24_dir" "sp24-cod.exe" 2>/dev/null || true)
      [ -n "$bo6_exe_path" ] && exe_rel="${sp24_sub}\\${bo6_exe_path##*/}"
    else
      sp24_dir="$bo6_dir"
      bo6_exe_path=$(bo6_find_file_ci "$bo6_dir" "sp24-cod.exe" 2>/dev/null || true)
      [ -n "$bo6_exe_path" ] && exe_rel="${bo6_exe_path##*/}"
    fi
  fi

  [ -n "$bo6_exe_path" ] && [ -f "$bo6_exe_path" ] && [ -s "$bo6_exe_path" ] ||
    die "sp24/sp24-cod.exe was not found or is empty in \"$bo6_dir\"."
  /usr/bin/file -b "$bo6_exe_path" | grep -q 'PE32+.*x86-64' ||
    die "Expected a 64-bit Windows (PE32+ x86-64) Black Ops 6 executable (sp24-cod.exe)."

  # Require at least one corroborating BO6 Campaign asset/metadata marker.
  if ! bo6_find_file_ci "$sp24_dir" "cod24.txt" >/dev/null 2>&1 &&
     ! bo6_find_file_ci "$sp24_dir" "sp24a.xpak" >/dev/null 2>&1 &&
     ! bo6_find_file_ci "$bo6_dir" "codhq24_shared.xpak" >/dev/null 2>&1; then
    die "Selected folder is missing Black Ops 6 Campaign data (expected sp24/cod24.txt, sp24/sp24a.xpak, or codhq24_shared.xpak)."
  fi
}

# Dynamically parse the Ricochet kernel driver service name:
#   1. !start_sp24.bat (SET DRIVERNAME=...)
#   2. sp24/bootstrap.data.bin (atvi-randgrid*)
#   3. Fallback: atvi-randgrid_sr_offline
bo6_detect_driver_name() {   # <bo6_dir> [sp24_dir]
  local root_dir=$1 sub_dir=${2:-$1} name="" f=""
  f=$(bo6_find_file_ci "$root_dir" "!start_sp24.bat" 2>/dev/null || true)
  [ -z "$f" ] && [ "$sub_dir" != "$root_dir" ] && f=$(bo6_find_file_ci "$sub_dir" "!start_sp24.bat" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(tr -d '\r' < "$f" 2>/dev/null |
      sed -nE 's/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+"?DRIVERNAME=([A-Za-z0-9_-]+)"?.*/\1/p' |
      head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(bo6_find_file_ci "$sub_dir" "bootstrap.data.bin" 2>/dev/null || true)
    [ -z "$f" ] && [ "$sub_dir" != "$root_dir" ] && f=$(bo6_find_file_ci "$root_dir" "bootstrap.data.bin" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-randgrid[A-Za-z0-9_-]*' | head -1 || true)
    fi
  fi
  printf '%s\n' "${name:-atvi-randgrid_sr_offline}"
}

# Helper kept outside $(...) because macOS Bash 3.2 parses quotes/parens inside $(<<'HEREDOC').
bo6_parse_bat_args() {   # <bat_file> -> newline-separated args
  /usr/bin/perl - "$1" <<'PERL' 2>/dev/null || true
use strict;
use warnings;

my %NON_LAUNCH = map { $_ => 1 } qw(
    rem echo set if for goto taskkill taskkill.exe
    del erase copy xcopy robocopy move ren rename
    dir sc sc.exe where where.exe find findstr attrib
    icacls rd rmdir md mkdir cd pushd popd title
    pause timeout exit fsutil reg reg.exe net net.exe
    schtasks bootstrapper bootstrapper.exe
);

my $LAUNCH_RE = qr{
    ^(?:(?:call|start(?:\s+(?:"[^"]*"|/[Dd]\s+(?:"[^"]*"|\S+)|/[A-Za-z0-9]+))*)\s+)?
    (?:"(?:[^"]*[\\/])?(?:sp24-cod\.exe|%EXENAME%)"|(?:[^\s"'\\/]*[\\/])*(?:sp24-cod\.exe|%EXENAME%))
    (?:\s+(.*))?$
}ix;

sub strip_shell_ops {
    my ($s) = @_;
    my @out;
    my $in_q = "";
    my $i = 0;
    my $n = length($s);
    while ($i < $n) {
        my $ch = substr($s, $i, 1);
        if ($in_q ne "") {
            push @out, $ch;
            $in_q = "" if $ch eq $in_q;
            $i++;
            next;
        }
        if ($ch eq '"' || $ch eq "'") {
            $in_q = $ch;
            push @out, $ch;
            $i++;
            next;
        }
        if ($ch eq '&' || $ch eq '|') {
            last;
        }
        if ($ch eq '>' || $ch eq '<') {
            if (@out && $out[-1] =~ /^[0-9]$/ && (@out == 1 || $out[-2] =~ /^\s$/)) {
                pop @out;
            }
            $i++;
            $i++ if $i < $n && substr($s, $i, 1) eq $ch;
            $i++ while $i < $n && substr($s, $i, 1) =~ /^\s$/;
            if ($i < $n && substr($s, $i, 1) eq '&') {
                $i++;
                $i++ while $i < $n && substr($s, $i, 1) =~ /^[0-9]$/;
            } else {
                my $q2 = "";
                while ($i < $n) {
                    my $c2 = substr($s, $i, 1);
                    if ($q2 ne "") {
                        $q2 = "" if $c2 eq $q2;
                        $i++;
                    } elsif ($c2 eq '"' || $c2 eq "'") {
                        $q2 = $c2;
                        $i++;
                    } elsif ($c2 =~ /^\s$/ || $c2 eq '&' || $c2 eq '|' || $c2 eq '>' || $c2 eq '<') {
                        last;
                    } else {
                        $i++;
                    }
                }
            }
            next;
        }
        push @out, $ch;
        $i++;
    }
    my $res = join("", @out);
    $res =~ s/^\s+|\s+$//g;
    return $res;
}

sub split_nonposix {
    my ($s) = @_;
    my @toks;
    my $cur = "";
    my $in_tok = 0;
    my $q = "";
    my $i = 0;
    my $n = length($s);
    while ($i < $n) {
        my $ch = substr($s, $i, 1);
        if ($q ne "") {
            $cur .= $ch;
            $q = "" if $ch eq $q;
        } elsif ($ch eq '"' || $ch eq "'") {
            $q = $ch;
            $cur .= $ch;
            $in_tok = 1;
        } elsif ($ch =~ /^\s$/) {
            if ($in_tok) {
                push @toks, $cur;
                $cur = "";
                $in_tok = 0;
            }
        } else {
            $cur .= $ch;
            $in_tok = 1;
        }
        $i++;
    }
    return split(/\s+/, $s) if $q ne "";
    push @toks, $cur if $in_tok;
    return @toks;
}

open(my $fh, "<:raw", $ARGV[0]) or exit 0;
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
    $first = "" unless defined $first;
    $first =~ s/^["']+|["']+$//g;
    $first = lc($first);
    next if $NON_LAUNCH{$first} || $first =~ /^(?:echo[.\/:]|rem\.)/;
    my $cleaned = strip_shell_ops($s);
    next if $cleaned eq "";
    next unless $cleaned =~ $LAUNCH_RE && defined($1) && $1 ne "";
    my $arg_str = $1;
    $arg_str =~ s/^\s+|\s+$//g;
    my @raw_toks = split_nonposix($arg_str);
    my @tokens;
    for my $tok (@raw_toks) {
        my $t = $tok;
        $t =~ s/^["']+|["']+$//g;
        next if $t eq "" || $t =~ /^%/;
        push @tokens, $t;
    }
    if (@tokens) {
        print join("\n", @tokens), "\n";
        last;
    }
}
PERL
}

# Parse optional explicit launch args from !start_sp24.bat, defaulting to
# bootstrapper.exe's verified IW9 campaign launch token.
bo6_detect_launch_args() {   # <bo6_dir> [sp24_dir] -> newline-separated args
  local root_dir=$1 sub_dir=${2:-$1} bat="" parsed=""
  bat=$(bo6_find_file_ci "$root_dir" "!start_sp24.bat" 2>/dev/null || true)
  [ -z "$bat" ] && [ "$sub_dir" != "$root_dir" ] && bat=$(bo6_find_file_ci "$sub_dir" "!start_sp24.bat" 2>/dev/null || true)
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    parsed=$(bo6_parse_bat_args "$bat")
  fi
  if [ -n "$parsed" ]; then
    printf '%s\n' "$parsed"
  else
    printf '%s\n' "hdeyguxs3zaumvlgvybm2vyc"
  fi
}

# Clear stale 4-byte Safe Mode lock markers (__sp24-cod and __cod) ONLY when
# the parent is a real directory and the marker is a regular non-symlink 4-byte file.
bo6_clear_locks() {
  local dir name marker
  for dir in "$@"; do
    [ -n "$dir" ] && [ ! -L "$dir" ] && [ -d "$dir" ] || continue
    for name in __sp24-cod __cod; do
      marker="$dir/$name"
      [ ! -L "$marker" ] && [ -f "$marker" ] &&
        [ "$(/usr/bin/stat -f '%z' "$marker" 2>/dev/null || true)" = "4" ] || continue
      rm -f -- "$marker" 2>/dev/null || true
    done
  done
}

# Safely remove %APPDATA%\r4v3n_steam_files inside the private Wine prefix
# (matching !start_sp24.bat line 49) without ever following symlinks.
bo6_clean_r4v3n_files() {   # <prefix>
  local pfx=$1
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  /usr/bin/perl - "$pfx" <<'PERL' 2>/dev/null || true
use strict;
use warnings;
use Fcntl qw(O_RDONLY O_DIRECTORY O_NOFOLLOW);

my $prefix = $ARGV[0] // "";
exit 0 if $prefix !~ m{^/} || grep { $_ eq ".." } split(m{/}, $prefix);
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
            if (-l _) {
                unlink($kid);
            } elsif (-d _) {
                rmtree_cwd($dfd, $kid);
            } else {
                unlink($kid);
            }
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

my %SKIP_USERS = map { $_ => 1 } ("public", "default", "all users", "default user");
for my $uname (@unames) {
    next if $uname =~ /^\./ || $SKIP_USERS{lc($uname)};
    chdir($users_fd) or last;
    my @ust = lstat($uname);
    next unless @ust && !-l _ && -d _;
    my $roaming_fd = open_dir_step($uname, "AppData", "Roaming");
    next unless defined $roaming_fd;
    my @rst = lstat("r4v3n_steam_files");
    if (@rst && !-l _) {
        if (-d _) {
            rmtree_cwd($roaming_fd, "r4v3n_steam_files");
        } elsif (-f _) {
            unlink("r4v3n_steam_files");
        }
    }
    close($roaming_fd);
}
close($users_fd);
PERL
}

# Reap BO6 crash handlers without touching unrelated Siliconium titles or
# live sessions when invoked under a custom sandbox SIL_HOME.
bo6_reap_crash_handlers() {
  local pids="" pid default_home=0
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  pids=$(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk -v pfx="$bo6_ca_prefix" -v def="$default_home" '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|bo6\.sh/) next
      if (low !~ /(codcrashhandler|bootstrappercrashhandler|werfault)\.exe/) next
      if ((pfx != "" && index(low, tolower(pfx)) > 0) ||
          (def == 1 && (low ~ /c:\\bo6\\/ || low ~ /prefix-bo6-crossarch/))) {
        print pid
      }
    }' || true)
  for pid in $pids; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] && kill -TERM "$pid" 2>/dev/null || true
  done
}

# Run Wine sc.exe writing output to a private regular file (not a pipe) so
# background Wine services inheriting stderr can never hang command substitution.
bo6_sc_run() {   # <wine_bin> <verb> <service> [args...]
  local wbin=$1 verb=$2 svc=$3 out rc=0
  shift 3
  out=$(mktemp "${bo6_logs:-$home/logs}/.bo6-sc.XXXXXX") || return 1
  WINEDEBUG="-all,err+sc" "$wbin" sc "$verb" "$svc" "$@" </dev/null >"$out" 2>&1 || rc=$?
  bo6_last_sc_out=$(tr -d '\r' < "$out" 2>/dev/null || true)
  rm -f "$out"
  return "$rc"
}

bo6_service_ready() {   # <wine_bin> <service> <win_driver_path>
  local wbin=$1 svc=$2 win_path=$3 i=0 poll_delay="${BO6_SC_POLL_DELAY:-0.5}"
  bo6_last_sc_out=""
  if ! bo6_sc_run "$wbin" query "$svc"; then
    bo6_sc_run "$wbin" create "$svc" type= kernel start= demand binPath= "$win_path" || true
  else
    bo6_sc_run "$wbin" config "$svc" binPath= "$win_path" || true
  fi
  if printf '%s\n' "$bo6_last_sc_out" | grep -q 'RUNNING'; then
    return 0
  fi
  bo6_sc_run "$wbin" start "$svc" || true
  while [ "$i" -lt 10 ]; do
    if bo6_sc_run "$wbin" query "$svc" && printf '%s\n' "$bo6_last_sc_out" | grep -q 'RUNNING'; then
      return 0
    fi
    i=$((i + 1))
    [ "$i" -lt 10 ] && sleep "$poll_delay"
  done
  return 1
}

# Only consider errors from this Wine invocation before its first renderer marker.
bo6_startup_state() {
  LC_ALL=C awk '
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = NR }
    /:err:virtual:virtual_setup_exception stack overflow |:err:seh:NtRaiseException Unhandled exception code c0000409([[:space:]]|$)/ { fault = NR }
    END {
      if (metal) print "metal"
      else if (ca_abort) print "abort:" ca_abort
      else if (fault) print "fault:" fault
    }
  ' "$1" 2>/dev/null
}

bo6_child_cpu() {
  local parent cpu
  read -r parent cpu < <(ps -p "$1" -o ppid=,time= 2>/dev/null) || return 1
  [ "$parent" = "$$" ] && [ -n "$cpu" ] || return 1
  printf '%s' "$cpu"
}

# Reuse MW4DialogueKeys --startup-window if installed; gracefully return 1 when absent.
bo6_startup_window() {
  local helper="${SIL_STARTUP_WINDOW_BIN:-$kit/../../Helpers/MW4DialogueKeys}"
  [ -x "$helper" ] && env -u DYLD_INSERT_LIBRARIES -u DIRHELPER_USER_DIR_SUFFIX -u MTL_HUD_ENABLED -u MTL_HUD_LOG_ENABLED \
    "$helper" --startup-window "$1" 2>/dev/null
}

bo6_splash_stamp() {
  local parent cpu rss size window band
  read -r parent cpu rss < <(LC_ALL=C ps -p "$1" -o ppid=,pcpu=,rss= 2>/dev/null) || return 1
  [ "$parent" = "$$" ] && [[ "$rss" =~ ^[1-9][0-9]*$ ]] || return 1
  if [[ "$cpu" =~ ^(9[0-9]|10[0-9])([.][0-9]+)?$ ]]; then
    band=1
  elif [[ "$cpu" =~ ^(29[0-9]|30[0-9])([.][0-9]+)?$ ]]; then
    band=3
  else
    return 1
  fi
  size=$(stat -f '%z-%m' "$2" 2>/dev/null) || return 1
  window=$(bo6_startup_window "$1") || return 1
  [[ "$window" == splash-* ]] || return 1
  printf '%s' "$window-$size-$band $rss"
}

# MW4-style pre-render startup watcher: never times out a slow healthy unpack,
# and only requests a single safe retry (status 75) on a confirmed pre-Metal fault/stall.
bo6_watch_startup() {
  local pid=$1 log=$2 metal=$3 attempt=${4:-1}
  local started=$SECONDS elapsed=0 last_tick=0
  local state cpu stamp idle_since=0 last_stamp=""
  local fault_stamp="" fault_since=0 fsize="" fwin=""
  local splash="" splash_since=0 last_sample=0
  local identity rss initial_rss=0 tolerance delay
  step "Unpacking Black Ops 6 Campaign…"
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$elapsed" -lt 2 ]; then
      sleep 0.2
    else
      sleep "${BO6_WATCH_INTERVAL:-2}"
    fi
    kill -0 "$pid" 2>/dev/null || break
    elapsed=$((SECONDS - started))
    state=$(bo6_startup_state "$log") || state=""
    if [ "$state" = metal ]; then
      step "Initializing Direct3D 12 & Apple Metal ${metal}…"
      if declare -F bo6_snapshot_fresh_defaults >/dev/null 2>&1; then
        bo6_snapshot_fresh_defaults "${bo6_ca_prefix:-}" "${perf_tune:-1}" "$pid" &
      fi
      return 0
    fi
    if [[ "$state" == fault:* ]] && cpu=$(bo6_child_cpu "$pid"); then
      stamp="$state-$cpu"
      if [ "$last_stamp" != "$stamp" ]; then
        last_stamp=$stamp
        idle_since=$elapsed
      elif [ $((elapsed - idle_since)) -ge 12 ]; then
        if [ "$(bo6_startup_window "$pid" || true)" = none ] &&
           [ "$(bo6_startup_state "$log")" = "$state" ] &&
           [ "$(bo6_child_cpu "$pid")" = "$cpu" ] &&
           kill -TERM "$pid" 2>/dev/null; then
          return 75
        fi
        step "Black Ops 6 reported a startup error. If stuck, select Stop and try again."
        return 0
      fi
      if [ "$attempt" = 1 ] && fsize=$(stat -f '%z' "$log" 2>/dev/null); then
        if [ "$fault_stamp" != "$state-$fsize" ]; then
          fault_stamp="$state-$fsize"
          fault_since=$elapsed
        elif [ $((elapsed - fault_since)) -ge 32 ]; then
          fwin=$(bo6_startup_window "$pid" || true)
          if { [ "$fwin" = none ] || [[ "$fwin" == splash-* ]]; } &&
             [ "$(bo6_startup_state "$log")" = "$state" ] &&
             [ "$(stat -f '%z' "$log" 2>/dev/null || true)" = "$fsize" ] &&
             bo6_child_cpu "$pid" >/dev/null &&
             kill -TERM "$pid" 2>/dev/null; then
            return 75
          fi
          step "Black Ops 6 reported a startup error. If stuck, select Stop and try again."
          return 0
        fi
      fi
    else
      last_stamp=""
      fault_stamp=""
    fi
    if [ "$attempt" = 1 ] && [ "$elapsed" -ge 150 ] && [ "$elapsed" -lt 300 ] &&
       [ $((elapsed - last_sample)) -ge 8 ]; then
      if [ $((elapsed - last_sample)) -gt 15 ]; then splash=""; fi
      last_sample=$elapsed
      if ! stamp=$(bo6_splash_stamp "$pid" "$log"); then
        splash=""
      else
        read -r identity rss <<< "$stamp"
        tolerance=0; delay=40
        if [[ "$identity" == *-3 ]]; then tolerance=2048; delay=56; fi
        if [ "$identity" != "$splash" ] || (( rss < initial_rss - tolerance || rss > initial_rss + tolerance )); then
          splash=$identity
          initial_rss=$rss
          splash_since=$elapsed
        elif [ $((elapsed - splash_since)) -ge "$delay" ] &&
             [ "$(bo6_splash_stamp "$pid" "$log")" = "$stamp" ] &&
             state=$(bo6_startup_state "$log") && [ "$state" != metal ] &&
             kill -TERM "$pid" 2>/dev/null; then
          step "Black Ops 6 stalled on the loading screen. Restarting the game…"
          return 75
        fi
      fi
    fi
    if [ $((elapsed - last_tick)) -ge 15 ]; then
      last_tick=$elapsed
      if [ "$elapsed" -ge 150 ] && [ "$(bo6_startup_window "$pid" || true)" = game ]; then
        return 0
      fi
      if [ "$elapsed" -ge 180 ]; then
        step "$(printf 'Still waiting for Black Ops 6 (%d:%02d). If stuck, select Stop and try again.' "$((elapsed/60))" "$((elapsed%60))")"
      else
        step "$(printf 'Unpacking Black Ops 6 Campaign (%d:%02d)…' "$((elapsed/60))" "$((elapsed%60))")"
      fi
    fi
  done
  return 1
}

bo6_wait_for_game() {
  local pid=$1 log=$2 metal=$3 attempt=${4:-1} status=0 rc=0 i
  bo6_watch_startup "$pid" "$log" "$metal" "$attempt" || status=$?
  if [ "$status" = 75 ]; then
    for ((i=0; i<25; i++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then
      die "Black Ops 6 stopped responding during startup. Close the game before trying again."
    fi
    wait "$pid" 2>/dev/null || rc=$?
    case "$rc" in 0|130|137) return "$rc" ;; esac
    return 75
  fi
  wait "$pid" || rc=$?
  case "$rc" in
    0|130|137|143) return "$rc" ;;
  esac
  local state=""
  if [ "$status" = 1 ]; then
    state=$(bo6_startup_state "$log") || state=""
    if [[ "$state" == fault:* ]] || { [ "$rc" = 134 ] && [[ "$state" == abort:* ]]; }; then
      return 75
    fi
  fi
  [ "$rc" -ne 75 ] || rc=1
  return "$rc"
}

bo6_stop() {
  local p dm_bin gpctl drv_name="" _i lock_pid="" child_pid default_home=0
  for p in "$bo6_ca_prefix" "$home/cache" "$bo6_ca_cache" "$bo6_ca_engine" \
           "$bo6_ca_engine/bin" "$bo6_ca_engine/bin/wineserver"; do
    [ ! -L "$p" ] || exit 1
  done
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1

  # Always scope teardown to this SIL_HOME's launch.pid + descendants first.
  if [ -f "$bo6_ca_cache/launch.pid" ] && [ ! -L "$bo6_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$bo6_ca_cache/launch.pid" 2>/dev/null || true)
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

  # Never run host-wide unscoped pkill when SIL_HOME is a custom sandbox.
  if [ "$default_home" = 1 ]; then
    pkill -TERM -if '(^|[[:space:]"])C:\\bo6\\(sp24\\)?sp24-cod\.exe([[:space:]"]|$)' 2>/dev/null || true
  fi
  bo6_reap_crash_handlers

  # Triple-redundant display & Game Mode restore BEFORE Randgrid/wineserver teardown.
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

  if [ -d "$bo6_ca_prefix" ] && [ -x "$bo6_ca_engine/bin/wineserver" ]; then
    if [ -f "$bo6_ca_cache/driver.name" ] && [ ! -L "$bo6_ca_cache/driver.name" ]; then
      drv_name=$(tr -d '\r\n' < "$bo6_ca_cache/driver.name" 2>/dev/null || true)
    elif [ -n "${OWN_BO6_DIR:-}" ] && [ -d "$OWN_BO6_DIR" ]; then
      drv_name=$(bo6_detect_driver_name "$OWN_BO6_DIR" "$OWN_BO6_DIR/sp24" 2>/dev/null || true)
    fi
    if [ -n "$drv_name" ] && [ -x "$bo6_ca_engine/bin/wine" ] &&
       { [ -f "$bo6_ca_cache/driver.name" ] || pgrep -qf "$bo6_ca_engine/bin/wineserver" 2>/dev/null; }; then
      WINEPREFIX="$bo6_ca_prefix" WINESERVER="$bo6_ca_engine/bin/wineserver" \
        WINEDLLPATH="$bo6_ca_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$bo6_ca_engine/bin/wine" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    rm -f "$bo6_ca_cache/driver.name" 2>/dev/null || true
    WINEPREFIX="$bo6_ca_prefix" bo6_stop_wineserver "$bo6_ca_engine/bin/wineserver"
  fi

  if [ -n "${OWN_BO6_DIR:-}" ] && [ ! -L "$OWN_BO6_DIR" ] && [ -d "$OWN_BO6_DIR" ]; then
    bo6_clear_locks "$OWN_BO6_DIR" "$OWN_BO6_DIR/sp24"
  fi
  bo6_clean_r4v3n_files "$bo6_ca_prefix"

  if [ -f "$bo6_ca_cache/launch.pid" ] && [ ! -L "$bo6_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$bo6_ca_cache/launch.pid" 2>/dev/null || true)
    if [ -z "$lock_pid" ] || ! kill -0 "$lock_pid" 2>/dev/null; then
      rm -f "$bo6_ca_cache/launch.pid" 2>/dev/null || true
    fi
  fi
}

bo6_launch() {
  local attempt=${1:-1}

  # Keep paths and child PIDs in script scope because macOS Bash 3.2 unwinds
  # function locals before executing EXIT traps.
  bo6_dir="" sp24_dir="" sp24_sub="" bo6_exe_path="" exe_rel=""
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_pid="" dm_switched=0 wine_pid="" drv_name="" has_randgrid=0
  bo6_lock_held=0 bo6_cleaned=0 bo6_cancelled=0
  wine_bin=""

  bo6_check_runtime_symlinks
  bo6_resolve_game_dir
  bo6_check_platform

  mkdir -p "$home/logs" "$home/cache" "$bo6_ca_cache" "$bo6_logs"
  /usr/bin/shlock -p $$ -f "$bo6_ca_cache/launch.pid" ||
    die "Call of Duty: Black Ops 6 Campaign is already starting or running."
  bo6_lock_held=1

  cleanup_bo6() {
    [ "$bo6_cleaned" = 1 ] && return 0
    bo6_cleaned=1
    trap - EXIT
    trap 'bo6_cancelled=1' INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE

    if [ -n "${wine_pid:-}" ] && kill -0 "$wine_pid" 2>/dev/null; then
      kill -TERM "$wine_pid" 2>/dev/null || true
    fi

    # Triple-redundant HiDPI + gamma restore BEFORE Randgrid/wineserver teardown.
    if declare -F sil_dx12_display_restore >/dev/null 2>&1; then
      sil_dx12_display_restore "$dm_bin" "$gpctl" "$home" "$kit" "${dm_pid:-}" "$dm_switched" 0
    else
      [ -x "$gpctl" ] && "$gpctl" game-mode set auto >/dev/null 2>&1 || true
      if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
        kill -TERM "$dm_pid" 2>/dev/null || true
        wait "$dm_pid" 2>/dev/null || true
      fi
      if [ "$dm_switched" = 1 ] && [ -x "$dm_bin" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >/dev/null 2>&1 || true
        env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
      fi
    fi

    bo6_reap_crash_handlers

    if [ "$has_randgrid" = 1 ] && [ -n "$drv_name" ] && [ -n "${wine_bin:-}" ] && [ -x "$wine_bin" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    rm -f "$bo6_ca_cache/driver.name" 2>/dev/null || true

    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      bo6_stop_wineserver "$WINESERVER"
    fi

    bo6_clear_locks "$bo6_dir" "$sp24_dir"
    bo6_clean_r4v3n_files "$bo6_ca_prefix"

    if [ "$bo6_lock_held" = 1 ]; then
      rm -f "$bo6_ca_cache/launch.pid" 2>/dev/null || true
      bo6_lock_held=0
    fi
  }
  trap cleanup_bo6 EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  bo6_ensure_crossarch_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine."
  bo6_load_shared_tools
  mkdir -p "$bo6_ca_prefix" "$bo6_ca_cache" "$bo6_logs"

  # Never leak Rosetta FrameGen, Rosetta audio shim, or base engine CX_ROOT into ARM64 CrossArch.
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS

  wine_bin="$bo6_ca_engine/bin/wine"
  export PATH="$bo6_ca_engine/bin:$PATH"
  export WINEPREFIX="$bo6_ca_prefix"
  export WINESERVER="$bo6_ca_engine/bin/wineserver"
  export WINEDLLPATH="$bo6_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$bo6_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"

  # Keep game-dir x86_64 CRT/crack overrides off during wineboot, regedit, and sc.
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  # 1. Controller environment (GCController background delivery + Input Monitoring probe)
  bo6_controllers

  # 2. Initialize prefix, isolate Documents, sync ARM64EC + GPTK4 modules, apply bo6-arm64.reg
  bo6_setup_prefix "$bo6_ca_prefix"

  # Symlink game folder to C:\bo6 inside the isolated prefix: clean ASCII path
  # even with spaces in folder name, zero duplication, zero edits to game files.
  local bo6_link="$bo6_ca_prefix/drive_c/bo6"
  [ ! -e "$bo6_link" ] || [ -L "$bo6_link" ] || die "The Black Ops 6 drive mapping (drive_c/bo6) is occupied."
  ln -sfn "$bo6_dir" "$bo6_link"

  # 3. Clean up any orphaned displaymode hold before querying current desktop size
  if declare -F sil_dx12_display_clear_stale >/dev/null 2>&1; then
    sil_dx12_display_clear_stale "$dm_bin" "$home" "$kit" if_killed
  fi

  # 4. Hardware-decoupled Apple Silicon profile, 1x display planning, D3DMetal 4 env,
  #    and self-validating IW9 enum/range config tuning
  mem_gb=16 gpu_cores=16 pcores=8 chip_gen=1 gpu_score=160 gpu_tier=1
  workers=6 vram_scale="0.550000" tex_qual="1" world_stream="High" gpu_upload_heaps="false"
  http_stream_mb="2048" dlss_mode="Balanced" model_q="High Quality"
  shadow_q="Low" sunshadow_res="512" vol_q="QUALITY_LOW" ao_q="Off"
  ssr_q="Off" refl_half="true" tex_filter="aniso 16x"
  target_res="none" cfg_w=1920 cfg_h=1080 cfg_hz=60
  perf_tune="${BO6_PERF_TUNE:-1}"

  bo6_plan_display
  bo6_graphics
  bo6_tune_prefix "$bo6_ca_prefix" ||
    die "Could not update Black Ops 6 settings. Check that the game is closed and the profile is writable."

  # Clear stale Safe Mode crash markers before launch
  bo6_clear_locks "$bo6_dir" "$sp24_dir"

  # 5. Switch display to validated 1x unscaled target BEFORE wineserver/game init
  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
    if declare -F sil_dx12_display_hold >/dev/null 2>&1; then
      sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "Black Ops 6" "$$" wh
    else
      dm_switched=1
      env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" "$cfg_w" "$cfg_h" $$ >> "$home/logs/displaymode.log" 2>&1 &
      dm_pid=$!
    fi
  fi

  # 6. Stop any lingering wineserver from an earlier session so winedevice/winebus
  #    re-reads fresh controller env, then start persistent ARM64 wineserver
  #    (with libmw4-msync-vmmap.dylib strictly on wineserver only) and Ricochet Randgrid.sys.
  bo6_stop_wineserver "$WINESERVER"
  bo6_start_wineserver "$WINESERVER"
  local rg_path=""
  rg_path=$(bo6_find_file_ci "$bo6_dir" "Randgrid.sys" 2>/dev/null || true)
  if [ -z "$rg_path" ] && [ "$sp24_dir" != "$bo6_dir" ]; then
    rg_path=$(bo6_find_file_ci "$sp24_dir" "Randgrid.sys" 2>/dev/null || true)
  fi
  if [ -n "$rg_path" ] && [ -f "$rg_path" ]; then
    has_randgrid=1
    drv_name=$(bo6_detect_driver_name "$bo6_dir" "$sp24_dir")
    printf '%s\n' "$drv_name" > "$bo6_ca_cache/driver.name" 2>/dev/null || true
    local win_rg="C:\\bo6\\${rg_path##*/}"
    if [ "${rg_path%/*}" = "$sp24_dir" ] && [ -n "$sp24_sub" ]; then
      win_rg="C:\\bo6\\${sp24_sub}\\${rg_path##*/}"
    fi
    if ! bo6_service_ready "$wine_bin" "$drv_name" "$win_rg"; then
      printf 'WARNING: Black Ops 6 Randgrid service %s did not confirm RUNNING before launch.\n' \
        "$drv_name" >> "$home/logs/bo6.log" 2>/dev/null || true
    fi
  fi

  # 7. Append BO6 native crack/SDK/CRT DLL overrides AFTER wineboot/regedit/sc
  #    (keeps ARM64EC ucrtbase as Wine builtin).
  local crt_prefix="C:\\bo6"
  [ -n "$sp24_sub" ] && crt_prefix="C:\\bo6\\${sp24_sub}"
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;discord_game_sdk=n,b;steam_api64=n,b;steam_api64_GSE=n,b;amd_ags_x64=n,b;amd_fidelityfx_dx12=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b;${crt_prefix}\\vcruntime140,${crt_prefix}\\vcruntime140_1,${crt_prefix}\\msvcp140,${crt_prefix}\\concrt140=n,b"

  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${BO6_HUD:-0}}"
  local eff_maxfps="${STEAM_BO6_MAXFPS:-${BO6_MAX_FPS:-${MAXFPS:-}}}"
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

  # Collect launch args dynamically (defaults to hdeyguxs3zaumvlgvybm2vyc)
  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(bo6_detect_launch_args "$bo6_dir" "$sp24_dir")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  # Evaluate ABI gate strictly for optional BO6 CrossArch shim injection
  local ca_nop_dylib="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  local ca_abi="" use_ca_nop=0 use_ds=0 use_sc=0 use_m4opt=0 bo6_dyld=""
  local eff_sc_cap="${BO6_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  if [ "${BO6_CROSSARCH_NOP:-1}" != "0" ] && [ -f "$ca_nop_dylib" ]; then
    use_ca_nop=1
    bo6_dyld="$ca_nop_dylib"
    if [ -f "$kit/tools/bo6-crossarch-abi.sh" ]; then
      . "$kit/tools/bo6-crossarch-abi.sh"
      if declare -F sil_bo6_crossarch_abi >/dev/null 2>&1; then
        ca_abi=$(sil_bo6_crossarch_abi "$bo6_ca_engine" 2>/dev/null || true)
      fi
    fi
  fi
  if [ "${BO6_DIRECT_SCANOUT:-1}" != "0" ] && [ "${SIL_DIRECT_SCANOUT:-1}" != "0" ] && [ -f "$ds_dylib" ]; then
    use_ds=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$ds_dylib"
  fi
  if [ "$eff_sc_cap" != "0" ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != "0" ] && [ -f "$sc_dylib" ]; then
    use_sc=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$sc_dylib"
  fi
  if [ "${BO6_METAL4_OPT:-1}" != "0" ] && [ "${SIL_METAL4_OPT:-1}" != "0" ] && [ -f "$m4_opt_dylib" ]; then
    use_m4opt=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$m4_opt_dylib"
  fi

  local session_log="$bo6_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local bo6_log="$home/logs/bo6.log"
  local gptk4_ver ctrl_summary mtl_ver=3
  gptk4_ver=$(bo6_gptk4_version)
  ctrl_summary=$(sil_ca_controller_log_summary "$bo6_ca_engine")
  [ "$D3DM_MTL4" = "1" ] && mtl_ver=4
  printf '%s\n' "--- $(date) Call of Duty: Black Ops 6 Campaign [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$bo6_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p w=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sbm=${SIL_BC_STAGE_MASK:-off} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-default} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} ov=${D3DM_EXE_OVERRIDE} drawables=${WINE_METAL_MAX_DRAWABLES} shim=${use_ca_nop} ds=${use_ds} sc=${use_sc} m4opt=${use_m4opt} rm=${bo6_eff_rm:-off} vram_cap=${bo6_eff_vram_cap:-off} abi=${ca_abi:-standard} single_step=${BO6_CA_SINGLE_STEP:-1} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]}" >> "$bo6_log"
  printf 'session log: %s\n' "$session_log" >> "$bo6_log"
  bo6_warn_gptk4_compat "$gptk4_ver" "$ca_abi" "$bo6_log" "" "$use_ca_nop" || true

  step "Launching Call of Duty: Black Ops 6 Campaign (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"

  # Launch directly with CWD = C:\bo6\sp24 (bypassing bootstrapper.exe TPM/UAC traps)
  local win_cwd_dir="$bo6_link"
  [ -n "$sp24_sub" ] && win_cwd_dir="$bo6_link/$sp24_sub"
  cd "$win_cwd_dir" || die "Could not enter Black Ops 6 game folder ($win_cwd_dir)."

  local rc=0 game_debug="$WINEDEBUG"
  if [ "$game_debug" = "-all" ]; then
    game_debug="-all,err+virtual,err+seh"
  fi

  if [ -n "$bo6_dyld" ]; then
    SIL_BO6_CA_ABI="$ca_abi" \
    SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
    BO6_CA_SINGLE_STEP="${BO6_CA_SINGLE_STEP:-1}" \
    BO6_MIC_CAPTURE="${BO6_MIC_CAPTURE:-0}" \
    BO6_SKIP_TESS="${BO6_SKIP_TESS:-0}" \
    BO6_PERF_TUNE="$perf_tune" \
    DYLD_INSERT_LIBRARIES="$bo6_dyld" \
    WINEDEBUG="$game_debug" \
      "$wine_bin" "C:\\bo6\\${exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 &
  else
    WINEDEBUG="$game_debug" \
      "$wine_bin" "C:\\bo6\\${exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 &
  fi
  wine_pid=$!

  bo6_wait_for_game "$wine_pid" "$session_log" "$mtl_ver" "$attempt" || rc=$?
  wine_pid=""
  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$bo6_log"
  cleanup_bo6
  trap - EXIT INT TERM
  [ "$bo6_cancelled" = 0 ] || exit 143

  if [ "$rc" = 75 ]; then
    if [ "$attempt" = 1 ]; then
      step "Black Ops 6 could not finish starting. Retrying once…"
      return 75
    fi
    die "Black Ops 6 could not start after two attempts. See logs/bo6/$(basename "$session_log")."
  fi
  # Exit codes 0, 130 (SIGINT), 137 (Cmd+Q SIGKILL), and 143 (Stop SIGTERM) are clean exits.
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Call of Duty: Black Ops 6 Campaign exited unexpectedly (code $rc). See logs/bo6/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
launch)
  bo6_launch 1 || { [ "$?" = 75 ] && bo6_launch 2; }
  ;;
stop)
  bo6_stop
  ;;
reset)
  bo6_stop
  if [ -f "$kit/uninstall.sh" ]; then
    /bin/bash "$kit/uninstall.sh" bo6
  else
    die "Missing kit/uninstall.sh for reset."
  fi
  ;;
*)
  die "usage: bo6.sh launch | stop | reset"
  ;;
esac
