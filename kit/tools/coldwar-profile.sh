# Siliconium: Call of Duty: Black Ops Cold War (T9) hardware-adaptive profile,
# 1x direct-to-display planner, and atomic config.ini tuner.
# Strictly isolated to Cold War's private Wine prefix. Never modifies game files
# on disk and never follows symlinks out of the prefix.

coldwar_plan_display() {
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
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4 Pro, M5 Pro -> up to 1440p 1x
  # Tier 3 (420..639): M2 Max 38c, M1 Ultra 48c, M3 Max, M4/M5 Max 32c -> up to 1440p 1x, High/Ultra
  # Tier 4 (>=640): M1 Ultra 64c, M4/M5/M6+ Max 40c+ & M2/M3+ Ultra -> up to native 4K 1x, Ultra
  if [ "$gpu_score" -ge 640 ]; then gpu_tier=4
  elif [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <(env -u DYLD_INSERT_LIBRARIES "$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  eff_display_mode="${STEAM_COLDWAR_DISPLAY_MODE:-${DISPLAY_MODE:-1}}"
  target_res="none"
  cfg_w="$cur_w"
  cfg_h="$cur_h"
  cfg_hz="$cur_hz"

  # Accept positive dimensions within Cold War's config.ini limits (1..16384).
  # Invalid overrides fall back to Automatic without clobbering saved prefs.
  res_pattern='^[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*([[:blank:]xX]|×)[[:blank:]]*([1-9][0-9]{0,4})[[:blank:]]*$'
  if [[ "${COLDWAR_RES:-}" =~ $res_pattern ]] && [ "${BASH_REMATCH[1]}" -le 16384 ] && [ "${BASH_REMATCH[3]}" -le 16384 ]; then
    cfg_w="${BASH_REMATCH[1]}"; cfg_h="${BASH_REMATCH[3]}"
    target_res="$cfg_w $cfg_h"
  elif [ "${COLDWAR_RES:-}" = "none" ] || [ "$eff_display_mode" = 0 ]; then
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
        if [ -d "${home:-}/logs" ]; then
          printf 'Cold War: %sx%s at 1x unavailable. Keeping %sx%s desktop.\n' \
            "$cfg_w" "$cfg_h" "$cur_w" "$cur_h" >> "$home/logs/displaymode.log" || true
        fi
        target_res="none"
        cfg_w="$cur_w"; cfg_h="$cur_h"; cfg_hz="$cur_hz"
      else
        case "${plan_w:-}" in [1-9]*) cfg_w="$plan_w" ;; esac
        case "${plan_h:-}" in [1-9]*) cfg_h="$plan_h" ;; esac
        case "${plan_hz:-}" in [1-9]*) cfg_hz="$plan_hz" ;; esac
        target_res="$cfg_w $cfg_h"
      fi
    else
      target_res="none"
      cfg_w="$cur_w"; cfg_h="$cur_h"; cfg_hz="$cur_hz"
    fi
  elif [ ! -x "$dm_bin" ]; then
    target_res="none"
  fi

  # Worker threads (Cold War range: 2..8). Leave P-core headroom for Metal
  # encoding, CrossArchitecture JIT, background PSO compiles, and CoreAudio.
  if [ "$pcores" -ge 12 ]; then workers=8; pso_excl=2
  elif [ "$pcores" -ge 10 ]; then workers=7; pso_excl=2
  elif [ "$pcores" -ge 8 ]; then workers=6; pso_excl=1
  elif [ "$pcores" -ge 5 ]; then workers=4; pso_excl=1
  elif [ "$pcores" -ge 4 ]; then workers=3; pso_excl=1
  else workers=2; pso_excl=1; fi
  case "${COLDWAR_WORKERS:-}" in
    [2-8])
      workers="$COLDWAR_WORKERS"
      if [ "$workers" -ge 7 ]; then pso_excl=2; else pso_excl=1; fi
      ;;
  esac

  # 1. Unified-memory-bound budgets (decoupled from GPU tier so strong GPUs on
  #    18 GB / 36 GB Macs are never under-tiered while 8-16 GB Macs stay safe
  #    from swap cliffs and OOM).
  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.55"; tex_qual="3"; high_res_ui="0"
  elif [ "$mem_gb" -le 16 ]; then
    vram_scale="0.60"; tex_qual="2"; high_res_ui="1"
  elif [ "$mem_gb" -le 20 ]; then
    vram_scale="0.65"; tex_qual="1"; high_res_ui="1"
  elif [ "$mem_gb" -le 31 ]; then
    vram_scale="0.70"; tex_qual="1"; high_res_ui="1"
  elif [ "$mem_gb" -le 47 ]; then
    if [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.75"; tex_qual="0"; high_res_ui="1"
    else
      vram_scale="0.70"; tex_qual="1"; high_res_ui="1"
    fi
  elif [ "$mem_gb" -le 63 ]; then
    vram_scale="0.80"; tex_qual="0"; high_res_ui="1"
  else
    vram_scale="0.85"; tex_qual="0"; high_res_ui="1"
  fi

  # 2. GPU-compute-bound quality preset (scales smoothly across M1-M6+ Base,
  #    Pro, Max, and Ultra while keeping M1 Pro 16 GB >= current 1080p floor).
  if [ "$gpu_tier" -ge 4 ]; then
    shadow_preset="0"; shadow_filt="1"; mesh_qual="4"; tex_filter="2"
    terrain_filter="4"; terrain_tiles="16"
    ssao="GTAO High Quality"; ssr="1"; vol_qual="1"; fx_shadows="1"
    dlss_mode="Quality"; aa_fallback="Filmic SMAA T2x"
  elif [ "$gpu_tier" -eq 3 ]; then
    shadow_preset="0"; shadow_filt="1"; mesh_qual="4"; tex_filter="2"
    terrain_filter="4"; terrain_tiles="16"
    ssao="GTAO Medium Quality"; ssr="1"; vol_qual="1"; fx_shadows="0"
    dlss_mode="Quality"; aa_fallback="Filmic SMAA T2x"
  elif [ "$gpu_tier" -eq 2 ]; then
    shadow_preset="1"; shadow_filt="1"; mesh_qual="3"; tex_filter="2"
    terrain_filter="3"; terrain_tiles="12"
    ssao="GTAO Low Quality"; ssr="0"; vol_qual="0"; fx_shadows="0"
    dlss_mode="Quality"; aa_fallback="SMAA T2x"
  elif [ "$gpu_score" -ge 190 ]; then
    shadow_preset="1"; shadow_filt="1"; mesh_qual="3"; tex_filter="2"
    terrain_filter="3"; terrain_tiles="10"
    ssao="GTAO Low Quality"; ssr="0"; vol_qual="0"; fx_shadows="0"
    dlss_mode="Quality"; aa_fallback="SMAA 1x"
  elif [ "$gpu_score" -ge 140 ]; then
    shadow_preset="2"; shadow_filt="0"; mesh_qual="2"; tex_filter="2"
    terrain_filter="2"; terrain_tiles="8"
    ssao="Disabled"; ssr="0"; vol_qual="0"; fx_shadows="0"
    dlss_mode="Quality"; aa_fallback="SMAA 1x"
  else
    shadow_preset="2"; shadow_filt="0"; mesh_qual="2"; tex_filter="1"
    terrain_filter="2"; terrain_tiles="8"
    ssao="Disabled"; ssr="0"; vol_qual="0"; fx_shadows="0"
    dlss_mode="Balanced"; aa_fallback="SMAA 1x"
  fi

  # 3. Low-RAM safety caps (protect 8-12 GB Macs from OOM/thrashing and keep
  #    <= 16 GB Macs clear of extra SSR/high-res volumetric/FX shadow targets).
  if [ "$mem_gb" -le 12 ]; then
    shadow_preset="3"; shadow_filt="0"; mesh_qual="1"; tex_filter="1"
    terrain_filter="1"; terrain_tiles="8"
    ssao="Disabled"; ssr="0"; vol_qual="0"; fx_shadows="0"
    dlss_mode="Balanced"; aa_fallback="SMAA 1x"
  elif [ "$mem_gb" -le 16 ]; then
    ssr="0"; vol_qual="0"; fx_shadows="0"
  fi

  if [[ "${COLDWAR_VRAM_SCALE:-}" =~ ^0\.[5-9][0-9]?$|^1(\.00?)?$ ]]; then
    vram_scale="$COLDWAR_VRAM_SCALE"
  fi
}

