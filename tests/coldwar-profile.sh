#!/bin/bash
# Offline unit checks for Cold War Apple Silicon hardware profile scaling,
# 1x display planning, non-destructive cw-v1/cw-v2 config.ini migrations,
# MetalFX fallback/restore, symlink safety, and D3DMetal IR isolation.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export SIL_HOME="$tmp/sil"
home="$SIL_HOME"
mkdir -p "$home/logs"

. "$kit/tools/coldwar-crossarch.sh"
. "$kit/tools/coldwar-profile.sh"

# Mock displaymode (configurable desktop size via MOCK_CUR_RES, defaults to 2560x1440 @ 154Hz)
mock_dm="$tmp/mock-displaymode"
cat > "$mock_dm" <<'DM'
#!/bin/bash
case "${1:-}" in
  current) echo "${MOCK_CUR_RES:-2560 1440 154}" ;;
  plan)
    if [ "${MOCK_PLAN_NONE:-0}" = 1 ]; then
      echo "$2 $3 154 none $2 $3"
    else
      echo "$2 $3 160 1x $2 $3"
    fi
    ;;
esac
DM
chmod +x "$mock_dm"
export SIL_DISPLAYMODE_BIN="$mock_dm"

sysctl() {
  case "$2" in
    machdep.cpu.brand_string) echo "${MOCK_CPU:-Apple M1 Pro}" ;;
    hw.memsize) echo "${MOCK_MEM:-17179869184}" ;;
    hw.perflevel0.physicalcpu) echo "${MOCK_PCORES:-8}" ;;
    *) return 1 ;;
  esac
}
ioreg() { printf '"gpu-core-count" = %s\n' "${MOCK_GPU:-16}"; }

unset STEAM_COLDWAR_DISPLAY_MODE DISPLAY_MODE COLDWAR_RES COLDWAR_WORKERS COLDWAR_VRAM_SCALE
unset COLDWAR_D3DM_FAST_IR COLDWAR_D3DM_MTL4 COLDWAR_METALFX COLDWAR_CA_DRAWABLES COLDWAR_D3DM_EXE_OVERRIDE
unset COLDWAR_D3DM_SAMPLE_NAN_TO_ZERO CW_D3DM_SAMPLE_NAN_TO_ZERO COLDWAR_D3DM_FLUSH_POS_INF_TO_NAN CW_D3DM_FLUSH_POS_INF_TO_NAN
unset COLDWAR_D3DM_RGB32_TYPED_BUFFERS CW_D3DM_RGB32_TYPED_BUFFERS D3DM_SUPPORT_RGB32_TYPED_BUFFERS
unset COLDWAR_D3DM_FORCE_RTZ_TEXWRITE CW_D3DM_FORCE_RTZ_TEXWRITE D3DM_FORCE_RTZ_TEXWRITE
unset COLDWAR_SAMPLE_NAN_STAGE_MASK CW_SAMPLE_NAN_STAGE_MASK SIL_SAMPLE_NAN_STAGE_MASK
unset COLDWAR_METAL4_OPT SIL_METAL4_OPT COLDWAR_STAGE_BC SIL_STAGE_BC COLDWAR_BC_STAGE_MASK SIL_BC_STAGE_MASK
unset COLDWAR_MTLFX_REACTIVE_MODE SIL_MTLFX_REACTIVE_MODE SIL_IR_COHERENT_MASK
unset COLDWAR_PERF_TUNE COLDWAR_BORDERLESS COLDWAR_FULLSCREEN_MODE MOCK_CUR_RES MOCK_PLAN_NONE

# 1. D3DMetal IR defaults & isolated cache suffix (Metal 4 Safety Triad on macOS 27+)
cw_sbm=""
cw_snm=""
if [ -f "$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" ]; then
  cw_sbm=".sbm100"
fi
coldwar_graphics
test "$D3DM_MTL4/$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_POSITION_INVARIANCE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/$D3DM_FORCE_RTZ_TEXWRITE" = "1/1/1/1/0/1/1"
test "$D3DM_EXE_OVERRIDE/${SIL_IR_COHERENT_MASK-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" = "gotg.exe/<unset>/<unset>"
test "$MVK_CONFIG_LOG_LEVEL" = "0"
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1${cw_sbm}.snan1.fnan1.rgb1.rtz1${cw_snm}"

