# Siliconium: Call of Duty: Black Ops 6 Campaign (cod24 / sp24-cod.exe)
# Hardware-decoupled Apple Silicon profile planner, 1x displaymode validator,
# first-boot snapshotter, and self-validating IW9 enum/range config tuner.
#
# Strictly isolated to BO6's private Wine prefix. Never modifies game files on
# disk and never follows symlinks outside the prefix.

bo6_plan_display() {
  local cpu_brand gpu_weight cur_w=1920 cur_h=1080 cur_hz=60
  local eff_display_mode mode_plan plan_w plan_h plan_hz plan_kind
  local res_pattern

  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
  case "$mem_gb" in ''|*[!0-9]*) mem_gb=16 ;; esac
  gpu_cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null |
    awk -F= '/"gpu-core-count"/ && !found {gsub(/[^0-9]/,"",$2); print $2; found=1}' || true)
  case "$gpu_cores" in ''|*[!0-9]*) gpu_cores=16 ;; esac
  pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)
  case "$pcores" in ''|*[!0-9]*) pcores=8 ;; esac
  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple M1")
  chip_gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$chip_gen" in ''|*[!0-9]*) chip_gen=1 ;; esac

  # Generation-weighted per-core GPU throughput factor (x10):
  # M1=10, M2=12, M3=14 (Dynamic Caching), M4=16, M5=19, M6+=22
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))

  # Tier 1 (<240): M1/M2/M3/M4/M5 base, M1 Pro, M2 Pro, M3 Pro 14c -> up to 1080p 1x
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4/M5 Pro -> up to 1440p 1x
  # Tier 3 (420..639): M2 Max 38c, M1 Ultra 48c, M3 Max, M4/M5 Max 32c -> up to 1440p 1x
  # Tier 4 (>=640): M1 Ultra 64c, M4/M5/M6+ Max 40c+ & M2/M3+ Ultra -> up to native 4K 1x
  if [ "$gpu_score" -ge 640 ]; then gpu_tier=4
  elif [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  dm_bin="${SIL_DISPLAYMODE_BIN:-${kit:-}/tools/displaymode}"
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <(env -u DYLD_INSERT_LIBRARIES "$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  eff_display_mode="${STEAM_BO6_DISPLAY_MODE:-${BO6_DISPLAY_MODE:-${DISPLAY_MODE:-1}}}"
  target_res="none"
  cfg_w="$cur_w"
  cfg_h="$cur_h"
  cfg_hz="$cur_hz"

  # Accept positive dimensions within IW9's window limits (1..32767).
  # Invalid overrides fall back to Automatic without rewriting saved prefs.
  res_pattern='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  if [[ "${BO6_RES:-}" =~ $res_pattern ]] && [ "${BASH_REMATCH[1]}" -le 32767 ] && [ "${BASH_REMATCH[3]}" -le 32767 ]; then
    cfg_w="${BASH_REMATCH[1]}"
    cfg_h="${BASH_REMATCH[3]}"
    target_res="$cfg_w $cfg_h"
  elif [ "${BO6_RES:-}" = "none" ] || [ "$eff_display_mode" = "0" ]; then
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

  if [ "$target_res" != "none" ] && [ -x "$dm_bin" ]; then
    if mode_plan=$(env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" plan "$cfg_w" "$cfg_h" 2>/dev/null); then
      read -r plan_w plan_h plan_hz plan_kind _ <<< "$mode_plan"
      if [ "${plan_kind:-none}" = "none" ]; then
        if [ -d "${home:-}/logs" ] && [ ! -L "${home:-}/logs" ]; then
          printf 'Black Ops 6: %sx%s at 1x unavailable. Keeping %sx%s desktop.\n' \
            "$cfg_w" "$cfg_h" "$cur_w" "$cur_h" >> "$home/logs/displaymode.log" 2>/dev/null || true
        fi
        target_res="none"
        cfg_w="$cur_w"; cfg_h="$cur_h"; cfg_hz="$cur_hz"
      else
        case "${plan_w:-}" in [1-9]*) cfg_w="$plan_w" ;; esac
        case "${plan_h:-}" in [1-9]*) cfg_h="$plan_h" ;; esac
        case "${plan_hz:-}" in [1-9]*) cfg_hz="$plan_hz" ;; esac
        target_res="$cfg_w $cfg_h"
      fi
    fi
  elif [ ! -x "$dm_bin" ]; then
    target_res="none"
  fi

  # P-core headroom: cap RendererWorkerCount strictly below P-cores so Metal
  # command encoding, CrossArchitecture JIT, PSO compiles, and CoreAudio never starve.
  # Example: 8P M1 Pro -> 6 workers.
  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 10 ]; then workers=7
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 5 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  case "${BO6_WORKERS:-}" in
    [2-9]|1[0-2]) workers="$BO6_WORKERS" ;;
  esac

  # 1. Unified-memory-bound budgets (decoupled from GPU compute tier so strong
  #    GPUs on 18-36 GB Macs are not under-tiered while 8-16 GB Macs stay clear
  #    of swap thrashing and macOS's wired-memory ceiling).
  #    Keep GPUUploadHeaps=false on Apple Silicon UMA (no discrete VRAM PCIe staging benefit).
  gpu_upload_heaps="false"
  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.450000"; vt_mem_mode="Small"; tex_qual="2"; world_stream="Low"; http_stream_mb="1024"
  elif [ "$mem_gb" -le 16 ]; then
    vram_scale="0.480000"; vt_mem_mode="Medium"; tex_qual="1"; world_stream="High"; http_stream_mb="2048"
  elif [ "$mem_gb" -le 20 ]; then
    vram_scale="0.550000"; vt_mem_mode="Medium"; tex_qual="1"; world_stream="High"; http_stream_mb="2048"
  elif [ "$mem_gb" -le 24 ]; then
    vram_scale="0.600000"; vt_mem_mode="Large"; tex_qual="0"; world_stream="High"; http_stream_mb="2048"
  elif [ "$mem_gb" -le 36 ]; then
    vram_scale="0.680000"; vt_mem_mode="Large"; tex_qual="0"; world_stream="High"; http_stream_mb="4096"
  elif [ "$mem_gb" -le 48 ]; then
    vram_scale="0.750000"; vt_mem_mode="Large"; tex_qual="0"; world_stream="High"; http_stream_mb="4096"
  else
    vram_scale="0.800000"; vt_mem_mode="Large"; tex_qual="0"; world_stream="High"; http_stream_mb="4096"
  fi

  # 2. GPU-compute-bound quality preset (decoupled from RAM).
  #    Harden SSRQuality=Off across ALL tiers to prevent IW9 water/SSR NaN artifacts.
  if [ "$gpu_tier" -ge 4 ]; then
    dlss_mode="Maximum Quality"; model_q="High Quality"; shadow_q="High"
    sunshadow_res="1024"; vol_q="QUALITY_HIGH"; ao_q="Medium"
    ssr_q="Off"; refl_half="false"; tex_filter="aniso 16x"
  elif [ "$gpu_tier" -eq 3 ]; then
    dlss_mode="Maximum Quality"; model_q="High Quality"; shadow_q="Medium"
    sunshadow_res="1024"; vol_q="QUALITY_MEDIUM"; ao_q="Low"
    ssr_q="Off"; refl_half="false"; tex_filter="aniso 16x"
  elif [ "$gpu_tier" -eq 2 ]; then
    dlss_mode="Maximum Quality"; model_q="High Quality"; shadow_q="Medium"
    sunshadow_res="1024"; vol_q="QUALITY_LOW"; ao_q="Off"
    ssr_q="Off"; refl_half="false"; tex_filter="aniso 16x"
  elif [ "$gpu_score" -ge 140 ]; then
    dlss_mode="Balanced"; model_q="High Quality"; shadow_q="Low"
    sunshadow_res="512"; vol_q="QUALITY_LOW"; ao_q="Off"
    ssr_q="Off"; refl_half="true"; tex_filter="aniso 16x"
  else
    dlss_mode="Maximum Performance"; model_q="High Quality"; shadow_q="Very_Low"
    sunshadow_res="512"; vol_q="QUALITY_LOW"; ao_q="Off"
    ssr_q="Off"; refl_half="true"; tex_filter="aniso 16x"
  fi

  # 3. Low-RAM safety caps (protect 8-12 GB Macs from OOM and keep <=16 GB
  #    clear of heavy extra SSR / high-res volumetric / AO render targets).
  if [ "$mem_gb" -le 12 ]; then
    dlss_mode="Maximum Performance"; model_q="Medium Quality"; shadow_q="Very_Low"
    sunshadow_res="512"; vol_q="QUALITY_LOW"; ao_q="Off"
    ssr_q="Off"; refl_half="true"; tex_filter="aniso 8x"
  elif [ "$mem_gb" -le 16 ]; then
    ssr_q="Off"; vol_q="QUALITY_LOW"; ao_q="Off"; refl_half="true"
  fi

  if [[ "${BO6_VRAM_SCALE:-}" =~ ^0\.[4-9][0-9]*$|^1(\.0+)?$ ]]; then
    vram_scale="$BO6_VRAM_SCALE"
  fi
}