coldwar_tune_prefix() {   # <prefix>
  local pfx=$1
  local perf_tune="${COLDWAR_PERF_TUNE:-1}"
  local borderless="${COLDWAR_BORDERLESS:-1}"
  local fs_mode="${COLDWAR_FULLSCREEN_MODE:-2}"
  case "$fs_mode" in 1|2) ;; *) fs_mode="2" ;; esac
  local metalfx="${D3DM_ENABLE_METALFX:-1}"
  local drawables="${WINE_METAL_MAX_DRAWABLES:-2}"
  local eff_pso_excl="${pso_excl:-1}"
  if [ -z "${pso_excl:-}" ] && [ "${workers:-6}" -ge 7 ]; then eff_pso_excl=2; fi
  local eff_gpu_score="${gpu_score:-160}"
  local eff_shadow_filt="${shadow_filt:-0}"
  local eff_terrain_filter="${terrain_filter:-2}"
  local eff_terrain_tiles="${terrain_tiles:-8}"
  local eff_fx_shadows="${fx_shadows:-0}"
  local eff_high_res_ui="${high_res_ui:-1}"
  local eff_aa_fallback="${aa_fallback:-SMAA 1x}"
  # Omit monitor resolution from hw_sig so plugging/unplugging a display never
  # resets the player's customized in-game graphics choices.
  local hw_sig="cw-v3:M${chip_gen:-1}:${mem_gb:-16}g:${gpu_cores:-16}g:s${eff_gpu_score}:t${gpu_tier:-1}:${pcores:-8}p:w${workers:-6}:v${vram_scale:-0.60}:${tex_qual:-2}:${shadow_preset:-2}:${mesh_qual:-2}:${dlss_mode:-Quality}"

  /usr/bin/python3 -I - \
    "$pfx" "$hw_sig" "$perf_tune" "$borderless" "$fs_mode" "${mem_gb:-16}" \
    "${vram_scale:-0.60}" "${workers:-6}" "$eff_pso_excl" "$drawables" "$metalfx" \
    "${cfg_w:-1920}" "${cfg_h:-1080}" "${cfg_hz:-60}" \
    "${tex_qual:-2}" "${shadow_preset:-2}" "$eff_shadow_filt" "${mesh_qual:-2}" \
    "${tex_filter:-2}" "$eff_terrain_filter" "$eff_terrain_tiles" \
    "${ssao:-Disabled}" "${ssr:-0}" "${vol_qual:-0}" "$eff_fx_shadows" \
    "$eff_high_res_ui" "${dlss_mode:-Quality}" "$eff_aa_fallback" \
    "${COLDWAR_VRAM_SCALE:-}" <<'PY'
