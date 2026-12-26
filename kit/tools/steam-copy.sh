# Siliconium: the copies of Steam games that community clients play from
# (CoD4X: tools/cod4x.sh, IW7-Mod: tools/iw7mod.sh) and Black Ops III's Mod
# Tools work from (bo3-modtools.sh), sourced by them. Also run:
#
#   steam-copy.sh tidy                    every copy nobody is using: Steam's
#                                         files leave it (launch.sh before a
#                                         start, the app when it opens)
#   steam-copy.sh release <client> <copy> <generation> [seconds]
#                                         after a game (launch.sh): the same for
#                                         that copy, after a wait, unless it was
#                                         made again or is in use meanwhile
#   steam-copy.sh release-all <client>    (uninstall.sh) every copy of a client
#
# Steam's own game folder is never changed. A client that must change or add
# files in it (CoD4X replaces iw3mp.exe and mss32.dll, IW7-Mod adds
# iw7-mod.exe) plays from a copy of it in Siliconium's folder, made with APFS
# clones at each start: a whole game in a fraction of a second and no disk
# space (Infinite Warfare, 1753 files, ~100 GB: 0.29 s; going through it file
# by file, as before, took 8.5 s). A minute after the game quits, Steam's files
# leave the copy again, so between games it holds only the client's own files
# (its executable, profile, saves, logs, what it downloaded). So:
#  - a game uninstalled in Steam gives its space back (the copy no longer
#    holds it); files Steam updates or removes are not held either;
#  - each start has Steam's files as they are now;
#  - Time Machine does not back the game up a second time: the copy is
#    excluded while it holds Steam's files (its sticky xattr, as tmutil
#    addexclusion writes it), then included again for the client's files.
# Which files are Steam's: the list made when the copy was cloned
# (.siliconium-steam-files: "f <file>" and "d <folder>"; empty between games).
# The client's are the ones its list below names (as they were kept before)
# and any file that did not come from Steam's folder. A copy made by an older
# Siliconium (no list) is read against Steam's folder as it is now.
# Without clones (Steam's library on another volume) the copy takes real
# space: CoD4X then keeps it between games and copies again only what Steam
# changed (IW7-Mod refuses instead, ~100 GB); Steam's files leave it once the
# game is no longer in Steam.

sil_copy_home=${home:-${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}}
sil_copy_error= sil_copy_dir= sil_copy_gen=
# com.apple.metadata:com_apple_backup_excludeItem = "com.apple.backupd" (bplist)
sil_copy_tm=62706C69737430305F1011636F6D2E6170706C652E6261636B75706408000000000000010100000000000000010000000000000000000000000000001C

# The client's own files in its copy (Siliconium's state files too)
sil_copy_own() {   # <client> <path in the copy>
  case "$2" in .siliconium-*) return 0 ;; esac
  case "$1" in
    cod4x) case "$2" in iw3mp.exe|mss32.dll|miles32.dll|players/*|__*|*.log|cod4x18_dedrun.exe|mods/mp_bots/*|main/localbotserver.cfg|usermaps/cod4x_patchv2/*) return 0 ;; esac ;;
    iw7mod) case "$2" in iw7-mod.exe|iw7-mod.exe.old|iw7-mod/*|players2/*|minidumps/*|*.log) return 0 ;; esac ;;
    horizonmw) case "$2" in hmw-mod.exe|hmw-mod.exe.old|hmw-mod/*|hmw-usermaps/*|players2/*|minidumps/*|imgui.ini|*.log) return 0 ;; esac ;;
    cod1plus) case "$2" in mss32.dll|mss32_original.dll|cod1reloaded.ini|cod1reloaded.log|cod1reloaded.gammadesk|rulesets/*|__rPAM*/*|main/zz_cod1x_ui.pk3|Main/zz_cod1x_ui.pk3|main/config_mp.cfg|Main/config_mp.cfg|main/demos/*|Main/demos/*|main/screenshots/*|Main/screenshots/*|__*|*.log) return 0 ;; esac ;;
  esac
  return 1
}
# The client's game process (its copy is in use while it runs). Mod Tools:
# any Windows program started from the workspace (the tools, a map test), by
# its Mac path or by the workspace's drive letter (bo3-modtools.sh)
sil_copy_exe() {
  local l ws=${2:-"$sil_copy_home/bo3-modtools/Call of Duty Black Ops III"}
  case "$1" in
    cod4x) echo 'iw3mp\.exe' ;; iw7mod) echo 'iw7-mod\.exe|cb-launcher\.exe' ;; horizonmw) echo 'hmw-mod\.exe' ;; cod1plus) echo '[Cc]o[Dd][Mm][Pp]\.exe' ;;
    bo3-modtools)
      l=$(sil_copy_drive "$ws")
      if [ -n "$l" ]; then
        printf '%s' '(\.siliconium|Siliconium)[/\]bo3-modtools[/\].*\.exe|(^|[^A-Za-z])['"$l$(printf '%s' "$l" | tr '[:lower:]' '[:upper:]')"']:\\.*\.exe'
      else printf '%s' '(\.siliconium|Siliconium)[/\]bo3-modtools[/\].*\.exe'; fi ;;
  esac
}
# The drive letter (lowercase) Steam's prefix maps to <folder>, if any
sil_copy_drive() {
  local d l
  for d in "$sil_copy_home/prefix-steam/dosdevices/"?:; do
    [ "$(readlink "$d" 2> /dev/null)" = "$1" ] || continue
    l=${d##*/}; printf '%s' "${l%:}"; return 0
  done
}
sil_copy_main() { case "$1" in cod4x) echo iw3mp.exe ;; iw7mod) echo iw7_ship.exe ;; horizonmw) echo h1_mp64_ship.exe ;; cod1plus) echo CoDMP.exe ;; bo3-modtools) echo BlackOps3.exe ;; esac; }
# Folders kept in a copy between sessions even when empty (the Mac folder of
# the player's Mod Tools work links to them)
sil_copy_keep_dirs() {
  case "$1" in bo3-modtools) echo "map_source usermaps mods model_export source_data texture_assets sound_assets" ;; esac
}
# Clients whose own files are all the ones that did not come from Steam (no
# names of Steam's files are theirs): their lists skip the per-file check
# (Black Ops III and its Mod Tools: ~188,000 files, 14 s in that loop)
sil_copy_no_own() { [ "$1" = bo3-modtools ]; }

