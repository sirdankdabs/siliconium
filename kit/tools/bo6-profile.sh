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
  if [ "$gpu_tier" -ge 4 ]; then
    dlss_mode="Maximum Quality"; model_q="High Quality"; shadow_q="High"
    sunshadow_res="1024"; vol_q="QUALITY_HIGH"; ao_q="Medium"
    ssr_q="Normal"; refl_half="false"; tex_filter="aniso 16x"
  elif [ "$gpu_tier" -eq 3 ]; then
    dlss_mode="Maximum Quality"; model_q="High Quality"; shadow_q="Medium"
    sunshadow_res="1024"; vol_q="QUALITY_MEDIUM"; ao_q="Low"
    ssr_q="Low"; refl_half="false"; tex_filter="aniso 16x"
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
  [ ! -e "$pfx/.sil-bo6-preset-v2" ] && [ ! -e "$pfx/.sil-bo6-preset-v1" ] && [ ! -e "$pfx/.sil-bo6-initial-v1.json" ] || return 0
  /usr/bin/python3 -I - "$pfx" "$gpid" <<'PY' 2>/dev/null || true
import json, os, re, stat, sys, tempfile, time
from pathlib import Path

prefix = Path(sys.argv[1]).resolve()
gpid = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 0
snap_path = prefix / ".sil-bo6-initial-v1.json"
if snap_path.exists() or snap_path.is_symlink():
    sys.exit(0)

setting_re = re.compile(
    r"^\ufeff?[ \t]*(\w+)@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*"
    r"((?:(?!//)[^\r\n])*?)(?=[ \t]*(?://[^\r\n]*)?\r?$)",
    re.MULTILINE,
)
gfx_name_re = re.compile(r"^s\.1\.0\.cod24\.txt\d*$")
audio_name_re = re.compile(r"^g\.(?:cod24\.)?1\.0\.l\.txt\d*$")

def safe_dir(base, parts):
    cur = base
    for part in parts:
        cur = cur / part
        if cur.is_symlink() or not cur.is_dir():
            return None
    try:
        resolved = cur.resolve()
    except OSError:
        return None
    if prefix != resolved and prefix not in resolved.parents:
        return None
    return cur

def iter_player_dirs():
    users = safe_dir(prefix, ("drive_c", "users"))
    if users is None:
        return
    try:
        entries = sorted(os.listdir(users))
    except OSError:
        return
    for name in entries:
        if name.startswith(".") or name.casefold() in ("public", "default", "all users", "default user"):
            continue
        udir = safe_dir(users, (name,))
        if udir is None:
            continue
        for rel in (
            ("AppData", "Local", "Activision", "Call of Duty", "players"),
            ("Documents", "Call of Duty", "players"),
        ):
            pdir = safe_dir(udir, rel)
            if pdir is not None:
                yield pdir

def collect_kv():
    gfx, audio = {}, {}
    for pdir in iter_player_dirs():
        try:
            items = sorted(os.listdir(pdir))
        except OSError:
            continue
        for fname in items:
            fpath = pdir / fname
            if fpath.is_symlink():
                continue
            if fpath.is_file() and gfx_name_re.match(fname):
                try:
                    text = fpath.read_bytes().decode("utf-8", "surrogateescape")
                except OSError:
                    continue
                for key, slot, val in setting_re.findall(text):
                    gfx[f"{key}@{slot}"] = val
                    gfx.setdefault(key, val)
            elif fpath.is_dir():
                try:
                    sub_items = sorted(os.listdir(fpath))
                except OSError:
                    continue
                for sname in sub_items:
                    if not audio_name_re.match(sname):
                        continue
                    spath = fpath / sname
                    if spath.is_symlink() or not spath.is_file():
                        continue
                    try:
                        text = spath.read_bytes().decode("utf-8", "surrogateescape")
                    except OSError:
                        continue
                    for key, slot, val in setting_re.findall(text):
                        audio[f"{key}@{slot}"] = val
                        audio.setdefault(key, val)
    return gfx, audio

gfx, audio = {}, {}
for _ in range(12):
    gfx, audio = collect_kv()
    if gfx and (audio or not gpid):
        break
    if gpid:
        try:
            os.kill(gpid, 0)
        except OSError:
            break
    time.sleep(1)

if not gfx and not audio:
    sys.exit(0)

payload = json.dumps({"graphics": gfx, "audio": audio}, sort_keys=True).encode()
fd, tmp = tempfile.mkstemp(dir=prefix)
try:
    with os.fdopen(fd, "wb") as f:
        os.fchmod(fd, 0o600)
        f.write(payload)
    os.replace(tmp, snap_path)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
PY
}