import os
import re
import stat
import sys

(prefix, hw_sig, perf_tune, borderless, fs_mode, mem_gb,
 vram_scale, workers, pso_excl, drawables, metalfx,
 cfg_w, cfg_h, hz,
 tex_qual, shadow_preset, shadow_filt, mesh_qual,
 tex_filter, terrain_filter, terrain_tiles,
 ssao, ssr, vol_qual, fx_shadows,
 high_res_ui, dlss_mode, aa_fallback,
 explicit_vram) = sys.argv[1:]

res = f"{cfg_w}x{cfg_h}"
tune = perf_tune != "0"
use_fullscreen = borderless != "0"
low_memory = tune and int(mem_gb) <= 20 and not explicit_vram
mfx_on = metalfx != "0"
stamp_name = ".sil-coldwar-hw-sig"

# Always-enforced D3DMetal stability and fullscreen geometry guards.
guards = {
    "rtx_ao": "Off",
    "rtx_sun_shadow": "Off",
    "rtx_local_shadow": "Off",
    "fft_water_tessellation": "0",
    "hdr_display_mode": "-1",
}
if use_fullscreen:
    guards["fullscreen_mode"] = fs_mode
    guards["fullscreen_preferred_mode"] = fs_mode
    guards["fullscreen_resolution"] = res
    guards["refresh_rate"] = hz
    guards["window_x"] = "0"
    guards["window_y"] = "0"
    guards["window_width"] = cfg_w
    guards["window_height"] = cfg_h
    guards["window_maximized"] = "0"

