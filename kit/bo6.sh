#!/bin/bash
# Siliconium: Call of Duty: Black Ops 6
#   - Steam Library via DepotDownloader (standalone Steam AppID 4384550) -> launches EXCLUSIVELY via t10-mod.exe (NEVER Steam)
#   - Your Own Game Files:
#       * Campaign-only build (< 60 GB, sp24/sp24-cod.exe) -> launches directly via sp24-cod.exe (100% preserved)
#       * Full build (>= 120 GB, or MP/Zombies/Steam layout) or explicit T10-Mod fix -> launches via t10-mod.exe
#
#   bo6.sh status                                key=value status (Steam packs, T10-Mod, GPTK 4, Own Files smart build detection)
#   bo6.sh detect <dir> [own|steam] [none|t10mod] smart build detector (key=value)
#   bo6.sh download <packs_spec> <dir> [opts...] download BO6 Steam AppID 4384550 packs via DepotDownloader
#   bo6.sh locate <dir>                          link an existing BO6 Steam Library folder (BO6_STEAM_DIR)
#   bo6.sh clear-auth                            clear saved BO6 DepotDownloader Steam login tokens
#   bo6.sh launch [--steam|--own|--t10|--no-t10] [--dir <path>]
#                                                launch BO6 via Native ARM64 CrossArchitecture + Wine 12 + Apple GPTK 4
#   bo6.sh stop                                  stop BO6, restore HiDPI display & Game Mode, stop Randgrid & wineservers, clean locks
#   bo6.sh reset                                 reset BO6's isolated Wine prefixes & staged engine (keeps game files)
#
# Strictly isolated from Cold War, MW4, BO7, MW2019, IW8-Mod, Steam, Battle.net, and Plutonium:
#   - Isolated engine staging: $home/cache/bo6-crossarch-engine/
#   - Isolated Own prefix:     $home/prefix-bo6-crossarch/
#   - Isolated Steam prefix:   $home/prefix-bo6-steam-crossarch/
#   - Isolated DepotDownloader auth/work: $home/cache/bo6-depotdownloader/
#   - Isolated cache & logs:   $home/cache/bo6-crossarch/, $home/logs/bo6/
#   - Isolated Metal cache:    DIRHELPER_USER_DIR_SUFFIX=io.siliconium.bo6.crossarch.mtl*.bc*[.nan1][.opt1]
#   - Read-only reuse of kit/payload/bo7/crossarch-overlay.tar.xz, cached ARM64 Wine archive,
#     and user-imported Apple GPTK 4 ($home/cache/gptk4/{D3DMetal,CrossArchitecture}.framework).
#   - Launches directly from OWN_BO6_DIR or BO6_STEAM_DIR via prefix symlink (C:\bo6) with zero
#     game-file duplication.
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
bo6_steam_ca_prefix="$home/prefix-bo6-steam-crossarch"
bo6_ca_cache="$home/cache/bo6-crossarch"
bo6_dd_dir="$home/cache/bo6-depotdownloader"
bo6_dd_xdg="$bo6_dd_dir/xdg-data"
bo6_dd_bin=""
bo6_logs="$home/logs/bo6"
bo6_gptk4_dir="$home/cache/gptk4"
bo6_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"

. "$kit/tools/bo6-crossarch.sh"
. "$kit/tools/bo6-profile.sh"
[ -f "$kit/tools/bo6-detect.sh" ] && . "$kit/tools/bo6-detect.sh"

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
           "$bo6_ca_prefix" "$bo6_steam_ca_prefix" "$bo6_dd_dir" "$home/logs" "$bo6_logs" \
           "$home/logs/bo6.log" "$home/logs/displaymode.log" \
           "$bo6_ca_cache/launch.pid" "$bo6_ca_cache/driver.name"; do
    [ ! -L "$p" ] || die "Black Ops 6 needs its own isolated runtime folders (symlink rejected: $p)."
  done
}

bo6_save_setting() {   # <KEY> <VALUE>
  local key=$1 val=$2 tmp
  mkdir -p "$home"
  tmp=$(mktemp "$home/.settings.XXXXXX") || return 1
  if [ -f "$home/settings.conf" ]; then
    awk -v k="$key" 'index($0, k "=") != 1' "$home/settings.conf" > "$tmp"
  fi
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  mv -f "$tmp" "$home/settings.conf"
}