bo6_tune_prefix() {   # <prefix>
  local pfx=$1
  local perf_tune="${BO6_PERF_TUNE:-1}"
  local ca_mtl4="${D3DM_MTL4:-${BO6_D3DM_MTL4:-1}}"
  local ca_mfx="${D3DM_ENABLE_METALFX:-${BO6_METALFX:-1}}"
  local ca_dlss_fg="${BO6_DLSS_FG:-auto}"

  [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0

  /usr/bin/python3 -I - \
    "$pfx" "${cfg_w:-1920}" "${cfg_h:-1080}" \
    "${mem_gb:-16}" "${gpu_cores:-16}" "${pcores:-8}" \
    "${gpu_tier:-1}" "${chip_gen:-1}" "${gpu_score:-160}" \
    "$ca_mtl4" "$ca_mfx" "$ca_dlss_fg" "$perf_tune" \
    "${BO6_WORKERS:-}" "${BO6_VRAM_SCALE:-}" \
    <<'PY'
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path

(pfx, cfg_w_s, cfg_h_s,
 mem_gb_s, gpu_cores_s, pcores_s,
 gpu_tier_s, chip_gen_s, gpu_score_s,
 ca_mtl4, ca_mfx, ca_dlss_fg, perf_tune,
 raw_workers, raw_vram) = sys.argv[1:]

cfg_w, cfg_h = int(cfg_w_s), int(cfg_h_s)
mem_gb, gpu_cores, pcores = int(mem_gb_s), int(gpu_cores_s), int(pcores_s)
gpu_tier, chip_gen, gpu_score = int(gpu_tier_s), int(chip_gen_s), int(gpu_score_s)

explicit_workers = raw_workers if re.fullmatch(r"(?:[2-9]|1[0-2])", raw_workers) else ""
explicit_vram = raw_vram if re.fullmatch(r"(?:0\.[4-9][0-9]*|1(?:\.0+)?)", raw_vram) else ""

prefix = Path(pfx).resolve()
native_dlss_fg_avail = (ca_mtl4 == "1" and ca_mfx == "1")
profile_sig = f"bo6-profile-v1:M{chip_gen}:{mem_gb}g:{gpu_cores}g:t{gpu_tier}:{pcores}p"

preset_stamp = prefix / ".sil-bo6-preset-v2"
legacy_stamp = prefix / ".sil-bo6-preset-v1"
profile_stamp = prefix / ".sil-bo6-profile-preset-v1"
mfx_fallback_path = prefix / ".sil-bo6-mfx-fallback"
initial_snap = prefix / ".sil-bo6-initial-v1.json"

BOOL_FALSE = ("false", "0", "Off", "Disabled", "None")
BOOL_TRUE = ("true", "1", "On", "Enabled")
DLSS_AA_SPEC = ("DLSS", "NVIDIA DLSS")
SMAA_AA_SPEC = ("Filmic SMAA T2x", "SMAA T2x", "SMAA", "SMAA 1x", "Off")

has_any_stamp = preset_stamp.exists() or legacy_stamp.exists()
prev_stamp = preset_stamp if preset_stamp.exists() else legacy_stamp
cur_sig = ""
if prev_stamp.is_file() and not prev_stamp.is_symlink():
    try:
        cur_sig = prev_stamp.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        cur_sig = ""

mfx_fallback_val = ""
if mfx_fallback_path.is_file() and not mfx_fallback_path.is_symlink():
    try:
        mfx_fallback_val = mfx_fallback_path.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        mfx_fallback_val = ""

def compute_hw_specs(m_gb, g_tier, g_score, p_cores, ov_workers="", ov_vram=""):
    # RAM-bound budgets (decoupled from GPU compute tier; keeps <=16 GB UMA clear of swap thrashing)
    if m_gb <= 12:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.450000", ("Small", "Medium", "Extra Small"), "2",
            ("Low", "Minimal", "Very Low", "Normal"), "1024",
        )
    elif m_gb <= 16:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.480000", ("Medium", "Small", "Large"), "1",
            ("High", "Optimal", "Normal", "Medium"), "2048",
        )
    elif m_gb <= 20:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.550000", ("Medium", "Large", "Small"), "1",
            ("High", "Optimal", "Normal", "Medium"), "2048",
        )
    elif m_gb <= 24:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.600000", ("Large", "Medium"), "0",
            ("High", "Optimal", "Normal", "Medium"), "2048",
        )
    elif m_gb <= 36:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.680000", ("Large", "Extra Large", "Medium"), "0",
            ("High", "Optimal", "Normal", "Medium"), "4096",
        )
    elif m_gb <= 48:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.750000", ("Large", "Extra Large"), "0",
            ("High", "Optimal", "Normal", "Medium"), "4096",
        )
    else:
        vram, vt_mode, tex_q, wstream, http_mb = (
            "0.800000", ("Large", "Extra Large"), "0",
            ("High", "Optimal", "Normal", "Medium"), "4096",
        )
    if ov_vram:
        vram = ov_vram

    # P-core headroom
    if p_cores >= 12:
        wk = "8"
    elif p_cores >= 10:
        wk = "7"
    elif p_cores >= 8:
        wk = "6"
    elif p_cores >= 5:
        wk = "4"
    elif p_cores >= 4:
        wk = "3"
    else:
        wk = "2"
    if ov_workers:
        wk = ov_workers

    # GPU-compute-bound quality presets
    if g_tier >= 4:
        dlss_pm = ("Maximum Quality", "Quality", "Balanced")
        model_q = ("High Quality", "High", "Normal", "Medium Quality")
        shadow_q = ("High", "Normal", "Medium")
        sunshadow = ("1024", "High", "Medium", "Normal")
        vol_q = ("QUALITY_HIGH", "High", "QUALITY_MEDIUM", "Medium")
        ao_q = ("Medium", "Both", "Low", "High", "Off")
        ssr_q = ("Normal", "Medium", "High", "Low")
        refl_half = "false"
        tfilt = ("aniso 16x", "aniso 8x", "aniso 4x", "linear")
    elif g_tier == 3:
        dlss_pm = ("Maximum Quality", "Quality", "Balanced")
        model_q = ("High Quality", "High", "Normal", "Medium Quality")
        shadow_q = ("Medium", "Normal", "Low")
        sunshadow = ("1024", "High", "Medium", "Normal")
        vol_q = ("QUALITY_MEDIUM", "Medium", "Normal", "QUALITY_LOW", "Low")
        ao_q = ("Low", "Static Objects", "Medium", "Off")
        ssr_q = ("Low", "Normal", "Off")
        refl_half = "false"
        tfilt = ("aniso 16x", "aniso 8x", "aniso 4x", "linear")
    elif g_tier == 2:
        dlss_pm = ("Maximum Quality", "Quality", "Balanced", "Maximum Performance", "Performance")
        model_q = ("High Quality", "High", "Medium Quality", "Normal")
        shadow_q = ("Medium", "Normal", "Low")
        sunshadow = ("1024", "Medium", "Normal", "Low")
        vol_q = ("QUALITY_LOW", "Low", "Very Low", "VeryLow")
        ao_q = ("Off", "Disabled", "None", "Low")
        ssr_q = ("Off", "Disabled", "None")
        refl_half = "false"
        tfilt = ("aniso 16x", "aniso 8x", "aniso 4x", "linear")
    elif g_score >= 140:
        dlss_pm = ("Balanced", "Maximum Quality", "Quality", "Maximum Performance", "Performance")
        model_q = ("High Quality", "High", "Medium Quality", "Normal")
        shadow_q = ("Low", "Normal", "Medium", "Very_Low", "Very Low", "VeryLow")
        sunshadow = ("512", "Low", "Very Low", "VeryLow")
        vol_q = ("QUALITY_LOW", "Low", "Very Low", "VeryLow")
        ao_q = ("Off", "Disabled", "None", "Low")
        ssr_q = ("Off", "Disabled", "None")
        refl_half = "true"
        tfilt = ("aniso 16x", "aniso 8x", "aniso 4x", "linear")
    else:
        dlss_pm = ("Maximum Performance", "Performance", "Balanced", "Ultra Performance")
        model_q = ("High Quality", "High", "Medium Quality", "Normal")
        shadow_q = ("Very_Low", "Very Low", "VeryLow", "Low", "Normal")
        sunshadow = ("512", "Low", "Very Low", "VeryLow")
        vol_q = ("QUALITY_LOW", "Low", "Very Low", "VeryLow")
        ao_q = ("Off", "Disabled", "None", "Low")
        ssr_q = ("Off", "Disabled", "None")
        refl_half = "true"
        tfilt = ("aniso 16x", "aniso 8x", "aniso 4x", "linear")

    # Low-RAM safety caps
    if m_gb <= 12:
        dlss_pm = ("Maximum Performance", "Performance", "Ultra Performance", "Balanced")
        model_q = ("Medium Quality", "Medium", "Normal", "Low Quality", "Low")
        shadow_q = ("Very_Low", "Very Low", "VeryLow", "Low")
        sunshadow = ("512", "Low", "Very Low", "VeryLow")
        vol_q = ("QUALITY_LOW", "Low", "Very Low", "VeryLow")
        ao_q = ("Off", "Disabled", "None", "Low")
        ssr_q = ("Off", "Disabled", "None")
        refl_half = "true"
        tfilt = ("aniso 8x", "aniso 4x", "aniso 16x", "linear")
    elif m_gb <= 16:
        ssr_q = ("Off", "Disabled", "None")
        vol_q = ("QUALITY_LOW", "Low", "Very Low", "VeryLow")
        ao_q = ("Off", "Disabled", "None", "Low")
        refl_half = "true"

    dlss_fg_on = native_dlss_fg_avail and (ca_dlss_fg == "1" or (ca_dlss_fg == "auto" and g_tier >= 2))
    persist_dmg = BOOL_FALSE if g_tier < 2 else BOOL_TRUE
    corpse_lim = ("8",) if g_tier < 2 else ("28",)

    return {
        "VideoMemoryScale": (vram,),
        "VirtualTexturingMemoryMode": vt_mode,
        "TextureQuality": (tex_q,),
        "WorldStreamingQuality": wstream,
        "HTTPStreamUsageLimit": BOOL_TRUE,
        "HTTPStreamLimitMBytes": (http_mb,),
        "GPUUploadHeaps": BOOL_FALSE,
        "RendererWorkerCount": (wk,),
        "DLSSPerfMode": dlss_pm,
        "DLSSFrameGeneration": BOOL_TRUE if dlss_fg_on else BOOL_FALSE,
        "ModelQuality": model_q,
        "ShadowQuality": shadow_q,
        "StaticSunshadowClipmapResolution": sunshadow,
        "VolumetricQuality": vol_q,
        "AmbientLightingQuality": ao_q,
        "SSRQuality": ssr_q,
        "ReflectionProbeHalfResolution": BOOL_TRUE if refl_half == "true" else BOOL_FALSE,
        "TextureFilter": tfilt,
        "PersistentDamageLayer": persist_dmg,
        "CorpseLimit": corpse_lim,
    }