# Hardware-matched defaults (also eligible for non-destructive migration when
# upgrading from cw-v1 or moving the prefix to a different Apple Silicon Mac).
hw_defaults = {
    "texture_quality": tex_qual,
    "high_resolution_ui_textures": high_res_ui,
    "shadow_preset": shadow_preset,
    "shadow_filtering": shadow_filt,
    "mesh_quality": mesh_qual,
    "texture_filter": tex_filter,
    "terrain_filter_quality": terrain_filter,
    "terrain_tile_update_qty": terrain_tiles,
    "ssao_technique": ssao,
    "ssr": ssr,
    "volumetric_light_quality": vol_qual,
    "fx_shadows": fx_shadows,
    "dlss_perf_mode": dlss_mode,
    "aa_technique": "NVIDIA DLSS" if mfx_on else aa_fallback,
    "aa_technique_preferred": aa_fallback,
    "worker_threads": workers,
    "pso_excluded_workers": pso_excl,
    "video_memory": vram_scale,
}

# One-time baseline defaults (never clobbered after first tune).
defaults = {
    "max_fps": "0",
    "max_fps_menu": "60",
    "maxfps_inactive": "15",
    "smooth_framerate": "0",
    "automatic_process_priority": "0",
    "vsync": "0",
    "vsync_menu": "0",
    "fullscreen_resolution": res,
    "refresh_rate": hz,
    "resolution_percent": "100",
    "use_extra_mips": "0",
    "oit": "0",
    "subsurface_scattering": "0",
    "nextgen_volumetrics": "0",
    "nextgen_shadow_updates": "0",
    "fx_nextgen": "0",
    "nv_reflex_enabled": "1",
    "nv_reflex_boost_mode": "0",
    "backbuffer_count": drawables if drawables in ("2", "3") else "2",
    "enable_voice": "0",
    **hw_defaults,
}

def compute_v1_hw_defaults(old_mem, old_tier, old_w, old_vram, old_tex, old_sh, old_dlss):
    if old_mem <= 12:
        o_mesh, o_filt, o_ssao, o_ssr, o_vol = "1", "0", "Disabled", "0", "0"
    elif old_mem <= 20:
        o_mesh, o_filt, o_ssao, o_ssr, o_vol = "2", "1", "Disabled", "0", "0"
    elif old_mem <= 36:
        if old_tier >= 2:
            o_mesh, o_filt, o_ssao, o_ssr, o_vol = "3", "2", "GTAO Low Quality", "0", "0"
        else:
            o_mesh, o_filt, o_ssao, o_ssr, o_vol = "2", "1", "Disabled", "0", "0"
    else:
        o_mesh, o_filt, o_ssao, o_ssr, o_vol = "4", "2", "GTAO Medium Quality", "1", "1"
    return {
        "texture_quality": old_tex,
        "high_resolution_ui_textures": "1",
        "shadow_preset": old_sh,
        "shadow_filtering": "0" if int(old_sh) >= 2 else "1",
        "mesh_quality": o_mesh,
        "texture_filter": o_filt,
        "terrain_filter_quality": "2",
        "terrain_tile_update_qty": "8",
        "ssao_technique": o_ssao,
        "ssr": o_ssr,
        "volumetric_light_quality": o_vol,
        "fx_shadows": "0",
        "dlss_perf_mode": old_dlss,
        "aa_technique": "NVIDIA DLSS",
        "aa_technique_preferred": "FXAA",
        "worker_threads": str(old_w),
        "pso_excluded_workers": "2" if old_w >= 7 else "1",
        "video_memory": old_vram,
    }