bo6_detect_steam_login_user() {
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

bo6_detect_cached_dd_user() {
  [ -d "$bo6_dd_xdg" ] || return 0
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$bo6_dd_xdg" <<'PERL' 2>/dev/null || true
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
}

BO6_DD_CLEANUP_DONE=0
_bo6_dd_cleanup() {
  [ "$BO6_DD_CLEANUP_DONE" -eq 0 ] || return 0
  BO6_DD_CLEANUP_DONE=1
  if declare -F sil_dd_cleanup_prep >/dev/null 2>&1; then
    sil_dd_cleanup_prep
  elif declare -F sil_curl_progress_cleanup >/dev/null 2>&1; then
    sil_curl_progress_cleanup
  fi
}
_bo6_dd_on_signal() {
  local code=$1
  _bo6_dd_cleanup
  exit "$code"
}

bo6_ensure_depotdownloader() {
  declare -F sil_ensure_depotdownloader >/dev/null 2>&1 || . "$kit/tools/depotdownloader.sh"
  mkdir -p "$bo6_dd_dir" "$bo6_dd_xdg" || return 1
  chmod 700 "$bo6_dd_xdg" 2>/dev/null || true
  local SIL_DD_ARCH="arm64"
  sil_ensure_depotdownloader || return 1
  [ -n "${SIL_DD_BIN:-}" ] || return 1
  bo6_dd_bin="$SIL_DD_BIN"
  return 0
}

# Remove orphan 0-block sparse files left by cancelled DepotDownloader runs and
# prune unverified .manifest/.manifest.sha entries (pure stock Perl, zero CLT dependency).
bo6_cleanup_steam_sparse() {   # <bo6_dir>
  local dir=${1:-}
  [ -n "$dir" ] && [ -d "$dir" ] && [ ! -L "$dir" ] || return 0
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$dir" <<'PERL' 2>/dev/null || true
use strict;
use warnings;
use Fcntl qw(:DEFAULT :mode O_NOFOLLOW);
use File::Find qw(find);
use JSON::PP ();

my ($bo6_dir) = @ARGV;
exit 0 unless defined($bo6_dir) && $bo6_dir ne "" && -d $bo6_dir;

my $removed = 0;
find({
  no_chdir => 1,
  preprocess => sub {
    my @out;
    for my $e (@_) {
      next if $e eq "." || $e eq ".." || $e eq ".DepotDownloader";
      my $p = "$File::Find::dir/$e";
      next if -l $p;
      push @out, $e;
    }
    return @out;
  },
  wanted => sub {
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
  },
}, $bo6_dir);

my $pack_file = "$bo6_dir/.siliconium-bo6-packs.json";
my $done_depots;
if (-f $pack_file && !-l $pack_file && open(my $pfh, "<:raw", $pack_file)) {
  local $/;
  my $raw = <$pfh>;
  close($pfh);
  my $st = eval { defined($raw) ? JSON::PP->new->utf8(1)->decode($raw) : undef };
  $done_depots = $st->{depots} if ref($st) eq "HASH" && ref($st->{depots}) eq "HASH";
}
my $dd_dir = "$bo6_dir/.DepotDownloader";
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
PERL
}

bo6_explicit_t10_setting() {
  local mod_lc
  mod_lc=$(printf '%s' "${OWN_MOD_BO6:-}" | tr '[:upper:]' '[:lower:]')
  if [ "$mod_lc" = "t10mod" ] || [ "$mod_lc" = "t10-mod" ] || [ "$mod_lc" = "t10" ] || [ "${BO6_T10_MOD:-0}" = "1" ]; then
    printf 't10mod\n'
  else
    printf 'none\n'
  fi
}

# Resolve OWN_BO6_DIR (or explicit --dir), auto-step up from sp24/ when parent holds Randgrid.sys or
# codhq24_shared.xpak, reject .MacPacker-* temporary extraction dirs, and verify
# PE32+ x86-64 sp24/sp24-cod.exe + corroborating BO6 Campaign data files.
bo6_resolve_game_dir() {
  bo6_dir="${bo6_explicit_dir:-${OWN_BO6_DIR:-}}"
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
bo6_detect_driver_name() {   # <bo6_dir> [sp24_dir] [default_name]
  local root_dir=$1 sub_dir=${2:-$1} fallback=${3:-atvi-randgrid_sr_offline} name="" f=""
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
  if [ -z "$name" ]; then
    for f in "$root_dir"/installscript_*.vdf "$root_dir"/InstallScript_*.vdf; do
      [ -f "$f" ] || continue
      name=$(grep -oE 'atvi-randgrid[A-Za-z0-9_-]*' "$f" 2>/dev/null | head -1 || true)
      [ -n "$name" ] && break
    done
  fi
  printf '%s\n' "${name:-$fallback}"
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

# Clear stale 4-byte Safe Mode lock markers (__sp24-cod, __cod, __cod-cod24, __cod24-cod, __mp24-cod, __t10-mod)
# ONLY when the parent is a real directory and the marker is a regular non-symlink 4-byte file.
bo6_clear_locks() {
  local dir name marker
  for dir in "$@"; do
    [ -n "$dir" ] && [ ! -L "$dir" ] && [ -d "$dir" ] || continue
    for name in __sp24-cod __cod __cod-cod24 __cod24-cod __mp24-cod __t10-mod; do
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
  pids=$(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk -v pfx="$bo6_ca_prefix" -v spfx="$bo6_steam_ca_prefix" -v def="$default_home" '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|bo6\.sh/) next
      if (low !~ /(codcrashhandler|bootstrappercrashhandler|werfault)\.exe/) next
      if ((pfx != "" && index(low, tolower(pfx)) > 0) ||
          (spfx != "" && index(low, tolower(spfx)) > 0) ||
          (def == 1 && (low ~ /c:\\bo6\\/ || low ~ /prefix-bo6-(steam-)?crossarch/))) {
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
  local pid=$1 log=$2 metal=$3 attempt=${4:-1} label=${5:-Black Ops 6 Campaign} active_pfx=${6:-${bo6_active_prefix:-${bo6_ca_prefix:-}}}
  local started=$SECONDS elapsed=0 last_tick=0
  local state cpu stamp idle_since=0 last_stamp=""
  local fault_stamp="" fault_since=0 fsize="" fwin=""
  local splash="" splash_since=0 last_sample=0
  local identity rss initial_rss=0 tolerance delay
  step "Unpacking ${label}…"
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
        bo6_snapshot_fresh_defaults "$active_pfx" "${perf_tune:-1}" "$pid" &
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
    if [ "$attempt" = 1 ] && [ "${bo6_use_t10:-0}" = 0 ] && [ "$elapsed" -ge 150 ] && [ "$elapsed" -lt 300 ] &&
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
        step "$(printf 'Unpacking %s (%d:%02d)…' "$label" "$((elapsed/60))" "$((elapsed%60))")"
      fi
    fi
  done
  return 1
}

bo6_t10_active_pids() {   # <active_pfx>
  local pfx=${1:-} pfx_real="" default_home=0
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  [ "$home" = "$HOME/Library/Application Support/Siliconium" ] && default_home=1
  pfx_real=$(cd -P -- "$pfx" 2>/dev/null && pwd -P) || pfx_real="$pfx"
  pfx_real=${pfx_real%/}
  local pid cmd cwd
  while IFS= read -r pid; do
    [ -n "$pid" ] && [ "$pid" != "$$" ] || continue
    if [ "$default_home" = 1 ]; then
      cmd=$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)
      if printf '%s' "$cmd" | grep -iqE '(^|[[:space:]"])C:\\bo6\\((sp24\\)?sp24-cod|t10-mod|cod-cod24|(cod24\\)?cod24-cod|(mp24\\)?mp24-cod|cod)\.exe([[:space:]"]|$)'; then
        printf '%s\n' "$pid"
        continue
      fi
    fi
    cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
    case "$cwd/" in "$pfx_real/"*) printf '%s\n' "$pid" ;; esac
  done < <(/bin/ps -axo pid=,command= 2>/dev/null | LC_ALL=C awk '
    {
      pid = $1
      low = tolower($0)
      if (low ~ /awk|bo6\.sh/) next
      if (low ~ /(^|[[:space:]"\\\/])(t10-mod|cod24-cod|cod-cod24|mp24-cod|sp24-cod|cod)\.exe([[:space:]"]|$)/) {
        print pid
      }
    }' || true)
}

bo6_extract_t10_error() {   # <session_log> <active_pfx> [min_epoch]
  local logf=${1:-} pfx=${2:-} min_epoch=${3:-0} err="" u llog mt="" txt=""
  if [ -n "$pfx" ] && [ -d "$pfx/drive_c/users" ] && [ ! -L "$pfx/drive_c/users" ]; then
    for u in "$pfx/drive_c/users/"*; do
      [ -d "$u" ] && [ ! -L "$u" ] || continue
      llog="$u/AppData/Local/t10-mod/launcher.log"
      [ -f "$llog" ] && [ ! -L "$llog" ] && [ -s "$llog" ] || continue
      mt=$(/usr/bin/stat -f '%m' "$llog" 2>/dev/null || echo 0)
      case "$mt" in ''|*[!0-9]*) mt=0 ;; esac
      [ "$mt" -ge "$min_epoch" ] || continue
      txt=$(LC_ALL=C tr -d '\r' < "$llog" 2>/dev/null || true)
      if printf '%s\n' "$txt" | grep -Fq 'The game closed.'; then
        return 0
      fi
      err=$(printf '%s\n' "$txt" | awk '/\[ERROR\]/ { line = $0 } END { print line }')
      [ -n "$err" ] && break
    done
  fi
  if [ -z "$err" ] && [ -n "$logf" ] && [ -f "$logf" ] && [ ! -L "$logf" ]; then
    # Wine conhost wraps stdout lines at 80 cols; join continuation lines that do not start with '['.
    err=$(LC_ALL=C tr -d '\r' < "$logf" 2>/dev/null | awk '
      /^\[/ {
        if (cur != "" && index(cur, "[ERROR]") > 0) last = cur
        cur = $0
        next
      }
      cur != "" { cur = cur $0 }
      END {
        if (cur != "" && index(cur, "[ERROR]") > 0) last = cur
        print last
      }
    ')
  fi
  [ -n "$err" ] && printf '%s\n' "$err"
}

bo6_wait_for_game() {
  local pid=$1 log=$2 metal=$3 attempt=${4:-1} label=${5:-Black Ops 6 Campaign} active_pfx=${6:-${bo6_active_prefix:-${bo6_ca_prefix:-}}} status=0 rc=0 i
  bo6_watch_startup "$pid" "$log" "$metal" "$attempt" "$label" "$active_pfx" || status=$?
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
  # If t10-mod.exe exited 0 after spawning a replacement (e.g., -updated self-update,
  # runas elevation, or detached game child), keep waiting until the spawned BO6
  # launcher/game process in this prefix finishes before tearing down wineserver.
  if [ "$rc" = 0 ] && [ "${bo6_use_t10:-0}" = 1 ]; then
    local settle_delay="0.5" poll_delay="1"
    if [ "${SIL_TEST_MODE:-0}" = "1" ]; then
      settle_delay="0.05"
      poll_delay="0.05"
    fi
    sleep "$settle_delay"
    while [ -n "$(bo6_t10_active_pids "$active_pfx")" ]; do
      sleep "$poll_delay"
    done
    return 0
  fi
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
  local p dm_bin gpctl drv_name="" _i lock_pid="" child_pid default_home=0 pfx steam_dir=""
  for p in "$bo6_ca_prefix" "$bo6_steam_ca_prefix" "$home/cache" "$bo6_ca_cache" "$bo6_ca_engine" \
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
    pkill -TERM -if '(^|[[:space:]"])C:\\bo6\\((sp24\\)?sp24-cod|t10-mod|cod-cod24|(cod24\\)?cod24-cod|(mp24\\)?mp24-cod|cod)\.exe([[:space:]"]|$)' 2>/dev/null || true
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

  if [ -f "$bo6_ca_cache/driver.name" ] && [ ! -L "$bo6_ca_cache/driver.name" ]; then
    drv_name=$(tr -d '\r\n' < "$bo6_ca_cache/driver.name" 2>/dev/null || true)
  elif [ -n "${OWN_BO6_DIR:-}" ] && [ -d "$OWN_BO6_DIR" ]; then
    drv_name=$(bo6_detect_driver_name "$OWN_BO6_DIR" "$OWN_BO6_DIR/sp24" 2>/dev/null || true)
  fi
  for pfx in "$bo6_ca_prefix" "$bo6_steam_ca_prefix"; do
    [ -d "$pfx" ] && [ -x "$bo6_ca_engine/bin/wineserver" ] || continue
    if [ -x "$bo6_ca_engine/bin/wine" ] &&
       { [ -f "$bo6_ca_cache/driver.name" ] || pgrep -qf "$bo6_ca_engine/bin/wineserver" 2>/dev/null; }; then
      if [ -n "$drv_name" ]; then
        WINEPREFIX="$pfx" WINESERVER="$bo6_ca_engine/bin/wineserver" \
          WINEDLLPATH="$bo6_ca_engine/lib/wine" WINEDEBUG=-all \
          WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$bo6_ca_engine/bin/wine" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      fi
      WINEPREFIX="$pfx" WINESERVER="$bo6_ca_engine/bin/wineserver" \
        WINEDLLPATH="$bo6_ca_engine/lib/wine" WINEDEBUG=-all \
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$bo6_ca_engine/bin/wine" sc stop "lumen_randgrid_cer" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    WINEPREFIX="$pfx" bo6_stop_wineserver "$bo6_ca_engine/bin/wineserver"
    bo6_clean_r4v3n_files "$pfx"
  done
  rm -f "$bo6_ca_cache/driver.name" 2>/dev/null || true

  if [ -n "${OWN_BO6_DIR:-}" ] && [ ! -L "$OWN_BO6_DIR" ] && [ -d "$OWN_BO6_DIR" ]; then
    bo6_clear_locks "$OWN_BO6_DIR" "$OWN_BO6_DIR/sp24"
  fi
  steam_dir="${BO6_STEAM_DIR:-}"
  if [ -n "$steam_dir" ] && [ ! -L "$steam_dir" ] && [ -d "$steam_dir" ]; then
    bo6_clear_locks "$steam_dir" "$steam_dir/sp24"
  fi

  if [ -f "$bo6_ca_cache/launch.pid" ] && [ ! -L "$bo6_ca_cache/launch.pid" ]; then
    lock_pid=$(tr -dc '0-9' < "$bo6_ca_cache/launch.pid" 2>/dev/null || true)
    if [ -z "$lock_pid" ] || ! kill -0 "$lock_pid" 2>/dev/null; then
      rm -f "$bo6_ca_cache/launch.pid" 2>/dev/null || true
    fi
  fi
}

bo6_launch_mode="own"
bo6_t10_flag="auto"
bo6_explicit_dir=""

bo6_launch() {
  local attempt=${1:-1}

  # Keep paths and child PIDs in script scope because macOS Bash 3.2 unwinds
  # function locals before executing EXIT traps.
  bo6_dir="" sp24_dir="" sp24_sub="" bo6_exe_path="" exe_rel=""
  bo6_active_prefix="$bo6_ca_prefix"
  bo6_use_t10=0
  bo6_source_tag="own"
  bo6_t10_src=""
  bo6_t10_exe_name="t10-mod.exe"
  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_pid="" dm_switched=0 wine_pid="" drv_name="" has_randgrid=0
  bo6_lock_held=0 bo6_cleaned=0 bo6_cancelled=0
  wine_bin=""

  bo6_check_runtime_symlinks

  # Resolve source (Steam Library vs Your Own Game Files vs T10-Mod) and smart build detection:
  #   - Steam Library BO6: ALWAYS launches exclusively via t10-mod.exe, NEVER Steam.
  #   - Own Files <60 GB Campaign-only build: launches sp24/sp24-cod.exe untouched unless explicit T10-Mod fix.
  #   - Own Files >=120 GB / full build or explicit T10-Mod fix: launches exclusively via t10-mod.exe.
  local raw_dir="" explicit_fix="none"
  case "$bo6_launch_mode" in
    steam)
      bo6_source_tag="steam"
      bo6_active_prefix="$bo6_steam_ca_prefix"
      bo6_use_t10=1
      if [ -n "$bo6_explicit_dir" ]; then
        raw_dir="$bo6_explicit_dir"
      elif declare -F bo6_resolve_steam_dir >/dev/null 2>&1; then
        raw_dir=$(bo6_resolve_steam_dir 2>/dev/null || true)
      else
        raw_dir="${BO6_STEAM_DIR:-}"
      fi
      [ -n "$raw_dir" ] && [ -d "$raw_dir" ] ||
        die "Black Ops 6 is not downloaded in Steam Library yet. Click Download on Black Ops 6 in Steam Library first."
      if declare -F bo6_detect_build >/dev/null 2>&1; then
        bo6_detect_build "$raw_dir" steam t10mod quiet
        [ "$BO6_DET_VALID" = "yes" ] ||
          die "Selected Steam Library folder does not contain a valid Black Ops 6 installation."
        bo6_dir="$BO6_DET_ROOT"
        sp24_dir="$BO6_DET_SP24_DIR"
        sp24_sub="$BO6_DET_SP24_SUB"
      else
        bo6_dir=$(cd -P -- "$raw_dir" 2>/dev/null && pwd -P) ||
          die "Cannot open the Steam Library Black Ops 6 folder."
        sp24_dir="$bo6_dir"
      fi
      ;;
    t10)
      bo6_use_t10=1
      if [ -n "$bo6_explicit_dir" ]; then
        raw_dir="$bo6_explicit_dir"
        if [ "${BO6_T10_SOURCE:-}" = "steam" ] || { [ -n "${BO6_STEAM_DIR:-}" ] && [ "$raw_dir" = "$BO6_STEAM_DIR" ]; }; then
          bo6_source_tag="steam"
          bo6_active_prefix="$bo6_steam_ca_prefix"
        else
          bo6_source_tag="own"
          bo6_active_prefix="$bo6_ca_prefix"
        fi
      elif [ "${BO6_T10_SOURCE:-}" = "steam" ]; then
        bo6_source_tag="steam"
        bo6_active_prefix="$bo6_steam_ca_prefix"
        raw_dir=$(bo6_resolve_steam_dir 2>/dev/null || printf '%s' "${BO6_STEAM_DIR:-}")
      elif [ "${BO6_T10_SOURCE:-}" = "own" ]; then
        bo6_source_tag="own"
        bo6_active_prefix="$bo6_ca_prefix"
        raw_dir="${OWN_BO6_DIR:-}"
      else
        raw_dir=$(bo6_resolve_steam_dir 2>/dev/null || true)
        if [ -n "$raw_dir" ] && [ -d "$raw_dir" ]; then
          bo6_source_tag="steam"
          bo6_active_prefix="$bo6_steam_ca_prefix"
        else
          bo6_source_tag="own"
          bo6_active_prefix="$bo6_ca_prefix"
          raw_dir="${OWN_BO6_DIR:-}"
        fi
      fi
      [ -n "$raw_dir" ] && [ -d "$raw_dir" ] ||
        die "Choose your Call of Duty: Black Ops 6 folder (or download Black Ops 6 in Steam Library) before launching T10-Mod."
      case "$(cd -P -- "$raw_dir" 2>/dev/null && pwd -P)/" in
        */.MacPacker-*/*) die "Wait for extraction to finish and select the final Black Ops 6 folder." ;;
      esac
      if declare -F bo6_detect_build >/dev/null 2>&1; then
        bo6_detect_build "$raw_dir" "$bo6_source_tag" t10mod quiet
        [ "$BO6_DET_VALID" = "yes" ] ||
          die "Selected folder does not contain a valid Call of Duty: Black Ops 6 installation."
        bo6_dir="$BO6_DET_ROOT"
        sp24_dir="$BO6_DET_SP24_DIR"
        sp24_sub="$BO6_DET_SP24_SUB"
      else
        bo6_dir=$(cd -P -- "$raw_dir" 2>/dev/null && pwd -P) ||
          die "Cannot open the Call of Duty: Black Ops 6 folder."
        sp24_dir="$bo6_dir"
      fi
      ;;
    own|*)
      bo6_source_tag="own"
      bo6_active_prefix="$bo6_ca_prefix"
      raw_dir="${bo6_explicit_dir:-${OWN_BO6_DIR:-}}"
      explicit_fix=$(bo6_explicit_t10_setting)
      [ "$bo6_t10_flag" = "force" ] && explicit_fix="t10mod"
      if [ "$bo6_t10_flag" != "disable" ] && declare -F bo6_detect_build >/dev/null 2>&1 &&
         [ -n "$raw_dir" ] && [ -d "$raw_dir" ]; then
        bo6_detect_build "$raw_dir" own "$explicit_fix" quiet
        if [ "$BO6_DET_VALID" = "yes" ] && [ "$BO6_DET_USE_T10" = "yes" ]; then
          bo6_use_t10=1
          bo6_dir="$BO6_DET_ROOT"
          sp24_dir="$BO6_DET_SP24_DIR"
          sp24_sub="$BO6_DET_SP24_SUB"
        fi
      fi
      if [ "$bo6_use_t10" = 0 ]; then
        bo6_resolve_game_dir
      fi
      ;;
  esac

  # Validate t10-mod.exe presence BEFORE touching display mode, Game Mode, or Wine.
  if [ "$bo6_use_t10" = 1 ]; then
    if declare -F bo6_find_t10_mod >/dev/null 2>&1; then
      bo6_t10_src=$(bo6_find_t10_mod "$bo6_dir" 2>/dev/null || true)
    fi
    if [ -z "$bo6_t10_src" ]; then
      if declare -F bo6_t10_missing_error >/dev/null 2>&1; then
        die "$(bo6_t10_missing_error)"
      else
        die "t10-mod.exe is not installed yet. Download t10-mod.exe from the Nebula Discord server and place it inside your Black Ops 6 folder (or in ~/Library/Application Support/Siliconium/t10mod/t10-mod.exe), then try again. More information is available in the Siliconium Discord: https://discord.gg/4hpEXFqvNR"
      fi
    fi
  fi

  bo6_check_platform

  # Stage t10-mod.exe atomically into the game folder if not already placed there by the user.
  if [ "$bo6_use_t10" = 1 ]; then
    local existing_t10=""
    existing_t10=$(bo6_find_file_ci "$bo6_dir" "t10-mod.exe" 2>/dev/null || true)
    if [ -n "$existing_t10" ] && bo6_is_pe_binary "$existing_t10"; then
      bo6_t10_exe_name="${existing_t10##*/}"
    else
      [ ! -L "$bo6_dir" ] || die "Black Ops 6 game folder cannot be a symlink when staging t10-mod.exe."
      [ ! -L "$bo6_dir/t10-mod.exe" ] || die "Refusing to overwrite symlinked t10-mod.exe in \"$bo6_dir\"."
      bo6_sync_module "$bo6_t10_src" "$bo6_dir/t10-mod.exe" ||
        die "Could not stage t10-mod.exe into \"$bo6_dir\". Check folder permissions and try again."
      bo6_t10_exe_name="t10-mod.exe"
    fi
    exe_rel="$bo6_t10_exe_name"
  fi

  local bo6_title="Call of Duty: Black Ops 6 Campaign"
  local bo6_watch_label="Black Ops 6 Campaign"
  if [ "$bo6_use_t10" = 1 ]; then
    bo6_title="Call of Duty: Black Ops 6 (T10-Mod)"
    bo6_watch_label="Black Ops 6"
  fi

  mkdir -p "$home/logs" "$home/cache" "$bo6_ca_cache" "$bo6_logs"
  /usr/bin/shlock -p $$ -f "$bo6_ca_cache/launch.pid" ||
    die "${bo6_title} is already starting or running."
  bo6_lock_held=1

  # Clean orphan 0-block sparse files only under launch lock and only for Siliconium DepotDownloader folders.
  if { [ -d "$bo6_dir/.DepotDownloader" ] && [ ! -L "$bo6_dir/.DepotDownloader" ]; } ||
     { [ -f "$bo6_dir/.siliconium-bo6-packs.json" ] && [ ! -L "$bo6_dir/.siliconium-bo6-packs.json" ]; }; then
    bo6_cleanup_steam_sparse "$bo6_dir"
  fi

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

    if [ -n "${wine_bin:-}" ] && [ -x "$wine_bin" ]; then
      if [ "$has_randgrid" = 1 ] && [ -n "$drv_name" ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      fi
      if [ "${bo6_use_t10:-0}" = 1 ]; then
        WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          "$wine_bin" sc stop "lumen_randgrid_cer" </dev/null >/dev/null 2>&1 || true
      fi
      if [ "$has_randgrid" = 1 ] || [ "${bo6_use_t10:-0}" = 1 ]; then
        sleep 0.2
      fi
    fi
    rm -f "$bo6_ca_cache/driver.name" 2>/dev/null || true

    if [ -n "${WINESERVER:-}" ] && [ -x "$WINESERVER" ]; then
      bo6_stop_wineserver "$WINESERVER"
    fi

    bo6_clear_locks "$bo6_dir" "$sp24_dir"
    bo6_clean_r4v3n_files "$bo6_active_prefix"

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
  mkdir -p "$bo6_active_prefix" "$bo6_ca_cache" "$bo6_logs"

  # Never leak Rosetta FrameGen, Rosetta audio shim, Steam IDs, or base engine CX_ROOT into ARM64 CrossArch.
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX D3DM_MAX_FPS SteamAppId SteamGameId

  wine_bin="$bo6_ca_engine/bin/wine"
  export PATH="$bo6_ca_engine/bin:$PATH"
  export WINEPREFIX="$bo6_active_prefix"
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
  bo6_setup_prefix "$bo6_active_prefix"

  # Symlink game folder to C:\bo6 inside the isolated prefix: clean ASCII path
  # even with spaces in folder name, zero duplication, zero edits to game files.
  local bo6_link="$bo6_active_prefix/drive_c/bo6"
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
  bo6_tune_prefix "$bo6_active_prefix" ||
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
  local rg_path="" rg_cand_dir=""
  rg_path=$(bo6_find_file_ci "$bo6_dir" "Randgrid.sys" 2>/dev/null || true)
  if [ -z "$rg_path" ] && [ -n "$sp24_dir" ] && [ "$sp24_dir" != "$bo6_dir" ]; then
    rg_path=$(bo6_find_file_ci "$sp24_dir" "Randgrid.sys" 2>/dev/null || true)
  fi
  if [ -z "$rg_path" ] && [ "$bo6_use_t10" = 1 ]; then
    for rg_cand_dir in "cod24" "mp24"; do
      local sub_d=""
      sub_d=$(bo6_find_dir_ci "$bo6_dir" "$rg_cand_dir" 2>/dev/null || true)
      if [ -n "$sub_d" ]; then
        rg_path=$(bo6_find_file_ci "$sub_d" "Randgrid.sys" 2>/dev/null || true)
        [ -n "$rg_path" ] && break
      fi
    done
  fi
  if [ -n "$rg_path" ] && [ -f "$rg_path" ]; then
    has_randgrid=1
    local drv_fallback="atvi-randgrid_sr_offline"
    [ "$bo6_source_tag" = "steam" ] && drv_fallback="atvi-randgrid_sr"
    local drv_sub="${rg_path%/*}"
    [ "$drv_sub" = "$bo6_dir" ] && [ -n "$sp24_dir" ] && drv_sub="$sp24_dir"
    drv_name=$(bo6_detect_driver_name "$bo6_dir" "$drv_sub" "$drv_fallback")
    printf '%s\n' "$drv_name" > "$bo6_ca_cache/driver.name" 2>/dev/null || true
    local rg_rel="${rg_path#"$bo6_dir"/}"
    local win_rg="C:\\bo6\\${rg_rel//\//\\}"
    if ! bo6_service_ready "$wine_bin" "$drv_name" "$win_rg"; then
      printf 'WARNING: Black Ops 6 Randgrid service %s did not confirm RUNNING before launch.\n' \
        "$drv_name" >> "$home/logs/bo6.log" 2>/dev/null || true
    fi
  fi

  # 7. Append BO6 native crack/SDK/CRT DLL overrides AFTER wineboot/regedit/sc
  #    (keeps ARM64EC ucrtbase as Wine builtin). In T10-Mod mode, add version=n,b
  #    so the game loads t10-mod's version.dll (t10-mod.exe itself does not import version.dll);
  #    never set version=n,b in <60 GB Campaign-only mode.
  local crt_ov="" t10_dll_ov="" extra_ov=""
  if [ "$bo6_use_t10" = 1 ]; then
    t10_dll_ov="version=n,b;"
    crt_ov="C:\\bo6\\vcruntime140,C:\\bo6\\vcruntime140_1,C:\\bo6\\msvcp140,C:\\bo6\\concrt140=n,b"
    if [ -n "$sp24_sub" ]; then
      crt_ov="${crt_ov};C:\\bo6\\${sp24_sub}\\vcruntime140,C:\\bo6\\${sp24_sub}\\vcruntime140_1,C:\\bo6\\${sp24_sub}\\msvcp140,C:\\bo6\\${sp24_sub}\\concrt140=n,b"
    fi
  else
    local crt_prefix="C:\\bo6"
    [ -n "$sp24_sub" ] && crt_prefix="C:\\bo6\\${sp24_sub}"
    crt_ov="${crt_prefix}\\vcruntime140,${crt_prefix}\\vcruntime140_1,${crt_prefix}\\msvcp140,${crt_prefix}\\concrt140=n,b"
  fi
  if [ "${BO6_SKIP_VULKAN:-1}" != "0" ]; then
    extra_ov="${extra_ov};vulkan-1=;winevulkan="
    export MVK_CONFIG_LOG_LEVEL=0
  fi
  if [ "${D3DM_ENABLE_METALFX:-1}" = "1" ] && [ "${BO6_SKIP_XESS:-1}" != "0" ]; then
    extra_ov="${extra_ov};libxess="
  fi
  if [ "${BO6_STEAM_OVERLAY_DISABLE_DX12:-1}" != "0" ]; then
    export SteamOverlayDisableDX12=1
  else
    unset SteamOverlayDisableDX12
  fi
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;${t10_dll_ov}discord_game_sdk=n,b;steam_api64=n,b;steam_api64_GSE=n,b;amd_ags_x64=n,b;amd_fidelityfx_dx12=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b;${crt_ov}${extra_ov}"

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

  # Collect launch args dynamically (Campaign-only defaults to hdeyguxs3zaumvlgvybm2vyc;
  # T10-Mod receives only optional GAME_ARGS).
  local launch_args=() arg_line
  if [ "$bo6_use_t10" = 0 ]; then
    while IFS= read -r arg_line; do
      [ -n "$arg_line" ] && launch_args+=("$arg_line")
    done < <(bo6_detect_launch_args "$bo6_dir" "$sp24_dir")
  fi
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  # Evaluate ABI gate strictly for optional BO6 CrossArch shim injection.
  # Invariant #13: NEVER chain standalone libdx12-reflex-sleep-arm64 alongside
  # libbo6-crossarch-arm64 (libbo6-crossarch embeds Reflex JIT v2 for all target
  # game executables via SIL_CROSSARCH_EXE). Only load standalone libdx12-reflex-sleep
  # in T10-Mod mode when BO6_CROSSARCH_NOP=0 (omitting sp24-cod.exe and t10-mod.exe).
  local ca_nop_dylib="$kit/payload/bo6/libbo6-crossarch-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  local ca_abi="" use_ca_nop=0 use_reflex=0 use_ds=0 use_sc=0 use_m4opt=0 bo6_dyld=""
  local eff_sc_cap="${BO6_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local eff_reflex_sleep="${BO6_REFLEX_SLEEP:-${SIL_REFLEX_SLEEP:-1}}"
  local eff_bink_fix="${BO6_BINK_FIX:-0}"
  local eff_bink_jit="${BO6_BINK_JIT:-${SIL_BINK_JIT:-0}}"
  local eff_rwx_elide="${BO6_CROSSARCH_RWX_ELIDE:-${SIL_CROSSARCH_RWX_ELIDE:-0}}"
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
  if [ "$bo6_use_t10" = 1 ] && [ "$use_ca_nop" = 0 ] && [ "$eff_reflex_sleep" != "0" ] && [ -f "$reflex_dylib" ]; then
    use_reflex=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$reflex_dylib"
  fi
  if [ "${BO6_DIRECT_SCANOUT:-1}" != "0" ] && [ "${SIL_DIRECT_SCANOUT:-1}" != "0" ] && [ -f "$ds_dylib" ]; then
    use_ds=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$ds_dylib"
  fi
  if [ "$eff_sc_cap" != "0" ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != "0" ] && [ -f "$sc_dylib" ]; then
    use_sc=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$sc_dylib"
  fi
  if [ -f "$m4_opt_dylib" ] && {
       { [ "${BO6_METAL4_OPT:-1}" != "0" ] && [ "${SIL_METAL4_OPT:-1}" != "0" ]; } ||
       [ "${bo6_eff_cap_fix:-0}" = "1" ] || [ "${bo6_eff_eft_w3d:-0}" = "1" ];
     }; then
    use_m4opt=1
    bo6_dyld="${bo6_dyld:+${bo6_dyld}:}$m4_opt_dylib"
  fi

  local session_log="$bo6_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local bo6_log="$home/logs/bo6.log"
  local gptk4_ver ctrl_summary mtl_ver=3 mode_tag=""
  gptk4_ver=$(bo6_gptk4_version)
  ctrl_summary=$(sil_ca_controller_log_summary "$bo6_ca_engine")
  [ "$D3DM_MTL4" = "1" ] && mtl_ver=4
  if [ "$bo6_use_t10" = 1 ]; then
    if [ "$bo6_source_tag" = "steam" ]; then
      mode_tag="Steam · T10-Mod · "
    else
      mode_tag="Own Files · T10-Mod · "
    fi
  fi
  printf '%s\n' "--- $(date) ${bo6_title} [${mode_tag}Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$bo6_dir exe=${exe_rel} pfx=${bo6_active_prefix##*/} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p w=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sbm=${SIL_BC_STAGE_MASK:-off} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-default} rtz=${D3DM_FORCE_RTZ_TEXWRITE:-def} nan=${D3DM_SAMPLE_NAN_TO_ZERO},${D3DM_FLUSH_POS_INF_TO_NAN} snm=${SIL_SAMPLE_NAN_STAGE_MASK:-off} ov=${D3DM_EXE_OVERRIDE} drawables=${WINE_METAL_MAX_DRAWABLES} shim=${use_ca_nop} reflex=${use_reflex} ds=${use_ds} sc=${use_sc} m4opt=${use_m4opt} cap=${bo6_eff_cap_fix:-0} eft=${bo6_eff_eft_w3d:-0} rm=${bo6_eff_rm:-off} vram_cap=${bo6_eff_vram_cap:-off} bink=${eff_bink_fix} bink_jit=${eff_bink_jit} rwx=${eff_rwx_elide} abi=${ca_abi:-standard} single_step=${BO6_CA_SINGLE_STEP:-1} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${launch_args[*]:-}" >> "$bo6_log"
  printf 'session log: %s\n' "$session_log" >> "$bo6_log"
  [ "$bo6_use_t10" = 1 ] && printf 't10-mod log: %s/t10-mod.log\n' "$bo6_dir" >> "$bo6_log"
  bo6_warn_gptk4_compat "$gptk4_ver" "$ca_abi" "$bo6_log" "" "$use_ca_nop" || true
  bo6_sync_shadercache "$bo6_log"

  step "Launching ${bo6_title} (Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"

  # Campaign-only launches with CWD = C:\bo6\sp24; T10-Mod launches with CWD = C:\bo6.
  local win_cwd_dir="$bo6_link"
  [ "$bo6_use_t10" = 0 ] && [ -n "$sp24_sub" ] && win_cwd_dir="$bo6_link/$sp24_sub"
  cd "$win_cwd_dir" || die "Could not enter Black Ops 6 game folder ($win_cwd_dir)."

  local rc=0 game_debug="$WINEDEBUG" bo6_launch_epoch
  bo6_launch_epoch=$(date +%s)
  if [ "$game_debug" = "-all" ]; then
    game_debug="-all,err+virtual,err+seh"
  fi

  local bo6_t10_game_exes="cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe,sp24-cod.exe"
  local bo6_eff_mic="${BO6_MIC_CAPTURE:-0}"
  # Honor app-level "Keep off" privacy policy (SIL_MIC_CAPTURE=0) over per-game settings.
  if [ "${SIL_MIC_CAPTURE:-}" = "0" ]; then
    bo6_eff_mic=0
  fi
  if [ -n "$bo6_dyld" ]; then
    if [ "$bo6_use_t10" = 1 ]; then
      SIL_BO6_CA_ABI="$ca_abi" \
      SIL_CROSSARCH_ABI="$ca_abi" \
      SIL_CROSSARCH_EXE="${SIL_CROSSARCH_EXE:-$bo6_t10_game_exes}" \
      BO6_REFLEX_SLEEP="$eff_reflex_sleep" \
      SIL_REFLEX_SLEEP="$eff_reflex_sleep" \
      SIL_REFLEX_APP="bo6" \
      SIL_REFLEX_EXE="cod-cod24.exe,cod24-cod.exe,mp24-cod.exe,cod.exe" \
      SIL_REFLEX_BOOST_ON_LL="${BO6_REFLEX_BOOST_ON_LL:-${SIL_REFLEX_BOOST_ON_LL:-1}}" \
      SIL_MIC_CAPTURE="$bo6_eff_mic" \
      SIL_DIRECT_SCANOUT_EXE="${SIL_DIRECT_SCANOUT_EXE:-$bo6_t10_game_exes}" \
      SIL_MTL_CACHE_EXE="${SIL_MTL_CACHE_EXE:-$bo6_t10_game_exes}" \
      SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-$bo6_t10_game_exes}" \
      SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
      SIL_CROSSARCH_RWX_ELIDE="$eff_rwx_elide" \
      BO6_BINK_FIX="$eff_bink_fix" \
      SIL_BINK_JIT="$eff_bink_jit" \
      BO6_CA_SINGLE_STEP="${BO6_CA_SINGLE_STEP:-1}" \
      BO6_MIC_CAPTURE="$bo6_eff_mic" \
      BO6_SKIP_TESS="${BO6_SKIP_TESS:-0}" \
      BO6_PERF_TUNE="$perf_tune" \
      DYLD_INSERT_LIBRARIES="$bo6_dyld" \
      WINEDEBUG="$game_debug" \
        "$wine_bin" "C:\\bo6\\${exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 &
    else
      SIL_BO6_CA_ABI="$ca_abi" \
      SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" \
      SIL_CROSSARCH_RWX_ELIDE="$eff_rwx_elide" \
      BO6_BINK_FIX="$eff_bink_fix" \
      SIL_BINK_JIT="$eff_bink_jit" \
      BO6_CA_SINGLE_STEP="${BO6_CA_SINGLE_STEP:-1}" \
      SIL_MIC_CAPTURE="$bo6_eff_mic" \
      BO6_MIC_CAPTURE="$bo6_eff_mic" \
      BO6_SKIP_TESS="${BO6_SKIP_TESS:-0}" \
      BO6_PERF_TUNE="$perf_tune" \
      DYLD_INSERT_LIBRARIES="$bo6_dyld" \
      WINEDEBUG="$game_debug" \
        "$wine_bin" "C:\\bo6\\${exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 &
    fi
  else
    WINEDEBUG="$game_debug" \
      "$wine_bin" "C:\\bo6\\${exe_rel}" ${launch_args[@]+"${launch_args[@]}"} </dev/null > "$session_log" 2>&1 &
  fi
  wine_pid=$!

  bo6_wait_for_game "$wine_pid" "$session_log" "$mtl_ver" "$attempt" "$bo6_watch_label" "$bo6_active_prefix" || rc=$?
  wine_pid=""
  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$bo6_log"
  local t10_err=""
  # Check launcher.log / session_log even on rc=0 because t10-mod.exe's initial
  # process exits 0 after handing off via ShellExecuteExW("runas") or -updated.
  if [ "$bo6_use_t10" = 1 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    t10_err=$(bo6_extract_t10_error "$session_log" "$bo6_active_prefix" "$bo6_launch_epoch" 2>/dev/null || true)
    if [ "$rc" -eq 0 ] && [ -n "$t10_err" ]; then
      rc=1
    fi
  fi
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
    if [ "$bo6_use_t10" = 1 ] && [ -n "$t10_err" ]; then
      if printf '%s' "$t10_err" | grep -qi 'not a version of Black Ops 6 that t10-mod supports'; then
        die "t10-mod.exe does not support this Black Ops 6 build yet ($t10_err). t10-mod currently supports Black Ops 6 builds up to Season 6 (1.22.0), whereas the latest Steam standalone build (AppID 4384550) is newer. Wait for a t10-mod update from the Nebula Discord server, or select a supported 1.00.0–1.22.0 build in Your Own Game Files. See logs/bo6/$(basename "$session_log")."
      fi
      die "t10-mod.exe reported an error (code $rc): $t10_err. See logs/bo6/$(basename "$session_log")."
    fi
    if [ "$bo6_use_t10" = 1 ] && [ -f "$bo6_dir/t10-mod.log" ]; then
      die "${bo6_title} exited unexpectedly (code $rc). See logs/bo6/$(basename "$session_log") and $bo6_dir/t10-mod.log."
    fi
    die "${bo6_title} exited unexpectedly (code $rc). See logs/bo6/$(basename "$session_log")."
  fi
  return 0
}

bo6_status() {
  local dir="" def_dir="" cached_user="" has_token="no" dd_state="missing"
  local gptk4_state="missing" gptk4_ver="" ca_state="missing"
  local t10_state="missing" t10_path="" t10_found=""
  local own_dir="${OWN_BO6_DIR:-}" own_kind="none" own_size_gb="0" own_uses_t10="no" own_fix="none"

  if declare -F bo6_resolve_steam_dir >/dev/null 2>&1; then
    dir=$(bo6_resolve_steam_dir 2>/dev/null || true)
    def_dir=$(bo6_default_steam_dir)
  else
    dir="${BO6_STEAM_DIR:-}"
    def_dir="$home/games/Call of Duty Black Ops 6"
  fi

  cached_user=$(bo6_detect_cached_dd_user 2>/dev/null || true)
  [ -n "$cached_user" ] && has_token="yes"
  if [ -z "$cached_user" ]; then
    cached_user=$(bo6_detect_steam_login_user 2>/dev/null || true)
  fi

  if [ -f "$kit/tools/depotdownloader.sh" ]; then
    if ( . "$kit/tools/depotdownloader.sh"; SIL_DD_ARCH="arm64" sil_dd_is_installed ); then
      dd_state="installed"
    fi
  fi

  if [ -n "$(bo6_gptk4_bin)" ]; then
    gptk4_state="installed"
    gptk4_ver=$(bo6_gptk4_version)
  fi
  if bo6_has_gptk4_crossarch; then
    ca_state="installed"
  fi

  if declare -F bo6_expected_t10_mod_path >/dev/null 2>&1; then
    t10_path=$(bo6_expected_t10_mod_path)
  else
    t10_path="$home/t10mod/t10-mod.exe"
  fi
  if declare -F bo6_find_t10_mod >/dev/null 2>&1; then
    t10_found=$(bo6_find_t10_mod "$dir" 2>/dev/null || true)
    if [ -z "$t10_found" ] && [ -n "$own_dir" ] && [ -d "$own_dir" ]; then
      t10_found=$(bo6_find_t10_mod "$own_dir" 2>/dev/null || true)
    fi
    if [ -n "$t10_found" ]; then
      t10_state="installed"
      t10_path="$t10_found"
    fi
  fi

  if [ -n "$own_dir" ] && [ -d "$own_dir" ] && declare -F bo6_detect_build >/dev/null 2>&1; then
    own_fix=$(bo6_explicit_t10_setting)
    bo6_detect_build "$own_dir" own "$own_fix" quiet
    own_kind="$BO6_DET_BUILD_KIND"
    own_size_gb="$BO6_DET_SIZE_GB"
    own_uses_t10="$BO6_DET_USE_T10"
  fi

  PERL5LIB= PERL5OPT= /usr/bin/perl - \
    "$dir" "$def_dir" "$cached_user" "$has_token" "$dd_state" \
    "$gptk4_state" "$gptk4_ver" "$ca_state" \
    "$t10_state" "$t10_path" "$own_dir" "$own_kind" "$own_size_gb" "$own_uses_t10" <<'PERL'
use strict;
use warnings;
use JSON::PP ();

my ($install_dir, $def_dir, $cached_user, $has_token, $dd_state,
    $gptk4_state, $gptk4_ver, $ca_state,
    $t10_state, $t10_path, $own_dir, $own_kind, $own_size_gb, $own_uses_t10) = @ARGV;

my %packs_done;
my @langs_done;
my $installed = 0;
my $gamedir = "";

if (defined($install_dir) && $install_dir ne "" && -d $install_dir) {
  my $pack_file = "$install_dir/.siliconium-bo6-packs.json";
  if (-f $pack_file && !-l $pack_file) {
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
          $gamedir = $install_dir;
        }
      }
    }
  }
  if (!$installed) {
    for my $f ("cod-cod24.exe", "t10-mod.exe", "cod.exe", "sp24/sp24-cod.exe") {
      if (-f "$install_dir/$f") {
        $installed = 1;
        $gamedir = $install_dir;
        last;
      }
    }
  }
}

my @core_order = (
  ["Zombies",     "zombies"],
  ["Multiplayer", "multiplayer"],
  ["Campaign",    "campaign"],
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
print "gptk4=$gptk4_state\n";
print "gptk4_version=$gptk4_ver\n";
print "crossarch=$ca_state\n";
print "default_dir=$def_dir\n";
print "t10_mod=$t10_state\n";
print "t10_mod_path=$t10_path\n";
print "own_dir=$own_dir\n";
print "own_build_kind=$own_kind\n";
print "own_size_gb=$own_size_gb\n";
print "own_uses_t10=$own_uses_t10\n";
PERL
}

case "${1:-}" in
status)
  bo6_status
  ;;
detect)
  shift
  target_dir=${1:-}
  det_source=${2:-own}
  det_fix=${3:-}
  [ -n "$det_fix" ] || {
    if [ "$det_source" = "steam" ]; then
      det_fix="t10mod"
    else
      det_fix=$(bo6_explicit_t10_setting)
    fi
  }
  declare -F bo6_detect_build >/dev/null 2>&1 || die "Missing kit/tools/bo6-detect.sh."
  bo6_detect_build "$target_dir" "$det_source" "$det_fix" print
  ;;