def compute_v1_hw_specs(m_gb, g_tier, g_score, p_cores, ov_workers="", ov_vram=""):
    """Reconstruct prior bo6-v1 hardware + unmanaged game defaults for non-destructive v1 -> v2 migration."""
    specs = compute_hw_specs(m_gb, g_tier, g_score, p_cores, ov_workers, ov_vram)
    if m_gb <= 12:
        v1_vram, v1_tex = "0.500000", "2"
    elif m_gb <= 16:
        v1_vram, v1_tex = "0.550000", "1"
    elif m_gb <= 24:
        v1_vram, v1_tex = "0.600000", "1"
    elif m_gb <= 36:
        v1_vram = "0.680000"
        v1_tex = "0" if (m_gb >= 32 and g_tier >= 2) else "1"
    elif m_gb <= 48:
        v1_vram, v1_tex = "0.750000", "0"
    else:
        v1_vram, v1_tex = "0.800000", "0"
    if ov_vram:
        v1_vram = ov_vram
    specs["VideoMemoryScale"] = (v1_vram,)
    specs["TextureQuality"] = (v1_tex,)
    # Keys unmanaged in bo6-v1 held BO6's stock defaults unless edited by the player.
    specs["VirtualTexturingMemoryMode"] = ("Large",)
    specs["PersistentDamageLayer"] = BOOL_TRUE
    specs["CorpseLimit"] = ("28",)
    specs["MaxFpsInGame"] = ("250",)
    specs["WindowWidth"] = ("640",)
    specs["WindowHeight"] = ("400",)
    specs["WindowMaximized"] = BOOL_TRUE
    specs["ReflectionProbeRelighting"] = ("1",)
    specs["EnableVelocityBasedBlur"] = BOOL_TRUE
    return specs

