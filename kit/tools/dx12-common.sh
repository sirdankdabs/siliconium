# Siliconium: Shared Bash 3.2-safe DX12 launcher primitives.
# Sourced by bo7-kronos.sh, mw4.sh, mw19.sh, iw8mod.sh, bo6.sh, bo6-crossarch.sh,
# coldwar.sh, and coldwar-crossarch.sh. Compatible with `set -euo pipefail`.

# Load KEY=value settings from settings.conf without overriding caller env.
# - EOF-safe (handles files lacking a trailing newline)
# - Strips trailing CR (\r) for CRLF files
# - Skips blank lines, comments (#), and lines without '='
# - Preserves '#' and trailing whitespace in *_DIR values (valid macOS folder names)
# - Strips inline '#' comments and trailing whitespace on non-*_DIR values
sil_dx12_load_settings() {   # <settings_file>
  local file=${1:-} line="" k="" v=""
  [ -n "$file" ] && [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in
      *=*) ;;
      *) continue ;;
    esac
    k=${line%%=*}
    v=${line#*=}
    k=${k//[[:space:]]/}
    case "$k" in ''|\#*) continue ;; esac
    case "$k" in
      *_DIR) ;;
      *)
        v=${v%%#*}
        v=${v%"${v##*[![:space:]]}"}
        ;;
    esac
    if [[ "$k" =~ ^[A-Z_][A-Z0-9_]*$ ]] && [ -z "${!k+x}" ]; then
      export "$k=$v"
    fi
  done < "$file"
}