download)
  pack=${2:-}
  target_dir=${3:-}
  [ -n "$pack" ] || die "missing pack spec (everything|zombies|multiplayer|campaign|comma-separated|lang:<key>)"
  if [ -z "$target_dir" ]; then
    if declare -F bo6_default_steam_dir >/dev/null 2>&1; then
      target_dir=$(bo6_default_steam_dir)
    else
      target_dir="$home/games/Call of Duty Black Ops 6"
    fi
  fi
  shift 3 || shift $#

  BO6_DD_CLEANUP_DONE=0
  trap '_bo6_dd_cleanup' EXIT
  trap '_bo6_dd_on_signal 143' TERM
  trap '_bo6_dd_on_signal 130' INT
  trap '_bo6_dd_on_signal 129' HUP

  mkdir -p "$target_dir" || die "Cannot create folder \"$target_dir\". Check permissions and try again."
  bo6_ensure_depotdownloader || die "Could not prepare DepotDownloader for Black Ops 6."
  bo6_save_setting "BO6_STEAM_DIR" "$target_dir"

  trap - EXIT TERM INT HUP
  exec /bin/bash "$kit/tools/bo6-depot.sh" \
    --dd "$bo6_dd_bin" \
    --pack "$pack" \
    --dir "$target_dir" \
    --work-dir "$bo6_dd_dir" \
    --xdg-data "$bo6_dd_xdg" \
    "$@"
  ;;