def compute_v2_hw_defaults(o_gen, o_mem, o_gpu, o_pcores, o_w=None, o_vram=None):
    if o_gen >= 6: w = 22
    elif o_gen == 5: w = 19
    elif o_gen == 4: w = 16
    elif o_gen == 3: w = 14
    elif o_gen == 2: w = 12
    else: w = 10
    score = o_gpu * w
    if score >= 640: tier = 4
    elif score >= 420: tier = 3
    elif score >= 240: tier = 2
    else: tier = 1

    if o_pcores >= 12: ow, opso = "8", "2"
    elif o_pcores >= 10: ow, opso = "7", "2"
    elif o_pcores >= 8: ow, opso = "6", "1"
    elif o_pcores >= 5: ow, opso = "4", "1"
    elif o_pcores >= 4: ow, opso = "3", "1"
    else: ow, opso = "2", "1"
    if o_w is not None:
        ow = str(o_w)
        opso = "2" if int(o_w) >= 7 else "1"

    if o_mem <= 12: ovram, otex, oui = "0.55", "3", "0"
    elif o_mem <= 16: ovram, otex, oui = "0.60", "2", "1"
    elif o_mem <= 20: ovram, otex, oui = "0.65", "1", "1"
    elif o_mem <= 31: ovram, otex, oui = "0.70", "1", "1"
    elif o_mem <= 47:
        ovram, otex, oui = ("0.75", "0", "1") if tier >= 2 else ("0.70", "1", "1")
    elif o_mem <= 63: ovram, otex, oui = "0.80", "0", "1"
    else: ovram, otex, oui = "0.85", "0", "1"
    if o_vram is not None:
        ovram = o_vram

    if tier >= 4:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "0", "1", "4", "2", "4", "16"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "GTAO High Quality", "1", "1", "1", "Quality", "Filmic SMAA T2x"
    elif tier == 3:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "0", "1", "4", "2", "4", "16"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "GTAO Medium Quality", "1", "1", "0", "Quality", "Filmic SMAA T2x"
    elif tier == 2:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "1", "1", "3", "2", "3", "12"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "GTAO Low Quality", "0", "0", "0", "Quality", "SMAA T2x"
    elif score >= 190:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "1", "1", "3", "2", "3", "10"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "GTAO Low Quality", "0", "0", "0", "Quality", "SMAA 1x"
    elif score >= 140:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "2", "0", "2", "2", "2", "8"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "Disabled", "0", "0", "0", "Quality", "SMAA 1x"
    else:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "2", "0", "2", "1", "2", "8"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "Disabled", "0", "0", "0", "Balanced", "SMAA 1x"

    if o_mem <= 12:
        osh, oshf, omesh, ofilt, otfilt, ottiles = "3", "0", "1", "1", "1", "8"
        ossao, ossr, ovol, ofxs, odlss, oaafb = "Disabled", "0", "0", "0", "Balanced", "SMAA 1x"
    elif o_mem <= 16:
        ossr, ovol, ofxs = "0", "0", "0"

    return {
        "texture_quality": otex,
        "high_resolution_ui_textures": oui,
        "shadow_preset": osh,
        "shadow_filtering": oshf,
        "mesh_quality": omesh,
        "texture_filter": ofilt,
        "terrain_filter_quality": otfilt,
        "terrain_tile_update_qty": ottiles,
        "ssao_technique": ossao,
        "ssr": ossr,
        "volumetric_light_quality": ovol,
        "fx_shadows": ofxs,
        "dlss_perf_mode": odlss,
        "aa_technique": "NVIDIA DLSS" if mfx_on else oaafb,
        "aa_technique_preferred": oaafb,
        "worker_threads": ow,
        "pso_excluded_workers": opso,
        "video_memory": ovram,
    }