cur_hw = compute_hw_specs(mem_gb, gpu_tier, gpu_score, pcores, explicit_workers, explicit_vram)
# Omit monitor dimensions from hw_sig so plugging/unplugging an external
# display never resets customized in-game graphics preferences.
hw_sig = (
    f"bo6-v2:M{chip_gen}:{mem_gb}g:{gpu_cores}g:s{gpu_score}:"
    f"t{gpu_tier}:{pcores}p:w{cur_hw['RendererWorkerCount'][0]}:v{cur_hw['VideoMemoryScale'][0]}"
)
apply_preset = (perf_tune != "0") and (cur_sig != hw_sig)

aa_pref_spec = DLSS_AA_SPEC if ca_mfx == "1" else SMAA_AA_SPEC
reflection_stages = os.environ.get("BO6_REFLECTION_STAGES", "")
eff_refl_stages = reflection_stages if reflection_stages in ("1", "2", "3", "4") else "2"

# Verified sp24-cod.exe baseline defaults (applied once on first tune; user edits preserved thereafter).
preset_base = {
    "Resolution": (f"{cfg_w}x{cfg_h}",),
    "WindowWidth": (str(cfg_w),),
    "WindowHeight": (str(cfg_h),),
    "WindowMaximized": BOOL_FALSE,
    "ResolutionMultiplier": ("100",),
    "SustainabilityMenuSceneResolution": ("full", "Full"),
    "DisplayMode": ("Fullscreen borderless window", "Fullscreen borderless", "Borderless", "Fullscreen"),
    "PreferredDisplayMode": ("Fullscreen borderless window", "Fullscreen borderless", "Borderless", "Fullscreen"),
    "CapFps": BOOL_TRUE,
    "MaxFpsInGame": ("120",),
    "MaxFpsInMenu": ("60",),
    "MaxFpsOutOfFocus": ("5",),
    "VSync": ("disabled", "Off", "false", "0"),
    "VSyncInMenu": ("disabled", "Off", "false", "0"),
    "AATechniquePreferred": aa_pref_spec,
    "DLSSMode": DLSS_AA_SPEC,
    "DLSSSharpness": ("0.800000",),
    "NvidiaReflex": ("Enabled", "Enabled + boost"),
    "FSRFrameInterpolation": BOOL_FALSE,
    "ReflectionProbeRelighting": (eff_refl_stages,),
    "EnableVelocityBasedBlur": BOOL_FALSE,
    "ScreenSpaceShadowQuality": ("Off", "Disabled", "None", "Low"),
    "WeatherGridVolumesQuality": ("Off", "Disabled", "None", "Low"),
    "SkipIntro@1": BOOL_TRUE,
    "AudioMixPreset": ("headphones", "Headphones", "Headphone", "Headphones Bass Boost", "Home Theater"),
    "ImmerseSpatialAudio": BOOL_FALSE,
}

