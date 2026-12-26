# Siliconium: Call of Duty: Black Ops 6 smart build detection & T10-Mod lookup.
# Sourced by kit/bo6.sh and callable standalone via `bo6.sh detect <dir> [own|steam]`.
#
# Smart Build Detection Rules (decimal GB = 1,000,000,000 bytes, matching Finder):
#   1. Steam Library BO6 (source=steam): ALWAYS uses t10-mod.exe exclusively, NEVER Steam.
#   2. Your Own Game Files (source=own):
#      - Campaign-only build (< 60 GB with sp24/sp24-cod.exe):
#        Kept 100% intact WITHOUT t10-mod.exe unless the user explicitly selects T10-Mod Fix!
#      - Full build (>= 120 GB, OR .siliconium-bo6-packs.json, OR full-exe-only without
#        sp24-cod.exe, OR >= 60 GB with MP/Zombies/HQ structural markers):
#        Automatically uses t10-mod.exe exclusively!
#      - Explicit T10-Mod Fix toggle (OWN_MOD_BO6=t10mod / BO6_T10_MOD=1 / --t10):
#        Uses t10-mod.exe!

BO6_CAMPAIGN_MAX_BYTES=60000000000
BO6_FULL_MIN_BYTES=120000000000

if ! declare -F bo6_find_file_ci >/dev/null 2>&1; then
  bo6_find_file_ci() {   # <dir> <filename> -> prints matching path
    local d=$1 want=$2 found=""
    [ -d "$d" ] || return 1
    [ -f "$d/$want" ] && { printf '%s\n' "$d/$want"; return 0; }
    found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type f -iname "$want" -print -quit 2>/dev/null || true)
    [ -n "$found" ] && { printf '%s\n' "$found"; return 0; }
    return 1
  }
fi

if ! declare -F bo6_find_dir_ci >/dev/null 2>&1; then
  bo6_find_dir_ci() {   # <dir> <dirname> -> prints matching path
    local d=$1 want=$2 found=""
    [ -d "$d" ] || return 1
    [ -d "$d/$want" ] && { printf '%s\n' "$d/$want"; return 0; }
    found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type d -iname "$want" -print -quit 2>/dev/null || true)
    [ -n "$found" ] && { printf '%s\n' "$found"; return 0; }
    return 1
  }
fi

bo6_expected_t10_mod_path() {
  printf '%s/t10mod/t10-mod.exe\n' "${home:-}"
}

bo6_is_pe_binary() {   # <path>
  local p=${1:-}
  [ -n "$p" ] && [ ! -L "$p" ] && [ -f "$p" ] && [ -s "$p" ] || return 1
  /usr/bin/file -b "$p" 2>/dev/null | grep -qE 'PE32(\+)? executable'
}