v1_sig_re = re.compile(r'^cw-v1:M(\d+):(\d+)g:(\d+)g:t(\d+):(\d+)p:w(\d+):v([0-9.]+):(\d+):(\d+):(.+)$')
v2_sig_re = re.compile(r'^cw-v[23]:M(\d+):(\d+)g:(\d+)g:s\d+:t\d+:(\d+)p:w(\d+):v([0-9.]+):')
thermal_cap_upgrades = {
    "max_fps_menu": ("0", "60"),
    "maxfps_inactive": ("60", "15"),
}

def val_matches(key, cur, expected):
    if cur == expected:
        return True
    if key == "video_memory":
        try:
            return abs(float(cur) - float(expected)) < 1e-6
        except ValueError:
            return False
    return False

line_re = re.compile(r'^(\s*)([A-Za-z0-9_]+)(\s*=\s*)"([^"]*)"(.*)$')

def open_dir_nofollow(parent_fd, name, create=False):
    if create:
        try:
            os.mkdir(name, 0o700, dir_fd=parent_fd)
        except FileExistsError:
            pass
    return os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)

def regular_or_missing(folder_fd, name):
    try:
        return stat.S_ISREG(os.stat(name, dir_fd=folder_fd, follow_symlinks=False).st_mode)
    except FileNotFoundError:
        return True

