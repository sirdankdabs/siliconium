#!/bin/bash
# Test the actual Play and cleanup branches in a sandbox. No game or Wine required.
set -euo pipefail
kit=${1:-"$(cd "$(dirname "$0")/../kit" && pwd)"}
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
# Exercise the same preset writer as both launch paths, with synthetic profiles.
sed -n '/^bo7_tune_profiles() {/,/^}/p' "$kit/bo7-kronos.sh" > "$home/preset.sh"
. "$home/preset.sh"
for engine in native crossarch; do
  pfx="$home/$engine prefix"
  players="$pfx/drive_c/users/test/AppData/Local/Activision/Call of Duty/players"
  cfg="$players/s.1.0.cod25.txt0"
  audio="$players/123/g.cod25.1.0.l.txt0"
  stamp="$pfx/.sil-bo7-native-preset-v3"
  mkdir -p "$players/123"
  if [ "$engine" = native ]; then
    scale=0.380000 terrain=Low fg=false legacy=""
    preset(){ bo7_tune_profiles "$pfx" "$@" native; }
  else
    scale=0.480000 terrain="Very Low" fg=true legacy=" engine=crossarch"
    preset(){ bo7_tune_profiles "$pfx" "$@" crossarch 1 1 auto; }
  fi
  # A missing config must not mark the preset as applied.
  preset 1920 1080 16 16 8 1 1
  test ! -e "$stamp"
  cat > "$cfg" <<'CFG'
Resolution@0 = 800x600
VideoMemoryScaleMP@0 = 0.300000
TextureQuality@0 = 9
RendererWorkerCount@0 = 1 // workers
TerrainQuality@0 = Medium
DLSSPerfModeMP@0 = Balanced
DLSSFrameGeneration@0 = true
ShadowQuality@0 = Medium
VRS@0 = true
CFG
  cp "$cfg" "$cfg.bak"
  cp "$cfg" "$pfx/original"
  echo "Volume@0 = 0.300000" > "$audio"
  preset 1920 1080 16 16 8 1 1
  grep -Fxq "VideoMemoryScaleMP@0 = $scale" "$cfg"
  grep -Fxq "TerrainQuality@0 = $terrain" "$cfg"
  grep -Fxq 'RendererWorkerCount@0 = 6 // workers' "$cfg"
  grep -Fxq 'Volume@0 = 1.000000' "$audio"
  grep -Fxq 'DLSSFrameGeneration@0 = false' "$cfg"
  grep -Fxq 'VRS@0 = false' "$cfg"

  # Custom graphics, resolution and audio survive a monitor change and a move.
  sed 's/ShadowQuality@0 = .*/ShadowQuality@0 = High/;s/TextureQuality@0 = .*/TextureQuality@0 = 1/' "$cfg" > "$pfx/custom"
  cp "$pfx/custom" "$cfg"
  echo 'Volume@0 = 0.250000' > "$audio"
  cp "$stamp" "$pfx/saved"
  preset 2560 1440 16 16 8 1 1
  cmp "$pfx/custom" "$cfg"
  cmp "$pfx/saved" "$stamp"
  preset 2560 1440 64 40 12 3 4
  grep -Fxq 'VideoMemoryScaleMP@0 = 0.750000' "$cfg"
  grep -Fxq 'RendererWorkerCount@0 = 8 // workers' "$cfg"
  grep -Fxq 'TerrainQuality@0 = High' "$cfg"
  grep -Fxq 'DLSSPerfModeMP@0 = Maximum Quality' "$cfg"
  grep -Fxq "DLSSFrameGeneration@0 = $fg" "$cfg"
  grep -Fxq 'Resolution@0 = 1920x1080' "$cfg"
  grep -Fxq 'ShadowQuality@0 = High' "$cfg"
  grep -Fxq 'TextureQuality@0 = 1' "$cfg"
  grep -Fxq 'Volume@0 = 0.250000' "$audio"
  grep -q 'chip_gen=4 gpu_tier=3' "$stamp"

  # Old v3 records identify RAM and CPU but lack GPU generation/tier.
  echo "res=2560x1440 mem_gb=64 gpu_cores=40 pcores=12$legacy" > "$stamp"
  preset 1920 1080 16 16 8 1 1
  grep -Fxq "VideoMemoryScaleMP@0 = $scale" "$cfg"
  grep -Fxq 'RendererWorkerCount@0 = 6 // workers' "$cfg"
  grep -Fxq 'DLSSPerfModeMP@0 = Maximum Quality' "$cfg"
  grep -q 'chip_gen=1 gpu_tier=1' "$stamp"

  # A deliberately empty migration marker preserves every optional setting.
  : > "$stamp"
  cp "$cfg" "$pfx/migrated"
  preset 2560 1440 64 40 12 3 4
  test ! -s "$stamp"
  cmp "$pfx/migrated" "$cfg"
  cmp "$pfx/original" "$cfg.bak"
  grep -Fxq 'Volume@0 = 0.250000' "$audio"
  echo "PASS $engine hardware, monitor, preferences and migrated presets"
done
bo7_logs="$home/logs/bo7-kronos"
bo7_dir="$home/Game with spaces"
cod25_root="$bo7_dir/cod25"
mkdir -p "$bo7_logs" "$cod25_root"
touch "$cod25_root/cod25-cod.exe"
WINELOADER="$home/fake-wine"
WINESERVER=/usr/bin/true
cat > "$WINELOADER" <<'MOCK'
#!/bin/bash
if [[ "$1" = sc ]]; then exit 0; fi
sleep 1
echo "cbl: join PrivateName: join_session queued ok"
echo "X-Kronos-Token: hidden"
echo 'WSAGetLastError() = 10060'
sleep 1
MOCK
chmod 700 "$WINELOADER"
bo7_gptk4_installed_version(){ echo "D3DMetal-4.0b4"; }
step(){ :; }
die(){ echo "$*" >&2;exit 1; }
# Do not see other live games in the wait loop.
ps(){ :; }
pkill(){ return 1; }
pgrep(){ return 1; }
{
 echo 'run_test(){'
 sed -n '/^bo7_launch_native()/,/^}/p' "$kit/bo7-kronos.sh" | sed -n '/^  local dm_pid=/,/^  trap cleanup_native_display EXIT INT TERM/p' | sed 's|^  local gpctl=.*|  local gpctl=""|'
 sed -n '/^bo7_launch_native()/,/^}/p' "$kit/bo7-kronos.sh" | sed -n '/^  local session_log=/,/^  return 0$/p'
 echo '}'
} > "$home/run.sh"
. "$home/run.sh"
fg_label=off target_res=none chip_gen=0 mem_gb=0 gpu_cores=0 gpu_tier=0 pcores=0 D3DM_ENABLE_METALFX=0 dm_bin="" fg_mode=off
use_launcher=1
run_test
trap 'rm -rf "$home"' EXIT
set -- "$bo7_logs"/party/*.txt
test -f "$1"
grep -q 'observed join.queued' "$1"
grep -q 'network.code=10060' "$1"
grep -q 'monitor stop' "$1"
! grep -Eq 'PrivateName|hidden|Token|/Users/|Game with spaces' "$1" || exit 1
echo "PASS Play, captured events, cleanup, privacy"
touch "$home/bo7-party.off"
run_test
trap 'rm -rf "$home"' EXIT
rm "$home/bo7-party.off"
use_launcher=0
run_test
trap 'rm -rf "$home"' EXIT
set -- "$bo7_logs"/party/*.txt
test "$#" = 1
echo "PASS disabled and offline"