COLDWAR_D3DM_FAST_IR=1 coldwar_graphics
test "$D3DM_BOUNDS_CHECK/$D3DM_SAMPLE_NAN_TO_ZERO/$D3DM_FLUSH_POS_INF_TO_NAN/$D3DM_POSITION_INVARIANCE/$D3DM_SUPPORT_RGB32_TYPED_BUFFERS/${D3DM_FORCE_RTZ_TEXWRITE-<unset>}/${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" = "0/0/0/0/0/<unset>/<unset>"
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl1.fast.rgb0"

COLDWAR_D3DM_MTL4=0 COLDWAR_D3DM_POSITION_INVARIANCE=1 coldwar_graphics
test "$DIRHELPER_USER_DIR_SUFFIX" = "io.siliconium.coldwar.crossarch.mtl0${cw_sbm}.snan1.fnan1.pi1.rgb1.rtz1${cw_snm}"
coldwar_graphics

# 2. Full Apple Silicon hardware matrix (M1..M6+ Base, Pro, Max, Ultra; 8 GB..128 GB)
GB=1073741824

# M1 8GB (8GPU, 4P): safe low-RAM preset, never OOMs
MOCK_CPU="Apple M1" MOCK_MEM=$((8*GB)) MOCK_PCORES=4 MOCK_GPU=8 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale" = "1/80/3/1/0.55"
test "$tex_qual/$high_res_ui/$shadow_preset/$shadow_filt/$mesh_qual/$tex_filter/$ssao/$ssr/$vol_qual/$dlss_mode" = "3/0/3/0/1/1/Disabled/0/0/Balanced"
test "$target_res" = "1920 1080"

# M1 16GB (8GPU, 4P): 16GB textures with balanced entry-GPU load
MOCK_CPU="Apple M1" MOCK_MEM=$((16*GB)) MOCK_PCORES=4 MOCK_GPU=8 coldwar_plan_display
test "$gpu_tier/$workers/$vram_scale/$tex_qual/$high_res_ui/$shadow_preset/$mesh_qual/$dlss_mode" = "1/3/0.60/2/1/2/2/Balanced"

# M1 Pro 16GB (16GPU, 8P): reference floor — NEVER below existing visuals (16x AF upgrade!)
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=16 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale" = "1/160/6/1/0.60"
test "$tex_qual/$high_res_ui/$shadow_preset/$shadow_filt/$mesh_qual/$tex_filter/$terrain_filter/$terrain_tiles/$ssao/$ssr/$vol_qual/$dlss_mode/$aa_fallback" = "2/1/2/0/2/2/2/8/Disabled/0/0/Quality/SMAA 1x"
test "$target_res" = "1920 1080"
test "$cfg_w/$cfg_h/$cfg_hz" = "1920/1080/160"

# M1 Pro 32GB (16GPU, 8P): extra unified RAM unlocks High textures without overloading T1 GPU
MOCK_CPU="Apple M1 Pro" MOCK_MEM=$((32*GB)) MOCK_PCORES=8 MOCK_GPU=16 coldwar_plan_display
test "$gpu_tier/$vram_scale/$tex_qual/$shadow_preset/$mesh_qual/$target_res" = "1/0.70/1/2/2/1920 1080"

# M2 Pro 16GB (19GPU, 8P): upper Tier 1 scales shadows/mesh/SSAO while respecting 16GB RAM cap
MOCK_CPU="Apple M2 Pro" MOCK_MEM=$((16*GB)) MOCK_PCORES=8 MOCK_GPU=19 coldwar_plan_display
test "$gpu_tier/$gpu_score/$vram_scale/$tex_qual/$shadow_preset/$shadow_filt/$mesh_qual/$ssao/$ssr/$vol_qual" = "1/228/0.60/2/1/1/3/GTAO Low Quality/0/0"

# M3 Pro 18GB (14GPU, 5P): upper Tier 1 + 18GB High textures
MOCK_CPU="Apple M3 Pro" MOCK_MEM=$((18*GB)) MOCK_PCORES=5 MOCK_GPU=14 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$vram_scale/$tex_qual/$shadow_preset/$mesh_qual/$ssao/$target_res" = "1/196/4/0.65/1/1/3/GTAO Low Quality/1920 1080"

# M3 Pro 18GB (18GPU, 6P): Tier 2 1440p — NOT under-tiered purely by 18GB RAM!
MOCK_CPU="Apple M3 Pro" MOCK_MEM=$((18*GB)) MOCK_PCORES=6 MOCK_GPU=18 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale" = "2/252/4/1/0.65"
test "$tex_qual/$shadow_preset/$shadow_filt/$mesh_qual/$tex_filter/$terrain_filter/$terrain_tiles/$ssao/$ssr/$vol_qual/$dlss_mode/$aa_fallback" = "1/1/1/3/2/3/12/GTAO Low Quality/0/0/Quality/SMAA T2x"
test "$target_res" = "2560 1440"