# Mandatory Metal stability keys enforced on EVERY launch regardless of stamp.
always_map = {
    "ShaderQuality": ("Low", "Very Low", "VeryLow", "Default"),
    "Tessellation": ("0_Off", "Off", "Disabled", "None", "0"),
    "DxrMode@0": ("Off", "Disabled", "None", "false", "0"),
    "DxrMode@1": ("Off", "Disabled", "None", "false", "0"),
    "DxrMode": ("Off", "Disabled", "None", "false", "0"),
    "DisableHWChangeDetection": BOOL_TRUE,
    "DynamicSceneResolution": BOOL_FALSE,
    "VRS": BOOL_FALSE,
    "HDR": ("Off", "Disabled", "None", "false", "0"),
    "WindowsSonicEnable": BOOL_FALSE,
    "AudioWantedChannelsNumber": ("2",),
}
if not native_dlss_fg_avail or ca_dlss_fg == "0":
    always_map["DLSSFrameGeneration"] = BOOL_FALSE
elif ca_dlss_fg == "1":
    always_map["DLSSFrameGeneration"] = BOOL_TRUE
    always_map["FSRFrameInterpolation"] = BOOL_FALSE

if reflection_stages in ("1", "2", "3", "4"):
    always_map["ReflectionProbeRelighting"] = (reflection_stages,)

# Mandatory audio stability keys enforced on */g.1.0.l.txt* and */g.cod24.1.0.l.txt*
# on EVERY launch (even when BO6_PERF_TUNE=0 or profile_stamp already exists).
audio_always_map = {
    "WindowsSonicEnable": BOOL_FALSE,
    "AudioWantedChannelsNumber": ("2",),
}

profile_preset_map = {
    "AudioMixPreset": ("headphones", "Headphones", "Headphone", "Headphones Bass Boost", "Home Theater"),
    "ImmerseSpatialAudio": BOOL_FALSE,
    "HTTPStreamUsageLimit": BOOL_TRUE,
    "HTTPStreamLimitMBytes": cur_hw["HTTPStreamLimitMBytes"],
}

snap_data = {}
if initial_snap.is_file() and not initial_snap.is_symlink():
    try:
        snap_data = json.loads(initial_snap.read_text(encoding="utf-8", errors="replace"))
    except (OSError, ValueError):
        snap_data = {}

initial_map = {}
old_exact = {}   # key -> raw snapshot string (from first-boot capture)
old_specs = {}   # key -> prior hardware spec tuple (from hw_sig migration)
new_specs = {}   # key -> target spec tuple

# Keys that must always apply on the one-time first-boot -> tuned transition
# (e.g. resetting BO6's blurry first-run/pre-DLSS render scale to 100%) while
# preserving any subsequent user edits once .sil-bo6-preset-v1 is stamped.
first_tune_force_keys = {"ResolutionMultiplier"}

if apply_preset:
    if not has_any_stamp:
        first_preset = {**preset_base, **cur_hw}
        snap_gfx = snap_data.get("graphics") if isinstance(snap_data, dict) else None
        if isinstance(snap_gfx, dict) and snap_gfx:
            old_exact = {
                k: v for k, v in snap_gfx.items()
                if k in first_preset and k not in first_tune_force_keys
            }
            initial_map = {k: v for k, v in first_preset.items() if k not in old_exact}
            new_specs = first_preset
        else:
            initial_map = first_preset
    else:
        m = re.fullmatch(
            r"bo6-v([12]):M(\d+):(\d+)g:(\d+)g(?::s(\d+))?:t(\d+):(\d+)p:w(\d+):v([0-9.]+)",
            cur_sig,
        )
        if m:
            o_ver = int(m.group(1))
            o_gen, o_mem, o_gpu = int(m.group(2)), int(m.group(3)), int(m.group(4))
            if m.group(5) is not None:
                o_score = int(m.group(5))
            else:
                o_wgt = 22 if o_gen >= 6 else (19 if o_gen == 5 else (16 if o_gen == 4 else (14 if o_gen == 3 else (12 if o_gen == 2 else 10))))
                o_score = o_gpu * o_wgt
            o_tier, o_pcores, o_w, o_vram = int(m.group(6)), int(m.group(7)), m.group(8), m.group(9)
            if o_ver == 1:
                old_specs = compute_v1_hw_specs(o_mem, o_tier, o_score, o_pcores, o_w, o_vram)
                new_specs = {
                    **cur_hw,
                    "MaxFpsInGame": ("120",),
                    "WindowWidth": (str(cfg_w),),
                    "WindowHeight": (str(cfg_h),),
                    "WindowMaximized": BOOL_FALSE,
                    "ReflectionProbeRelighting": (eff_refl_stages,),
                    "EnableVelocityBasedBlur": BOOL_FALSE,
                }
            else:
                old_specs = compute_hw_specs(o_mem, o_tier, o_score, o_pcores, o_w, o_vram)
                new_specs = cur_hw