# Universal M1-M6+ Apple Silicon hardware detection.
# Uses bare `sysctl` and `ioreg` so offline tests can mock them cleanly.
# Args:
#   $1 = tier4_threshold (default 640; pass 0 for 3-tier BO7/MW4, 650 for MW19/IW8-Mod)
#   $2 = fallback_mode   (default "standard"; pass "strict" for IW8-Mod Verdansk gating)
# Populates caller-scoped:
#   mem_gb, ram_gb, gpu_cores, pcores, cpu_brand, chip_gen, chip_family,
#   has_dynamic_caching, gpu_weight, gpu_score, gpu_tier, hw_detected
sil_dx12_detect_hw() {   # [tier4_threshold] [fallback_mode]
  local t4_min=${1:-640} mode=${2:-standard}
  local mem_bytes="" raw_gpu="" raw_pcores="" raw_gen=""
  hw_detected=1

  mem_bytes=$(sysctl -n hw.memsize 2>/dev/null || true)
  if [ "$mode" = "strict" ]; then
    if [[ "$mem_bytes" =~ ^[1-9][0-9]{9,14}$ ]]; then
      mem_gb=$((mem_bytes / 1073741824))
    else
      mem_gb=16
      hw_detected=0
    fi
  else
    if [[ "$mem_bytes" =~ ^[1-9][0-9]*$ ]]; then
      mem_gb=$((mem_bytes / 1073741824))
    else
      mem_gb=16
      hw_detected=0
    fi
    case "$mem_gb" in ''|0|*[!0-9]*) mem_gb=16; hw_detected=0 ;; esac
  fi
  ram_gb=$mem_gb

  raw_gpu=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null |
    awk -F= '/"gpu-core-count"/ && !found { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; found=1 }' || true)
  if [[ "$raw_gpu" =~ ^[1-9][0-9]{0,2}$ ]]; then
    gpu_cores=$raw_gpu
  else
    if [ "$mode" = "strict" ]; then gpu_cores=8; else gpu_cores=16; fi
    hw_detected=0
  fi

  local nperf=0 plevel=1 pl_name="" pl_cpu=""
  if [ "$mode" = "strict" ]; then
    # Total physical core count includes efficiency cores; strict mode reads P-cores only.
    raw_pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || true)
    if [[ "$raw_pcores" =~ ^[1-9][0-9]{0,2}$ ]]; then
      pcores=$raw_pcores
    else
      pcores=4
      hw_detected=0
    fi
  else
    raw_pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || true)
    if [[ "$raw_pcores" =~ ^[1-9][0-9]{0,2}$ ]]; then
      pcores=$raw_pcores
    else
      pcores=8
      hw_detected=0
    fi
  fi
  # Future 3-tier Apple Silicon chips (e.g. Super + Performance + Efficiency):
  # add non-Efficiency perf levels when hw.nperflevels >= 3 without altering 2-level M1-M4 Macs.
  if [ "$hw_detected" = 1 ] || [[ "$raw_pcores" =~ ^[1-9][0-9]{0,2}$ ]]; then
    nperf=$(sysctl -n hw.nperflevels 2>/dev/null || true)
    if [[ "$nperf" =~ ^[1-9][0-9]*$ ]] && [ "$nperf" -ge 3 ]; then
      while [ "$plevel" -lt "$nperf" ]; do
        pl_name=$(sysctl -n "hw.perflevel${plevel}.name" 2>/dev/null || true)
        case "$pl_name" in
          *[Ee]fficiency*|*[Ee]co*|"") ;;
          *)
            pl_cpu=$(sysctl -n "hw.perflevel${plevel}.physicalcpu" 2>/dev/null || true)
            if [[ "$pl_cpu" =~ ^[1-9][0-9]{0,2}$ ]]; then
              pcores=$((pcores + pl_cpu))
            fi
            ;;
        esac
        plevel=$((plevel + 1))
      done
    fi
  fi

  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple M1")
  raw_gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  if [[ "$raw_gen" =~ ^[1-9][0-9]{0,2}$ ]]; then
    chip_gen=$raw_gen
  else
    chip_gen=1
    hw_detected=0
  fi

  # Generation-weighted per-core GPU throughput factor (x10), Metal GPU family,
  # and Dynamic Caching capability (M3/Apple9+):
  # M1=10 (Apple7), M2=12 (Apple8), M3=14 (Apple9), M4=16 (Apple9), M5=19 (Apple10), M6+=22 (Apple11)
  if [ "$chip_gen" -ge 6 ]; then
    gpu_weight=22
    chip_family="Apple11"
    has_dynamic_caching=1
  elif [ "$chip_gen" -eq 5 ]; then
    gpu_weight=19
    chip_family="Apple10"
    has_dynamic_caching=1
  elif [ "$chip_gen" -eq 4 ]; then
    gpu_weight=16
    chip_family="Apple9"
    has_dynamic_caching=1
  elif [ "$chip_gen" -eq 3 ]; then
    gpu_weight=14
    chip_family="Apple9"
    has_dynamic_caching=1
  elif [ "$chip_gen" -eq 2 ]; then
    gpu_weight=12
    chip_family="Apple8"
    has_dynamic_caching=0
  else
    gpu_weight=10
    chip_family="Apple7"
    has_dynamic_caching=0
  fi
  gpu_score=$((gpu_cores * gpu_weight))

  if [ "$t4_min" -gt 0 ] && [ "$gpu_score" -ge "$t4_min" ]; then
    gpu_tier=4
  elif [ "$gpu_score" -ge 420 ]; then
    gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then
    gpu_tier=2
  else
    gpu_tier=1
  fi
}