# M4 Pro 24GB (20GPU, 10P): Tier 2 1440p, 7 workers, 2 PSO excluded
MOCK_CPU="Apple M4 Pro" MOCK_MEM=$((24*GB)) MOCK_PCORES=10 MOCK_GPU=20 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale/$tex_qual/$shadow_preset/$mesh_qual/$ssao/$target_res" = "2/320/7/2/0.70/1/1/3/GTAO Low Quality/2560 1440"

# M3 Max 36GB (30GPU, 10P): Tier 3 1440p High/Ultra — NOT under-tiered by 36GB RAM!
MOCK_CPU="Apple M3 Max" MOCK_MEM=$((36*GB)) MOCK_PCORES=10 MOCK_GPU=30 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale" = "3/420/7/2/0.75"
test "$tex_qual/$shadow_preset/$shadow_filt/$mesh_qual/$terrain_filter/$terrain_tiles/$ssao/$ssr/$vol_qual/$fx_shadows/$aa_fallback" = "0/0/1/4/4/16/GTAO Medium Quality/1/1/0/Filmic SMAA T2x"
test "$target_res" = "2560 1440"

# M4 Max 36GB (32GPU, 10P): Tier 3 1440p High/Ultra on 4K display caps cleanly to 1440p 1x
MOCK_CUR_RES="3840 2160 160" MOCK_CPU="Apple M4 Max" MOCK_MEM=$((36*GB)) MOCK_PCORES=10 MOCK_GPU=32 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$vram_scale/$tex_qual/$shadow_preset/$mesh_qual/$ssao/$ssr/$vol_qual" = "3/512/7/0.75/0/0/4/GTAO Medium Quality/1/1"
test "$target_res" = "2560 1440"

# M4 Max 48GB (40GPU, 12P) on 4K display: Tier 4 native 4K 1x Ultra
MOCK_CUR_RES="3840 2160 160" MOCK_CPU="Apple M4 Max" MOCK_MEM=$((48*GB)) MOCK_PCORES=12 MOCK_GPU=40 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale" = "4/640/8/2/0.80"
test "$tex_qual/$shadow_preset/$shadow_filt/$mesh_qual/$terrain_filter/$terrain_tiles/$ssao/$ssr/$vol_qual/$fx_shadows" = "0/0/1/4/4/16/GTAO High Quality/1/1/1"
test "$target_res" = "3840 2160"

# M4 Max 64GB (40GPU, 12P) on 1440p desktop: Tier 4 keeps 1440p (never upscales above desktop)
MOCK_CPU="Apple M4 Max" MOCK_MEM=$((64*GB)) MOCK_PCORES=12 MOCK_GPU=40 coldwar_plan_display
test "$gpu_tier/$workers/$vram_scale/$tex_qual/$ssao" = "4/8/0.85/0/GTAO High Quality"
test "$target_res" = "2560 1440"

# M5 Max 64GB (40GPU, 12P) on 4K display: Tier 4 4K 1x Ultra
MOCK_CUR_RES="3840 2160 160" MOCK_CPU="Apple M5 Max" MOCK_MEM=$((64*GB)) MOCK_PCORES=12 MOCK_GPU=40 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$vram_scale/$target_res" = "4/760/8/0.85/3840 2160"

# M3 Ultra 96GB (80GPU, 24P) on 5K display: Tier 4 caps cleanly to 4K 1x Ultra
MOCK_CUR_RES="5120 2880 60" MOCK_CPU="Apple M3 Ultra" MOCK_MEM=$((96*GB)) MOCK_PCORES=24 MOCK_GPU=80 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$pso_excl/$vram_scale/$target_res" = "4/1120/8/2/0.85/3840 2160"

# M6 Ultra 128GB (80GPU, 24P) on 4K display: future-gen weight=22
MOCK_CUR_RES="3840 2160 160" MOCK_CPU="Apple M6 Ultra" MOCK_MEM=$((128*GB)) MOCK_PCORES=24 MOCK_GPU=80 coldwar_plan_display
test "$gpu_tier/$gpu_score/$workers/$vram_scale/$target_res" = "4/1760/8/0.85/3840 2160"

# 3. Display mode & COLDWAR_RES normalization / fallback checks
STEAM_COLDWAR_DISPLAY_MODE=0 coldwar_plan_display
test "$target_res" = "none"
test "$cfg_w/$cfg_h/$cfg_hz" = "2560/1440/154"