# Locate user-supplied t10-mod.exe without ever following symlinks.
# Siliconium never bundles t10-mod.exe inside the app bundle.
# Search order:
#   1. <game_dir>/t10-mod.exe (user-placed directly in game folder)
#   2. <game_dir>/cod24/t10-mod.exe (nested cod24 folder)
#   3. $home/t10mod/t10-mod.exe (primary Application Support drop-in)
#   4. $home/payload/bo6/t10-mod.exe (alternate Application Support drop-in)
bo6_find_t10_mod() {   # [game_dir]
  local gdir=${1:-} cand="" found="" cod24_dir=""
  if [ -n "$gdir" ] && [ -d "$gdir" ]; then
    found=$(bo6_find_file_ci "$gdir" "t10-mod.exe" 2>/dev/null || true)
    if [ -n "$found" ] && bo6_is_pe_binary "$found"; then
      printf '%s\n' "$found"
      return 0
    fi
    cod24_dir=$(bo6_find_dir_ci "$gdir" "cod24" 2>/dev/null || true)
    if [ -n "$cod24_dir" ]; then
      found=$(bo6_find_file_ci "$cod24_dir" "t10-mod.exe" 2>/dev/null || true)
      if [ -n "$found" ] && bo6_is_pe_binary "$found"; then
        printf '%s\n' "$found"
        return 0
      fi
    fi
  fi
  for cand in \
    "${home:-}/t10mod/t10-mod.exe" \
    "${home:-}/payload/bo6/t10-mod.exe"
  do
    [ -n "$cand" ] || continue
    if bo6_is_pe_binary "$cand"; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

bo6_t10_missing_error() {
  printf '%s\n' \
    "t10-mod.exe is not installed yet. Download t10-mod.exe from the Nebula Discord server and place it inside your Black Ops 6 folder (or in ~/Library/Application Support/Siliconium/t10mod/t10-mod.exe), then try again. More information is available in the Siliconium Discord: https://discord.gg/4hpEXFqvNR"
}

bo6_default_steam_dir() {
  local steam_common="${home:-}/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common"
  if [ -d "${home:-}/prefix-steam/drive_c/Program Files (x86)/Steam" ]; then
    printf '%s/Call of Duty Black Ops 6\n' "$steam_common"
  else
    printf '%s/games/Call of Duty Black Ops 6\n' "${home:-}"
  fi
}

bo6_looks_like_steam_dir() {   # <dir>
  local d=${1:-}
  [ -n "$d" ] && [ -d "$d" ] || return 1
  [ -f "$d/.siliconium-bo6-packs.json" ] && return 0
  bo6_find_file_ci "$d" "cod-cod24.exe" >/dev/null 2>&1 && return 0
  bo6_find_file_ci "$d" "cod24-cod.exe" >/dev/null 2>&1 && return 0
  bo6_find_file_ci "$d" "mp24-cod.exe" >/dev/null 2>&1 && return 0
  bo6_find_file_ci "$d" "t10-mod.exe" >/dev/null 2>&1 && return 0
  bo6_find_file_ci "$d" "cod.exe" >/dev/null 2>&1 && return 0
  [ -d "$d/cod24" ] && bo6_find_file_ci "$d/cod24" "cod24-cod.exe" >/dev/null 2>&1 && return 0
  [ -d "$d/mp24" ] && bo6_find_file_ci "$d/mp24" "mp24-cod.exe" >/dev/null 2>&1 && return 0
  [ -d "$d/sp24" ] && bo6_find_file_ci "$d/sp24" "sp24-cod.exe" >/dev/null 2>&1 && return 0
  return 1
}

bo6_resolve_steam_dir() {
  local cand
  if [ -n "${BO6_STEAM_DIR:-}" ] && [ -d "$BO6_STEAM_DIR" ]; then
    printf '%s\n' "$BO6_STEAM_DIR"
    return 0
  fi
  for cand in \
    "${home:-}/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops 6" \
    "${home:-}/games/Call of Duty Black Ops 6"
  do
    if bo6_looks_like_steam_dir "$cand"; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

# Measure total non-sparse regular file size in bytes (excluding .DepotDownloader and symlinks).
# Uses stock macOS /usr/bin/perl so it never requires Xcode Command Line Tools.
bo6_dir_size_bytes() {   # <dir>
  local d=${1:-}
  if [ "${SIL_TEST_MODE:-0}" = "1" ] && [[ "${SIL_BO6_TEST_SIZE_BYTES:-}" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "$SIL_BO6_TEST_SIZE_BYTES"
    return 0
  fi
  [ -n "$d" ] && [ -d "$d" ] || { printf '0\n'; return 0; }
  PERL5LIB= PERL5OPT= /usr/bin/perl - "$d" <<'PERL' 2>/dev/null || printf '0\n'
use strict;
use warnings;
use File::Find qw(find);

my ($root) = @ARGV;
my $total = 0;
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
    return unless @st && -f _ && !-l _;
    # Exclude 0-block pre-allocated sparse files from cancelled DepotDownloader runs.
    return if $st[7] >= 4096 && $st[12] == 0;
    $total += $st[7];
  },
}, $root);
print "$total\n";
PERL
}

# Smart BO6 build detector shared by bo6.sh launch, bo6.sh status, and bo6.sh detect.
# Sets BO6_DET_* shell variables AND prints key=value lines when $4 = "print".
bo6_detect_build() {   # <raw_dir> [source: own|steam] [explicit_fix: none|t10mod] [mode: quiet|print]
  local raw_dir=${1:-} source=${2:-own} explicit_fix=${3:-none} out_mode=${4:-print}
  BO6_DET_VALID="no"
  BO6_DET_SOURCE="$source"
  BO6_DET_ROOT=""
  BO6_DET_SP24_DIR=""
  BO6_DET_SP24_SUB=""
  BO6_DET_BUILD_KIND="none"
  BO6_DET_USE_T10="no"
  BO6_DET_SIZE_BYTES="0"
  BO6_DET_SIZE_GB="0"
  BO6_DET_EXE=""
  BO6_DET_EXE_PATH=""
  BO6_DET_REASON="invalid"
  BO6_DET_T10_MOD="missing"
  BO6_DET_T10_PATH="$(bo6_expected_t10_mod_path)"

  local resolved="" parent_dir="" base_lower=""
  local sp24_dir="" sp24_sub="" sp24_exe=""
  local full_exe="" t10_in_dir="" has_pack_json=0 has_campaign_marker=0 has_full_marker=0
  local t10_found=""

  if [ -n "$raw_dir" ] && [ -d "$raw_dir" ]; then
    resolved=$(cd -P -- "$raw_dir" 2>/dev/null && pwd -P) || resolved=""
  fi

  if [ -n "$resolved" ]; then
    case "$resolved/" in
      */.MacPacker-*/*) resolved="" ;;
    esac
  fi

  if [ -n "$resolved" ]; then
    # Auto-step up if user selected sp24/ directly and parent is the real BO6 root.
    base_lower=$(basename -- "$resolved" | tr '[:upper:]' '[:lower:]')
    parent_dir=$(dirname -- "$resolved")
    if [ "$base_lower" = "sp24" ] && {
      bo6_find_file_ci "$parent_dir" "Randgrid.sys" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "codhq24_shared.xpak" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "cod-cod24.exe" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "cod24-cod.exe" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "mp24-cod.exe" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "cod.exe" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "bootstrapper.exe" >/dev/null 2>&1 ||
      bo6_find_file_ci "$parent_dir" "t10-mod.exe" >/dev/null 2>&1 ||
      [ -f "$parent_dir/.siliconium-bo6-packs.json" ]
    }; then
      resolved="$parent_dir"
      case "$resolved/" in
        */.MacPacker-*/*) resolved="" ;;
      esac
    fi
  fi

  if [ -n "$resolved" ]; then
    BO6_DET_ROOT="$resolved"
    t10_found=$(bo6_find_t10_mod "$resolved" 2>/dev/null || true)
    if [ -n "$t10_found" ]; then
      BO6_DET_T10_MOD="installed"
      BO6_DET_T10_PATH="$t10_found"
    fi

    # Locate sp24/sp24-cod.exe or root sp24-cod.exe
    sp24_dir=$(bo6_find_dir_ci "$resolved" "sp24" 2>/dev/null || true)
    if [ -n "$sp24_dir" ] && [ -d "$sp24_dir" ]; then
      sp24_sub="${sp24_dir##*/}"
      sp24_exe=$(bo6_find_file_ci "$sp24_dir" "sp24-cod.exe" 2>/dev/null || true)
    else
      sp24_dir="$resolved"
      sp24_sub=""
      sp24_exe=$(bo6_find_file_ci "$resolved" "sp24-cod.exe" 2>/dev/null || true)
    fi
    BO6_DET_SP24_DIR="$sp24_dir"
    BO6_DET_SP24_SUB="$sp24_sub"

    # Locate full-game executables (Steam standalone cod-cod24.exe, t10-mod cod24-cod.exe / mp24-cod.exe,
    # CoD HQ cod.exe, cod24/*, mp24/*, or t10-mod.exe)
    local cand_exe="" cod24_dir="" mp24_dir=""
    for cand_exe in "cod-cod24.exe" "cod24-cod.exe" "mp24-cod.exe" "cod.exe"; do
      full_exe=$(bo6_find_file_ci "$resolved" "$cand_exe" 2>/dev/null || true)
      [ -n "$full_exe" ] && break
    done
    if [ -z "$full_exe" ]; then
      cod24_dir=$(bo6_find_dir_ci "$resolved" "cod24" 2>/dev/null || true)
      if [ -n "$cod24_dir" ]; then
        for cand_exe in "cod-cod24.exe" "cod24-cod.exe" "mp24-cod.exe" "cod.exe"; do
          full_exe=$(bo6_find_file_ci "$cod24_dir" "$cand_exe" 2>/dev/null || true)
          [ -n "$full_exe" ] && break
        done
      fi
    fi
    if [ -z "$full_exe" ]; then
      mp24_dir=$(bo6_find_dir_ci "$resolved" "mp24" 2>/dev/null || true)
      if [ -n "$mp24_dir" ]; then
        for cand_exe in "mp24-cod.exe" "cod24-cod.exe" "cod.exe"; do
          full_exe=$(bo6_find_file_ci "$mp24_dir" "$cand_exe" 2>/dev/null || true)
          [ -n "$full_exe" ] && break
        done
      fi
    fi
    t10_in_dir=$(bo6_find_file_ci "$resolved" "t10-mod.exe" 2>/dev/null || true)

    [ -f "$resolved/.siliconium-bo6-packs.json" ] && has_pack_json=1

    if bo6_find_file_ci "$sp24_dir" "cod24.txt" >/dev/null 2>&1 ||
       bo6_find_file_ci "$sp24_dir" "sp24a.xpak" >/dev/null 2>&1 ||
       bo6_find_file_ci "$resolved" "codhq24_shared.xpak" >/dev/null 2>&1; then
      has_campaign_marker=1
    fi

    # Structural markers for full BO6 builds (MP / Zombies / Steam standalone / HQ layout)
    if [ -n "$full_exe" ] || [ -n "$t10_in_dir" ] ||
       bo6_find_dir_ci "$resolved" "mp24" >/dev/null 2>&1 ||
       bo6_find_dir_ci "$resolved" "zm24" >/dev/null 2>&1 ||
       [ -n "$(/usr/bin/find "$resolved" -maxdepth 2 -type f \( -iname '*mp24*.xpak' -o -iname '*zm24*.xpak' \) -print -quit 2>/dev/null || true)" ]; then
      has_full_marker=1
    fi

    BO6_DET_SIZE_BYTES=$(bo6_dir_size_bytes "$resolved")
    case "$BO6_DET_SIZE_BYTES" in ''|*[!0-9]*) BO6_DET_SIZE_BYTES=0 ;; esac
    BO6_DET_SIZE_GB=$(( BO6_DET_SIZE_BYTES / 1000000000 ))

    if [ "$source" = "steam" ]; then
      # Steam Library BO6: ALWAYS T10-Mod exclusively, NEVER Steam.
      if [ "$has_pack_json" = 1 ] || [ -n "$full_exe" ] || [ -n "$t10_in_dir" ] || [ -n "$sp24_exe" ]; then
        BO6_DET_VALID="yes"
        BO6_DET_BUILD_KIND="steam"
        BO6_DET_USE_T10="yes"
        BO6_DET_EXE="t10-mod.exe"
        BO6_DET_EXE_PATH="${t10_in_dir:-$resolved/t10-mod.exe}"
        BO6_DET_REASON="steam_library"
      fi
    else
      # Your Own Game Files: smart detection preserving <60 GB Campaign-only build 100%.
      local has_sp24_pe=0 has_full_pe=0
      if [ -n "$sp24_exe" ] && bo6_is_pe_binary "$sp24_exe"; then
        has_sp24_pe=1
      fi
      if { [ -n "$full_exe" ] && bo6_is_pe_binary "$full_exe"; } || { [ -n "$t10_in_dir" ] && bo6_is_pe_binary "$t10_in_dir"; }; then
        has_full_pe=1
      fi

      if [ "$has_pack_json" = 1 ]; then
        BO6_DET_VALID="yes"
        BO6_DET_BUILD_KIND="full"
        BO6_DET_USE_T10="yes"
        BO6_DET_EXE="t10-mod.exe"
        BO6_DET_EXE_PATH="${t10_in_dir:-$resolved/t10-mod.exe}"
        BO6_DET_REASON="steam_pack_marker"
      elif [ "$BO6_DET_SIZE_BYTES" -ge "$BO6_FULL_MIN_BYTES" ] && { [ "$has_sp24_pe" = 1 ] || [ "$has_full_pe" = 1 ]; }; then
        BO6_DET_VALID="yes"
        BO6_DET_BUILD_KIND="full"
        BO6_DET_USE_T10="yes"
        BO6_DET_EXE="t10-mod.exe"
        BO6_DET_EXE_PATH="${t10_in_dir:-$resolved/t10-mod.exe}"
        BO6_DET_REASON="size_full_build"
      elif [ "$has_sp24_pe" = 0 ] && [ "$has_full_pe" = 1 ]; then
        BO6_DET_VALID="yes"
        BO6_DET_BUILD_KIND="full"
        BO6_DET_USE_T10="yes"
        BO6_DET_EXE="t10-mod.exe"
        BO6_DET_EXE_PATH="${t10_in_dir:-$resolved/t10-mod.exe}"
        BO6_DET_REASON="full_exe_only"
      elif [ "$BO6_DET_SIZE_BYTES" -ge "$BO6_CAMPAIGN_MAX_BYTES" ] && [ "$has_full_marker" = 1 ] && { [ "$has_sp24_pe" = 1 ] || [ "$has_full_pe" = 1 ]; }; then
        BO6_DET_VALID="yes"
        BO6_DET_BUILD_KIND="full"
        BO6_DET_USE_T10="yes"
        BO6_DET_EXE="t10-mod.exe"
        BO6_DET_EXE_PATH="${t10_in_dir:-$resolved/t10-mod.exe}"
        BO6_DET_REASON="structural_full_build"
      elif [ "$has_sp24_pe" = 1 ] && [ "$has_campaign_marker" = 1 ]; then
        BO6_DET_VALID="yes"
        BO6_DET_BUILD_KIND="campaign"
        if [ "$explicit_fix" = "t10mod" ]; then
          BO6_DET_USE_T10="yes"
          BO6_DET_EXE="t10-mod.exe"
          BO6_DET_EXE_PATH="${t10_in_dir:-$resolved/t10-mod.exe}"
          BO6_DET_REASON="explicit_t10"
        else
          BO6_DET_USE_T10="no"
          if [ -n "$sp24_sub" ]; then
            BO6_DET_EXE="${sp24_sub}/${sp24_exe##*/}"
          else
            BO6_DET_EXE="${sp24_exe##*/}"
          fi
          BO6_DET_EXE_PATH="$sp24_exe"
          BO6_DET_REASON="campaign_only"
        fi
      fi
    fi
  else
    t10_found=$(bo6_find_t10_mod "" 2>/dev/null || true)
    if [ -n "$t10_found" ]; then
      BO6_DET_T10_MOD="installed"
      BO6_DET_T10_PATH="$t10_found"
    fi
  fi

  if [ "$out_mode" = "print" ]; then
    printf 'valid=%s\n' "$BO6_DET_VALID"
    printf 'source=%s\n' "$BO6_DET_SOURCE"
    printf 'root_dir=%s\n' "$BO6_DET_ROOT"
    printf 'build_kind=%s\n' "$BO6_DET_BUILD_KIND"
    printf 'use_t10=%s\n' "$BO6_DET_USE_T10"
    printf 'size_bytes=%s\n' "$BO6_DET_SIZE_BYTES"
    printf 'size_gb=%s\n' "$BO6_DET_SIZE_GB"
    printf 'exe=%s\n' "$BO6_DET_EXE"
    printf 'reason=%s\n' "$BO6_DET_REASON"
    printf 't10_mod=%s\n' "$BO6_DET_T10_MOD"
    printf 't10_mod_path=%s\n' "$BO6_DET_T10_PATH"
  fi
}