# Match key@slot[;hash...] = value [// comment][CR] while preserving BOM,
# whitespace, hashes, inline comments, CRLF/LF, and final newline verbatim.
setting_re = re.compile(
    r"^(\ufeff?[ \t]*(\w+)@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*)"
    r"((?:(?!//)[^\r\n])*?)"
    r"([ \t]*(?://([^\r\n]*))?)(\r?)$",
    re.MULTILINE,
)
gfx_name_re = re.compile(r"^s\.1\.0\.cod24\.txt\d*$")
audio_name_re = re.compile(r"^g\.(?:cod24\.)?1\.0\.l\.txt\d*$")

def strip_quotes(val):
    if len(val) >= 2 and val[0] == '"' and val[-1] == '"':
        return val[1:-1], True
    return val, False

def norm_token(s):
    return re.sub(r"[\s_-]+", "", s).casefold()

def norm_token_strip_prefix(s):
    s2 = re.sub(r"^\d+[_ -]+", "", s)
    return re.sub(r"[\s_-]+", "", s2).casefold()

def parse_one_of(comment):
    m = re.match(r"^\s*one\s+of\s+(.*)$", comment, re.IGNORECASE)
    if not m:
        return None
    raw = m.group(1).strip()
    if raw.startswith("[") and "]" in raw:
        raw = raw[1:raw.index("]")].strip()
    elif raw.startswith("(") and ")" in raw:
        raw = raw[1:raw.index(")")].strip()
    if not raw:
        return None
    opts = []
    for part in raw.split(","):
        tok = part.strip()
        if len(tok) >= 2 and ((tok[0] == '"' and tok[-1] == '"') or (tok[0] == "'" and tok[-1] == "'")):
            tok = tok[1:-1]
        if tok:
            opts.append(tok)
    return opts or None

def parse_range(comment):
    m = re.match(r"^\s*(-?\d+(?:\.\d+)?)\s+to\s+(-?\d+(?:\.\d+)?)\b", comment, re.IGNORECASE)
    if not m:
        return None
    lo_s, hi_s = m.group(1), m.group(2)
    is_float = ("." in lo_s) or ("." in hi_s)
    lo, hi = float(lo_s), float(hi_s)
    if lo > hi:
        lo, hi = hi, lo
    decimals = 0
    if is_float:
        decimals = max(
            len(lo_s.split(".")[1]) if "." in lo_s else 0,
            len(hi_s.split(".")[1]) if "." in hi_s else 0,
        )
    return (lo, hi, is_float, decimals)

def resolve_value(candidates, current, comment):
    """Resolve preferred candidate aliases against inline // one of [...] or // min to max.
    Returns exact valid spelling (preserving current quoting), or None if no candidate is valid."""
    if isinstance(candidates, str):
        candidates = (candidates,)
    if len(candidates) == 1:
        c0_cf = candidates[0].casefold()
        if c0_cf == "false":
            candidates = BOOL_FALSE
        elif c0_cf == "true":
            candidates = BOOL_TRUE
    cur_unquoted, was_quoted = strip_quotes(current)

    def wrap(v):
        return f'"{v}"' if was_quoted else v

    if comment:
        opts = parse_one_of(comment)
        if opts is not None:
            # Pass 1: exact case-insensitive match
            for cand in candidates:
                cf = cand.casefold()
                for opt in opts:
                    if opt.casefold() == cf:
                        return wrap(opt)
            # Pass 2: underscore/hyphen/space-normalized match (e.g. Very_Low <-> VeryLow)
            for cand in candidates:
                nc = norm_token(cand)
                for opt in opts:
                    if norm_token(opt) == nc:
                        return wrap(opt)
            # Pass 3: strip optional numeric enum prefix (e.g. 0_Off <-> Off)
            for cand in candidates:
                ns = norm_token_strip_prefix(cand)
                for opt in opts:
                    if norm_token_strip_prefix(opt) == ns:
                        return wrap(opt)
            # Never emit an unvalidated enum token
            return None

        rng = parse_range(comment)
        if rng is not None:
            lo, hi, is_float, decimals = rng
            for cand in candidates:
                try:
                    num = float(cand)
                except ValueError:
                    continue
                clamped = max(lo, min(hi, num))
                if is_float:
                    cand_dec = len(cand.split(".")[1]) if "." in cand else 0
                    if lo <= num <= hi and "." in cand and cand_dec >= decimals:
                        return wrap(cand)
                    prec = max(decimals, cand_dec, 6 if "." in cur_unquoted and len(cur_unquoted.split(".")[1]) >= 6 else 0)
                    return wrap(f"{clamped:.{prec}f}")
                return wrap(str(int(round(clamped))))
            return None

        if re.match(r"^\s*0\s+or\s+1\b", comment, re.IGNORECASE):
            c0 = candidates[0].casefold()
            if c0 in ("true", "on", "1"):
                return wrap("1")
            if c0 in ("false", "off", "0"):
                return wrap("0")
        elif re.match(r"^\s*(?:false\s+or\s+true|true\s+or\s+false)\b", comment, re.IGNORECASE):
            c0 = candidates[0].casefold()
            if c0 in ("true", "on", "1"):
                return wrap("true")
            if c0 in ("false", "off", "0"):
                return wrap("false")

    return wrap(candidates[0])