MOCK_PLAN_NONE=1 coldwar_plan_display
test "$target_res" = "none"
test "$cfg_w/$cfg_h" = "2560/1440"
unset MOCK_PLAN_NONE

for res in '2560x1440' '2560X1440' '2560 1440' ' 2560 × 1440 '; do
  COLDWAR_RES="$res" DISPLAY_MODE=0 coldwar_plan_display
  test "$target_res/$cfg_hz" = "2560 1440/160"
done

for bad_res in auto nonsense '1600' '1600 900 extra' '0x900' '1600x0' '20000x1080'; do
  COLDWAR_RES="$bad_res" coldwar_plan_display
  test "$target_res" = "1920 1080"
done

COLDWAR_RES=none coldwar_plan_display
test "$target_res" = "none"

COLDWAR_WORKERS=7 COLDWAR_VRAM_SCALE=1.00 coldwar_plan_display
test "$workers/$pso_excl/$vram_scale" = "7/2/1.00"

# 4. Fresh config.ini tuning on M1 Pro 16GB (CRLF & comment preservation)
coldwar_plan_display
pfx="$tmp/prefix"
pdir="$pfx/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir"
cat > "$pdir/config.ini" <<'INI'
config_version = "7" // 0 or bigger
max_fps = "60" // 0 to 1000
max_fps_menu = "0" // 0 to 1000
maxfps_inactive = "60" // 15 to 1000
vsync = "1" // 0 or 1
fullscreen_mode = "0" // 0 to 3
fullscreen_preferred_mode = "1" // 1 to 3
window_x = "3" // -8192 to 8192
window_y = "52" // -8192 to 8192
window_width = "2554" // 0 to 16384
window_height = "1366" // 0 to 16384
window_maximized = "1" // 0 or 1
fullscreen_resolution = "2560x1440" // any text
refresh_rate = "60" // 1 to 400
resolution_percent = "50" // 20 to 200
mesh_quality = "0" // 0 to 4
texture_filter = "0" // 0 to 2
texture_quality = "0" // 0 to 7
terrain_filter_quality = "0" // 0 to 4
terrain_tile_update_qty = "16" // 8 to 16
shadow_preset = "0" // 0 to 3
shadow_filtering = "1" // 0 or 1
ssao_technique = "GTAO Ultra Quality" // ssao
ssr = "1" // 0 or 1
volumetric_light_quality = "1" // 0 to 1
fx_shadows = "1" // 0 or 1
oit = "1" // 0 or 1
subsurface_scattering = "1" // 0 or 1
high_resolution_ui_textures = "0" // 0 or 1
aa_technique = "SMAA 1x" // aa
aa_technique_preferred = "FXAA" // aa
dlss_perf_mode = "Performance" // mode
hdr_display_mode = "1" // -1 to 2
rtx_ao = "On" // Off, Auto, or On
rtx_sun_shadow = "Auto" // Off, Auto, or On
rtx_local_shadow = "On" // Off, Auto, or On
fft_water_tessellation = "1"
enable_voice = "1" // 0 or 1
worker_threads = "8" // 2 to 8
video_memory = "0.9" // 0.5 to 1
pso_excluded_workers = "0" // 0 to 15
backbuffer_count = "2" // 2 to 3
INI

