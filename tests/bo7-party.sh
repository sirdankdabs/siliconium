#!/bin/bash
# Test the actual Play and cleanup branches in a sandbox. No game or Wine required.
set -euo pipefail
kit=${1:-"$(cd "$(dirname "$0")/../kit" && pwd)"}
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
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
 sed -n '/^  local dm_pid=/,/^  trap cleanup_native_display EXIT INT TERM/p' "$kit/bo7-kronos.sh"
 sed -n '/^  local session_log=/,/^  return 0$/p' "$kit/bo7-kronos.sh"
 echo '}'
} > "$home/run.sh"
. "$home/run.sh"
fg_label=off target_res=none chip_gen=0 mem_gb=0 gpu_cores=0 gpu_tier=0 pcores=0 D3DM_ENABLE_METALFX=0 dm_bin="" fg_mode=off
use_launcher=1
run_test
set -- "$bo7_logs"/party/*.txt
test -f "$1"
grep -q 'observed join.queued' "$1"
grep -q 'network.code=10060' "$1"
grep -q 'monitor stop' "$1"
! grep -Eq 'PrivateName|hidden|Token|/Users/|Game with spaces' "$1" || exit 1
echo "PASS Play, captured events, cleanup, privacy"
touch "$home/bo7-party.off"
run_test
rm "$home/bo7-party.off"
use_launcher=0
run_test
set -- "$bo7_logs"/party/*.txt
test "$#" = 1
echo "PASS disabled and offline"