locate)
  target_dir=${2:-}
  [ -n "$target_dir" ] && [ -d "$target_dir" ] || die "Choose an existing Black Ops 6 folder."
  target_dir=$(cd -P -- "$target_dir" 2>/dev/null && pwd -P) || target_dir=${target_dir%/}
  case "$target_dir/" in
    */.MacPacker-*/*) die "Wait for extraction to finish and select the final Black Ops 6 folder." ;;
  esac
  if declare -F bo6_detect_build >/dev/null 2>&1; then
    bo6_detect_build "$target_dir" steam t10mod quiet
    [ "$BO6_DET_VALID" = "yes" ] ||
      die "That folder does not look like a Black Ops 6 installation (expected cod-cod24.exe, t10-mod.exe, cod.exe, or sp24/sp24-cod.exe)."
    target_dir="$BO6_DET_ROOT"
  elif ! bo6_find_file_ci "$target_dir" "cod-cod24.exe" >/dev/null 2>&1 &&
       ! bo6_find_file_ci "$target_dir" "t10-mod.exe" >/dev/null 2>&1 &&
       ! bo6_find_file_ci "$target_dir" "cod.exe" >/dev/null 2>&1 &&
       [ ! -f "$target_dir/.siliconium-bo6-packs.json" ]; then
    die "That folder does not look like a Black Ops 6 installation."
  fi
  bo6_save_setting "BO6_STEAM_DIR" "$target_dir"
  step "Linked Black Ops 6 Steam Library folder: $target_dir"
  ;;
clear-auth)
  rm -rf "$bo6_dd_xdg"
  mkdir -p "$bo6_dd_xdg" && chmod 700 "$bo6_dd_xdg"
  step "Cleared saved BO6 Depot Downloader Steam login"
  ;;
launch)
  shift
  bo6_launch_mode="own"
  bo6_mode_explicit=0
  bo6_t10_flag="auto"
  bo6_explicit_dir=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --steam)
        bo6_launch_mode="steam"
        bo6_mode_explicit=1
        bo6_t10_flag="force"
        ;;
      --own)
        bo6_launch_mode="own"
        bo6_mode_explicit=1
        ;;
      --t10)
        if [ "$bo6_mode_explicit" = 0 ]; then
          bo6_launch_mode="t10"
        fi
        bo6_t10_flag="force"
        ;;
      --no-t10)
        bo6_t10_flag="disable"
        ;;
      --dir)
        shift
        [ "$#" -gt 0 ] || die "missing path after --dir"
        bo6_explicit_dir=$1
        ;;
      *) die "usage: bo6.sh launch [--steam|--own|--t10|--no-t10] [--dir <path>]" ;;
    esac
    shift
  done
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
  die "usage: bo6.sh status | detect <dir> [own|steam] | download <packs_spec> <dir> [...] | locate <dir> | clear-auth | launch [--steam|--own|--t10|--no-t10] [--dir <path>] | stop | reset"
  ;;
esac