# Atomic symlink-safe module sync (subshell body isolates EXIT trap from caller).
# Never follows a symlink at dst or overwrites hard-linked files in place.
# Optional $3 = temp file prefix (default ".sil-module")
# Optional $4 = "1" or "sign" to ad-hoc codesign temp copy before atomic mv
sil_dx12_sync_module() (   # <src> <dst> [tmp_prefix] [codesign_flag]
  local src=${1:-} dst=${2:-} prefix=${3:-.sil-module} do_sign=${4:-0} dst_dir="." temp=""
  [[ -n "$src" && -n "$dst" && -f "$src" && ! -L "$dst" && ( ! -e "$dst" || -f "$dst" ) ]] || return 1
  if [ "$do_sign" != "1" ] && [ "$do_sign" != "sign" ]; then
    cmp -s "$src" "$dst" 2>/dev/null && return 0
  fi
  case "$dst" in
    */*) dst_dir=${dst%/*}; [ -n "$dst_dir" ] || dst_dir="/" ;;
  esac
  temp=$(mktemp "${dst_dir}/${prefix}.XXXXXX") || return 1
  trap 'rm -f "${temp:-}"' EXIT
  cp -p "$src" "$temp" && cmp -s "$src" "$temp" || return 1
  if [ "$do_sign" = "1" ] || [ "$do_sign" = "sign" ]; then
    /usr/bin/codesign -fs - "$temp" >/dev/null 2>&1 || return 1
  fi
  mv -f "$temp" "$dst"
)

# Validate and normalize custom resolution strings ("1600 900", "1600x900", " 1600 × 900 ").
# Prints "<w> <h>" and returns 0 on valid input within 1..max_dim (default 32767);
# returns 1 with no output on invalid values, "auto", or "none".
sil_dx12_validate_res() {   # <res> [max_dim]
  local res=${1:-} max_dim=${2:-32767}
  local pat='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  if [[ "$res" =~ $pat ]] &&
     [ "${BASH_REMATCH[1]}" -le "$max_dim" ] &&
     [ "${BASH_REMATCH[3]}" -le "$max_dim" ]; then
    printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}"
    return 0
  fi
  return 1
}

# Validate positive integer FPS cap. Prints clean integer and returns 0 when valid;
# returns 1 with no output for empty, "0", "auto", "off", negative, or garbage values.
sil_dx12_parse_maxfps() {   # <val>
  local val=${1:-} pat='^[[:blank:]]*([1-9][0-9]*)[[:blank:]]*$'
  if [[ "$val" =~ $pat ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# Convenience helper: export D3DM_MAX_FPS if valid positive integer, else unset it.
sil_dx12_apply_maxfps() {   # <val>
  local parsed=""
  if parsed=$(sil_dx12_parse_maxfps "${1:-}"); then
    export D3DM_MAX_FPS="$parsed"
  else
    unset D3DM_MAX_FPS
  fi
}

# Read sanitized macOS build version (kern.osversion) for shader cache isolation.
# Optional $1 = override env variable name (honored even when set to empty string).
sil_dx12_os_build() {   # [override_env_name]
  local ov_var=${1:-} raw="" clean=""
  if [ -n "$ov_var" ] && [ -n "${!ov_var+x}" ]; then
    raw="${!ov_var}"
  elif type sysctl >/dev/null 2>&1; then
    raw=$(sysctl -n kern.osversion 2>/dev/null || true)
  elif [ -x /usr/sbin/sysctl ]; then
    raw=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null || true)
  fi
  clean=$(printf '%s' "$raw" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9')
  if [ -n "$clean" ]; then
    printf '%s\n' "$clean"
  fi
  return 0
}

# Fast single-level case-insensitive file lookup (avoids scanning large folders on APFS).
sil_dx12_find_file_ci() {   # <dir> <filename>
  local d=${1:-} want=${2:-} found=""
  [ -n "$d" ] && [ -d "$d" ] && [ -n "$want" ] || return 1
  if [ -f "$d/$want" ]; then
    printf '%s\n' "$d/$want"
    return 0
  fi
  found=$(/usr/bin/find "$d" -mindepth 1 -maxdepth 1 -type f -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

# Return 0 iff <log_file> (after optional start_line) shows a CrossArchitecture abort
# BEFORE any Metal renderer banner appeared.
sil_dx12_pre_metal_ca_abort() {   # <log_file> [start_line]
  local logf=${1:-} start=${2:-0}
  [ -n "$logf" ] && [ -f "$logf" ] || return 1
  LC_ALL=C awk -v start="$start" '
    NR <= start { next }
    /\[D3DMetal:|\[libMTLHud\]|metal-HUD: [0-9]+,/ { metal = 1; exit }
    /assertion failed:.*emulated forward to an arm pc|ThreadContextRegisterState\.cpp:[0-9]+|move_to_instruction_boundary/ { ca_abort = 1 }
    END { exit !(ca_abort && !metal) }
  ' "$logf" 2>/dev/null
}

# Normalize a DX12 Metal 4 stage mask or compat-clear mask for shader cache
# isolation using exact native-parity semantics matching parse_stage_mask() and
# parse_opt_compat_clear_env() in dx12-metal4-opt-arm64.c / mw4-runtime-arm64.c:
#   - Full 64-bit unsigned long strtoul(..., 0) range (up to ULONG_MAX
#     18446744073709551615, clamping overflow to ULONG_MAX) with exact C
#     isspace() leading-whitespace and trailing-character handling.
#   - Full symbolic stage grammar (all/none/graphics and space/,/|/+ delimited
#     stage tokens -> canonical lowercase hex bitmask, never truncated strings).
# Modes ($2, default "stage"):
#   stage      : parse_stage_mask (& 0x1fe) -> lowercase hex
#   stage3     : parse_stage_mask (& 0x1fe) -> 3-digit lowercase hex (e.g. 0x0fe -> 0fe, 100 -> 064)
#   sbm        : same canonical hex bitmask as stage (default fallback 100 handled by caller when empty)
#   compat     : parse_opt_compat_clear_env (& 0x780, rejecting leading +/-) -> lowercase hex (invalid -> 0)
#   compat_set : parse_opt_compat_set_env (& 0x7a8, rejecting leading +/-) -> lowercase hex (invalid -> 0)
sil_dx12_norm_mask() {   # <raw_val> [mode: stage|stage3|sbm|compat|compat_set]
  local raw=${1:-} mode=${2:-stage}
  local ws=$' \t\n\v\f\r'
  local num_s="" neg=0 digits="" overflow=0 val=0 bitmask=510 fmt='%x\n'
  local d_hi=0 d_lo=0 is_num=0
  local lower="" rem="" tok="" mask=0
  local re_hex='^0[xX]([0-9a-fA-F]+)$'
  local re_oct='^0([0-7]*)$'
  local re_dec='^([1-9][0-9]*)$'

  [ -n "$raw" ] || return 0
  if [ "$mode" = "compat" ]; then
    bitmask=1920
    case "$raw" in
      -*|+*) printf '0\n'; return 0 ;;
    esac
  elif [ "$mode" = "compat_set" ]; then
    bitmask=1960
    case "$raw" in
      -*|+*) printf '0\n'; return 0 ;;
    esac
  elif [ "$mode" = "stage3" ]; then
    fmt='%03x\n'
  fi

  # Strip ONLY leading C isspace() bytes (matching strtoul; trailing whitespace rejects numeric parse).
  num_s=${raw#"${raw%%[!$ws]*}"}
  case "$num_s" in
    +*) num_s=${num_s#+} ;;
    -*) neg=1; num_s=${num_s#-} ;;
  esac

  if [[ "$num_s" =~ $re_hex ]]; then
    is_num=1
    digits=${BASH_REMATCH[1]}
    digits=${digits#"${digits%%[!0]*}"}
    [ -n "$digits" ] || digits=0
    if [ "${#digits}" -gt 16 ]; then
      overflow=1
    else
      if [ "${#digits}" -gt 4 ]; then digits=${digits:$(( ${#digits} - 4 ))}; fi
      val=$(( 16#$digits & 0x7ff ))
    fi
  elif [[ "$num_s" =~ $re_oct ]]; then
    is_num=1
    digits=${BASH_REMATCH[1]}
    digits=${digits#"${digits%%[!0]*}"}
    [ -n "$digits" ] || digits=0
    if [ "${#digits}" -gt 22 ]; then
      overflow=1
    elif [ "${#digits}" -eq 22 ]; then
      case "$digits" in
        [2-7]*) overflow=1 ;;
      esac
    fi
    if [ "$overflow" = 0 ]; then
      if [ "${#digits}" -gt 4 ]; then digits=${digits:$(( ${#digits} - 4 ))}; fi
      val=$(( 8#$digits & 0x7ff ))
    fi
  elif [[ "$num_s" =~ $re_dec ]]; then
    is_num=1
    digits=${BASH_REMATCH[1]}
    if [ "${#digits}" -gt 20 ]; then
      overflow=1
    elif [ "${#digits}" -eq 20 ]; then
      d_hi=$(( 10#${digits:0:10} ))
      d_lo=$(( 10#${digits:10:10} ))
      if [ "$d_hi" -gt 1844674407 ] || { [ "$d_hi" -eq 1844674407 ] && [ "$d_lo" -gt 3709551615 ]; }; then
        overflow=1
      fi
    fi
    if [ "$overflow" = 0 ]; then
      if [ "${#digits}" -le 18 ]; then
        val=$(( 10#$digits & 0x7ff ))
      else
        d_hi=${digits:0:$(( ${#digits} - 9 ))}
        d_lo=${digits:$(( ${#digits} - 9 ))}
        # 10^9 mod 2048 == 512
        val=$(( ((10#$d_hi & 0x7ff) * 512 + (10#$d_lo & 0x7ff)) & 0x7ff ))
      fi
    fi
  fi

  if [ "$is_num" = 1 ]; then
    if [ "$overflow" = 1 ]; then
      val=$(( 0x7ff ))
    elif [ "$neg" = 1 ]; then
      val=$(( (-val) & 0x7ff ))
    fi
    printf "$fmt" "$(( val & bitmask ))"
    return 0
  fi

  if [ "$mode" = "compat" ] || [ "$mode" = "compat_set" ]; then
    printf '0\n'
    return 0
  fi

  # Preserve any trailing newlines when lowercasing (exact strcasecmp parity).
  lower=$(printf '%sx' "$raw" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z')
  lower=${lower%x}
  case "$lower" in
    all)      printf "$fmt" "$(( 0x1fe ))"; return 0 ;;
    none)     printf "$fmt" 0; return 0 ;;
    graphics) printf "$fmt" "$(( 0x0fe ))"; return 0 ;;
  esac

  # Native token loop only treats ASCII space, ',', '|', '+' as delimiters.
  case "$lower" in
    *$'\n'*|*$'\r'*|*$'\t'*|*$'\v'*|*$'\f'*)
      printf "$fmt" "$(( 0x1fe ))"
      return 0
      ;;
  esac

  rem="$lower"
  while [ -n "$rem" ]; do
    rem=${rem#"${rem%%[! ,|+]*}"}
    [ -n "$rem" ] || break
    tok=${rem%%[ ,|+]*}
    rem=${rem:${#tok}}
    case "$tok" in
      vs|vertex)            mask=$(( mask | 0x002 )) ;;
      fs|ps|fragment|pixel) mask=$(( mask | 0x004 )) ;;
      hs|hull)              mask=$(( mask | 0x008 )) ;;
      ds|domain)            mask=$(( mask | 0x010 )) ;;
      ms|mesh)              mask=$(( mask | 0x020 )) ;;
      as|amplification)     mask=$(( mask | 0x040 )) ;;
      gs|geometry)          mask=$(( mask | 0x080 )) ;;
      cs|compute)           mask=$(( mask | 0x100 )) ;;
      graphics)             mask=$(( mask | 0x0fe )) ;;
      *)                    printf "$fmt" "$(( 0x1fe ))"; return 0 ;;
    esac
  done
  printf "$fmt" "$(( mask & 0x1fe ))"
}

# Verify GPTK libmetalirconverter.dylib arm64 Mach-O LC_UUID using pure /usr/bin/perl
# (zero CLT/otool dependency, full FAT32/FAT64 slice and load-command bounds validation).
# Accepts a direct dylib path, engine dir, GPTK4 dir, or D3DMetal.framework dir.
# Returns 0 iff the arm64 (non-arm64e) slice LC_UUID matches $2
# (default: Apple GPTK 4.0b4 2C8A7377-716C-33F7-9B43-A553F437692A).
sil_dx12_ir_converter_uuid_matches() {   # <framework_or_engine_or_dylib_path> [expected_uuid]
  local target=${1:-} want=${2:-2C8A7377-716C-33F7-9B43-A553F437692A}
  local conv="" cand="" got=""
  [ -n "$target" ] && [ -x /usr/bin/perl ] || return 1
  if [ -f "$target" ]; then
    conv="$target"
  elif [ -d "$target" ]; then
    for cand in \
      "$target/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
      "$target/lib/external/D3DMetal.framework/Versions/Current/Resources/libmetalirconverter.dylib" \
      "$target/lib/external/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
      "$target/D3DMetal.framework/Resources/libmetalirconverter.dylib" \
      "$target/D3DMetal.framework/Versions/Current/Resources/libmetalirconverter.dylib" \
      "$target/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib" \
      "$target/Resources/libmetalirconverter.dylib" \
      "$target/Versions/Current/Resources/libmetalirconverter.dylib" \
      "$target/Versions/A/Resources/libmetalirconverter.dylib"; do
      if [ -f "$cand" ]; then
        conv="$cand"
        break
      fi
    done
  fi
  [ -n "$conv" ] || return 1
  got=$(PERL5LIB= PERL5OPT= /usr/bin/perl -e '
    use strict; use warnings;
    my $p = $ARGV[0] // exit 0;
    open my $fh, "<", $p or exit 0;
    binmode $fh;
    my $fsz = (stat($fh))[7];
    exit 0 unless defined $fsz && $fsz >= 32;
    my $hdr; read($fh, $hdr, 8) == 8 or exit 0;
    my ($be_m, $be_n) = unpack("NN", $hdr);
    my $off = 0;
    my $slice_sz = $fsz;
    if ($be_m == 0xCAFEBABE || $be_m == 0xCAFEBABF) {
      exit 0 if $be_n == 0 || $be_n > 32;
      my $esz = ($be_m == 0xCAFEBABF) ? 32 : 20;
      my $hdr_end = 8 + $be_n * $esz;
      exit 0 if $hdr_end > $fsz;
      my $found = 0;
      for (1 .. $be_n) {
        my $e; read($fh, $e, $esz) == $esz or exit 0;
        my ($cpu, $sub, $so, $ssz) = ($be_m == 0xCAFEBABF)
          ? (unpack("NNQ>Q>", $e))[0, 1, 2, 3]
          : (unpack("NNNN", $e))[0, 1, 2, 3];
        if ($cpu == 0x0100000C && (($sub & 0x00FFFFFF) != 2)) {
          exit 0 if $so < $hdr_end || $so > $fsz;
          exit 0 if $ssz < 32 || $ssz > $fsz - $so;
          $off = $so;
          $slice_sz = $ssz;
          $found = 1;
          last;
        }
      }
      exit 0 unless $found;
    }
    seek($fh, $off, 0) or exit 0;
    my $mh; read($fh, $mh, 32) == 32 or exit 0;
    my ($magic, $cpu, $sub, undef, $ncmds, $szcmds) = unpack("VVVVVV", $mh);
    exit 0 unless $magic == 0xFEEDFACF && $cpu == 0x0100000C && (($sub & 0x00FFFFFF) != 2);
    exit 0 unless $szcmds > 0 && $szcmds <= 1048576 && $szcmds <= $slice_sz - 32;
    my $cmds; read($fh, $cmds, $szcmds) == $szcmds or exit 0;
    my $pos = 0;
    for (1 .. $ncmds) {
      last if $pos + 8 > $szcmds;
      my ($cmd, $csz) = unpack("VV", substr($cmds, $pos, 8));
      last if $csz < 8 || $pos + $csz > $szcmds;
      if ($cmd == 0x1B && $csz == 24) {
        printf "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X\n", unpack("C16", substr($cmds, $pos + 8, 16));
        exit 0;
      }
      $pos += $csz;
    }
  ' "$conv" 2>/dev/null || true)
  [ -n "$got" ] && [ "$got" = "$want" ]
}