coldwar_tune_prefix "$pfx"
cfg="$pdir/config.ini"
grep -q '^worker_threads = "6" // 2 to 8$' "$cfg"
grep -q '^pso_excluded_workers = "1"' "$cfg"
grep -q '^video_memory = "0.60"' "$cfg"
grep -q '^resolution_percent = "100"' "$cfg"
grep -q '^texture_quality = "2"' "$cfg"
grep -q '^texture_filter = "2"' "$cfg"
grep -q '^terrain_filter_quality = "2"' "$cfg"
grep -q '^terrain_tile_update_qty = "8"' "$cfg"
grep -q '^shadow_preset = "2"' "$cfg"
grep -q '^shadow_filtering = "0"' "$cfg"
grep -q '^mesh_quality = "2"' "$cfg"
grep -q '^ssao_technique = "Disabled"' "$cfg"
grep -q '^ssr = "0"' "$cfg"
grep -q '^volumetric_light_quality = "0"' "$cfg"
grep -q '^oit = "0"' "$cfg"
grep -q '^subsurface_scattering = "0"' "$cfg"
grep -q '^high_resolution_ui_textures = "1"' "$cfg"
grep -q '^aa_technique = "NVIDIA DLSS"' "$cfg"
grep -q '^aa_technique_preferred = "SMAA 1x"' "$cfg"
grep -q '^dlss_perf_mode = "Quality"' "$cfg"
grep -q '^fullscreen_mode = "2"' "$cfg"
grep -q '^fullscreen_preferred_mode = "2"' "$cfg"
grep -q '^fullscreen_resolution = "1920x1080"' "$cfg"
grep -q '^refresh_rate = "160"' "$cfg"
grep -q '^window_x = "0"' "$cfg"
grep -q '^window_y = "0"' "$cfg"
grep -q '^window_width = "1920"' "$cfg"
grep -q '^window_height = "1080"' "$cfg"
grep -q '^window_maximized = "0"' "$cfg"
grep -q '^rtx_ao = "Off"' "$cfg"
grep -q '^rtx_sun_shadow = "Off"' "$cfg"
grep -q '^rtx_local_shadow = "Off"' "$cfg"
grep -q '^fft_water_tessellation = "0"' "$cfg"
grep -q '^hdr_display_mode = "-1"' "$cfg"
grep -q '^enable_voice = "0"' "$cfg"
grep -q '^max_fps_menu = "60"' "$cfg"
grep -q '^maxfps_inactive = "15"' "$cfg"
grep -q '^backbuffer_count = "3"' "$cfg"
grep -q '^cw-v3:M1:16g:16g:s160:t1:8p:w6:v0.60:2:2:2:Quality$' "$pdir/.sil-coldwar-hw-sig"

# 5. Player customizations survive second launch + MetalFX off/on round-trip + VRAM ceiling
sed -i '' 's/^texture_quality = "2"/texture_quality = "1"/' "$cfg"
sed -i '' 's/^enable_voice = "0"/enable_voice = "1"/' "$cfg"
sed -i '' 's/^max_fps = "0"/max_fps = "120"/' "$cfg"
sed -i '' 's/^max_fps_menu = "60"/max_fps_menu = "90"/' "$cfg"
sed -i '' 's/^maxfps_inactive = "15"/maxfps_inactive = "30"/' "$cfg"
sed -i '' 's/^rtx_ao = "Off"/rtx_ao = "On"/' "$cfg"
sed -i '' 's/^video_memory = "0.60"/video_memory = "0.9"/' "$cfg"

D3DM_ENABLE_METALFX=0 coldwar_tune_prefix "$pfx"
grep -q '^texture_quality = "1"' "$cfg"
grep -q '^enable_voice = "1"' "$cfg"
grep -q '^max_fps = "120"' "$cfg"
grep -q '^max_fps_menu = "90"' "$cfg"
grep -q '^maxfps_inactive = "30"' "$cfg"
grep -q '^rtx_ao = "Off"' "$cfg"
grep -q '^video_memory = "0.60"' "$cfg"
grep -q '^aa_technique = "SMAA 1x"' "$cfg"
test -s "$pdir/.sil-coldwar-mfx-fallback"

# Re-enabling MetalFX restores NVIDIA DLSS automatically without touching user tweaks
D3DM_ENABLE_METALFX=1 coldwar_tune_prefix "$pfx"
grep -q '^aa_technique = "NVIDIA DLSS"' "$cfg"
test ! -e "$pdir/.sil-coldwar-mfx-fallback"
grep -q '^texture_quality = "1"' "$cfg"
grep -q '^enable_voice = "1"' "$cfg"
grep -q '^max_fps = "120"' "$cfg"
grep -q '^max_fps_menu = "90"' "$cfg"
grep -q '^maxfps_inactive = "30"' "$cfg"

# If player manually switches AA while MetalFX=0, re-enabling MetalFX respects their choice
D3DM_ENABLE_METALFX=0 coldwar_tune_prefix "$pfx"
sed -i '' 's/^aa_technique = "SMAA 1x"/aa_technique = "FXAA"/' "$cfg"
D3DM_ENABLE_METALFX=1 coldwar_tune_prefix "$pfx"
grep -q '^aa_technique = "FXAA"' "$cfg"
test ! -e "$pdir/.sil-coldwar-mfx-fallback"

# Monitor hotplug (1080p -> 4K desktop on same Mac): graphics untouched, display updated
STEAM_COLDWAR_DISPLAY_MODE=0 MOCK_CUR_RES="3840 2160 120" coldwar_plan_display
coldwar_tune_prefix "$pfx"
grep -q '^texture_quality = "1"' "$cfg"
grep -q '^max_fps = "120"' "$cfg"
grep -q '^fullscreen_resolution = "3840x2160"' "$cfg"
grep -q '^window_width = "3840"' "$cfg"
grep -q '^window_height = "2160"' "$cfg"

