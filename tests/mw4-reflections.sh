#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kit=${KIT:-$PWD/kit}
sed -n '/^# MW4_TUNE_PERL_BEGIN$/,/^# MW4_TUNE_PERL_END$/p' "$kit/mw4.sh" > "$tmp/tune.pl"
test -s "$tmp/tune.pl"

# Shadow python3 with a failing stub to prove reflection/profile tuning needs zero Xcode CLT.
mkdir -p "$tmp/noclt"
cat > "$tmp/noclt/python3" <<'SH'
#!/bin/sh
echo "FAIL: python3 must not be invoked by MW4 config tuner" >&2
exit 99
SH
chmod +x "$tmp/noclt/python3"

p="$tmp/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
mkdir -p "$p"
cfg="$p/s.1.0.cod26.txt"
cat > "$cfg" <<'CFG'
ReflectionProbeRelighting@0;42543;9045 = 1 // 1 to 4
ReflectionProbeHalfResolution@0;57752;48403 = true
TextureQuality@0;61129;7764 = 0 // user preference
DLSSPerfModeMP@0;27441;8284 = Balanced
CFG
cp "$cfg" "$tmp/original"
cp "$cfg" "$cfg.bak"

tune() {
    local refl=$1 pt=$2 tier=${3:-1} chip=${4:-1} ram=${5:-16} gpu=${6:-16}
    PATH="$tmp/noclt:/usr/bin:/bin" MW4_REFLECTION_STAGES="$refl" \
      /usr/bin/perl "$tmp/tune.pl" "$tmp" 1920 1080 "$ram" "$gpu" 8 "$tier" "$chip" 1 1 0 "$pt"
}

# Opt-out and invalid reflection stage values leave existing settings untouched.
tune "" 0
cmp "$cfg" "$tmp/original"
tune 4 0
cmp "$cfg" "$tmp/original"

# Stamped v6 prefix: toggling MW4_REFLECTION_STAGES updates only ReflectionProbeRelighting.
echo 'mw4-v6:M1:16g:16g:s160:t1:8p:w6:v0.550000' > "$tmp/.sil-mw4-preset-v6"
tune 2 1
sed 's/ = 1 / = 2 /' "$tmp/original" > "$tmp/expected"
cmp "$cfg" "$tmp/expected"
cmp "$cfg.bak" "$tmp/original"
tune "" 1
cmp "$cfg" "$tmp/expected"
tune 1 1
cmp "$cfg" "$tmp/original"
echo 'PASS MW4 reflection stages, preserved graphics and backup, v6 stamp, opt-out and restore (zero python3)'

# v3 -> v6 migration upgrades untouched ReflectionProbeRelighting=1 -> 2 while preserving custom TextureQuality=0.
rm -f "$tmp/.sil-mw4-preset-v6"
echo 'mw4-v3:M1:16g:16g:s160:t1:8p:w6:v0.550000' > "$tmp/.sil-mw4-preset-v3"
cp "$tmp/original" "$cfg"
tune "" 1
grep -qx 'ReflectionProbeRelighting@0;42543;9045 = 2 // 1 to 4' "$cfg"
grep -qx 'TextureQuality@0;61129;7764 = 0 // user preference' "$cfg"
grep -qx 'mw4-v6:M1:16g:16g:s160:t1:8p:w6:v0.550000' "$tmp/.sil-mw4-preset-v6"
rm -f "$tmp/.sil-mw4-preset-v3"
echo 'PASS MW4 v3->v6 migration upgrades untouched ReflectionProbeRelighting 1->2 while preserving custom graphics'

# v4 -> v6 and v5 -> v6 migrations preserve ReflectionProbeRelighting=2 and custom graphics while updating stamp to v6.
for oldv in v4 v5; do
  rm -f "$tmp/.sil-mw4-preset-v6"
  echo "mw4-${oldv}:M1:16g:16g:s160:t1:8p:w6:v0.550000" > "$tmp/.sil-mw4-preset-${oldv}"
  cp "$tmp/expected" "$cfg"
  tune "" 1
  grep -qx 'ReflectionProbeRelighting@0;42543;9045 = 2 // 1 to 4' "$cfg"
  grep -qx 'TextureQuality@0;61129;7764 = 0 // user preference' "$cfg"
  grep -qx 'mw4-v6:M1:16g:16g:s160:t1:8p:w6:v0.550000' "$tmp/.sil-mw4-preset-v6"
  rm -f "$tmp/.sil-mw4-preset-${oldv}"
done
echo 'PASS MW4 v4/v5->v6 migrations preserve ReflectionProbeRelighting=2 and custom graphics'

# Audio preset + custom volume preserved across hardware upgrades; 16 GB low-RAM guard
# keeps ReflectionProbeHalfResolution=true on Tier 2, while >=24 GB Tier 2 upgrades to false.
mkdir -p "$p/player"
audio="$p/player/g.cod26.1.0.l.txt"
echo 'Volume@0;54363;21371 = 0.400000' > "$audio"
tune "" 1
grep -qx 'Volume@0;54363;21371 = 1.000000' "$audio"
echo 'Volume@0;54363;21371 = 0.250000' > "$audio"
cp "$audio" "$tmp/custom-audio"

# Hardware change to M4 16 GB Tier 2 (low-RAM guard <=20 GB keeps half-res reflections true).
tune "" 1 2 4 16 20
grep -qx 'mw4-v6:M4:16g:20g:s320:t2:8p:w6:v0.550000' "$tmp/.sil-mw4-preset-v6"
grep -qx 'ReflectionProbeHalfResolution@0;57752;48403 = true' "$cfg"
cmp "$audio" "$tmp/custom-audio"

# Hardware change to M4 24 GB Tier 2 upgrades untouched half-res reflections to false.
tune "" 1 2 4 24 20
grep -qx 'mw4-v6:M4:24g:20g:s320:t2:8p:w6:v0.620000' "$tmp/.sil-mw4-preset-v6"
grep -qx 'ReflectionProbeHalfResolution@0;57752;48403 = false' "$cfg"
cmp "$audio" "$tmp/custom-audio"
echo 'PASS MW4 initial audio preset, custom volume, 16 GB half-res guard, and 24 GB Tier 2 upgrade'

# Launch-1 pre-seed defaults ReflectionProbeRelighting=2 and honors explicit MW4_REFLECTION_STAGES=1.
fresh="$tmp/fresh-refl"
mkdir -p "$fresh/drive_c/users/player"
PATH="$tmp/noclt:/usr/bin:/bin" MW4_REFLECTION_STAGES="" \
  /usr/bin/perl "$tmp/tune.pl" "$fresh" 1920 1080 16 16 8 1 1 1 1 auto 1
grep -qx 'ReflectionProbeRelighting@0;42543;9045 = 2' \
  "$fresh/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"

fresh1="$tmp/fresh-refl-1"
mkdir -p "$fresh1/drive_c/users/player"
PATH="$tmp/noclt:/usr/bin:/bin" MW4_REFLECTION_STAGES=1 \
  /usr/bin/perl "$tmp/tune.pl" "$fresh1" 1920 1080 16 16 8 1 1 1 1 auto 1
grep -qx 'ReflectionProbeRelighting@0;42543;9045 = 1' \
  "$fresh1/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"
echo 'PASS MW4 Launch-1 pre-seed defaults ReflectionProbeRelighting=2 and honors explicit MW4_REFLECTION_STAGES=1'