# Snapshot first-boot game-generated config defaults before the preset stamp exists,
# so any setting the player customizes in their very first session is preserved.
bo6_snapshot_fresh_defaults() {   # <prefix> [perf_tune] [game_pid]
  local pfx=$1 tune=${2:-1} gpid=${3:-}
  [ "$tune" != "0" ] || return 0
  [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  [ ! -e "$pfx/.sil-bo6-preset-v4" ] && [ ! -e "$pfx/.sil-bo6-preset-v3" ] && [ ! -e "$pfx/.sil-bo6-preset-v2" ] && [ ! -e "$pfx/.sil-bo6-preset-v1" ] && [ ! -e "$pfx/.sil-bo6-initial-v1.json" ] || return 0
  /usr/bin/perl - "$pfx" "$gpid" <<'PERL' 2>/dev/null || true
use strict;
use warnings;
use Cwd qw(realpath);
use Encode qw(decode FB_DEFAULT);
use File::Temp qw(tempfile);
use JSON::PP ();

my $prefix = realpath($ARGV[0] // "");
exit 0 unless defined $prefix && -d $prefix;
my $gpid = (defined $ARGV[1] && $ARGV[1] =~ /^\d+$/) ? int($ARGV[1]) : 0;
my $snap_path = "$prefix/.sil-bo6-initial-v1.json";
exit 0 if -e $snap_path || -l $snap_path;

my $setting_re = qr/^(?:\xef\xbb\xbf)?[ \t]*(\w+)\@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*((?:(?!\/\/)[^\r\n])*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/m;
my $gfx_name_re = qr/^s\.1\.0\.cod24\.txt\d*$/;
my $audio_name_re = qr/^g\.(?:cod24\.)?1\.0\.l\.txt\d*$/;
my %SKIP_USERS = map { $_ => 1 } ("public", "default", "all users", "default user");

sub safe_dir {
    my ($base, @parts) = @_;
    my $cur = $base;
    for my $part (@parts) {
        $cur = "$cur/$part";
        return undef if -l $cur || !-d $cur;
    }
    my $resolved = realpath($cur);
    return undef unless defined $resolved;
    return undef unless $resolved eq $prefix || index($resolved, "$prefix/") == 0;
    return $cur;
}

sub list_sorted {
    my ($dir) = @_;
    opendir(my $dh, $dir) or return ();
    my @items = sort grep { $_ ne "." && $_ ne ".." } readdir($dh);
    closedir($dh);
    return @items;
}

sub iter_player_dirs {
    my @dirs;
    my $users = safe_dir($prefix, "drive_c", "users");
    return @dirs unless defined $users;
    for my $name (list_sorted($users)) {
        next if $name =~ /^\./ || $SKIP_USERS{lc($name)};
        my $udir = safe_dir($users, $name);
        next unless defined $udir;
        for my $rel (
            ["AppData", "Local", "Activision", "Call of Duty", "players"],
            ["Documents", "Call of Duty", "players"],
        ) {
            my $pdir = safe_dir($udir, @$rel);
            push @dirs, $pdir if defined $pdir;
        }
    }
    return @dirs;
}

sub read_file_raw {
    my ($path) = @_;
    open(my $fh, "<:raw", $path) or return undef;
    local $/;
    my $data = <$fh>;
    close($fh);
    return $data;
}

sub collect_kv {
    my (%gfx, %audio);
    for my $pdir (iter_player_dirs()) {
        for my $fname (list_sorted($pdir)) {
            my $fpath = "$pdir/$fname";
            next if -l $fpath;
            if (-f $fpath && $fname =~ $gfx_name_re) {
                my $raw = read_file_raw($fpath);
                next unless defined $raw;
                while ($raw =~ /$setting_re/g) {
                    my ($key, $slot, $val) = ($1, $2, decode("UTF-8", $3, FB_DEFAULT));
                    $gfx{"$key\@$slot"} = $val;
                    $gfx{$key} = $val unless exists $gfx{$key};
                }
            } elsif (-d $fpath) {
                for my $sname (list_sorted($fpath)) {
                    next unless $sname =~ $audio_name_re;
                    my $spath = "$fpath/$sname";
                    next if -l $spath || !-f $spath;
                    my $raw = read_file_raw($spath);
                    next unless defined $raw;
                    while ($raw =~ /$setting_re/g) {
                        my ($key, $slot, $val) = ($1, $2, decode("UTF-8", $3, FB_DEFAULT));
                        $audio{"$key\@$slot"} = $val;
                        $audio{$key} = $val unless exists $audio{$key};
                    }
                }
            }
        }
    }
    return (\%gfx, \%audio);
}

my ($gfx, $audio) = ({}, {});
for (1 .. 12) {
    ($gfx, $audio) = collect_kv();
    last if %$gfx && (%$audio || !$gpid);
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
my ($fh, $tmp) = tempfile(".sil-bo6-snap-XXXXXX", DIR => $prefix, UNLINK => 0);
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

bo6_tune_prefix() {   # <prefix>
  local pfx=$1
  local perf_tune="${BO6_PERF_TUNE:-1}"
  local ca_mtl4="${D3DM_MTL4:-${BO6_D3DM_MTL4:-1}}"
  local ca_mfx="${D3DM_ENABLE_METALFX:-${BO6_METALFX:-1}}"
  local ca_dlss_fg="${BO6_DLSS_FG:-auto}"

  [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0

  /usr/bin/perl - \
    "$pfx" "${cfg_w:-1920}" "${cfg_h:-1080}" \
    "${mem_gb:-16}" "${gpu_cores:-16}" "${pcores:-8}" \
    "${gpu_tier:-1}" "${chip_gen:-1}" "${gpu_score:-160}" \
    "$ca_mtl4" "$ca_mfx" "$ca_dlss_fg" "$perf_tune" \
    "${BO6_WORKERS:-}" "${BO6_VRAM_SCALE:-}" \
    <<'PERL'
use strict;
use warnings;
use Cwd qw(realpath);
use File::Basename qw(dirname);
use File::Temp qw(tempfile);
use JSON::PP ();

my ($pfx, $cfg_w_s, $cfg_h_s,
    $mem_gb_s, $gpu_cores_s, $pcores_s,
    $gpu_tier_s, $chip_gen_s, $gpu_score_s,
    $ca_mtl4, $ca_mfx, $ca_dlss_fg, $perf_tune,
    $raw_workers, $raw_vram) = @ARGV;

my ($cfg_w, $cfg_h) = (int($cfg_w_s), int($cfg_h_s));
my ($mem_gb, $gpu_cores, $pcores) = (int($mem_gb_s), int($gpu_cores_s), int($pcores_s));
my ($gpu_tier, $chip_gen, $gpu_score) = (int($gpu_tier_s), int($chip_gen_s), int($gpu_score_s));

my $explicit_workers = (defined $raw_workers && $raw_workers =~ /^(?:[2-9]|1[0-2])$/) ? $raw_workers : "";
my $explicit_vram = (defined $raw_vram && $raw_vram =~ /^(?:0\.[4-9][0-9]*|1(?:\.0+)?)$/) ? $raw_vram : "";

my $prefix = realpath($pfx);
exit 0 unless defined $prefix && -d $prefix;

my $native_dlss_fg_avail = ($ca_mtl4 eq "1" && $ca_mfx eq "1") ? 1 : 0;
my $profile_sig = "bo6-profile-v1:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p";

my $preset_stamp = "$prefix/.sil-bo6-preset-v4";
my $legacy_v3    = "$prefix/.sil-bo6-preset-v3";
my $legacy_v2    = "$prefix/.sil-bo6-preset-v2";
my $legacy_stamp = "$prefix/.sil-bo6-preset-v1";
my $profile_stamp = "$prefix/.sil-bo6-profile-preset-v1";
my $mfx_fallback_path = "$prefix/.sil-bo6-mfx-fallback";
my $initial_snap = "$prefix/.sil-bo6-initial-v1.json";

my $BOOL_FALSE = ["false", "0", "Off", "Disabled", "None"];
my $BOOL_TRUE  = ["true", "1", "On", "Enabled"];
my $DLSS_AA_SPEC = ["DLSS", "NVIDIA DLSS"];
my $SMAA_AA_SPEC = ["Filmic SMAA T2x", "SMAA T2x", "SMAA", "SMAA 1x", "Off"];

sub read_file_raw {
    my ($path) = @_;
    open(my $fh, "<:raw", $path) or return undef;
    local $/;
    my $data = <$fh>;
    close($fh);
    return $data;
}

sub read_trimmed_text {
    my ($path) = @_;
    return "" if -l $path || !-f $path;
    my $raw = read_file_raw($path);
    return "" unless defined $raw;
    $raw =~ s/^\s+|\s+$//g;
    return $raw;
}

sub lexists {
    my ($path) = @_;
    return (-e $path || -l $path) ? 1 : 0;
}

my $has_any_stamp = (-e $preset_stamp || -e $legacy_v3 || -e $legacy_v2 || -e $legacy_stamp) ? 1 : 0;
my $prev_stamp = (-e $preset_stamp) ? $preset_stamp
               : (-e $legacy_v3)    ? $legacy_v3
               : (-e $legacy_v2)    ? $legacy_v2
               :                      $legacy_stamp;
my $cur_sig = read_trimmed_text($prev_stamp);
my $mfx_fallback_val = read_trimmed_text($mfx_fallback_path);

sub compute_hw_specs {
    my ($m_gb, $g_tier, $g_score, $p_cores, $ov_workers, $ov_vram) = @_;
    $ov_workers //= "";
    $ov_vram    //= "";

    # RAM-bound budgets (decoupled from GPU compute tier; keeps <=16 GB UMA clear of swap thrashing)
    my ($vram, $vt_mode, $tex_q, $wstream, $http_mb);
    if ($m_gb <= 12) {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.450000", ["Small", "Medium", "Extra Small"], "2",
            ["Low", "Minimal", "Very Low", "Normal"], "1024",
        );
    } elsif ($m_gb <= 16) {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.480000", ["Medium", "Small", "Large"], "1",
            ["High", "Optimal", "Normal", "Medium"], "2048",
        );
    } elsif ($m_gb <= 20) {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.550000", ["Medium", "Large", "Small"], "1",
            ["High", "Optimal", "Normal", "Medium"], "2048",
        );
    } elsif ($m_gb <= 24) {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.600000", ["Large", "Medium"], "0",
            ["High", "Optimal", "Normal", "Medium"], "2048",
        );
    } elsif ($m_gb <= 36) {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.680000", ["Large", "Extra Large", "Medium"], "0",
            ["High", "Optimal", "Normal", "Medium"], "4096",
        );
    } elsif ($m_gb <= 48) {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.750000", ["Large", "Extra Large"], "0",
            ["High", "Optimal", "Normal", "Medium"], "4096",
        );
    } else {
        ($vram, $vt_mode, $tex_q, $wstream, $http_mb) = (
            "0.800000", ["Large", "Extra Large"], "0",
            ["High", "Optimal", "Normal", "Medium"], "4096",
        );
    }
    $vram = $ov_vram if $ov_vram ne "";

    # P-core headroom
    my $wk;
    if ($p_cores >= 12) {
        $wk = "8";
    } elsif ($p_cores >= 10) {
        $wk = "7";
    } elsif ($p_cores >= 8) {
        $wk = "6";
    } elsif ($p_cores >= 5) {
        $wk = "4";
    } elsif ($p_cores >= 4) {
        $wk = "3";
    } else {
        $wk = "2";
    }
    $wk = $ov_workers if $ov_workers ne "";

    # GPU-compute-bound quality presets (SSRQuality=Off across ALL tiers to stop IW9 water/SSR NaN artifacts)
    my ($dlss_pm, $model_q, $shadow_q, $sunshadow, $vol_q, $ao_q, $ssr_q, $refl_half, $tfilt);
    if ($g_tier >= 4) {
        $dlss_pm   = ["Maximum Quality", "Quality", "Balanced"];
        $model_q   = ["High Quality", "High", "Normal", "Medium Quality"];
        $shadow_q  = ["High", "Normal", "Medium"];
        $sunshadow = ["1024", "High", "Medium", "Normal"];
        $vol_q     = ["QUALITY_HIGH", "High", "QUALITY_MEDIUM", "Medium"];
        $ao_q      = ["Medium", "Both", "Low", "High", "Off"];
        $ssr_q     = ["Off", "Disabled", "None"];
        $refl_half = "false";
        $tfilt     = ["aniso 16x", "aniso 8x", "aniso 4x", "linear"];
    } elsif ($g_tier == 3) {
        $dlss_pm   = ["Maximum Quality", "Quality", "Balanced"];
        $model_q   = ["High Quality", "High", "Normal", "Medium Quality"];
        $shadow_q  = ["Medium", "Normal", "Low"];
        $sunshadow = ["1024", "High", "Medium", "Normal"];
        $vol_q     = ["QUALITY_MEDIUM", "Medium", "Normal", "QUALITY_LOW", "Low"];
        $ao_q      = ["Low", "Static Objects", "Medium", "Off"];
        $ssr_q     = ["Off", "Disabled", "None"];
        $refl_half = "false";
        $tfilt     = ["aniso 16x", "aniso 8x", "aniso 4x", "linear"];
    } elsif ($g_tier == 2) {
        $dlss_pm   = ["Maximum Quality", "Quality", "Balanced", "Maximum Performance", "Performance"];
        $model_q   = ["High Quality", "High", "Medium Quality", "Normal"];
        $shadow_q  = ["Medium", "Normal", "Low"];
        $sunshadow = ["1024", "Medium", "Normal", "Low"];
        $vol_q     = ["QUALITY_LOW", "Low", "Very Low", "VeryLow"];
        $ao_q      = ["Off", "Disabled", "None", "Low"];
        $ssr_q     = ["Off", "Disabled", "None"];
        $refl_half = "false";
        $tfilt     = ["aniso 16x", "aniso 8x", "aniso 4x", "linear"];
    } elsif ($g_score >= 140) {
        $dlss_pm   = ["Balanced", "Maximum Quality", "Quality", "Maximum Performance", "Performance"];
        $model_q   = ["High Quality", "High", "Medium Quality", "Normal"];
        $shadow_q  = ["Low", "Normal", "Medium", "Very_Low", "Very Low", "VeryLow"];
        $sunshadow = ["512", "Low", "Very Low", "VeryLow"];
        $vol_q     = ["QUALITY_LOW", "Low", "Very Low", "VeryLow"];
        $ao_q      = ["Off", "Disabled", "None", "Low"];
        $ssr_q     = ["Off", "Disabled", "None"];
        $refl_half = "true";
        $tfilt     = ["aniso 16x", "aniso 8x", "aniso 4x", "linear"];
    } else {
        $dlss_pm   = ["Maximum Performance", "Performance", "Balanced", "Ultra Performance"];
        $model_q   = ["High Quality", "High", "Medium Quality", "Normal"];
        $shadow_q  = ["Very_Low", "Very Low", "VeryLow", "Low", "Normal"];
        $sunshadow = ["512", "Low", "Very Low", "VeryLow"];
        $vol_q     = ["QUALITY_LOW", "Low", "Very Low", "VeryLow"];
        $ao_q      = ["Off", "Disabled", "None", "Low"];
        $ssr_q     = ["Off", "Disabled", "None"];
        $refl_half = "true";
        $tfilt     = ["aniso 16x", "aniso 8x", "aniso 4x", "linear"];
    }

    # Low-RAM safety caps
    if ($m_gb <= 12) {
        $dlss_pm   = ["Maximum Performance", "Performance", "Ultra Performance", "Balanced"];
        $model_q   = ["Medium Quality", "Medium", "Normal", "Low Quality", "Low"];
        $shadow_q  = ["Very_Low", "Very Low", "VeryLow", "Low"];
        $sunshadow = ["512", "Low", "Very Low", "VeryLow"];
        $vol_q     = ["QUALITY_LOW", "Low", "Very Low", "VeryLow"];
        $ao_q      = ["Off", "Disabled", "None", "Low"];
        $ssr_q     = ["Off", "Disabled", "None"];
        $refl_half = "true";
        $tfilt     = ["aniso 8x", "aniso 4x", "aniso 16x", "linear"];
    } elsif ($m_gb <= 16) {
        $ssr_q     = ["Off", "Disabled", "None"];
        $vol_q     = ["QUALITY_LOW", "Low", "Very Low", "VeryLow"];
        $ao_q      = ["Off", "Disabled", "None", "Low"];
        $refl_half = "true";
    }

    my $dlss_fg_on = $native_dlss_fg_avail && ($ca_dlss_fg eq "1" || ($ca_dlss_fg eq "auto" && $g_tier >= 2));
    my $persist_dmg = ($g_tier < 2) ? $BOOL_FALSE : $BOOL_TRUE;
    my $corpse_lim  = ($g_tier < 2) ? ["8"] : ["28"];

    return {
        VideoMemoryScale                => [$vram],
        VirtualTexturingMemoryMode      => $vt_mode,
        TextureQuality                  => [$tex_q],
        WorldStreamingQuality           => $wstream,
        HTTPStreamUsageLimit            => $BOOL_TRUE,
        HTTPStreamLimitMBytes           => [$http_mb],
        GPUUploadHeaps                  => $BOOL_FALSE,
        RendererWorkerCount             => [$wk],
        DLSSPerfMode                    => $dlss_pm,
        DLSSFrameGeneration             => $dlss_fg_on ? $BOOL_TRUE : $BOOL_FALSE,
        ModelQuality                    => $model_q,
        ShadowQuality                   => $shadow_q,
        StaticSunshadowClipmapResolution => $sunshadow,
        VolumetricQuality               => $vol_q,
        AmbientLightingQuality          => $ao_q,
        SSRQuality                      => $ssr_q,
        ReflectionProbeHalfResolution   => ($refl_half eq "true") ? $BOOL_TRUE : $BOOL_FALSE,
        TextureFilter                   => $tfilt,
        PersistentDamageLayer           => $persist_dmg,
        CorpseLimit                     => $corpse_lim,
    };
}

sub compute_v1_hw_specs {
    my ($m_gb, $g_tier, $g_score, $p_cores, $ov_workers, $ov_vram) = @_;
    my $specs = compute_hw_specs($m_gb, $g_tier, $g_score, $p_cores, $ov_workers, $ov_vram);
    my ($v1_vram, $v1_tex);
    if ($m_gb <= 12) {
        ($v1_vram, $v1_tex) = ("0.500000", "2");
    } elsif ($m_gb <= 16) {
        ($v1_vram, $v1_tex) = ("0.550000", "1");
    } elsif ($m_gb <= 24) {
        ($v1_vram, $v1_tex) = ("0.600000", "1");
    } elsif ($m_gb <= 36) {
        $v1_vram = "0.680000";
        $v1_tex = ($m_gb >= 32 && $g_tier >= 2) ? "0" : "1";
    } elsif ($m_gb <= 48) {
        ($v1_vram, $v1_tex) = ("0.750000", "0");
    } else {
        ($v1_vram, $v1_tex) = ("0.800000", "0");
    }
    $v1_vram = $ov_vram if defined $ov_vram && $ov_vram ne "";
    $specs->{VideoMemoryScale} = [$v1_vram];
    $specs->{TextureQuality} = [$v1_tex];
    # Keys unmanaged in bo6-v1 held BO6's stock defaults unless edited by the player.
    $specs->{VirtualTexturingMemoryMode} = ["Large"];
    $specs->{PersistentDamageLayer}      = $BOOL_TRUE;
    $specs->{CorpseLimit}                = ["28"];
    $specs->{MaxFpsInGame}               = ["250"];
    $specs->{WindowWidth}                = ["640"];
    $specs->{WindowHeight}               = ["400"];
    $specs->{WindowMaximized}            = $BOOL_TRUE;
    $specs->{ReflectionProbeRelighting}  = ["1"];
    $specs->{EnableVelocityBasedBlur}    = $BOOL_TRUE;
    return $specs;
}

my $cur_hw = compute_hw_specs($mem_gb, $gpu_tier, $gpu_score, $pcores, $explicit_workers, $explicit_vram);
# Omit monitor dimensions from hw_sig so plugging/unplugging an external
# display never resets customized in-game graphics preferences.
my $hw_sig =
    "bo6-v4:M${chip_gen}:${mem_gb}g:${gpu_cores}g:s${gpu_score}:" .
    "t${gpu_tier}:${pcores}p:w$cur_hw->{RendererWorkerCount}[0]:v$cur_hw->{VideoMemoryScale}[0]";
my $apply_preset = ($perf_tune ne "0" && $cur_sig ne $hw_sig) ? 1 : 0;

my $aa_pref_spec = ($ca_mfx eq "1") ? $DLSS_AA_SPEC : $SMAA_AA_SPEC;
my $reflection_stages = $ENV{BO6_REFLECTION_STAGES} // "";
my $eff_refl_stages = ($reflection_stages =~ /^[1234]$/) ? $reflection_stages : "2";

# Verified sp24-cod.exe baseline defaults (applied once on first tune; user edits preserved thereafter).
my %preset_base = (
    Resolution                        => ["${cfg_w}x${cfg_h}"],
    WindowWidth                       => ["$cfg_w"],
    WindowHeight                      => ["$cfg_h"],
    WindowMaximized                   => $BOOL_FALSE,
    ResolutionMultiplier              => ["100"],
    SustainabilityMenuSceneResolution => ["full", "Full"],
    DisplayMode                       => ["Fullscreen borderless window", "Fullscreen borderless", "Borderless", "Fullscreen"],
    PreferredDisplayMode              => ["Fullscreen borderless window", "Fullscreen borderless", "Borderless", "Fullscreen"],
    CapFps                            => $BOOL_TRUE,
    MaxFpsInGame                      => ["120"],
    MaxFpsInMenu                      => ["60"],
    MaxFpsOutOfFocus                  => ["5"],
    VSync                             => ["disabled", "Off", "false", "0"],
    VSyncInMenu                       => ["disabled", "Off", "false", "0"],
    AATechniquePreferred              => $aa_pref_spec,
    DLSSMode                          => $DLSS_AA_SPEC,
    DLSSSharpness                     => ["0.000000"],
    NvidiaReflex                      => ["Enabled", "Enabled + boost"],
    FSRFrameInterpolation             => $BOOL_FALSE,
    ReflectionProbeRelighting         => [$eff_refl_stages],
    EnableVelocityBasedBlur           => $BOOL_FALSE,
    DepthOfField                      => $BOOL_FALSE,
    WaterCausticsMode                 => ["Off", "Disabled", "None"],
    ScreenSpaceShadowQuality          => ["Off", "Disabled", "None", "Low"],
    WeatherGridVolumesQuality         => ["Off", "Disabled", "None", "Low"],
    "SkipIntro\@1"                    => $BOOL_TRUE,
    AudioMixPreset                    => ["headphones", "Headphones", "Headphone", "Headphones Bass Boost", "Home Theater"],
    ImmerseSpatialAudio               => $BOOL_FALSE,
);

# Mandatory Metal stability keys enforced on EVERY launch regardless of stamp.
my %always_map = (
    ShaderQuality            => ["Low", "Very Low", "VeryLow", "Default"],
    Tessellation             => ["0_Off", "Off", "Disabled", "None", "0"],
    "DxrMode\@0"             => ["Off", "Disabled", "None", "false", "0"],
    "DxrMode\@1"             => ["Off", "Disabled", "None", "false", "0"],
    DxrMode                  => ["Off", "Disabled", "None", "false", "0"],
    DisableHWChangeDetection => $BOOL_TRUE,
    DynamicSceneResolution   => $BOOL_FALSE,
    VRS                      => $BOOL_FALSE,
    HDR                      => ["Off", "Disabled", "None", "false", "0"],
    WindowsSonicEnable       => $BOOL_FALSE,
    AudioWantedChannelsNumber => ["2"],
);
if (!$native_dlss_fg_avail || $ca_dlss_fg eq "0") {
    $always_map{DLSSFrameGeneration} = $BOOL_FALSE;
} elsif ($ca_dlss_fg eq "1") {
    $always_map{DLSSFrameGeneration} = $BOOL_TRUE;
    $always_map{FSRFrameInterpolation} = $BOOL_FALSE;
}

if ($reflection_stages =~ /^[1234]$/) {
    $always_map{ReflectionProbeRelighting} = [$reflection_stages];
}

# Mandatory audio stability keys enforced on */g.1.0.l.txt* and */g.cod24.1.0.l.txt*
# on EVERY launch (even when BO6_PERF_TUNE=0 or profile_stamp already exists).
my %audio_always_map = (
    WindowsSonicEnable        => $BOOL_FALSE,
    AudioWantedChannelsNumber => ["2"],
);

my %profile_preset_map = (
    AudioMixPreset        => ["headphones", "Headphones", "Headphone", "Headphones Bass Boost", "Home Theater"],
    ImmerseSpatialAudio   => $BOOL_FALSE,
    HTTPStreamUsageLimit  => $BOOL_TRUE,
    HTTPStreamLimitMBytes => $cur_hw->{HTTPStreamLimitMBytes},
);

my $snap_data = {};
if (!-l $initial_snap && -f $initial_snap) {
    my $raw_snap = read_file_raw($initial_snap);
    if (defined $raw_snap) {
        my $decoded = eval { JSON::PP->new->utf8(1)->decode($raw_snap) };
        $snap_data = $decoded if ref($decoded) eq "HASH";
    }
}

my (%initial_map, %old_exact, %old_specs, %new_specs);
# Keys that must always apply on the one-time first-boot -> tuned transition
# (e.g. resetting BO6's blurry first-run/pre-DLSS render scale to 100%) while
# preserving any subsequent user edits once .sil-bo6-preset-v4 is stamped.
my %first_tune_force_keys = (ResolutionMultiplier => 1);

if ($apply_preset) {
    if (!$has_any_stamp) {
        my %first_preset = (%preset_base, %$cur_hw);
        my $snap_gfx = (ref($snap_data) eq "HASH") ? $snap_data->{graphics} : undef;
        if (ref($snap_gfx) eq "HASH" && %$snap_gfx) {
            for my $k (keys %$snap_gfx) {
                $old_exact{$k} = $snap_gfx->{$k}
                    if exists $first_preset{$k} && !$first_tune_force_keys{$k};
            }
            for my $k (keys %first_preset) {
                $initial_map{$k} = $first_preset{$k} unless exists $old_exact{$k};
            }
            %new_specs = %first_preset;
        } else {
            %initial_map = %first_preset;
        }
    } elsif ($cur_sig =~ /^bo6-v([1234]):M(\d+):(\d+)g:(\d+)g(?::s(\d+))?:t(\d+):(\d+)p:w(\d+):v([0-9.]+)$/) {
        my ($o_ver, $o_gen, $o_mem, $o_gpu, $o_score_s, $o_tier, $o_pcores, $o_w, $o_vram) =
            (int($1), int($2), int($3), int($4), $5, int($6), int($7), $8, $9);
        my $o_score;
        if (defined $o_score_s) {
            $o_score = int($o_score_s);
        } else {
            my $o_wgt = $o_gen >= 6 ? 22 : ($o_gen == 5 ? 19 : ($o_gen == 4 ? 16 : ($o_gen == 3 ? 14 : ($o_gen == 2 ? 12 : 10))));
            $o_score = $o_gpu * $o_wgt;
        }
        if ($o_ver == 1) {
            %old_specs = %{ compute_v1_hw_specs($o_mem, $o_tier, $o_score, $o_pcores, $o_w, $o_vram) };
            %new_specs = (
                %$cur_hw,
                MaxFpsInGame              => ["120"],
                WindowWidth               => ["$cfg_w"],
                WindowHeight              => ["$cfg_h"],
                WindowMaximized           => $BOOL_FALSE,
                ReflectionProbeRelighting => [$eff_refl_stages],
                EnableVelocityBasedBlur   => $BOOL_FALSE,
            );
        } else {
            %old_specs = %{ compute_hw_specs($o_mem, $o_tier, $o_score, $o_pcores, $o_w, $o_vram) };
            %new_specs = %$cur_hw;
        }
        if ($o_ver <= 2) {
            $old_specs{DLSSSharpness} = ["0.800000"];
            $new_specs{DLSSSharpness} = ["0.000000"];
        }
        if ($o_ver <= 3) {
            # Restore bo6-v1..v3 tier-dependent SSRQuality prior defaults so untouched
            # T3/T4 (>16 GB) prefixes migrate cleanly to Off while preserving custom edits.
            if ($o_mem > 16 && $o_tier >= 4) {
                $old_specs{SSRQuality} = ["Normal", "Medium", "High", "Low"];
            } elsif ($o_mem > 16 && $o_tier == 3) {
                $old_specs{SSRQuality} = ["Low", "Normal", "Off"];
            } else {
                $old_specs{SSRQuality} = ["Off", "Disabled", "None"];
            }
            # One-time non-destructive water caustics & DoF hardening for bo6-v1..v3 upgrades;
            # subsequent user edits survive once .sil-bo6-preset-v4 is stamped.
            $initial_map{WaterCausticsMode} = ["Off", "Disabled", "None"];
            $initial_map{DepthOfField}      = $BOOL_FALSE;
        }
    }
}

# Match key@slot[;hash...] = value [// comment][CR] while preserving BOM,
# whitespace, hashes, inline comments, CRLF/LF, and final newline verbatim.
my $setting_re = qr/^((?:\xef\xbb\xbf)?[ \t]*(\w+)\@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*)((?:(?!\/\/)[^\r\n])*?)([ \t]*(?:\/\/([^\r\n]*))?)(\r?)$/m;
my $gfx_name_re = qr/^s\.1\.0\.cod24\.txt\d*$/;
my $audio_name_re = qr/^g\.(?:cod24\.)?1\.0\.l\.txt\d*$/;
my %SKIP_USERS = map { $_ => 1 } ("public", "default", "all users", "default user");

sub is_num {
    my ($s) = @_;
    return defined($s) && $s =~ /^\s*[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\s*$/;
}

sub strip_quotes {
    my ($val) = @_;
    if (length($val) >= 2 && substr($val, 0, 1) eq '"' && substr($val, -1) eq '"') {
        return (substr($val, 1, length($val) - 2), 1);
    }
    return ($val, 0);
}

sub norm_token {
    my ($s) = @_;
    $s =~ s/[\s_-]+//g;
    return lc($s);
}

sub norm_token_strip_prefix {
    my ($s) = @_;
    $s =~ s/^\d+[_ -]+//;
    $s =~ s/[\s_-]+//g;
    return lc($s);
}

sub parse_one_of {
    my ($comment) = @_;
    return undef unless $comment =~ /^\s*one\s+of\s+(.*)$/i;
    my $raw = $1;
    $raw =~ s/^\s+|\s+$//g;
    return undef if $raw eq "";
    if (substr($raw, 0, 1) eq "[" && index($raw, "]") >= 0) {
        $raw = substr($raw, 1, index($raw, "]") - 1);
        $raw =~ s/^\s+|\s+$//g;
    } elsif (substr($raw, 0, 1) eq "(" && index($raw, ")") >= 0) {
        $raw = substr($raw, 1, index($raw, ")") - 1);
        $raw =~ s/^\s+|\s+$//g;
    }
    return undef if $raw eq "";
    my @opts;
    for my $part (split(/,/, $raw)) {
        my $tok = $part;
        $tok =~ s/^\s+|\s+$//g;
        if (length($tok) >= 2 &&
            ((substr($tok, 0, 1) eq '"' && substr($tok, -1) eq '"') ||
             (substr($tok, 0, 1) eq "'" && substr($tok, -1) eq "'"))) {
            $tok = substr($tok, 1, length($tok) - 2);
        }
        push @opts, $tok if $tok ne "";
    }
    return @opts ? \@opts : undef;
}

sub parse_range {
    my ($comment) = @_;
    return undef unless $comment =~ /^\s*(-?\d+(?:\.\d+)?)\s+to\s+(-?\d+(?:\.\d+)?)\b/i;
    my ($lo_s, $hi_s) = ($1, $2);
    my $is_float = ($lo_s =~ /\./ || $hi_s =~ /\./) ? 1 : 0;
    my ($lo, $hi) = ($lo_s + 0, $hi_s + 0);
    ($lo, $hi) = ($hi, $lo) if $lo > $hi;
    my $decimals = 0;
    if ($is_float) {
        my $d1 = ($lo_s =~ /\.(\d+)/) ? length($1) : 0;
        my $d2 = ($hi_s =~ /\.(\d+)/) ? length($1) : 0;
        $decimals = ($d1 > $d2) ? $d1 : $d2;
    }
    return [$lo, $hi, $is_float, $decimals];
}

sub resolve_value {
    my ($candidates, $current, $comment) = @_;
    $candidates = [$candidates] unless ref($candidates) eq "ARRAY";
    if (@$candidates == 1) {
        my $c0_cf = lc($candidates->[0]);
        if ($c0_cf eq "false") {
            $candidates = $BOOL_FALSE;
        } elsif ($c0_cf eq "true") {
            $candidates = $BOOL_TRUE;
        }
    }
    my ($cur_unquoted, $was_quoted) = strip_quotes($current);
    my $wrap = sub { my ($v) = @_; return $was_quoted ? "\"$v\"" : $v; };

    if (defined $comment && $comment ne "") {
        my $opts = parse_one_of($comment);
        if (defined $opts) {
            # Pass 1: exact case-insensitive match
            for my $cand (@$candidates) {
                my $cf = lc($cand);
                for my $opt (@$opts) {
                    return $wrap->($opt) if lc($opt) eq $cf;
                }
            }
            # Pass 2: underscore/hyphen/space-normalized match (e.g. Very_Low <-> VeryLow)
            for my $cand (@$candidates) {
                my $nc = norm_token($cand);
                for my $opt (@$opts) {
                    return $wrap->($opt) if norm_token($opt) eq $nc;
                }
            }
            # Pass 3: strip optional numeric enum prefix (e.g. 0_Off <-> Off)
            for my $cand (@$candidates) {
                my $ns = norm_token_strip_prefix($cand);
                for my $opt (@$opts) {
                    return $wrap->($opt) if norm_token_strip_prefix($opt) eq $ns;
                }
            }
            # Never emit an unvalidated enum token
            return undef;
        }

        my $rng = parse_range($comment);
        if (defined $rng) {
            my ($lo, $hi, $is_float, $decimals) = @$rng;
            for my $cand (@$candidates) {
                next unless is_num($cand);
                my $num = $cand + 0;
                my $clamped = $num < $lo ? $lo : ($num > $hi ? $hi : $num);
                if ($is_float) {
                    my $cand_dec = ($cand =~ /\.(\d+)/) ? length($1) : 0;
                    if ($lo <= $num && $num <= $hi && $cand =~ /\./ && $cand_dec >= $decimals) {
                        return $wrap->($cand);
                    }
                    my $cur_dec = ($cur_unquoted =~ /\.(\d+)/ && length($1) >= 6) ? 6 : 0;
                    my $prec = $decimals;
                    $prec = $cand_dec if $cand_dec > $prec;
                    $prec = $cur_dec if $cur_dec > $prec;
                    return $wrap->(sprintf("%.${prec}f", $clamped));
                }
                my $rounded = int(sprintf("%.0f", $clamped) + 0);
                return $wrap->("$rounded");
            }
            return undef;
        }

        if ($comment =~ /^\s*0\s+or\s+1\b/i) {
            my $c0 = lc($candidates->[0]);
            return $wrap->("1") if $c0 eq "true" || $c0 eq "on" || $c0 eq "1";
            return $wrap->("0") if $c0 eq "false" || $c0 eq "off" || $c0 eq "0";
        } elsif ($comment =~ /^\s*(?:false\s+or\s+true|true\s+or\s+false)\b/i) {
            my $c0 = lc($candidates->[0]);
            return $wrap->("true")  if $c0 eq "true" || $c0 eq "on" || $c0 eq "1";
            return $wrap->("false") if $c0 eq "false" || $c0 eq "off" || $c0 eq "0";
        }
    }

    return $wrap->($candidates->[0]);
}

sub values_equal {
    my ($cur, $expected) = @_;
    return 1 if $cur eq $expected;
    my ($c_u) = strip_quotes($cur);
    my ($e_u) = strip_quotes($expected);
    return 1 if $c_u eq $e_u;
    if (is_num($c_u) && is_num($e_u)) {
        return abs(($c_u + 0) - ($e_u + 0)) < 1e-6 ? 1 : 0;
    }
    return 0;
}

sub atomic_write {
    my ($path, $data) = @_;
    my @st = stat($path);
    my $mode = @st ? ($st[2] & 07777) : 0600;
    my ($fh, $tmp) = tempfile(".sil-bo6-XXXXXX", DIR => dirname($path), UNLINK => 0);
    eval {
        binmode($fh, ":raw");
        chmod($mode, $fh);
        print {$fh} $data or die "write failed: $!";
        close($fh) or die "close failed: $!";
        rename($tmp, $path) or die "rename failed: $!";
        1;
    } or do {
        close($fh) if defined $fh;
        unlink($tmp) if defined $tmp && -e $tmp;
        die $@;
    };
}

sub safe_dir {
    my ($base, @parts) = @_;
    my $cur = $base;
    for my $part (@parts) {
        $cur = "$cur/$part";
        return undef if -l $cur || !-d $cur;
    }
    my $resolved = realpath($cur);
    return undef unless defined $resolved;
    return undef unless $resolved eq $prefix || index($resolved, "$prefix/") == 0;
    return $cur;
}

sub list_sorted {
    my ($dir) = @_;
    opendir(my $dh, $dir) or return ();
    my @items = sort grep { $_ ne "." && $_ ne ".." } readdir($dh);
    closedir($dh);
    return @items;
}

sub iter_player_dirs {
    my @dirs;
    my $users = safe_dir($prefix, "drive_c", "users");
    return @dirs unless defined $users;
    for my $name (list_sorted($users)) {
        next if $name =~ /^\./ || $SKIP_USERS{lc($name)};
        my $udir = safe_dir($users, $name);
        next unless defined $udir;
        for my $rel (
            ["AppData", "Local", "Activision", "Call of Duty", "players"],
            ["Documents", "Call of Duty", "players"],
        ) {
            my $pdir = safe_dir($udir, @$rel);
            push @dirs, $pdir if defined $pdir;
        }
    }
    return @dirs;
}

sub iter_target_files {
    my ($kind) = @_;
    my @files;
    for my $pdir (iter_player_dirs()) {
        my @items = list_sorted($pdir);
        if ($kind eq "graphics") {
            for my $fname (@items) {
                next unless $fname =~ $gfx_name_re;
                my $fpath = "$pdir/$fname";
                next if -l $fpath || !-f $fpath;
                my $res = realpath($fpath);
                next unless defined $res && index($res, "$prefix/") == 0;
                push @files, $fpath;
            }
        } elsif ($kind eq "audio") {
            for my $sub (@items) {
                my $sdir = "$pdir/$sub";
                next if -l $sdir || !-d $sdir;
                for my $fname (list_sorted($sdir)) {
                    next unless $fname =~ $audio_name_re;
                    my $fpath = "$sdir/$fname";
                    next if -l $fpath || !-f $fpath;
                    my $res = realpath($fpath);
                    next unless defined $res && index($res, "$prefix/") == 0;
                    push @files, $fpath;
                }
            }
        }
    }
    return @files;
}

my $mfx_set_token;
my $mfx_clear = 0;
# Always-on <=16 GB unified-RAM VRAM safety ceiling on existing stamped prefixes:
# clamps dangerous stock/runaway VideoMemoryScale (e.g. 0.85/0.90) without
# throttling >=24 GB Macs, BO6_PERF_TUNE=0, or explicit BO6_VRAM_SCALE overrides.
my $low_mem_vram_cap;
if ($perf_tune ne "0" && $explicit_vram eq "") {
    if ($mem_gb <= 12) {
        $low_mem_vram_cap = "0.450000";
    } elsif ($mem_gb <= 16) {
        $low_mem_vram_cap = "0.650000";
    }
}
my $low_mem_vram_cap_val = defined($low_mem_vram_cap) ? ($low_mem_vram_cap + 0) : undef;

sub update_files {
    my ($kind, $force_map, $migrate_exact, $migrate_specs, $target_specs) = @_;
    $migrate_exact //= {};
    $migrate_specs //= {};
    $target_specs  //= {};
    my $touched = 0;

    for my $path (iter_target_files($kind)) {
        my $original = read_file_raw($path);
        next unless defined $original;

        my $updated = $original;
        $updated =~ s{$setting_re}{
            my ($head, $name, $slot, $current, $tail, $comment, $cr) = ($1, $2, $3, $4, $5, $6, $7);
            my $full = "$head$current$tail$cr";
            my $slot_key = "$name\@$slot";
            my $out;

            # 0. MetalFX 0 <-> 1 round-trip tracking for AATechniquePreferred:
            #    switching MetalFX off records the SMAA fallback token in .sil-bo6-mfx-fallback,
            #    and re-enabling MetalFX restores DLSS unless the player chose a different AA mode.
            if ($kind eq "graphics" && $name eq "AATechniquePreferred") {
                my ($cur_u) = strip_quotes($current);
                my $cur_norm = norm_token($cur_u);
                my $is_dlss = scalar(grep { $cur_norm eq norm_token($_) } @$DLSS_AA_SPEC);
                if ($ca_mfx eq "0") {
                    my $first_untouched = (
                        $apply_preset
                        && !$has_any_stamp
                        && (!%old_exact || (exists $old_exact{AATechniquePreferred} && values_equal($current, $old_exact{AATechniquePreferred})))
                    );
                    if ($is_dlss || $first_untouched) {
                        $touched = 1;
                        my $fb = resolve_value($SMAA_AA_SPEC, $current, $comment);
                        if (defined $fb) {
                            ($mfx_set_token) = strip_quotes($fb);
                            $out = "$head$fb$tail$cr";
                        } else {
                            $out = $full;
                        }
                    } else {
                        $out = $full;
                    }
                } elsif ($mfx_fallback_val ne "") {
                    $mfx_clear = 1;
                    if (lc($cur_u) eq lc($mfx_fallback_val)) {
                        my $resolved = resolve_value($DLSS_AA_SPEC, $current, $comment);
                        if (defined $resolved) {
                            $touched = 1;
                            $out = "$head$resolved$tail$cr";
                        } else {
                            $out = $full;
                        }
                    } else {
                        $out = $full;
                    }
                }
            }

            if (!defined $out) {
                # 1. Forced or initial preset values (always_map + first-run initial_map)
                my $spec = exists($force_map->{$slot_key}) ? $force_map->{$slot_key} : $force_map->{$name};
                if (defined $spec) {
                    $touched = 1;
                    my $resolved = resolve_value($spec, $current, $comment);
                    $out = defined($resolved) ? "$head$resolved$tail$cr" : $full;
                }
                # 2. First-boot snapshot preservation (update only keys untouched by user)
                elsif (exists $migrate_exact->{$slot_key} || exists $migrate_exact->{$name}) {
                    my $k = exists($migrate_exact->{$slot_key}) ? $slot_key : $name;
                    if (exists $target_specs->{$k}) {
                        $touched = 1;
                        if (values_equal($current, $migrate_exact->{$k})) {
                            my $resolved = resolve_value($target_specs->{$k}, $current, $comment);
                            $out = defined($resolved) ? "$head$resolved$tail$cr" : $full;
                        }
                    }
                }
                # 3. Hardware-change / preset-version migration (update only keys still matching prior default)
                elsif (exists $migrate_specs->{$slot_key} || exists $migrate_specs->{$name}) {
                    my $k = exists($migrate_specs->{$slot_key}) ? $slot_key : $name;
                    if (exists $target_specs->{$k}) {
                        $touched = 1;
                        my $prior_resolved = resolve_value($migrate_specs->{$k}, $current, $comment);
                        if (defined $prior_resolved && values_equal($current, $prior_resolved)) {
                            my $resolved = resolve_value($target_specs->{$k}, $current, $comment);
                            $out = defined($resolved) ? "$head$resolved$tail$cr" : $full;
                        }
                    }
                }
                # 4. Always-on <=16 GB VideoMemoryScale safety ceiling (also runs when
                #    Branches #2/#3 declined to rewrite a user-edited above-cap value).
                if (!defined $out && $kind eq "graphics" && $name eq "VideoMemoryScale" && defined $low_mem_vram_cap_val) {
                    my ($cur_u) = strip_quotes($current);
                    if (is_num($cur_u) && ($cur_u + 0) > $low_mem_vram_cap_val + 1e-6) {
                        my $resolved = resolve_value([$low_mem_vram_cap], $current, $comment);
                        if (defined $resolved) {
                            $touched = 1;
                            $out = "$head$resolved$tail$cr";
                        }
                    }
                }
                $out = $full unless defined $out;
            }

            $out;
        }ge;

        if ($updated ne $original) {
            atomic_write($path, $updated);
        }
    }

    return $touched;
}

my %graphics_force = (%initial_map, %always_map);
my $gfx_touched = update_files(
    "graphics",
    \%graphics_force,
    \%old_exact,
    \%old_specs,
    \%new_specs,
);
if ($gfx_touched && $apply_preset && !-l $preset_stamp) {
    atomic_write($preset_stamp, "$hw_sig\n");
    for my $old_stamp ($legacy_v3, $legacy_v2, $legacy_stamp) {
        if (!-l $old_stamp && -f $old_stamp) {
            unlink($old_stamp);
        }
    }
}

if (defined $mfx_set_token && $mfx_set_token ne "" && !-l $mfx_fallback_path) {
    atomic_write($mfx_fallback_path, "$mfx_set_token\n");
} elsif ($ca_mfx eq "1" && ($mfx_clear || $mfx_fallback_val ne "")) {
    if (!-l $mfx_fallback_path && -f $mfx_fallback_path) {
        unlink($mfx_fallback_path);
    }
}

# Always enforce mandatory audio stability keys (WindowsSonicEnable, AudioWantedChannelsNumber)
# on */g.1.0.l.txt* and */g.cod24.1.0.l.txt* on EVERY launch (even when BO6_PERF_TUNE=0 or
# profile_stamp exists), while applying AudioMixPreset/ImmerseSpatialAudio/HTTPStream* once
# and preserving user edits thereafter.
if ($perf_tune ne "0" && !lexists($profile_stamp)) {
    my $snap_audio = (ref($snap_data) eq "HASH") ? $snap_data->{audio} : undef;
    my %old_audio;
    if (ref($snap_audio) eq "HASH") {
        for my $k (keys %$snap_audio) {
            $old_audio{$k} = $snap_audio->{$k} if exists $profile_preset_map{$k};
        }
    }
    my %missing_audio;
    for my $k (keys %profile_preset_map) {
        $missing_audio{$k} = $profile_preset_map{$k} unless exists $old_audio{$k};
    }
    my %audio_force = (%missing_audio, %audio_always_map);
    my $audio_touched = update_files(
        "audio",
        \%audio_force,
        \%old_audio,
        {},
        \%profile_preset_map,
    );
    if ($audio_touched) {
        atomic_write($profile_stamp, "$profile_sig\n");
    }
} else {
    update_files("audio", \%audio_always_map);
}

if (!-l $initial_snap && -f $initial_snap && -e $preset_stamp && lexists($profile_stamp)) {
    unlink($initial_snap);
}
PERL
}