# COLDWAR_FULLSCREEN_MODE=1 and COLDWAR_BORDERLESS=0
coldwar_plan_display
COLDWAR_FULLSCREEN_MODE=1 coldwar_tune_prefix "$pfx"
grep -q '^fullscreen_mode = "1"' "$cfg"
grep -q '^fullscreen_preferred_mode = "1"' "$cfg"
sed -i '' 's/^fullscreen_mode = "1"/fullscreen_mode = "0"/' "$cfg"
sed -i '' 's/^window_width = "1920"/window_width = "1280"/' "$cfg"
COLDWAR_BORDERLESS=0 coldwar_tune_prefix "$pfx"
grep -q '^fullscreen_mode = "0"' "$cfg"
grep -q '^window_width = "1280"' "$cfg"

# COLDWAR_PERF_TUNE=0 enforces stability guards without clamping VRAM or overriding defaults
sed -i '' 's/^video_memory = "0.60"/video_memory = "0.85"/' "$cfg"
sed -i '' 's/^rtx_ao = "Off"/rtx_ao = "On"/' "$cfg"
COLDWAR_PERF_TUNE=0 coldwar_tune_prefix "$pfx"
grep -q '^video_memory = "0.85"' "$cfg"
grep -q '^rtx_ao = "Off"' "$cfg"

# Explicit COLDWAR_WORKERS override updates worker_threads without clobbering user tweaks
COLDWAR_WORKERS=4 coldwar_plan_display
coldwar_tune_prefix "$pfx"
grep -q '^worker_threads = "4"' "$cfg"
grep -q '^texture_quality = "1"' "$cfg"
grep -q '^enable_voice = "1"' "$cfg"
coldwar_plan_display
coldwar_tune_prefix "$pfx"
grep -q '^worker_threads = "6"' "$cfg"

# 6. Non-destructive cw-v1 -> cw-v2 migration (fixes stuck SMAA 1x + under-tiered M3 Pro / M4 Max)
pfx_v1="$tmp/prefix-v1-m1pro"
pdir_v1="$pfx_v1/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_v1"
printf 'cw-v1:M1:16g:16g:t1:8p:w6:v0.60:2:2:Quality\n' > "$pdir_v1/.sil-coldwar-hw-sig"
cat > "$pdir_v1/config.ini" <<'INI'
config_version = "7"
max_fps = "120"
max_fps_menu = "0"
maxfps_inactive = "60"
enable_voice = "1"
window_x = "3"
window_y = "52"
window_width = "2554"
window_height = "1366"
fullscreen_mode = "2"
fullscreen_preferred_mode = "2"
fullscreen_resolution = "1920x1080"
refresh_rate = "160"
texture_quality = "2"
texture_filter = "1"
shadow_preset = "2"
mesh_quality = "2"
aa_technique = "SMAA 1x"
aa_technique_preferred = "FXAA"
dlss_perf_mode = "Quality"
worker_threads = "6"
video_memory = "0.6"
INI
coldwar_plan_display
coldwar_tune_prefix "$pfx_v1"
grep -q '^aa_technique = "NVIDIA DLSS"' "$pdir_v1/config.ini"
grep -q '^aa_technique_preferred = "SMAA 1x"' "$pdir_v1/config.ini"
grep -q '^texture_filter = "2"' "$pdir_v1/config.ini"
grep -q '^window_x = "0"' "$pdir_v1/config.ini"
grep -q '^window_width = "1920"' "$pdir_v1/config.ini"
grep -q '^max_fps = "120"' "$pdir_v1/config.ini"
grep -q '^max_fps_menu = "60"' "$pdir_v1/config.ini"
grep -q '^maxfps_inactive = "15"' "$pdir_v1/config.ini"
grep -q '^enable_voice = "1"' "$pdir_v1/config.ini"
grep -q '^cw-v3:M1:16g:16g:' "$pdir_v1/.sil-coldwar-hw-sig"

# 6b. Non-destructive cw-v2 -> cw-v3 migration: upgrades stock menu/OOF caps, preserves custom caps
pfx_v2="$tmp/prefix-v2-thermal"
pdir_v2="$pfx_v2/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_v2"
printf 'cw-v2:M1:16g:16g:s160:t1:8p:w6:v0.60:2:2:2:Quality\n' > "$pdir_v2/.sil-coldwar-hw-sig"
cat > "$pdir_v2/config.ini" <<'INI'
config_version = "7"
max_fps = "144"
max_fps_menu = "0"
maxfps_inactive = "60"
texture_quality = "1"
INI
coldwar_plan_display
coldwar_tune_prefix "$pfx_v2"
grep -q '^max_fps = "144"' "$pdir_v2/config.ini"
grep -q '^max_fps_menu = "60"' "$pdir_v2/config.ini"
grep -q '^maxfps_inactive = "15"' "$pdir_v2/config.ini"
grep -q '^texture_quality = "1"' "$pdir_v2/config.ini"
grep -q '^cw-v3:M1:16g:16g:' "$pdir_v2/.sil-coldwar-hw-sig"