def read_text(folder_fd, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder_fd)
    except FileNotFoundError:
        return ""
    with os.fdopen(fd, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()

def save_atomic(folder_fd, name, old, new):
    if old == new:
        return
    tmp = f".sil-cw-{os.getpid()}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder_fd)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new.encode("utf-8", "surrogateescape"))
        os.replace(tmp, name, src_dir_fd=folder_fd, dst_dir_fd=folder_fd)
    except Exception:
        try:
            os.unlink(tmp, dir_fd=folder_fd)
        except OSError:
            pass
        raise

def tune_player_dir(player_fd):
    mfx_fallback_name = ".sil-coldwar-mfx-fallback"
    if (not regular_or_missing(player_fd, "config.ini") or
            not regular_or_missing(player_fd, stamp_name) or
            not regular_or_missing(player_fd, mfx_fallback_name)):
        return
    old = read_text(player_fd, "config.ini")
    if not old.strip():
        # Let Cold War generate its initial full config.ini on a brand-new prefix
        # (and avoid touching fixture prefixes that never run the real game).
        return
    prev_sig = read_text(player_fd, stamp_name).strip()
    fb_text = read_text(player_fd, mfx_fallback_name).strip()
    was_mfx_fallback = bool(fb_text)
    is_full_cfg = "config_version" in old

    mode = "keep"
    prior_hw = {}
    migrating_v1 = False
    if tune and not prev_sig:
        mode = "fresh"
    elif tune and prev_sig != hw_sig:
        m1 = v1_sig_re.match(prev_sig)
        m2 = v2_sig_re.match(prev_sig)
        if m1:
            mode = "migrate"
            migrating_v1 = True
            _, o_mem, _, o_tier, _, o_w, o_vram, o_tex, o_sh, o_dlss = m1.groups()
            prior_hw = compute_v1_hw_defaults(
                int(o_mem), int(o_tier), int(o_w), o_vram, o_tex, o_sh, o_dlss
            )
        elif m2:
            mode = "migrate"
            o_gen, o_mem, o_gpu, o_pcores, o_w, o_vram = m2.groups()
            prior_hw = compute_v2_hw_defaults(
                int(o_gen), int(o_mem), int(o_gpu), int(o_pcores), int(o_w), o_vram
            )
        else:
            # Unknown/future stamp format: keep player settings intact and apply guards only.
            mode = "unknown"

    fresh = mode == "fresh"
    migrating = mode == "migrate"
    migrating_thermal_caps = migrating and prev_sig.startswith(("cw-v1:", "cw-v2:"))
    accepted_fallbacks = {aa_fallback, "SMAA 1x"}
    if fb_text and fb_text != "1":
        accepted_fallbacks.add(fb_text)

    lines = old.splitlines()
    seen = set()
    values = {**defaults, **guards} if fresh else dict(guards)
    set_mfx_fallback = False
    clear_mfx_fallback = False
    for i, line in enumerate(lines):
        m = line_re.match(line)
        if not m:
            continue
        indent, key, eq, cur_val, tail = m.groups()
        seen.add(key)
        if key == "aa_technique" and not mfx_on and cur_val == "NVIDIA DLSS":
            lines[i] = f'{indent}{key}{eq}"{aa_fallback}"{tail}'
            set_mfx_fallback = True
        elif key == "aa_technique" and mfx_on and (
                fresh
                or (was_mfx_fallback and cur_val in accepted_fallbacks)
                or (migrating_v1 and cur_val == "SMAA 1x")
                or (migrating and key in prior_hw and val_matches(key, cur_val, prior_hw[key]))):
            lines[i] = f'{indent}{key}{eq}"NVIDIA DLSS"{tail}'
            if was_mfx_fallback:
                clear_mfx_fallback = True
        elif key == "resolution_percent" and fresh and mfx_on:
            lines[i] = f'{indent}{key}{eq}"100"{tail}'
        elif key in values:
            lines[i] = f'{indent}{key}{eq}"{values[key]}"{tail}'
        elif migrating and key in hw_defaults and key in prior_hw and val_matches(key, cur_val, prior_hw[key]):
            lines[i] = f'{indent}{key}{eq}"{hw_defaults[key]}"{tail}'
        elif migrating_thermal_caps and key in thermal_cap_upgrades:
            old_def, new_def = thermal_cap_upgrades[key]
            if cur_val == old_def:
                lines[i] = f'{indent}{key}{eq}"{new_def}"{tail}'
        elif low_memory and key == "video_memory":
            try:
                if float(cur_val) > float(vram_scale):
                    lines[i] = f'{indent}{key}{eq}"{vram_scale}"{tail}'
            except ValueError:
                pass

    if fresh:
        for k, v in values.items():
            if k not in seen:
                lines.append(f'{k} = "{v}"')
    else:
        for k, v in guards.items():
            if k not in seen:
                lines.append(f'{k} = "{v}"')

    nl = "\r\n" if "\r\n" in old else "\n"
    new = nl.join(lines) + nl
    save_atomic(player_fd, "config.ini", old, new)
    if set_mfx_fallback:
        save_atomic(player_fd, mfx_fallback_name, read_text(player_fd, mfx_fallback_name), aa_fallback + "\n")
    elif clear_mfx_fallback or (mfx_on and was_mfx_fallback):
        try:
            os.unlink(mfx_fallback_name, dir_fd=player_fd)
        except OSError:
            pass
    if tune and is_full_cfg and mode in ("fresh", "migrate"):
        save_atomic(player_fd, stamp_name, read_text(player_fd, stamp_name), hw_sig + "\n")

try:
    prefix_fd = open_dir_nofollow(None, prefix)
except OSError:
    sys.exit(0)
try:
    drive_fd = open_dir_nofollow(prefix_fd, "drive_c")
except OSError:
    os.close(prefix_fd)
    sys.exit(0)
try:
    users_fd = open_dir_nofollow(drive_fd, "users")
except OSError:
    os.close(drive_fd)
    os.close(prefix_fd)
    sys.exit(0)
try:
    for user in os.listdir(users_fd):
        if user.startswith(".") or user.casefold() in ("public", "default", "all users", "default user"):
            continue
        try:
            st = os.stat(user, dir_fd=users_fd, follow_symlinks=False)
        except OSError:
            continue
        if not stat.S_ISDIR(st.st_mode):
            continue
        fds = []
        try:
            cur = open_dir_nofollow(users_fd, user)
            fds.append(cur)
            for part in ("Documents", "Call Of Duty Black Ops Cold War", "player"):
                cur = open_dir_nofollow(cur, part)
                fds.append(cur)
            tune_player_dir(cur)
        except OSError:
            pass
        finally:
            for fd in reversed(fds):
                os.close(fd)
finally:
    os.close(users_fd)
    os.close(drive_fd)
    os.close(prefix_fd)
PY
}