def values_equal(cur, expected):
    if cur == expected:
        return True
    c_u, _ = strip_quotes(cur)
    e_u, _ = strip_quotes(expected)
    if c_u == e_u:
        return True
    try:
        return abs(float(c_u) - float(e_u)) < 1e-6
    except ValueError:
        return False

def atomic_write(path, data):
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o600
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".sil-bo6-")
    try:
        with os.fdopen(fd, "wb") as f:
            os.fchmod(fd, mode)
            f.write(data)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

def safe_dir(base, parts):
    cur = base
    for part in parts:
        cur = cur / part
        if cur.is_symlink() or not cur.is_dir():
            return None
    try:
        resolved = cur.resolve()
    except OSError:
        return None
    if prefix != resolved and prefix not in resolved.parents:
        return None
    return cur

def iter_player_dirs():
    users = safe_dir(prefix, ("drive_c", "users"))
    if users is None:
        return
    try:
        entries = sorted(os.listdir(users))
    except OSError:
        return
    for name in entries:
        if name.startswith(".") or name.casefold() in ("public", "default", "all users", "default user"):
            continue
        udir = safe_dir(users, (name,))
        if udir is None:
            continue
        for rel in (
            ("AppData", "Local", "Activision", "Call of Duty", "players"),
            ("Documents", "Call of Duty", "players"),
        ):
            pdir = safe_dir(udir, rel)
            if pdir is not None:
                yield pdir

def iter_target_files(kind):
    for pdir in iter_player_dirs():
        try:
            items = sorted(os.listdir(pdir))
        except OSError:
            continue
        if kind == "graphics":
            for fname in items:
                if not gfx_name_re.match(fname):
                    continue
                fpath = pdir / fname
                if fpath.is_symlink() or not fpath.is_file():
                    continue
                try:
                    if prefix not in fpath.resolve().parents:
                        continue
                except OSError:
                    continue
                yield fpath
        elif kind == "audio":
            for sub in items:
                sdir = pdir / sub
                if sdir.is_symlink() or not sdir.is_dir():
                    continue
                try:
                    sub_items = sorted(os.listdir(sdir))
                except OSError:
                    continue
                for fname in sub_items:
                    if not audio_name_re.match(fname):
                        continue
                    fpath = sdir / fname
                    if fpath.is_symlink() or not fpath.is_file():
                        continue
                    try:
                        if prefix not in fpath.resolve().parents:
                            continue
                    except OSError:
                        continue
                    yield fpath

mfx_set_token = None
mfx_clear = False
# Always-on <=16 GB unified-RAM VRAM safety ceiling on existing stamped prefixes:
# clamps dangerous stock/runaway VideoMemoryScale (e.g. 0.85/0.90) without
# throttling >=24 GB Macs, BO6_PERF_TUNE=0, or explicit BO6_VRAM_SCALE overrides.
low_mem_vram_cap = None
if perf_tune != "0" and not explicit_vram:
    if mem_gb <= 12:
        low_mem_vram_cap = "0.450000"
    elif mem_gb <= 16:
        low_mem_vram_cap = "0.650000"
low_mem_vram_cap_val = float(low_mem_vram_cap) if low_mem_vram_cap is not None else None