sil_copy_files() {   # <folder>: its files, one path per line, sorted
  (cd "$1" && find . -mindepth 1 \( -type f -o -type l \) -print) | sed -e 's|^\./||' -e '/^\.siliconium-/d' | LC_ALL=C sort
}
sil_copy_list() {    # <client> <Steam's folder or its fresh copy>: Steam's files and folders
  local rel
  if sil_copy_no_own "$1"; then
    sil_copy_files "$2" | sed 's/^/f /'
  else
    sil_copy_files "$2" | while IFS= read -r rel; do
      sil_copy_own "$1" "$rel" || printf 'f %s\n' "$rel"
    done
  fi
  (cd "$2" && find . -mindepth 1 -type d -print) | sed 's|^\./||' | LC_ALL=C sort | sed 's|^|d |'
}

# One change to a copy at a time (a start, the release after a game, tidy)
sil_copy_lock() {    # <copy>
  local l="$1.lock" p i empty=0
  for i in $(seq 1 120); do
    if mkdir "$l" 2> /dev/null; then echo $$ > "$l/pid"; return 0; fi
    p=$(cat "$l/pid" 2> /dev/null)
    if [ -n "$p" ]; then
      kill -0 "$p" 2> /dev/null || { rm -rf "$l"; continue; }   # its holder is gone
    else
      empty=$((empty + 1)); [ "$empty" -lt 60 ] || { rm -rf "$l"; continue; }
    fi
    sleep 0.5
  done
  return 1
}
sil_copy_unlock() { rm -rf "$1.lock"; }
# Remove a staging or old copy even if files inside are read-only or locked.
sil_copy_rm() {      # <path>
  [ -e "$1" ] || [ -L "$1" ] || return 0
  rm -rf "$1" 2> /dev/null && [ ! -e "$1" ] && [ ! -L "$1" ] && return 0
  chflags -R nouchg "$1" 2> /dev/null || true
  chmod -RN "$1" 2> /dev/null || true
  chmod -R u+w "$1" 2> /dev/null || true
  rm -rf "$1" 2> /dev/null || true
  [ ! -e "$1" ] && [ ! -L "$1" ]
}
# A change stopped half way (Siliconium quit, the Mac went off): the copy is
# the previous one or the new one, never lost
sil_copy_recover() { # <copy>
  if [ ! -d "$1" ] && [ -d "$1.old" ]; then mv "$1.old" "$1" || true; fi
  if [ -d "$1" ]; then sil_copy_rm "$1.old" || true; fi
  sil_copy_rm "$1.part" || true
}
# In use: a start that made it is still running, or the client's game is
sil_copy_busy() {    # <client> <copy>
  local p
  p=$(cat "$2/.siliconium-in-use" 2> /dev/null)
  [ -n "$p" ] && kill -0 "$p" 2> /dev/null && return 0
  pgrep -if "$(sil_copy_exe "$1" "$2")" > /dev/null && return 0
  return 1
}
# Choose the copy folder for <client> given <src>:
#  - same volume as Siliconium's home: "$sil_copy_home/$client/<Game>" (unchanged)
#  - external APFS volume (writable): "<lib_or_parent>/.siliconium/$client/<Game>"
#    so APFS clonefile(2) stays on the same volume (instant, 0 extra bytes!)
#  - non-APFS external volume (exFAT/HFS+): "$sil_copy_home/$client/<Game>"
#    (staged with zero-space symlinks for IW7-Mod/Horizon MW, or full copy for CoD4X/COD1Plus)
sil_copy_target_dir() {   # <client> <src>
  local client=$1 src=${2%/} name home_dev src_dev base lib_root
  name=$(basename -- "$src")
  home_dev=$(stat -Lf %d "$sil_copy_home" 2> /dev/null || echo "")
  src_dev=$(stat -Lf %d "$src" 2> /dev/null || echo "")
  if [ -n "$home_dev" ] && [ -n "$src_dev" ] && [ "$home_dev" != "$src_dev" ] &&
     df -T apfs "$src" > /dev/null 2>&1; then
    case "$src/" in
      */[Ss][Tt][Ee][Aa][Mm][Aa][Pp][Pp][Ss]/[Cc][Oo][Mm][Mm][Oo][Nn]/*)
        lib_root=${src%%/[Ss][Tt][Ee][Aa][Mm][Aa][Pp][Pp][Ss]/[Cc][Oo][Mm][Mm][Oo][Nn]/*}
        [ -n "$lib_root" ] || lib_root=$(dirname -- "$(dirname -- "$(dirname -- "$src")")")
        base="$lib_root/.siliconium" ;;
      *)
        base="$(dirname -- "$src")/.siliconium" ;;
    esac
    if mkdir -p "$base/$client" 2> /dev/null && [ -w "$base/$client" ]; then
      printf '%s\n' "$base/$client/$name"
      return 0
    fi
  fi
  printf '%s\n' "$sil_copy_home/$client/$name"
}
# Record external copy directories so sil_copy_tidy and uninstall.sh release them too.
sil_copy_track_external() {   # <client> <dst>
  local client=$1 dst=${2%/} reg="$sil_copy_home/cache/external-copies.list" entry
  case "$dst" in "$sil_copy_home/"*) return 0 ;; esac
  mkdir -p "$sil_copy_home/cache" 2> /dev/null || return 0
  entry=$(printf '%s\t%s' "$client" "$dst")
  if [ -f "$reg" ] && grep -Fxq "$entry" "$reg" 2> /dev/null; then return 0; fi
  printf '%s\n' "$entry" >> "$reg" 2> /dev/null || true
}
# Zero-space symlink staging (real directories, symlinked Steam files) used when
# a large Steam game (IW7-Mod, Horizon MW) lives on a non-APFS external drive
# (e.g. exFAT) where APFS clonefile is unavailable. Steam's files stay untouched.
sil_copy_symlink_stage() {   # <src> <dst>
  local src=${1%/} dst=${2%/}
  mkdir -p "$dst" || return 1
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e '
      use strict;
      use warnings;
      my ($src, $dst) = @ARGV;
      sub walk {
        my ($s, $d) = @_;
        opendir(my $dh, $s) or die "opendir $s: $!";
        my @entries = readdir($dh);
        closedir($dh);
        for my $e (@entries) {
          next if $e eq "." || $e eq ".." || $e eq ".DS_Store";
          my $sp = "$s/$e";
          my $dp = "$d/$e";
          if (!-l $sp && -d $sp) {
            mkdir($dp) unless -d $dp;
            walk($sp, $dp);
          } else {
            symlink($sp, $dp) or die "symlink $dp -> $sp: $!";
          }
        }
      }
      walk($src, $dst);
    ' "$src" "$dst" 2> /dev/null && return 0
    rm -rf "$dst"
    mkdir -p "$dst" || return 1
  fi
  local d f rel
  while IFS= read -r -d '' d; do
    rel=${d#./}
    mkdir -p "$dst/$rel" || return 1
  done < <(cd "$src" && find . -mindepth 1 -type d -print0)
  while IFS= read -r -d '' f; do
    rel=${f#./}
    case "${rel##*/}" in .DS_Store) continue ;; esac
    ln -s "$src/$rel" "$dst/$rel" || return 1
  done < <(cd "$src" && find . -mindepth 1 \( -type f -o -type l \) -print0)
}
# Steam's folder an older Siliconium's copy came from, when the game is there
sil_copy_source() {  # <client> <copy>
  local name=${2##*/} key s
  case "$1" in cod4x) key=COD4X_DIR ;; iw7mod) key=IW7MOD_DIR ;; horizonmw) key=HMW_DIR ;; cod1plus) key=OWN_COD1_DIR ;; *) return 1 ;; esac
  for s in "$(sed -n "s/^$key=//p" "$sil_copy_home/settings.conf" 2> /dev/null | tail -1)" \
           "$sil_copy_home/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/$name"; do
    [ -n "$s" ] && [ "${s##*/}" = "$name" ] && [ -f "$s/$(sil_copy_main "$1")" ] || continue
    case "$s/" in */steamapps/common/*) printf '%s\n' "$s"; return 0 ;; esac
  done
  return 1
}

# Record baseline (size, mtime) for Steam-supplied files so edited samples or
# author-created files are never discarded on refresh or delayed release.
sil_copy_record_meta() {   # <copy_dir> <steam_list> <out_meta>
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$1" "$2" "$3" <<'PERL'
use strict;
use warnings;
my ($root, $list, $out) = @ARGV;
open my $in, '<:raw', $list or exit 1;
open my $fh, '>:raw', $out  or exit 1;
while (my $line = <$in>) {
  chomp $line;
  next unless $line =~ s/^f //;
  my @st = lstat("$root/$line");
  next unless @st;
  my $kind = -l _ ? 'l' : 'f';
  print {$fh} "$kind\t$st[7]\t$st[9]\t$line\n" or exit 1;
}
close $fh or exit 1;
PERL
}

# Print relative paths of Steam-listed files whose baseline (kind, size, mtime)
# changed on disk — or that are missing from baseline metadata — so edited
# samples and uncertain creator files are never discarded on refresh.
sil_copy_modified_steam_files() {   # <copy_dir> <meta_file> <steam_list>
  local root=$1 meta=$2 steam_list=$3
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 1
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$root" "$meta" "$steam_list" <<'PERL'
use strict;
use warnings;
my ($root, $meta, $steam_list) = @ARGV;
sub safe_rel {
  my ($p) = @_;
  return 0 unless defined $p && length $p;
  return 0 if $p =~ m{\0} || $p =~ m{^/} || $p =~ m{(?:^|/)\.\.?(?:/|$)} || $p =~ m{//};
  return 1;
}
exit 1 if -l $meta;
open my $in, '<:raw', $meta or exit 1;
my %base;
while (my $line = <$in>) {
  chomp $line;
  my ($kind, $sz, $mt, $rel) = split /\t/, $line, 4;
  exit 1 unless defined $kind && defined $sz && defined $mt && safe_rel($rel);
  $base{$rel} = [$kind, $sz, $mt];
}
close $in or exit 1;
open my $sl, '<:raw', $steam_list or exit 1;
while (my $rel = <$sl>) {
  chomp $rel;
  next unless length $rel;
  exit 1 unless safe_rel($rel);
  my @st = lstat("$root/$rel");
  next unless @st;
  my $b = $base{$rel};
  if (!$b) {
    # Missing baseline row for an existing file: preserve as uncertain rather than discarding.
    print "$rel\n";
    next;
  }
  my $cur_kind = -l _ ? 'l' : 'f';
  if ($cur_kind ne $b->[0] || $st[7] != $b->[1] || $st[9] != $b->[2]) {
    print "$rel\n";
  }
}
close $sl or exit 1;
PERL
}

# The client's files from the previous copy into the new one: its own files,
# author-created files (even if a later Steam depot update introduces the same
# path), and Steam-supplied sample files the creator modified on disk.
sil_copy_carry() {   # <client> <previous copy> <new copy>
  local client=$1 old=$2 new=$3 t rel d
  t=$(mktemp -d "${TMPDIR:-/tmp}/siliconium-copy.XXXXXX") || return 1
  if ! sil_copy_files "$old" > "$t/old" || ! sil_copy_files "$new" > "$t/new"; then
    rm -rf "$t"; return 1
  fi
  if [ -f "$old/.siliconium-steam-files" ]; then
    sed -n 's/^f //p' "$old/.siliconium-steam-files" | LC_ALL=C sort > "$t/steam" || { rm -rf "$t"; return 1; }
  else
    cp "$t/new" "$t/steam" || { rm -rf "$t"; return 1; }
  fi
  if sil_copy_no_own "$client"; then
    # Author-created files (not in old Steam manifest) are ALWAYS preserved even if
    # a newer Steam depot update adds a file at the same path; modified Steam samples
    # (detected via baseline .siliconium-steam-meta) are also preserved.
    # If Steam files are still present in $old yet baseline metadata is missing or
    # unreadable, abort refresh instead of risking silent loss of creator edits.
    if [ -s "$t/steam" ] && { [ ! -f "$old/.siliconium-steam-meta" ] || [ -L "$old/.siliconium-steam-meta" ]; }; then
      sil_copy_error="Missing baseline metadata in $old; refusing to refresh over potential creator edits."
      rm -rf "$t"
      return 1
    fi
    {
      LC_ALL=C comm -23 "$t/old" "$t/steam" || exit 1
      if [ -s "$t/steam" ]; then
        sil_copy_modified_steam_files "$old" "$old/.siliconium-steam-meta" "$t/steam" || exit 1
      fi
    } | LC_ALL=C sort -u > "$t/carry" || { rm -rf "$t"; return 1; }
  else
    {
      while IFS= read -r rel; do sil_copy_own "$client" "$rel" && printf '%s\n' "$rel"; done < "$t/old"
      LC_ALL=C comm -23 "$t/old" "$t/steam" | LC_ALL=C comm -23 - "$t/new"
    } | LC_ALL=C sort -u > "$t/carry" || { rm -rf "$t"; return 1; }
  fi
  # (the Mod Tools' workspace: thousands of the player's files, converted
  # textures among them; one Python process clones them, as sil_copy_merge)
  if sil_copy_no_own "$client" && [ -s "$t/carry" ] && xcode-select -p > /dev/null 2>&1; then
    local py_rc=0
    /usr/bin/python3 -I - "$old" "$new" "$t/carry" 2> /dev/null <<'PY' || py_rc=$?
import ctypes, errno, os, sys
libc = ctypes.CDLL(None, use_errno=True)
old, new, listing = sys.argv[1:4]
for rel in open(listing, encoding='utf-8', errors='surrogateescape').read().split('\n'):
    if not rel:
        continue
    if rel.startswith('/') or '\x00' in rel:
        sys.exit(1)
    parts = rel.split('/')
    if any(p in ('', '.', '..') for p in parts):
        sys.exit(1)
    cur = new
    for seg in parts[:-1]:
        cur = os.path.join(cur, seg)
        if os.path.islink(cur):
            sys.exit(1)
    s, d = os.path.join(old, rel), os.path.join(new, rel)
    os.makedirs(os.path.dirname(d), exist_ok=True)
    if os.path.lexists(d):
        os.unlink(d)
    if os.path.islink(s):
        os.symlink(os.readlink(s), d)
    elif libc.clonefile(s.encode('utf-8', 'surrogateescape'), d.encode('utf-8', 'surrogateescape'), 1) != 0:
        err = ctypes.get_errno()
        if err in (errno.EXDEV, errno.ENOTSUP, errno.EOPNOTSUPP, errno.ENOSYS):
            sys.exit(2)  # fallback to shell copy
        sys.exit(1)
PY
    if [ "$py_rc" -eq 0 ]; then
      : > "$t/carry"
    elif [ "$py_rc" -ne 2 ]; then
      rm -rf "$t"; return 1
    fi
  fi
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    case "$rel" in /*) rm -rf "$t"; return 1 ;; esac
    case "/$rel/" in */../*|*/./*|//* ) rm -rf "$t"; return 1 ;; esac
    # Refuse symlink ancestors inside destination before creating or replacing files
    local sub_anc=${rel%/*} anc_cur="$new" seg
    if [ "$sub_anc" != "$rel" ]; then
      while [ -n "$sub_anc" ]; do
        seg=${sub_anc%%/*}
        anc_cur="$anc_cur/$seg"
        [ ! -L "$anc_cur" ] || { rm -rf "$t"; return 1; }
        [ "$sub_anc" = "${sub_anc#*/}" ] && break
        sub_anc=${sub_anc#*/}
      done
    fi
    d=$(dirname -- "$new/$rel")
    mkdir -p "$d" && rm -f "$new/$rel" || { rm -rf "$t"; return 1; }
    if [ -L "$old/$rel" ]; then
      ln -s "$(readlink "$old/$rel")" "$new/$rel"
    else
      cp -cp "$old/$rel" "$new/$rel" 2> /dev/null || cp -p "$old/$rel" "$new/$rel"
    fi || { rm -rf "$t"; return 1; }
  done < "$t/carry"
  # (empty folders the client made)
  while IFS= read -r -d '' rel; do
    rel=${rel#./}
    [ -n "$rel" ] || continue
    case "$rel" in /*) rm -rf "$t"; return 1 ;; esac
    case "/$rel/" in */../*|*/./*|//* ) rm -rf "$t"; return 1 ;; esac
    local dir_rem="$rel" anc_cur="$new" seg
    while [ -n "$dir_rem" ]; do
      seg=${dir_rem%%/*}
      anc_cur="$anc_cur/$seg"
      [ ! -L "$anc_cur" ] || { rm -rf "$t"; return 1; }
      [ "$dir_rem" = "${dir_rem#*/}" ] && break
      dir_rem=${dir_rem#*/}
    done
    mkdir -p "$new/$rel" || { rm -rf "$t"; return 1; }
  done < <(cd "$old" && find . -mindepth 1 -type d -empty -print0)
  rm -rf "$t"
  return 0
}

# A full copy (no clones) brought up to date: what Steam changed is copied
# again, what Steam removed goes
sil_copy_sync_full() {   # <client> <Steam's folder> <copy>
  local client=$1 src=$2 dst=$3 s d rel
  while IFS= read -r -d '' s; do
    rel=${s#"$src"/}
    sil_copy_own "$client" "$rel" && continue
    d="$dst/$rel"
    [ -f "$d" ] && [ "$(stat -f '%z %m' "$s")" = "$(stat -f '%z %m' "$d")" ] && continue
    mkdir -p "$(dirname "$d")" && rm -f "$d" && { cp -cp "$s" "$d" 2> /dev/null || cp -p "$s" "$d"; } || return 1
  done < <(find "$src" -type f -print0)
  sil_copy_list "$client" "$src" > "$dst/.siliconium-steam-files.new" || return 1
  LC_ALL=C comm -23 <(sed -n 's/^f //p' "$dst/.siliconium-steam-files" 2> /dev/null | LC_ALL=C sort) \
    <(sed -n 's/^f //p' "$dst/.siliconium-steam-files.new" | LC_ALL=C sort) |
    while IFS= read -r rel; do rm -f "$dst/$rel"; done
  mv -f "$dst/.siliconium-steam-files.new" "$dst/.siliconium-steam-files"
}

# Two Steam folders in one copy, the second's files over the first's, with
# APFS clones (no disk space). clonefile(2) clones a whole folder tree in one
# call: the second folder is cloned whole, then each entry of the first it
# does not have, also whole; folders both have are merged the same way one
# level down. One Python process does it (Black Ops III + its Mod Tools,
# 187,600 files: 3.2 s for the tools' tree); cp -c, a process per entry and a
# file at a time inside folders both have, took 46 s (12.5 s merging only
# zone/). Python only when the Command Line Tools are there (otherwise macOS's
# python3 asks to install them); cp -c otherwise.
sil_copy_merge() {   # <first> <second> <copy>
  local e n f
  if xcode-select -p > /dev/null 2>&1; then
    /usr/bin/python3 -I - "$1" "$2" "$3" 2> /dev/null <<'PY' && return 0
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
def clone(a, b):   # CLONE_NOFOLLOW: a link is cloned as a link
    if libc.clonefile(a.encode(), b.encode(), 1) != 0:
        raise OSError(ctypes.get_errno(), b)
def merge(src, dst):
    for n in os.listdir(src):
        s, d = os.path.join(src, n), os.path.join(dst, n)
        if not os.path.lexists(d):
            clone(s, d)
        elif os.path.isdir(s) and not os.path.islink(s) and os.path.isdir(d) and not os.path.islink(d):
            merge(s, d)
first, second, copy = sys.argv[1:4]
clone(second, copy)
merge(first, copy)
PY
    rm -rf "$3"
  fi
  cp -cRp "$2" "$3" 2> /dev/null || return 1
  while IFS= read -r -d '' e; do
    n=${e##*/}
    if [ ! -e "$3/$n" ] && [ ! -L "$3/$n" ]; then
      cp -cRp "$e" "$3/$n" 2> /dev/null || return 1
    elif [ -d "$e" ] && [ ! -L "$e" ] && [ -d "$3/$n" ] && [ ! -L "$3/$n" ]; then
      while IFS= read -r -d '' f; do
        f=${f#./}
        [ -e "$3/$n/$f" ] || [ -L "$3/$n/$f" ] && continue
        mkdir -p "$(dirname "$3/$n/$f")" && cp -cp "$e/$f" "$3/$n/$f" 2> /dev/null || return 1
      done < <(cd "$e" && find . -mindepth 1 \( -type f -o -type l \) -print0)
    fi
  done < <(find "$1" -mindepth 1 -maxdepth 1 -print0)
}
# sil_copy_make <client> <Steam's folder> <copy> [<Steam's folder 2>]: the
# copy for this start, with Steam's current files and the client's own. A
# second folder goes over the first (Black Ops III's Mod Tools: Steam puts
# them in a folder of their own, the tools need them beside the game). Sets
# sil_copy_dir and sil_copy_gen when Steam's files are to leave it after the
# game (clones); sil_copy_error says why it failed ("clones": no APFS clones,
# for IW7-Mod and the Mod Tools).
sil_copy_make() {
  local client=$1 src=${2%/} dst=${3%/} over=${4:-} part old full= cp_src cp_over="" src_dev="" dst_dev="" over_dev="" same_apfs=0 main_exe="" legacy_dst=""
  part="$dst.part" old="$dst.old"
  sil_copy_error= sil_copy_dir= sil_copy_gen=
  case "$dst" in
    "$sil_copy_home/cod4x/"?*|"$sil_copy_home/iw7mod/"?*|"$sil_copy_home/horizonmw/"?*|"$sil_copy_home/cod1plus/"?*|"$sil_copy_home/bo3-modtools/"?*) ;;
    */.siliconium/cod4x/?*|*/.siliconium/iw7mod/?*|*/.siliconium/horizonmw/?*|*/.siliconium/cod1plus/?*|*/.siliconium/bo3-modtools/?*) ;;
    *) sil_copy_error="unexpected copy folder: $dst"; return 1 ;;
  esac
  mkdir -p "$(dirname "$dst")" || return 1
  sil_copy_track_external "$client" "$dst"
  sil_copy_lock "$dst" || { sil_copy_error="Siliconium is still updating its copy of the game: press Play again in a moment."; return 1; }
  sil_copy_recover "$dst"
  if [ -e "$part" ] || [ -L "$part" ]; then
    sil_copy_error="Could not clear the previous staging copy at $part."
    sil_copy_unlock "$dst"
    return 1
  fi
  # Resolve a symlinked source directory so cp -cRp clones real files instead
  # of copying the symlink itself (which would break relative links or expose
  # the original Steam folder to sil_copy_release).
  cp_src=$src
  if [ -L "$src" ]; then
    cp_src=$(cd -P -- "$src" 2> /dev/null && pwd -P) || {
      sil_copy_error="The game folder link is unavailable: $src"
      sil_copy_unlock "$dst"
      return 1
    }
  fi
  if [ -n "$over" ]; then
    cp_over=$over
    if [ -L "$over" ]; then
      cp_over=$(cd -P -- "$over" 2> /dev/null && pwd -P) || {
        sil_copy_error="The overlay folder link is unavailable: $over"
        sil_copy_unlock "$dst"
        return 1
      }
    fi
  fi
  # Modern macOS cp -c falls back to a full copyfile(2) across filesystems.
  # Only attempt APFS clones when source and destination share the same APFS
  # volume so external non-APFS drives take the zero-space symlink or full-copy path.
  src_dev=$(stat -Lf %d "$cp_src" 2> /dev/null || echo "")
  dst_dev=$(stat -Lf %d "$(dirname "$dst")" 2> /dev/null || echo "")
  if [ -n "$src_dev" ] && [ -n "$dst_dev" ] && [ "$src_dev" = "$dst_dev" ] &&
     df -T apfs "$cp_src" > /dev/null 2>&1; then
    same_apfs=1
  fi
  if [ -n "$cp_over" ] && [ "$same_apfs" = 1 ]; then
    over_dev=$(stat -Lf %d "$cp_over" 2> /dev/null || echo "")
    [ "$over_dev" = "$dst_dev" ] || same_apfs=0
  fi
  if [ "$same_apfs" != 1 ] ||
     ! if [ -n "$cp_over" ]; then sil_copy_merge "$cp_src" "$cp_over" "$part"; else cp -cRp "$cp_src" "$part" 2> /dev/null; fi; then
    sil_copy_rm "$part" || true
    if [ "$client" = iw7mod ] || [ "$client" = horizonmw ]; then
      printf '==> %s\n' "Linking Steam game files from external drive (zero extra disk space)"
      if ! sil_copy_symlink_stage "$cp_src" "$part"; then
        sil_copy_rm "$part" || true
        sil_copy_error=clones
        sil_copy_unlock "$dst"
        return 1
      fi
    elif [ "$client" != cod4x ] && [ "$client" != cod1plus ]; then
      sil_copy_error=clones; sil_copy_unlock "$dst"; return 1
    else
      if [ -f "$dst/.siliconium-full-copy" ]; then   # kept between games: brought up to date
        sil_copy_sync_full "$client" "$cp_src" "$dst" || { sil_copy_unlock "$dst"; return 1; }
        printf '%s\n' "$cp_src" > "$dst/.siliconium-full-copy"
        echo $$ > "$dst/.siliconium-in-use"
        sil_copy_unlock "$dst"
        return 0
      fi
      if [ "$client" = cod1plus ]; then
        printf '==> %s\n' "Copying Call of Duty for COD1Plus (game folder is on another disk: original files stay untouched)"
      else
        printf '==> %s\n' "Copying Call of Duty 4 for CoD4X (Steam's library is on another disk: Steam's files stay untouched)"
      fi
      cp -Rp "$cp_src" "$part" || { sil_copy_rm "$part" || true; sil_copy_unlock "$dst"; return 1; }
      full=1
    fi
  fi
  # If any required top-level entry in the source was a relative symlink,
  # cp -cRp preserves it as a broken link in $part; retry with -L so symlinks
  # dereference cleanly instead of swapping in an unusable copy.
  main_exe=$(sil_copy_main "$client")
  if [ -z "$cp_over" ] && [ -n "$main_exe" ] && [ -f "$cp_src/$main_exe" ] &&
     { [ ! -f "$part/$main_exe" ] || { [ "$client" = iw7mod ] && { [ ! -f "$part/common.ff" ] || [ ! -d "$part/main" ]; }; }; }; then
    sil_copy_rm "$part" || true
    if [ "$same_apfs" = 1 ]; then
      cp -cRLp "$cp_src" "$part" 2> /dev/null || { sil_copy_rm "$part" || true; sil_copy_error="Could not copy $main_exe into $dst."; sil_copy_unlock "$dst"; return 1; }
    else
      cp -RLp "$cp_src" "$part" 2> /dev/null || { sil_copy_rm "$part" || true; sil_copy_error="Could not copy $main_exe into $dst."; sil_copy_unlock "$dst"; return 1; }
    fi
    if [ ! -f "$part/$main_exe" ] || { [ "$client" = iw7mod ] && { [ ! -f "$part/common.ff" ] || [ ! -d "$part/main" ]; }; }; then
      sil_copy_rm "$part" || true
      sil_copy_error="The prepared game copy in $dst is missing required files."
      sil_copy_unlock "$dst"
      return 1
    fi
  fi
  chmod u+w "$part" 2> /dev/null || true
  # Earlier 1.5.3-1.6.0 builds placed external APFS Steam copies inside
  # steamapps/common/.siliconium/ due to a steamapps glob typo; carry client
  # files (profiles, saves, mods) over once when migrating to <lib>/.siliconium/.
  if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
    case "$src/" in
      */[Ss][Tt][Ee][Aa][Mm][Aa][Pp][Pp][Ss]/[Cc][Oo][Mm][Mm][Oo][Nn]/*)
        case "$dst" in
          */.siliconium/"$client"/*)
            legacy_dst="$(dirname -- "$src")/.siliconium/$client/$(basename -- "$dst")"
            [ "$legacy_dst" != "$dst" ] && [ ! -L "$legacy_dst" ] && [ -d "$legacy_dst" ] || legacy_dst="" ;;
        esac ;;
    esac
  fi
  sil_copy_list "$client" "$part" > "$part/.siliconium-steam-files" &&
    { ! sil_copy_no_own "$client" || sil_copy_record_meta "$part" "$part/.siliconium-steam-files" "$part/.siliconium-steam-meta"; } &&
    { if [ ! -L "$dst" ] && [ -d "$dst" ]; then sil_copy_carry "$client" "$dst" "$part"
      elif [ -n "$legacy_dst" ]; then sil_copy_carry "$client" "$legacy_dst" "$part"; fi; } || {
    sil_copy_rm "$part" || true; sil_copy_unlock "$dst"; return 1; }
  if [ -n "$full" ]; then printf '%s\n' "$cp_src" > "$part/.siliconium-full-copy"; fi
  echo $$ > "$part/.siliconium-in-use"
  # Time Machine: Steam's files are backed up from Steam's folder already
  xattr -wx com.apple.metadata:com_apple_backup_excludeItem "$sil_copy_tm" "$part" 2> /dev/null
  if [ -e "$dst" ] || [ -L "$dst" ]; then mv "$dst" "$old" || { sil_copy_rm "$part" || true; sil_copy_unlock "$dst"; return 1; }; fi
  if ! mv "$part" "$dst"; then
    if [ -e "$old" ] || [ -L "$old" ]; then mv "$old" "$dst" || true; fi
    sil_copy_rm "$part" || true; sil_copy_unlock "$dst"; return 1
  fi
  sil_copy_rm "$old" || true
  if [ -n "$legacy_dst" ]; then sil_copy_release "$client" "$legacy_dst" || true; fi
  if [ -z "$full" ]; then
    sil_copy_dir=$dst
    sil_copy_gen=$(stat -f %i "$dst/.siliconium-steam-files")
  fi
  sil_copy_unlock "$dst"
  return 0
}

# sil_copy_release <client> <copy> [generation]: Steam's files leave the copy
# (a full copy only when the game is no longer in Steam). Nothing happens
# while it is in use, or when it was made again since <generation>.
sil_copy_release() {
  local client=$1 dst=$2 gen=${3:-} list="$2/.siliconium-steam-files" src d tmp_list
  [ ! -L "$dst" ] && [ -d "$dst" ] || return 0
  [ ! -L "$list" ] || return 1
  # (between games already: only the client's files)
  [ -f "$list" ] && [ ! -s "$list" ] && [ ! -e "$dst/.siliconium-in-use" ] && [ ! -e "$dst.part" ] && [ ! -e "$dst.old" ] && return 0
  sil_copy_lock "$dst" || return 1
  sil_copy_recover "$dst"
  if [ -L "$list" ]; then sil_copy_unlock "$dst"; return 1; fi
  if [ -n "$gen" ] && [ "$(stat -f %i "$list" 2> /dev/null)" != "$gen" ]; then sil_copy_unlock "$dst"; return 1; fi
  if sil_copy_busy "$client" "$dst"; then sil_copy_unlock "$dst"; return 1; fi
  if [ -f "$dst/.siliconium-full-copy" ]; then
    src=$(cat "$dst/.siliconium-full-copy")
    if [ -f "$src/$(sil_copy_main "$client")" ]; then
      rm -f "$dst/.siliconium-in-use"; sil_copy_unlock "$dst"; return 0
    fi
  elif [ ! -f "$list" ]; then
    # an older Siliconium's copy: Steam's files are those in Steam's folder now
    src=$(sil_copy_source "$client" "$dst") || { sil_copy_unlock "$dst"; return 1; }
    tmp_list=$(mktemp "$dst/.siliconium-steam-files.XXXXXX") || { sil_copy_unlock "$dst"; return 1; }
    if ! sil_copy_list "$client" "$src" > "$tmp_list" || ! mv -f "$tmp_list" "$list"; then
      rm -f "$tmp_list"
      sil_copy_unlock "$dst"
      return 1
    fi
  fi
  if [ -L "$list" ]; then sil_copy_unlock "$dst"; return 1; fi
  local meta_arg=""
  if [ -e "$dst/.siliconium-steam-meta" ]; then
    [ -f "$dst/.siliconium-steam-meta" ] && [ ! -L "$dst/.siliconium-steam-meta" ] || { sil_copy_unlock "$dst"; return 1; }
    meta_arg="$dst/.siliconium-steam-meta"
  elif sil_copy_no_own "$client" && [ -s "$list" ]; then
    # Refuse releasing a non-empty BO3 Mod Tools workspace if its baseline metadata is missing.
    sil_copy_unlock "$dst"; return 1
  fi
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$dst" "$list" "$meta_arg" <<'PERL' || { sil_copy_unlock "$dst"; return 1; }
use strict;
use warnings;
use POSIX qw(ENOENT ENOTEMPTY EEXIST);
my ($root, $list_path, $meta_path) = @ARGV;
exit 1 if -l $list_path;
sub safe_rel {
  my ($p) = @_;
  return 0 unless defined $p && length $p;
  return 0 if $p =~ m{\0} || $p =~ m{^/} || $p =~ m{(?:^|/)\.\.?(?:/|$)} || $p =~ m{//};
  return 1;
}
sub has_symlink_ancestor {
  my ($base, $rel) = @_;
  my @parts = split m{/}, $rel;
  pop @parts;
  my $cur = $base;
  for my $seg (@parts) {
    $cur .= "/$seg";
    my @st = lstat($cur);
    return 1 if @st && (-l _ || !-d _);
  }
  return 0;
}
my $has_meta = (defined $meta_path && length $meta_path) ? 1 : 0;
my %base;
if ($has_meta) {
  exit 1 if -l $meta_path;
  open my $mf, '<:raw', $meta_path or exit 1;
  while (my $line = <$mf>) {
    chomp $line;
    my ($kind, $sz, $mt, $rel) = split /\t/, $line, 4;
    exit 1 unless defined $kind && defined $sz && defined $mt && safe_rel($rel);
    $base{$rel} = [$kind, $sz, $mt];
  }
  close $mf or exit 1;
}
open my $lf, '<:raw', $list_path or exit 1;
my (@files, @dirs);
while (my $line = <$lf>) {
  chomp $line;
  if ($line =~ s/^f //) {
    exit 1 unless safe_rel($line);
    push @files, $line;
  } elsif ($line =~ s/^d //) {
    exit 1 unless safe_rel($line);
    push @dirs, $line;
  }
}
close $lf or exit 1;
my $failed = 0;
for my $rel (@files) {
  if (has_symlink_ancestor($root, $rel)) {
    $failed = 1;
    next;
  }
  my $full = "$root/$rel";
  my @st = lstat($full);
  next unless @st;
  if ($has_meta) {
    my $b = $base{$rel};
    next unless $b; # Preserve file if missing from baseline metadata
    my $cur_kind = -l _ ? 'l' : 'f';
    if ($cur_kind ne $b->[0] || $st[7] != $b->[1] || $st[9] != $b->[2]) {
      next; # Creator edited this Steam-supplied file: keep it!
    }
  }
  if (!unlink($full) && $! != ENOENT) {
    $failed = 1;
  }
}
for my $rel (sort { $b cmp $a } @dirs) {
  if (has_symlink_ancestor($root, $rel)) {
    $failed = 1;
    next;
  }
  my $full = "$root/$rel";
  my @st = lstat($full);
  next unless @st && !-l _ && -d _;
  if (!rmdir($full) && $! != ENOENT && $! != ENOTEMPTY && $! != EEXIST) {
    $failed = 1;
  }
}
exit($failed ? 1 : 0);
PERL
  local tmp_list
  tmp_list=$(mktemp "$dst/.siliconium-steam-files.XXXXXX") || { sil_copy_unlock "$dst"; return 1; }
  if ! mv -f "$tmp_list" "$list"; then
    rm -f "$tmp_list"
    sil_copy_unlock "$dst"
    return 1
  fi
  rm -f "$dst/.siliconium-steam-meta"
  for d in $(sil_copy_keep_dirs "$client"); do mkdir -p "$dst/$d"; done
  rm -f "$dst/.siliconium-in-use" "$dst/.siliconium-full-copy"
  xattr -d com.apple.metadata:com_apple_backup_excludeItem "$dst" 2> /dev/null
  sil_copy_unlock "$dst"
  return 0
}

sil_copy_tidy() {    # [client]: every copy (of that client)
  local client c base reg="$sil_copy_home/cache/external-copies.list" ec_client ec_path
  for client in ${1:-cod4x iw7mod horizonmw cod1plus bo3-modtools}; do
    for c in "$sil_copy_home/$client"/*; do
      [ -d "$c" ] || continue
      case "${c##*/}" in
        kept|*.lock) continue ;;
        *.part|*.old)   # left by a start stopped half way, with no copy beside it
          base=${c%.*}
          if [ ! -d "$base" ] && sil_copy_lock "$base"; then sil_copy_recover "$base"; sil_copy_unlock "$base"; fi
          continue ;;
      esac
      sil_copy_release "$client" "$c" || true
    done
  done
  if [ -f "$reg" ]; then
    while IFS=$'\t' read -r ec_client ec_path; do
      [ -n "$ec_client" ] && [ -n "$ec_path" ] || continue
      [ -n "${1:-}" ] && [ "$ec_client" != "$1" ] && continue
      [ -d "$ec_path" ] || continue
      sil_copy_release "$ec_client" "$ec_path" || true
    done < "$reg"
  fi
}

# Run (not sourced)
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  case "${1:-}" in
    tidy) sil_copy_tidy ;;
    release-all) sil_copy_tidy "${2:?client}" ;;
    release)
      [ -n "${5:-}" ] && sleep "$5"
      sil_copy_release "${2:?client}" "${3:?copy}" "${4:-}" ;;
    *) echo "usage: steam-copy.sh tidy | release <client> <copy> <generation> [seconds] | release-all <client>" >&2; exit 2 ;;
  esac
  exit 0
fi