# Subsequent cw-v3 launch preserves user changing caps back to 0 / 60
sed -i '' 's/^max_fps_menu = "60"/max_fps_menu = "0"/' "$pdir_v2/config.ini"
sed -i '' 's/^maxfps_inactive = "15"/maxfps_inactive = "60"/' "$pdir_v2/config.ini"
coldwar_tune_prefix "$pfx_v2"
grep -q '^max_fps_menu = "0"' "$pdir_v2/config.ini"
grep -q '^maxfps_inactive = "60"' "$pdir_v2/config.ini"

# Custom values in cw-v2 are NEVER overwritten during cw-v2 -> cw-v3 migration
pfx_v2c="$tmp/prefix-v2-custom"
pdir_v2c="$pfx_v2c/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_v2c"
printf 'cw-v2:M1:16g:16g:s160:t1:8p:w6:v0.60:2:2:2:Quality\n' > "$pdir_v2c/.sil-coldwar-hw-sig"
cat > "$pdir_v2c/config.ini" <<'INI'
config_version = "7"
max_fps_menu = "90"
maxfps_inactive = "30"
INI
coldwar_tune_prefix "$pfx_v2c"
grep -q '^max_fps_menu = "90"' "$pdir_v2c/config.ini"
grep -q '^maxfps_inactive = "30"' "$pdir_v2c/config.ini"
grep -q '^cw-v3:M1:16g:16g:' "$pdir_v2c/.sil-coldwar-hw-sig"

# cw-v1 -> cw-v2 on M4 Max 36GB: upgrades untouched cw-v1 defaults to Tier 3 Ultra/High while keeping user shadow_preset
pfx_m4="$tmp/prefix-v1-m4max36"
pdir_m4="$pfx_m4/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_m4"
printf 'cw-v1:M4:36g:32g:t3:10p:w6:v0.75:1:1:Quality\n' > "$pdir_m4/.sil-coldwar-hw-sig"
cat > "$pdir_m4/config.ini" <<'INI'
config_version = "7"
enable_voice = "1"
texture_quality = "1"
shadow_preset = "2"
shadow_filtering = "1"
mesh_quality = "3"
texture_filter = "2"
terrain_filter_quality = "2"
terrain_tile_update_qty = "8"
ssao_technique = "GTAO Low Quality"
ssr = "0"
volumetric_light_quality = "0"
aa_technique = "NVIDIA DLSS"
worker_threads = "6"
pso_excluded_workers = "1"
video_memory = "0.75"
INI
MOCK_CPU="Apple M4 Max" MOCK_MEM=$((36*GB)) MOCK_PCORES=10 MOCK_GPU=32 coldwar_plan_display
coldwar_tune_prefix "$pfx_m4"
grep -q '^texture_quality = "0"' "$pdir_m4/config.ini"
grep -q '^shadow_preset = "2"' "$pdir_m4/config.ini"
grep -q '^mesh_quality = "4"' "$pdir_m4/config.ini"
grep -q '^terrain_filter_quality = "4"' "$pdir_m4/config.ini"
grep -q '^terrain_tile_update_qty = "16"' "$pdir_m4/config.ini"
grep -q '^ssao_technique = "GTAO Medium Quality"' "$pdir_m4/config.ini"
grep -q '^ssr = "1"' "$pdir_m4/config.ini"
grep -q '^volumetric_light_quality = "1"' "$pdir_m4/config.ini"
grep -q '^worker_threads = "7"' "$pdir_m4/config.ini"
grep -q '^pso_excluded_workers = "2"' "$pdir_m4/config.ini"
grep -q '^enable_voice = "1"' "$pdir_m4/config.ini"