def update_files(kind, force_map, migrate_exact=None, migrate_specs=None, target_specs=None):
    global mfx_set_token, mfx_clear
    migrate_exact = migrate_exact or {}
    migrate_specs = migrate_specs or {}
    target_specs = target_specs or {}
    touched = False

    for path in iter_target_files(kind):
        try:
            original = path.read_bytes().decode("utf-8", "surrogateescape")
        except OSError:
            continue

        def replace(m):
            nonlocal touched
            global mfx_set_token, mfx_clear
            head, name, slot, current, tail, comment, cr = m.groups()
            slot_key = f"{name}@{slot}"

            # 0. MetalFX 0 <-> 1 round-trip tracking for AATechniquePreferred:
            #    switching MetalFX off records the SMAA fallback token in .sil-bo6-mfx-fallback,
            #    and re-enabling MetalFX restores DLSS unless the player chose a different AA mode.
            if kind == "graphics" and name == "AATechniquePreferred":
                cur_u, _ = strip_quotes(current)
                is_dlss = any(norm_token(cur_u) == norm_token(t) for t in DLSS_AA_SPEC)
                if ca_mfx == "0":
                    first_untouched = (
                        apply_preset
                        and not has_any_stamp
                        and (not old_exact or ("AATechniquePreferred" in old_exact and values_equal(current, old_exact["AATechniquePreferred"])))
                    )
                    if is_dlss or first_untouched:
                        touched = True
                        fb = resolve_value(SMAA_AA_SPEC, current, comment)
                        if fb is not None:
                            mfx_set_token = strip_quotes(fb)[0]
                            return head + fb + tail + cr
                        return m.group(0)
                    return m.group(0)
                elif mfx_fallback_val:
                    mfx_clear = True
                    if cur_u.casefold() == mfx_fallback_val.casefold():
                        resolved = resolve_value(DLSS_AA_SPEC, current, comment)
                        if resolved is not None:
                            touched = True
                            return head + resolved + tail + cr
                    return m.group(0)

            # 1. Forced or initial preset values (always_map + first-run initial_map)
            spec = force_map.get(slot_key)
            if spec is None:
                spec = force_map.get(name)
            if spec is not None:
                touched = True
                resolved = resolve_value(spec, current, comment)
                if resolved is not None:
                    return head + resolved + tail + cr
                return m.group(0)

            # 2. First-boot snapshot preservation (update only keys untouched by user)
            if slot_key in migrate_exact or name in migrate_exact:
                k = slot_key if slot_key in migrate_exact else name
                if k in target_specs:
                    touched = True
                    if values_equal(current, migrate_exact[k]):
                        resolved = resolve_value(target_specs[k], current, comment)
                        if resolved is not None:
                            return head + resolved + tail + cr
                return m.group(0)

            # 3. Hardware-change migration (update only keys still matching prior Mac's default)
            if slot_key in migrate_specs or name in migrate_specs:
                k = slot_key if slot_key in migrate_specs else name
                if k in target_specs:
                    touched = True
                    prior_resolved = resolve_value(migrate_specs[k], current, comment)
                    if prior_resolved is not None and values_equal(current, prior_resolved):
                        resolved = resolve_value(target_specs[k], current, comment)
                        if resolved is not None:
                            return head + resolved + tail + cr
                return m.group(0)

            # 4. Always-on <=16 GB VideoMemoryScale safety ceiling on existing profiles
            if kind == "graphics" and name == "VideoMemoryScale" and low_mem_vram_cap_val is not None:
                cur_u, _ = strip_quotes(current)
                try:
                    if float(cur_u) > low_mem_vram_cap_val + 1e-6:
                        resolved = resolve_value((low_mem_vram_cap,), current, comment)
                        if resolved is not None:
                            touched = True
                            return head + resolved + tail + cr
                except ValueError:
                    pass

            return m.group(0)

        updated = setting_re.sub(replace, original)
        if updated != original:
            atomic_write(path, updated.encode("utf-8", "surrogateescape"))

    return touched

graphics_force = {**initial_map, **always_map}
gfx_touched = update_files(
    "graphics",
    graphics_force,
    migrate_exact=old_exact,
    migrate_specs=old_specs,
    target_specs=new_specs,
)
if gfx_touched and apply_preset and not preset_stamp.is_symlink():
    atomic_write(preset_stamp, (hw_sig + "\n").encode())
    if legacy_stamp.is_file() and not legacy_stamp.is_symlink():
        try:
            legacy_stamp.unlink()
        except OSError:
            pass

if mfx_set_token and not mfx_fallback_path.is_symlink():
    atomic_write(mfx_fallback_path, (mfx_set_token + "\n").encode())
elif ca_mfx == "1" and (mfx_clear or mfx_fallback_val):
    if mfx_fallback_path.is_file() and not mfx_fallback_path.is_symlink():
        try:
            mfx_fallback_path.unlink()
        except OSError:
            pass

# Always enforce mandatory audio stability keys (WindowsSonicEnable, AudioWantedChannelsNumber)
# on */g.1.0.l.txt* and */g.cod24.1.0.l.txt* on EVERY launch (even when BO6_PERF_TUNE=0 or
# profile_stamp exists), while applying AudioMixPreset/ImmerseSpatialAudio/HTTPStream* once
# and preserving user edits thereafter.
if perf_tune != "0" and not os.path.lexists(profile_stamp):
    snap_audio = snap_data.get("audio") if isinstance(snap_data, dict) else None
    old_audio = (
        {k: v for k, v in snap_audio.items() if k in profile_preset_map}
        if isinstance(snap_audio, dict)
        else {}
    )
    missing_audio = {k: v for k, v in profile_preset_map.items() if k not in old_audio}
    audio_touched = update_files(
        "audio",
        {**missing_audio, **audio_always_map},
        migrate_exact=old_audio,
        target_specs=profile_preset_map,
    )
    if audio_touched:
        atomic_write(profile_stamp, (profile_sig + "\n").encode())
else:
    update_files("audio", audio_always_map)

if initial_snap.is_file() and not initial_snap.is_symlink() and preset_stamp.exists() and os.path.lexists(profile_stamp):
    try:
        initial_snap.unlink()
    except OSError:
        pass
PY
}