# 7. Mac-to-Mac cw-v2 migration (M1 Pro 16GB prefix moved to M4 Max 36GB)
pfx_move="$tmp/prefix-move"
pdir_move="$pfx_move/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_move"
cat > "$pdir_move/config.ini" <<'INI'
config_version = "7"
max_fps = "144"
enable_voice = "1"
texture_quality = "2"
shadow_preset = "2"
shadow_filtering = "0"
mesh_quality = "2"
texture_filter = "2"
terrain_filter_quality = "2"
terrain_tile_update_qty = "8"
ssao_technique = "Disabled"
ssr = "0"
volumetric_light_quality = "0"
aa_technique = "NVIDIA DLSS"
worker_threads = "6"
pso_excluded_workers = "1"
video_memory = "0.60"
INI
coldwar_plan_display
coldwar_tune_prefix "$pfx_move"
sed -i '' 's/^max_fps = "0"/max_fps = "144"/' "$pdir_move/config.ini"
sed -i '' 's/^enable_voice = "0"/enable_voice = "1"/' "$pdir_move/config.ini"
sed -i '' 's/^mesh_quality = "2"/mesh_quality = "3"/' "$pdir_move/config.ini"
sed -i '' 's/^video_memory = "0.60"/video_memory = "0.6"/' "$pdir_move/config.ini"

MOCK_CPU="Apple M4 Max" MOCK_MEM=$((36*GB)) MOCK_PCORES=10 MOCK_GPU=32 coldwar_plan_display
coldwar_tune_prefix "$pfx_move"
grep -q '^texture_quality = "0"' "$pdir_move/config.ini"
grep -q '^shadow_preset = "0"' "$pdir_move/config.ini"
grep -q '^mesh_quality = "3"' "$pdir_move/config.ini"
grep -q '^ssao_technique = "GTAO Medium Quality"' "$pdir_move/config.ini"
grep -q '^worker_threads = "7"' "$pdir_move/config.ini"
grep -q '^video_memory = "0.75"' "$pdir_move/config.ini"
grep -q '^max_fps = "144"' "$pdir_move/config.ini"
grep -q '^enable_voice = "1"' "$pdir_move/config.ini"

# 8. Symlink safety: never modify symlinked config.ini, stamp, Documents, or WINEPREFIX
coldwar_plan_display
outside="$tmp/outside.ini"
printf 'config_version = "7"\nrtx_ao = "On"\n' > "$outside"
rm -f "$cfg"
ln -s "$outside" "$cfg"
coldwar_tune_prefix "$pfx"
grep -q '^rtx_ao = "On"' "$outside"

pfx_link="$tmp/prefix-symlink"
pfx_real="$tmp/prefix-target"
pdir_real="$pfx_real/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_real"
printf 'config_version = "7"\nrtx_ao = "On"\n' > "$pdir_real/config.ini"
ln -s "$pfx_real" "$pfx_link"
coldwar_tune_prefix "$pfx_link"
grep -q '^rtx_ao = "On"' "$pdir_real/config.ini"

pfx_doc="$tmp/prefix-doclink"
mkdir -p "$pfx_doc/drive_c/users/player"
ln -s "$pfx_real/drive_c/users/player/Documents" "$pfx_doc/drive_c/users/player/Documents"
coldwar_tune_prefix "$pfx_doc"
grep -q '^rtx_ao = "On"' "$pdir_real/config.ini"

# 9. Zero python3 dependency: stock /usr/bin/perl only (works without Xcode CLT)
! grep -qi 'python' "$kit/tools/coldwar-profile.sh"
no_py_bin="$tmp/no-py-bin"
mkdir -p "$no_py_bin"
cat > "$no_py_bin/python3" <<'PYSTUB'
#!/bin/sh
echo "FAIL: python3 must not be invoked by coldwar-profile.sh" >&2
exit 99
PYSTUB
chmod +x "$no_py_bin/python3"
pfx_nopy="$tmp/pfx-nopy"
pdir_nopy="$pfx_nopy/drive_c/users/player/Documents/Call Of Duty Black Ops Cold War/player"
mkdir -p "$pdir_nopy"
printf 'config_version = "7"\r\nrtx_ao = "On"\r\nfullscreen_mode = "0"\r\naa_technique = "SMAA 1x"\r\n' > "$pdir_nopy/config.ini"
PATH="$no_py_bin:$PATH" coldwar_plan_display
PATH="$no_py_bin:$PATH" coldwar_tune_prefix "$pfx_nopy"
grep -q '^rtx_ao = "Off"' "$pdir_nopy/config.ini"
grep -q '^fullscreen_mode = "2"' "$pdir_nopy/config.ini"
grep -q '^aa_technique = "NVIDIA DLSS"' "$pdir_nopy/config.ini"
test -f "$pdir_nopy/.sil-coldwar-hw-sig"

echo "PASS Cold War Apple Silicon matrix, display planner, config migration, symlink safety, and stock-Perl zero-python3 checks"
