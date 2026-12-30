#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kit=${KIT:-$PWD/kit}

# 0. Verify kit/mw4.sh has ZERO active python3 invocations (zero Xcode CLT dependency).
if awk '{ s = $0; sub(/#.*/, "", s) } s ~ /python3/ { print NR ": " $0; found=1 } END { exit !found }' "$kit/mw4.sh"; then
  echo "FAIL: kit/mw4.sh still invokes python3" >&2
  exit 1
fi
mkdir -p "$tmp/noclt"
cat > "$tmp/noclt/python3" <<'SH'
#!/bin/sh
echo "FAIL: python3 must not be invoked by MW4 helpers" >&2
exit 99
SH
chmod +x "$tmp/noclt/python3"
echo 'PASS kit/mw4.sh has zero python3 / Xcode CLT dependency'

sed -n '/^# MW4_TUNE_PERL_BEGIN$/,/^# MW4_TUNE_PERL_END$/p' "$kit/mw4.sh" > "$tmp/tune.pl"
test -s "$tmp/tune.pl"

# 1. Run the real /usr/bin/perl config tuner under a shadowed no-CLT PATH (zero python3, never touches real prefix).
PATH="$tmp/noclt:/usr/bin:/bin" /usr/bin/perl - "$tmp" <<'PL'
use strict;
use warnings;
use File::Path qw(make_path remove_tree);
use File::Spec;
use JSON::PP qw(encode_json);

my $tmp = $ARGV[0];
my $tune_pl = "$tmp/tune.pl";

sub read_file {
  my ($p) = @_;
  open(my $fh, '<:raw', $p) or die "open($p): $!";
  local $/;
  my $d = <$fh>;
  close($fh);
  return $d;
}

sub write_file {
  my ($p, $d) = @_;
  open(my $fh, '>:raw', $p) or die "write($p): $!";
  print {$fh} $d or die $!;
  close($fh) or die $!;
}

sub run_tune {
  my ($env_ref, @args) = @_;
  local %ENV = (%ENV, MW4_REFLECTION_STAGES => '', MW4_LIGHTING_GUARD => '1',
                MW4_AIM_INPUT => 'auto', SIL_CONTROLLER_CONNECTED => '0',
                MW4_WORKERS => '', MW4_VRAM_SCALE => '', MW4_RES => '',
                MW4_SHADER_QUALITY => '',
                %$env_ref);
  my $rc = system('/usr/bin/perl', $tune_pl, @args);
  die "tune.pl failed (rc=$rc) args=(@args)\n" if $rc != 0;
}

sub assert_eq {
  my ($got, $want, $msg) = @_;
  die "ASSERT FAILED ($msg): got=[$got] want=[$want]\n" unless defined($got) && $got eq $want;
}

sub assert_true {
  my ($cond, $msg) = @_;
  die "ASSERT FAILED: $msg\n" unless $cond;
}

sub parse_kv {
  my ($raw) = @_;
  my %kv;
  while ($raw =~ /^(?:\xEF\xBB\xBF)?[ \t]*(\w+)\@(\d+)(?:;[^=\r\n]*)?[ \t]*=[ \t]*((?:(?!\/\/)[^\r\n])*?)(?=[ \t]*(?:\/\/[^\r\n]*)?\r?$)/mg) {
    $kv{"$1\@$2"} = $3;
    $kv{$1} = $3 unless exists $kv{$1};
  }
  return \%kv;
}

# --- A. Launch-1 Pre-Seed & sp26-cod.exe Pass-1 Schema Verification ---
{
  my $pfx = "$tmp/fresh-launch1";
  make_path("$pfx/drive_c/users/player");
  run_tune({}, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);

  my $cfg = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt";
  assert_true(-f $cfg, 'Launch-1 pre-seed must create s.1.0.cod26.txt');
  my $raw = read_file($cfg);
  assert_true(substr($raw, 0, 3) ne "\xEF\xBB\xBF", 'pre-seed must have no UTF-8 BOM');
  assert_true($raw !~ /\r/, 'pre-seed uses Unix LF');
  my @lines = split /\n/, $raw, -1;
  assert_eq($lines[0], '1', 'Pass-1 version header line 1 must be 1');
  assert_eq($lines[1], '', 'blank line after version header');
  assert_eq($lines[-1], '', 'file ends with trailing LF');
  for my $i (2 .. $#lines) {
    next if $lines[$i] eq '';
    assert_true($lines[$i] =~ /^[A-Za-z0-9_]+\@[0-9]+;[0-9]+;[0-9]+ = [^\r\n"]+$/,
      "Pass-1 strict token check failed on line $i: [$lines[$i]]");
  }
  assert_true($raw !~ /MaxFpsInGame/, 'Launch-1 pre-seed must NEVER include MaxFpsInGame');
  my $kv = parse_kv($raw);
  for my $pair (
    ['ShaderQuality@0', 'Low'], ['ShadingQuality@0', 'Low'], ['Tessellation@0', '0_Off'],
    ['DxrMode@0', 'Off'], ['DxrMode@1', 'Off'], ['DisableHWChangeDetection@0', 'true'],
    ['DynamicSceneResolution@0', 'false'], ['VRS@0', 'false'], ['HDR@0', 'Off'],
    ['SSRQuality@0', 'Off'], ['SSRQuality@1', 'Off'], ['ScreenSpaceShadowQuality@0', 'Off'],
    ['AmbientLightingQuality@0', 'Off'], ['GPUUploadHeaps@0', 'false'], ['DofEnable@0', 'Off'],
    ['SubdivisionLevel@0', '2'], ['WeatherGridVolumesQuality@0', 'Off'], ['WaterCausticsMode@0', 'Off'],
    ['DxrDenoiser@0', 'Default'], ['DLSSModelUI@0', 'CNN'], ['RecommendedSet@0', 'true'],
    ['WindowMaximized@0', 'false'], ['SkipIntro@1', 'true'],
    ['VideoMemoryScaleMP@0', '0.650000'], ['RendererWorkerCount@0', '5'],
    ['DLSSPerfModeMP@0', 'Balanced'], ['DLSSSharpnessMP@0', '0.300000'], ['DLSSFrameGeneration@0', 'false'],
    ['DLSSFrameGenerationmulti@0', '1'], ['DLSSFrameGenerationmulti@1', '1'],
    ['DLSSFrameGenerationmultiType@0', 'Fixed'],
    ['IntelXeLL@1', 'false'], ['OfflineGameUpdaterUsage@0', 'minimum'],
    ['SustainabilityReduceQualityIdle@0', 'off'], ['SustainabilityReduceQualityIdle@1', 'off'],
    ['DofWeaponDisable@0', 'true'], ['DofWorldDisable@0', 'true'],
    ['DepthOfFieldQuality@0', 'Low'], ['WaterWaveWetness@0', 'false'],
    ['MarksEntsPlayerOnly@0', 'true'], ['BulletImpacts@0', 'true'],
    ['ReflectionProbeRelighting@0', '4'], ['StaticSunshadowClipmapResolution@0', '256'],
    ['WorldStreamingQuality@0', 'High'],
    ['STLodSkip@0', '0'], ['TextureFilter@0', 'aniso 16x'], ['DeferredPhysics@0', 'Low Quality'],
    ['ModelQuality@0', 'Medium Quality'], ['ShadowQuality@0', 'Very_Low'],
    ['ShadowFilteringQuality@0', 'Low'],
    ['TerrainQuality@0', 'Very Low'], ['ParticleQuality@0', 'very low'], ['CorpseLimit@0', '12'],
  ) {
    assert_eq($kv->{$pair->[0]}, $pair->[1], "Launch-1 pre-seed $pair->[0]");
  }
  assert_true(-f "$pfx/.sil-mw4-preset-v9", 'Launch-1 perf_tune=1 must write .sil-mw4-preset-v9');
  assert_true(-f "$pfx/.sil-mw4-thermal-v1", 'Launch-1 perf_tune=1 must write .sil-mw4-thermal-v1');

  # Launch-1 with MW4_PERF_TUNE=0: seeds ONLY always_kv (core + stability guards; ShaderQuality/SubdivisionLevel/Tessellation moved to one-time preset) and does NOT stamp .sil-mw4-preset-v9.
  my $pfx0 = "$tmp/fresh-launch1-optout";
  make_path("$pfx0/drive_c/users/player");
  run_tune({}, $pfx0, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 0, 160);
  my $cfg0 = "$pfx0/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt";
  assert_true(-f $cfg0, 'Launch-1 perf_tune=0 must still pre-seed safety keys');
  my $kv0 = parse_kv(read_file($cfg0));
  assert_eq($kv0->{'DxrMode@0'}, 'Off', 'opt-out pre-seed keeps core DxrMode@0=Off');
  assert_eq($kv0->{'VRS@0'}, 'false', 'opt-out pre-seed keeps core VRS=false');
  assert_true(!exists $kv0->{'ShaderQuality@0'}, 'opt-out pre-seed leaves unblocked ShaderQuality unforced');
  assert_true(!exists $kv0->{'SubdivisionLevel@0'}, 'opt-out pre-seed leaves SubdivisionLevel unforced');
  assert_true(!exists $kv0->{'Tessellation@0'}, 'opt-out pre-seed leaves Tessellation unforced');
  assert_true(!exists $kv0->{'ShadingQuality@0'}, 'opt-out pre-seed leaves demoted ShadingQuality unforced');
  assert_eq($kv0->{'GPUUploadHeaps@0'}, 'false', 'opt-out pre-seed keeps stability guard GPUUploadHeaps=false');
  assert_true(!exists $kv0->{'SSRQuality@0'}, 'opt-out pre-seed leaves demoted SSRQuality unforced');
  assert_true(!exists $kv0->{'WeatherGridVolumesQuality@0'}, 'opt-out pre-seed leaves demoted WeatherGridVolumesQuality unforced');
  assert_true(!exists $kv0->{'WaterCausticsMode@0'}, 'opt-out pre-seed leaves demoted WaterCausticsMode unforced');
  assert_true(!exists $kv0->{'DofEnable@0'}, 'opt-out pre-seed leaves demoted DofEnable unforced');
  assert_true(!exists $kv0->{'AmbientLightingQuality@0'}, 'opt-out pre-seed leaves AmbientLightingQuality unforced');
  assert_true(!exists $kv0->{'ScreenSpaceShadowQuality@0'}, 'opt-out pre-seed leaves ScreenSpaceShadowQuality unforced');
  assert_true(!exists $kv0->{'TextureQuality@0'}, 'opt-out pre-seed omits TextureQuality');
  assert_true(!exists $kv0->{'VideoMemoryScaleMP@0'}, 'opt-out pre-seed omits VideoMemoryScaleMP');
  assert_true(!-e "$pfx0/.sil-mw4-preset-v9", 'opt-out pre-seed must NOT stamp .sil-mw4-preset-v9');

  # Explicit MW4_SHADER_QUALITY (case-insensitive) writes into %always_kv even on MW4_PERF_TUNE=0.
  my $pfx_sq = "$tmp/fresh-launch1-sq";
  make_path("$pfx_sq/drive_c/users/player");
  run_tune({ MW4_SHADER_QUALITY => 'mEdIuM' }, $pfx_sq, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 0, 160);
  my $kv_sq = parse_kv(read_file("$pfx_sq/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"));
  assert_eq($kv_sq->{'ShaderQuality@0'}, 'Medium', 'MW4_SHADER_QUALITY=mEdIuM overrides into always_kv');

  # Launch-1 with MW4_PERF_TUNE=0 AND MW4_LIGHTING_GUARD=0: seeds ONLY core safety keys (VRS/DxrMode locked; GPUUploadHeaps omitted).
  my $pfx00 = "$tmp/fresh-launch1-optout-nolg";
  make_path("$pfx00/drive_c/users/player");
  run_tune({ MW4_LIGHTING_GUARD => '0' }, $pfx00, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 0, 160);
  my $kv00 = parse_kv(read_file("$pfx00/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"));
  assert_eq($kv00->{'VRS@0'}, 'false', 'core VRS stays guarded');
  assert_eq($kv00->{'DxrMode@0'}, 'Off', 'core DxrMode@0 stays guarded');
  assert_true(!exists $kv00->{'ShaderQuality@0'}, 'MW4_LIGHTING_GUARD=0 omits ShaderQuality on opt-out pre-seed');
  assert_true(!exists $kv00->{'ShadingQuality@0'}, 'MW4_LIGHTING_GUARD=0 omits ShadingQuality on opt-out pre-seed');
  assert_true(!exists $kv00->{'GPUUploadHeaps@0'}, 'MW4_LIGHTING_GUARD=0 omits GPUUploadHeaps on opt-out pre-seed');
  assert_true(!exists $kv00->{'SSRQuality@0'}, 'MW4_LIGHTING_GUARD=0 omits SSRQuality on opt-out pre-seed');
  assert_true(!exists $kv00->{'AmbientLightingQuality@0'}, 'MW4_LIGHTING_GUARD=0 omits AmbientLightingQuality on opt-out pre-seed');

  # Symlink safety: symlinked s.1.0.cod26.txt is NEVER written through or stamped.
  my $pfx_sym = "$tmp/fresh-symlink";
  my $pdir_sym = "$pfx_sym/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path($pdir_sym);
  my $outside = "$tmp/outside-config.txt";
  write_file($outside, "VRS\@0;57752;20945 = true\n");
  symlink($outside, "$pdir_sym/s.1.0.cod26.txt") or die $!;
  run_tune({}, $pfx_sym, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  assert_true(-l "$pdir_sym/s.1.0.cod26.txt", 'symlink must remain a symlink');
  assert_eq(read_file($outside), "VRS\@0;57752;20945 = true\n", 'outside target must be untouched');
  assert_true(!-e "$pfx_sym/.sil-mw4-preset-v9", 'symlink cannot consume preset stamp');

  # Existing config in Documents/Call of Duty/players is tuned and prevents duplicate AppData pre-seed.
  my $pfx_doc = "$tmp/docs-only";
  my $doc_p = "$pfx_doc/drive_c/users/player/Documents/Call of Duty/players";
  make_path($doc_p);
  write_file("$doc_p/s.1.0.cod26.txt", "ShaderQuality\@0;19450;7764 = Default\nSubdivisionLevel\@0;36080;58629 = 0\nShadingQuality\@0;14472;11445 = High\nSSRQuality\@0;63075;11445 = High\n");
  run_tune({}, $pfx_doc, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  my $d_kv = parse_kv(read_file("$doc_p/s.1.0.cod26.txt"));
  assert_eq($d_kv->{'ShaderQuality@0'}, 'Low', 'Documents players initial preset sets ShaderQuality=Low');
  assert_eq($d_kv->{'SubdivisionLevel@0'}, '2', 'Documents players initial T1 preset sets SubdivisionLevel=2');
  assert_eq($d_kv->{'ShadingQuality@0'}, 'Low', 'Documents players initial T1 preset sets ShadingQuality=Low');
  assert_eq($d_kv->{'SSRQuality@0'}, 'Off', 'Documents players first-setup preset tunes SSRQuality');
  assert_true(!-e "$pfx_doc/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt",
    'existing Documents config prevents duplicate AppData pre-seed');
  print "PASS Launch-1 pre-seed Pass-1 schema, opt-out, MW4_SHADER_QUALITY, symlink safety, and Documents players support\n";
}

# --- B. Hardened always_kv, MW4_LIGHTING_GUARD=0, ShaderQuality/SubdivisionLevel/Tessellation Persistence, v8/v7/v6/v5/v4/v3/v2->v9 Migration, Session-1->2 ---
for my $case ([1, 16, 16, 8, 1, 160], [5, 24, 20, 12, 2, 380]) {
  my ($chip, $ram, $gpu, $perf, $tier, $score) = @$case;
  my $pfx = "$tmp/M${chip} prefix";
  my $players = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path("$players/player");
  my $live = "$players/s.1.0.cod26.txt";
  my $audio = "$players/player/g.cod26.1.0.l.txt";
  my $stamp9 = "$pfx/.sil-mw4-preset-v9";
  my $profile = "$pfx/.sil-mw4-profile-preset-v1";
  my $vram_str = $ram == 16 ? '0.650000' : '0.700000';
  my $vram_v8  = $ram == 16 ? '0.600000' : '0.680000';
  my $vram_v7  = $ram == 16 ? '0.550000' : '0.620000';
  my $w_str = $perf == 8 ? '5' : '8';
  my $w_v7  = $perf == 8 ? '6' : '8';
  my $sig9 = "mw4-v9:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_str}:v${vram_str}\n";

  my $make_settings = sub {
    my ($vrs, $shader, $shading, $ssr, $sss, $ao, $heaps, $dof, $subdiv, $weather, $caustics, $den, $dlss_m, $rec) = @_;
    return join("\r\n",
      "\xEF\xBB\xBF  \tShaderQuality\@0;19450;7764 = $shader  // one of Default, Medium, Low",
      "  ShadingQuality\@0;14472;11445\t=\t$shading\t // one of Low, High",
      "VRS\@0;57752;20945 = $vrs",
      "SSRQuality\@0;63075;11445 = $ssr // one of Off, Low, Medium, High",
      "SSRQuality\@1;63075;43096 = $ssr // one of Off, Low, Medium, High",
      "ScreenSpaceShadowQuality\@0;42742;43096 = $sss // one of Off, Low, High",
      "AmbientLightingQuality\@0;20439;58629 = $ao // one of Off, Low, Medium, High, Ultra",
      "GPUUploadHeaps\@0;57752;20945 = $heaps",
      "DofEnable\@0;29449;43096 = $dof // one of Off, On, Script",
      "SubdivisionLevel\@0;36080;58629 = $subdiv // 0 to 8",
      "WeatherGridVolumesQuality\@0;38459;58629 = $weather // one of Off, Low, Medium, High, Ultra",
      "WaterCausticsMode\@0;41499;11445 = $caustics // one of Off, Low Quality, High Quality",
      "DxrDenoiser\@0;6377;7764 = $den // one of Default, FSR Ray Regeneration, DLSS Ray Reconstruction",
      "DLSSModelUI\@0;51058;48403 = $dlss_m // one of CNN, TRANSFORMER",
      "RecommendedSet\@0;57752;48403 = $rec",
      "Resolution\@0;56178;35888 = 1600x900",
      "TextureQuality\@0;61129;7764 = 2 // user preference",
      "DLSSFrameGeneration\@0;57752;48403 = " . ($tier == 1 ? 'true' : 'false'),
      "ReflectionProbeRelighting\@0;42543;9045 = 1",
      "VideoMemoryScaleMP\@0;59710;7707 = 0.480000",
      "ShaderQualityOverride\@0;19450;7764 = Default",
      "OtherShadingQuality\@0;14472;11445 = High",
      "DxrMode\@10;123;456 = keep",
      "// ShaderQuality\@0;19450;7764 = Default",
      "CustomSetting\@0;123;456 = keep",
    );
  };

  write_file($stamp9, $sig9);
  write_file($profile, "mw4-profile-v1:M1:16g:16g:t1:8p\n");
  write_file($audio, "Volume\@0;54363;21371 = 0.250000\r\n");
  my $broken = $make_settings->('true','Medium','High','High','High','High','true','On','4','Ultra','High Quality','DLSS Ray Reconstruction','TRANSFORMER','false');
  # On stamped v9 prefixes, ShaderQuality + SubdivisionLevel + ShadingQuality + SSR/Weather/Caustics/DoF/AO/SSS
  # persist across launches, while @always_core (VRS=false) and the 4 stability guards (GPUUploadHeaps,
  # DxrDenoiser, DLSSModelUI, RecommendedSet) stay locked.
  my $repaired = $make_settings->('false','Medium','High','High','High','High','false','On','4','Ultra','High Quality','Default','CNN','true');
  # Under MW4_LIGHTING_GUARD=0, ONLY @always_core (VRS=false) stays locked; the 4 stability guards relax.
  my $core_only = $make_settings->('false','Medium','High','High','High','High','true','On','4','Ultra','High Quality','DLSS Ray Reconstruction','TRANSFORMER','false');

  write_file("$live.bak", $broken);
  write_file("$live.tmp", $broken);
  write_file("$players/s.1.0.cod25.txt", $broken);
  my $unrelated = "$players/player/s.1.0.cod26.txt";
  write_file($unrelated, $broken);

  for my $tune (1, 0) {
    write_file($live, $broken);
    run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', $tune, $score);
    assert_eq(read_file($live), $repaired, "M$chip tune=$tune hardened always_kv repair (ShaderQuality/SubdivisionLevel/ShadingQuality/SSR/Weather/Caustics/DoF/AO/SSS preserved)");
    assert_eq(read_file("$live.bak"), $broken, "M$chip .bak untouched");
    assert_eq(read_file("$live.tmp"), $broken, "M$chip .tmp untouched");
    assert_eq(read_file("$players/s.1.0.cod25.txt"), $broken, "M$chip cod25 untouched");
    assert_eq(read_file($unrelated), $broken, "M$chip nested s.1.0 untouched");
    assert_eq(read_file($audio), "Volume\@0;54363;21371 = 0.250000\r\n", "M$chip audio untouched");

    # Zero redundant writes on relaunch.
    utime(1000000000, 1000000000, $live);
    my @b = stat($live);
    run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', $tune, $score);
    my @a = stat($live);
    assert_true($b[1] == $a[1] && $b[9] == $a[9], "M$chip tune=$tune must not rewrite unchanged config");
  }

  # Explicit MW4_SHADER_QUALITY overrides ShaderQuality on stamped v9 prefix (case-insensitive; invalid ignored).
  run_tune({ MW4_SHADER_QUALITY => 'LOW' }, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'ShaderQuality@0'}, 'Low', "M$chip MW4_SHADER_QUALITY=LOW applies");
  run_tune({ MW4_SHADER_QUALITY => 'default' }, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'ShaderQuality@0'}, 'Default', "M$chip MW4_SHADER_QUALITY=default applies");
  run_tune({ MW4_SHADER_QUALITY => 'bogus' }, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'ShaderQuality@0'}, 'Default', "M$chip invalid MW4_SHADER_QUALITY ignored");

  # MW4_LIGHTING_GUARD=0 relaxes stability guards while keeping core VRS=false locked.
  write_file($live, $broken);
  run_tune({ MW4_LIGHTING_GUARD => '0' }, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(read_file($live), $core_only, "M$chip MW4_LIGHTING_GUARD=0 relaxes stability guards while locking core VRS=false");

  # Non-destructive one-time v8 -> v9 migration: repairs ALL Wave 2 visual/FPS defaults without clobbering custom edits.
  unlink($stamp9);
  my $legacy8 = "$pfx/.sil-mw4-preset-v8";
  write_file($legacy8, "mw4-v8:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_str}:v${vram_v8}\n");
  my $v8_raw = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Default // one of Default, Medium, Low",
    "ShadingQuality\@0;14472;11445 = " . ($tier >= 2 && $ram >= 24 ? 'High' : 'Low') . " // one of Low, High",
    "SubdivisionLevel\@0;36080;58629 = 0 // 0 to 8",
    "Tessellation\@0;27349;11445 = 0_Off // one of 0_Off, 1_Near, 2_All",
    "WeatherGridVolumesQuality\@0;38459;58629 = Low // one of Off, Low, Medium, High, Ultra",
    "SSRQuality\@0;63075;11445 = Low // one of Off, Low, Medium, High",
    "SSRQuality\@1;63075;43096 = Low // one of Off, Low, Medium, High",
    "AmbientLightingQuality\@0;20439;58629 = " . ($tier == 1 ? 'Low' : 'Medium') . " // one of Off, Low, Medium, High, Ultra",
    "ScreenSpaceShadowQuality\@0;42742;43096 = Low // one of Off, Low, High",
    "DofEnable\@0;29449;43096 = Script // one of Off, On, Script",
    "DofWorldDisable\@0;57752;48403 = false",
    "SustainabilityReduceQualityIdle\@0;44449;11445 = full // one of off, min, full",
    "SustainabilityReduceQualityIdle\@1;51018;9045 = 30 seconds // one of off, 10 minutes, 5 minutes, 1 minute, 30 seconds",
    "ReflectionProbeRelighting\@0;42543;9045 = 2 // 1 to 4",
    "ReflectionProbeHalfResolution\@0;57752;48403 = false",
    "ShadowFilteringQuality\@0;43900;43096 = " . ($tier == 1 ? 'Medium' : 'Low') . " // one of Low, Medium, High, Ultra",
    "VolumetricQuality\@0;4276;43096 = QUALITY_LOW // one of QUALITY_LOW, QUALITY_MEDIUM, QUALITY_HIGH",
    "VolumetricQuality\@1;4276;58629 = QUALITY_LOW // one of QUALITY_LOW, QUALITY_MEDIUM, QUALITY_HIGH",
    "StaticSunshadowClipmapResolution\@0;21851;46253 = " . ($tier == 1 ? '512' : '1024'),
    "VideoMemoryScaleMP\@0;59710;7707 = ${vram_v8}",
    "Resolution\@0;56178;35888 = 1600x900",
    "MaxFpsInGame\@0;13305;58861 = 250",
  );
  write_file($live, $v8_raw);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m8 = parse_kv(read_file($live));
  assert_eq($m8->{'ShaderQuality@0'}, 'Low', "M$chip v8->v9 repairs legacy ShaderQuality Default->Low");
  assert_eq($m8->{'ShadingQuality@0'}, 'Low', "M$chip v8->v9 sets ShadingQuality=Low across all tiers");
  assert_eq($m8->{'SubdivisionLevel@0'}, ($tier >= 2 && $ram >= 24 ? '3' : '2'), "M$chip v8->v9 restores SubdivisionLevel");
  assert_eq($m8->{'Tessellation@0'}, ($tier >= 2 && $ram >= 24 ? '1_Near' : '0_Off'), "M$chip v8->v9 updates Tessellation");
  assert_eq($m8->{'WeatherGridVolumesQuality@0'}, 'Off', "M$chip v8->v9 repairs WeatherGridVolumesQuality Low->Off");
  assert_eq($m8->{'SSRQuality@0'}, 'Off', "M$chip v8->v9 repairs SSRQuality\@0 Low->Off");
  assert_eq($m8->{'SSRQuality@1'}, 'Off', "M$chip v8->v9 repairs SSRQuality\@1 Low->Off");
  assert_eq($m8->{'AmbientLightingQuality@0'}, ($tier == 1 ? 'Off' : 'Medium'), "M$chip v8->v9 updates AmbientLightingQuality");
  assert_eq($m8->{'ScreenSpaceShadowQuality@0'}, ($tier == 1 ? 'Off' : 'Low'), "M$chip v8->v9 updates ScreenSpaceShadowQuality");
  assert_eq($m8->{'DofEnable@0'}, 'Off', "M$chip v8->v9 repairs DofEnable Script->Off");
  assert_eq($m8->{'DofWorldDisable@0'}, 'true', "M$chip v8->v9 repairs DofWorldDisable false->true");
  assert_eq($m8->{'SustainabilityReduceQualityIdle@0'}, 'off', "M$chip v8->v9 disables idle eco \@0");
  assert_eq($m8->{'SustainabilityReduceQualityIdle@1'}, 'off', "M$chip v8->v9 disables idle eco \@1");
  assert_eq($m8->{'ReflectionProbeRelighting@0'}, '4', "M$chip v8->v9 migrates ReflectionProbeRelighting 2->4");
  assert_eq($m8->{'ReflectionProbeHalfResolution@0'}, ($tier == 1 ? 'true' : 'false'), "M$chip v8->v9 repairs ReflectionProbeHalfResolution");
  assert_eq($m8->{'ShadowFilteringQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'Medium' : 'Low'), "M$chip v8->v9 updates ShadowFilteringQuality");
  assert_eq($m8->{'VolumetricQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'QUALITY_MEDIUM' : 'QUALITY_LOW'), "M$chip v8->v9 updates VolumetricQuality\@0");
  assert_eq($m8->{'VolumetricQuality@1'}, ($tier >= 2 && $ram >= 24 ? 'QUALITY_MEDIUM' : 'QUALITY_LOW'), "M$chip v8->v9 updates VolumetricQuality\@1");
  assert_eq($m8->{'StaticSunshadowClipmapResolution@0'}, ($tier == 1 ? '256' : '512'), "M$chip v8->v9 updates StaticSunshadowClipmapResolution");
  assert_eq($m8->{'VideoMemoryScaleMP@0'}, $vram_str, "M$chip v8->v9 updates VideoMemoryScaleMP");
  assert_eq($m8->{'Resolution@0'}, '1600x900', "M$chip v8->v9 preserves custom Resolution");
  assert_eq($m8->{'MaxFpsInGame@0'}, '250', "M$chip v8->v9 preserves MaxFpsInGame");
  assert_eq(read_file($stamp9), $sig9, "M$chip v8->v9 writes v9 stamp");
  # 16 GB prefix carrying legacy v7 VideoMemoryScaleMP=0.550000 under a v8 stamp also repairs cleanly to 0.650000.
  if ($ram == 16) {
    unlink($stamp9);
    (my $v8_from_v7_vram = $v8_raw) =~ s/VideoMemoryScaleMP\@0;59710;7707 = ${vram_v8}/VideoMemoryScaleMP\@0;59710;7707 = 0.550000/;
    write_file($live, $v8_from_v7_vram);
    run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
    assert_eq(parse_kv(read_file($live))->{'VideoMemoryScaleMP@0'}, '0.650000', "M$chip 16GB v8->v9 repairs legacy 0.550000->0.650000");
  }
  # Custom non-legacy values on v8 must NEVER be overwritten during v8 -> v9 migration;
  # explicit MW4_SHADER_QUALITY still overrides cleanly during migration.
  unlink($stamp9);
  my $v8_custom = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Medium // one of Default, Medium, Low",
    "SubdivisionLevel\@0;36080;58629 = 4 // 0 to 8",
    "Tessellation\@0;27349;11445 = 2_All // one of 0_Off, 1_Near, 2_All",
    "WeatherGridVolumesQuality\@0;38459;58629 = Medium // one of Off, Low, Medium, High, Ultra",
    "SSRQuality\@0;63075;11445 = High // one of Off, Low, Medium, High",
    "SustainabilityReduceQualityIdle\@1;51018;9045 = 10 minutes // one of off, 10 minutes, 5 minutes, 1 minute, 30 seconds",
    "ReflectionProbeRelighting\@0;42543;9045 = 3 // 1 to 4",
    "ShadowFilteringQuality\@0;43900;43096 = High // one of Low, Medium, High, Ultra",
  );
  write_file($live, $v8_custom);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m8c = parse_kv(read_file($live));
  assert_eq($m8c->{'ShaderQuality@0'}, 'Low', "M$chip v8->v9 repairs legacy ShaderQuality Medium->Low when MW4_SHADER_QUALITY unset");
  assert_eq($m8c->{'SubdivisionLevel@0'}, '4', "M$chip v8->v9 preserves custom SubdivisionLevel=4");
  assert_eq($m8c->{'Tessellation@0'}, '2_All', "M$chip v8->v9 preserves custom Tessellation=2_All");
  assert_eq($m8c->{'WeatherGridVolumesQuality@0'}, 'Medium', "M$chip v8->v9 preserves custom Weather=Medium");
  assert_eq($m8c->{'SSRQuality@0'}, 'High', "M$chip v8->v9 preserves custom SSR=High");
  assert_eq($m8c->{'SustainabilityReduceQualityIdle@1'}, '10 minutes', "M$chip v8->v9 preserves custom Sustainability\@1=10 minutes");
  assert_eq($m8c->{'ReflectionProbeRelighting@0'}, '3', "M$chip v8->v9 preserves custom ReflectionProbeRelighting=3");
  assert_eq($m8c->{'ShadowFilteringQuality@0'}, 'High', "M$chip v8->v9 preserves custom ShadowFilteringQuality=High");
  # Explicit MW4_SHADER_QUALITY=medium is NEVER broken by v8 -> v9 migration.
  unlink($stamp9);
  write_file($live, $v8_custom);
  run_tune({ MW4_SHADER_QUALITY => 'medium' }, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'ShaderQuality@0'}, 'Medium', "M$chip v8->v9 respects explicit MW4_SHADER_QUALITY=medium");
  unlink($legacy8);

  # Non-destructive one-time v7 -> v9 migration: re-hardens untouched WeatherGridVolumesQuality Low->Off,
  # unblocks ShaderQuality Low->Default, upgrades DLSSSharpnessMP 0.000000->0.300000, raises T1b/T2 DLSSPerfModeMP,
  # upgrades T2 >=24 GB lighting, fixes 8P workers 6->5, and updates VideoMemoryScaleMP while preserving custom edits.
  unlink($stamp9);
  my $legacy7 = "$pfx/.sil-mw4-preset-v7";
  write_file($legacy7, "mw4-v7:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_v7}:v${vram_v7}\n");
  my $v7_raw = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Low",
    "ShadingQuality\@0;14472;11445 = Low",
    "WeatherGridVolumesQuality\@0;38459;58629 = Low // one of Off, Low, Medium, High, Ultra",
    "SSRQuality\@0;63075;11445 = Off // one of Off, Low, Medium, High",
    "SSRQuality\@1;63075;43096 = Off // one of Off, Low, Medium, High",
    "AmbientLightingQuality\@0;20439;58629 = Low // one of Off, Low, Medium, High, Ultra",
    "ShadowQuality\@0;3981;58629 = " . ($tier == 1 ? 'Very_Low' : 'Low'),
    "TerrainQuality\@0;36295;58629 = " . ($tier == 1 ? 'Very Low' : 'Medium'),
    "DLSSPerfModeMP\@0;27441;8284 = " . ($tier == 1 ? 'Maximum Performance' : 'Balanced'),
    "DLSSSharpnessMP\@0;14317;40397 = 0.000000 // 0.000000 to 1.000000",
    "RendererWorkerCount\@0;51989;59387 = ${w_v7}",
    "VideoMemoryScaleMP\@0;59710;7707 = ${vram_v7}",
    "Resolution\@0;56178;35888 = 1600x900",
    "MaxFpsInGame\@0;13305;58861 = 250",
  );
  write_file($live, $v7_raw);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m7 = parse_kv(read_file($live));
  assert_eq($m7->{'ShaderQuality@0'}, 'Low', "M$chip v7->v9 keeps ShaderQuality=Low default");
  assert_eq($m7->{'WeatherGridVolumesQuality@0'}, 'Off', "M$chip v7->v9 re-hardens untouched WeatherGridVolumesQuality Low->Off");
  assert_eq($m7->{'ShadingQuality@0'}, 'Low', "M$chip v7->v9 keeps ShadingQuality=Low across all tiers");
  assert_eq($m7->{'AmbientLightingQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'Medium' : 'Off'), "M$chip v7->v9 updates AO");
  assert_eq($m7->{'ShadowQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'Medium' : 'Very_Low'), "M$chip v7->v9 updates ShadowQuality");
  assert_eq($m7->{'TerrainQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'High' : 'Very Low'), "M$chip v7->v9 updates TerrainQuality");
  assert_eq($m7->{'DLSSPerfModeMP@0'}, ($tier == 1 ? 'Balanced' : 'Maximum Quality'), "M$chip v7->v9 upgrades DLSSPerfModeMP");
  assert_eq($m7->{'DLSSSharpnessMP@0'}, '0.300000', "M$chip v7->v9 upgrades untouched DLSSSharpnessMP 0.000000->0.300000");
  assert_eq($m7->{'RendererWorkerCount@0'}, $w_str, "M$chip v7->v9 updates RendererWorkerCount");
  assert_eq($m7->{'VideoMemoryScaleMP@0'}, $vram_str, "M$chip v7->v9 updates VideoMemoryScaleMP");
  assert_eq($m7->{'Resolution@0'}, '1600x900', "M$chip v7->v9 preserves custom Resolution");
  assert_eq($m7->{'MaxFpsInGame@0'}, '250', "M$chip v7->v9 preserves MaxFpsInGame");
  assert_eq(read_file($stamp9), $sig9, "M$chip v7->v9 writes v9 stamp");
  # Custom Weather=Medium & DLSSSharpnessMP=0.800000 on v7 must NOT be overwritten during v7->v9.
  unlink($stamp9);
  (my $v7_custom = $v7_raw) =~ s/WeatherGridVolumesQuality\@0;38459;58629 = Low/WeatherGridVolumesQuality\@0;38459;58629 = Medium/;
  $v7_custom =~ s/DLSSSharpnessMP\@0;14317;40397 = 0\.000000/DLSSSharpnessMP\@0;14317;40397 = 0.800000/;
  write_file($live, $v7_custom);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'WeatherGridVolumesQuality@0'}, 'Medium', "M$chip v7->v9 preserves custom WeatherGridVolumesQuality");
  assert_eq(parse_kv(read_file($live))->{'DLSSSharpnessMP@0'}, '0.800000', "M$chip v7->v9 preserves custom DLSSSharpnessMP");
  unlink($legacy7);

  # Non-destructive one-time v6 -> v9 migration: repairs stale WeatherGridVolumesQuality Low->Off & DofEnable On->Off
  # (fixes #27 v6->v8 skip gap!), upgrades ShaderQuality Low->Default, and preserves custom 0.800000 sharpness.
  unlink($stamp9);
  my $legacy6 = "$pfx/.sil-mw4-preset-v6";
  write_file($legacy6, "mw4-v6:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_v7}:v${vram_v7}\n");
  my $v6_raw = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Low",
    "ShadingQuality\@0;14472;11445 = Low",
    "WeatherGridVolumesQuality\@0;38459;58629 = Low // one of Off, Low, Medium, High, Ultra",
    "SSRQuality\@0;63075;11445 = Low // one of Off, Low, Medium, High",
    "SSRQuality\@1;63075;43096 = Low // one of Off, Low, Medium, High",
    "DofEnable\@0;29449;43096 = On // one of Off, On, Script",
    "DofWorldDisable\@0;57752;48403 = false",
    "AmbientLightingQuality\@0;20439;58629 = Low // one of Off, Low, Medium, High, Ultra",
    "DLSSSharpnessMP\@0;14317;40397 = 0.800000 // 0.000000 to 1.000000",
    "Resolution\@0;56178;35888 = 1600x900",
    "MaxFpsInGame\@0;13305;58861 = 250",
  );
  write_file($live, $v6_raw);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m6 = parse_kv(read_file($live));
  assert_eq($m6->{'ShaderQuality@0'}, 'Low', "M$chip v6->v9 keeps ShaderQuality=Low default");
  assert_eq($m6->{'WeatherGridVolumesQuality@0'}, 'Off', "M$chip v6->v9 repairs stale WeatherGridVolumesQuality Low->Off");
  assert_eq($m6->{'SSRQuality@0'}, 'Off', "M$chip v6->v9 repairs stale SSRQuality\@0 Low->Off");
  assert_eq($m6->{'DofEnable@0'}, 'Off', "M$chip v6->v9 repairs stale DofEnable On->Off");
  assert_eq($m6->{'DofWorldDisable@0'}, 'true', "M$chip v6->v9 repairs stale DofWorldDisable false->true");
  assert_eq($m6->{'AmbientLightingQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'Medium' : 'Off'), "M$chip v6->v9 updates AO");
  assert_eq($m6->{'DLSSSharpnessMP@0'}, '0.800000', "M$chip v6->v9 preserves user-chosen 0.800000 DLSSSharpnessMP");
  assert_eq($m6->{'Resolution@0'}, '1600x900', "M$chip v6->v9 preserves custom Resolution");
  assert_eq($m6->{'MaxFpsInGame@0'}, '250', "M$chip v6->v9 preserves MaxFpsInGame");
  assert_eq(read_file($stamp9), $sig9, "M$chip v6->v9 writes v9 stamp");
  unlink($legacy6);

  # Non-destructive one-time v5 -> v9 migration adjusts exact old default DLSSSharpnessMP 0.800000 -> 0.300000
  # while keeping WeatherGridVolumesQuality=Off, unblocking ShaderQuality, and preserving ALL custom user settings.
  unlink($stamp9);
  my $legacy5 = "$pfx/.sil-mw4-preset-v5";
  write_file($legacy5, "mw4-v5:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_v7}:v${vram_v7}\n");
  write_file($audio, "Volume\@0;54363;21371 = 0.250000\r\nEnableGamepad\@0;57752;20945 = true\r\n");
  my $v5_raw = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Low",
    "ShadingQuality\@0;14472;11445 = Low",
    "DynamicSceneResolution\@0;57752;48403 = false",
    "WeatherGridVolumesQuality\@0;38459;58629 = Off // one of Off, Low, Medium, High, Ultra",
    "DLSSSharpnessMP\@0;14317;40397 = 0.800000 // 0.000000 to 1.000000",
    "DLSSFrameGeneration\@0;57752;48403 = " . ($tier == 1 ? 'true' : 'false'),
    "WorldStreamingQuality\@0;6770;11445 = High",
    "STLodSkip\@0;52787;7764 = 0",
    "AmbientLightingQuality\@0;20439;58629 = Low",
    "Resolution\@0;56178;35888 = 1600x900",
    "TextureQuality\@0;61129;7764 = 2",
    "VideoMemoryScaleMP\@0;59710;7707 = 0.480000",
    "MaxFpsInGame\@0;13305;58861 = 250",
  );
  write_file($live, $v5_raw);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m5 = parse_kv(read_file($live));
  assert_eq($m5->{'DLSSSharpnessMP@0'}, '0.300000', "M$chip v5->v9 migrates default DLSSSharpnessMP 0.800000->0.300000");
  assert_eq($m5->{'WeatherGridVolumesQuality@0'}, 'Off', "M$chip v5->v9 keeps WeatherGridVolumesQuality=Off");
  assert_eq($m5->{'DLSSFrameGeneration@0'}, ($tier == 1 ? 'true' : 'false'), "M$chip v5->v9 preserves user DLSSFrameGeneration");
  assert_eq($m5->{'WorldStreamingQuality@0'}, 'High', "M$chip v5->v9 preserves WorldStreamingQuality=High");
  assert_eq($m5->{'STLodSkip@0'}, '0', "M$chip v5->v9 preserves STLodSkip=0");
  assert_eq($m5->{'ShadingQuality@0'}, 'Low', "M$chip v5->v9 keeps ShadingQuality=Low across all tiers");
  assert_eq($m5->{'ShaderQuality@0'}, 'Low', "M$chip v5->v9 keeps ShaderQuality=Low default");
  assert_eq($m5->{'DynamicSceneResolution@0'}, 'false', "M$chip v5->v9 keeps DynamicSceneResolution=false");
  assert_eq($m5->{'AmbientLightingQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'Medium' : 'Off'), "M$chip v5->v9 updates AO");
  assert_eq($m5->{'Resolution@0'}, '1600x900', "M$chip v5->v9 preserves custom Resolution");
  assert_eq($m5->{'TextureQuality@0'}, '2', "M$chip v5->v9 preserves custom TextureQuality");
  assert_eq($m5->{'VideoMemoryScaleMP@0'}, '0.480000', "M$chip v5->v9 preserves custom VideoMemoryScaleMP");
  assert_eq($m5->{'MaxFpsInGame@0'}, '250', "M$chip v5->v9 preserves MaxFpsInGame");
  assert_eq(parse_kv(read_file($audio))->{'EnableGamepad@0'}, 'true', "M$chip v5->v9 preserves EnableGamepad");
  assert_eq(read_file($stamp9), $sig9, "M$chip v5->v9 writes v9 stamp");

  # Once stamped v9, re-choosing 0.800000 persists on relaunch (migration is strictly one-time).
  (my $v9_custom_80 = read_file($live)) =~ s/DLSSSharpnessMP\@0;14317;40397 = 0\.300000/DLSSSharpnessMP\@0;14317;40397 = 0.800000/;
  write_file($live, $v9_custom_80);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'DLSSSharpnessMP@0'}, '0.800000', "M$chip post-v9 custom 0.800000 persists");

  # Custom non-0.80 sharpness on v5 is NEVER overwritten during v5 -> v9 migration.
  unlink($stamp9);
  (my $v5_custom = $v5_raw) =~ s/0\.800000/0.350000/;
  write_file($live, $v5_custom);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  assert_eq(parse_kv(read_file($live))->{'DLSSSharpnessMP@0'}, '0.350000', "M$chip v5->v9 preserves custom non-0.80 DLSSSharpnessMP");
  assert_eq(read_file($stamp9), $sig9, "M$chip v5->v9 custom sharpness still stamps v9");
  unlink($legacy5);
  write_file($audio, "Volume\@0;54363;21371 = 0.250000\r\n");

  # Non-destructive v4 -> v9 migration heals blurry 16 GB LOD/streaming/aniso, tunes DLSSSharpnessMP 0.80->0.30,
  # disables T1/T2 auto-FG, upgrades ReflectionProbeRelighting 2->4, and preserves custom user settings.
  unlink($stamp9);
  my $legacy4 = "$pfx/.sil-mw4-preset-v4";
  write_file($legacy4, "mw4-v4:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_v7}:v${vram_v7}\n");
  my $v4_raw = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Default",
    "ShadingQuality\@0;14472;11445 = High",
    "SSRQuality\@0;63075;11445 = High",
    "ScreenSpaceShadowQuality\@0;42742;43096 = High",
    "AmbientLightingQuality\@0;20439;58629 = Medium",
    "ReflectionProbeRelighting\@0;42543;9045 = 2",
    "DLSSSharpnessMP\@0;14317;40397 = 0.800000 // 0.000000 to 1.000000",
    "DLSSFrameGeneration\@0;57752;48403 = true",
    "WorldStreamingQuality\@0;6770;11445 = " . ($ram <= 16 ? 'Low' : 'High'),
    "STLodSkip\@0;52787;7764 = " . ($ram <= 16 ? '1' : '0'),
    "TextureFilter\@0;63279;8284 = " . ($ram <= 16 ? 'aniso 8x' : 'aniso 16x'),
    "IntelXeLL\@1;57752;20945 = true",
    "OfflineGameUpdaterUsage\@0;40218;11445 = efficient",
    "DofWeaponDisable\@0;57752;48403 = false",
    "DofWorldDisable\@0;57752;48403 = false",
    "DepthOfFieldQuality\@0;11629;11445 = High",
    "WaterWaveWetness\@0;57752;20945 = true",
    "MarksEntsPlayerOnly\@0;57752;48403 = false",
    "BulletImpacts\@0;57752;20945 = true",
    "Resolution\@0;56178;35888 = 1600x900",
    "TextureQuality\@0;61129;7764 = 2",
    "VideoMemoryScaleMP\@0;59710;7707 = 0.480000",
    "MaxFpsInGame\@0;13305;58861 = 250",
  );
  write_file($live, $v4_raw);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m4 = parse_kv(read_file($live));
  assert_eq($m4->{'DLSSSharpnessMP@0'}, '0.300000', "M$chip v4->v9 tunes default DLSSSharpnessMP 0.800000->0.300000");
  assert_eq($m4->{'DLSSFrameGeneration@0'}, 'false', "M$chip v4->v9 disables T1/T2 auto-FG");
  assert_eq($m4->{'ReflectionProbeRelighting@0'}, '4', "M$chip v4->v9 upgrades ReflectionProbeRelighting 2->4");
  assert_eq($m4->{'WorldStreamingQuality@0'}, 'High', "M$chip v4->v9 restores WorldStreamingQuality=High");
  assert_eq($m4->{'STLodSkip@0'}, '0', "M$chip v4->v9 restores STLodSkip=0");
  assert_eq($m4->{'TextureFilter@0'}, 'aniso 16x', "M$chip v4->v9 restores TextureFilter=aniso 16x");
  assert_eq($m4->{'IntelXeLL@1'}, 'false', "M$chip v4->v9 disables IntelXeLL");
  assert_eq($m4->{'OfflineGameUpdaterUsage@0'}, 'minimum', "M$chip v4->v9 sets OfflineGameUpdaterUsage=minimum");
  assert_eq($m4->{'DofWeaponDisable@0'}, 'true', "M$chip v4->v9 disables weapon DoF");
  assert_eq($m4->{'DofWorldDisable@0'}, 'true', "M$chip v4->v9 disables world DoF");
  assert_eq($m4->{'DepthOfFieldQuality@0'}, 'Low', "M$chip v4->v9 sets DepthOfFieldQuality=Low");
  assert_eq($m4->{'WaterWaveWetness@0'}, 'false', "M$chip v4->v9 sets WaterWaveWetness=false on T1/T2");
  assert_eq($m4->{'MarksEntsPlayerOnly@0'}, ($tier == 1 ? 'true' : 'false'), "M$chip v4->v9 sets MarksEntsPlayerOnly");
  assert_eq($m4->{'BulletImpacts@0'}, 'true', "M$chip v4->v9 keeps BulletImpacts=true on >=16 GB");
  assert_eq($m4->{'SSRQuality@0'}, 'High', "M$chip v4->v9 preserves custom SSRQuality");
  assert_eq($m4->{'AmbientLightingQuality@0'}, 'Medium', "M$chip v4->v9 preserves custom AmbientLightingQuality");
  assert_eq($m4->{'ScreenSpaceShadowQuality@0'}, 'High', "M$chip v4->v9 preserves custom ScreenSpaceShadowQuality");
  assert_eq($m4->{'Resolution@0'}, '1600x900', "M$chip v4->v9 preserves custom Resolution");
  assert_eq($m4->{'TextureQuality@0'}, '2', "M$chip v4->v9 preserves custom TextureQuality");
  assert_eq($m4->{'VideoMemoryScaleMP@0'}, '0.480000', "M$chip v4->v9 preserves custom VideoMemoryScaleMP");
  assert_eq($m4->{'MaxFpsInGame@0'}, '250', "M$chip v4->v9 preserves MaxFpsInGame");
  assert_eq(read_file($stamp9), $sig9, "M$chip v4->v9 writes v9 stamp");
  unlink($legacy4);

  # Non-destructive v3 -> v9 migration upgrades untouched v3 defaults while preserving custom settings.
  unlink($stamp9);
  my $legacy3 = "$pfx/.sil-mw4-preset-v3";
  write_file($legacy3, "mw4-v3:M${chip}:${ram}g:${gpu}g:s${score}:t${tier}:${perf}p:w${w_v7}:v${vram_v7}\n");
  my $v3_raw = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Default",
    "ShadingQuality\@0;14472;11445 = High",
    "SSRQuality\@0;63075;11445 = High",
    "ScreenSpaceShadowQuality\@0;42742;43096 = Off",
    "AmbientLightingQuality\@0;20439;58629 = Off",
    "ReflectionProbeRelighting\@0;42543;9045 = 1",
    "DLSSFrameGeneration\@0;57752;48403 = " . ($tier == 1 ? 'false' : 'true'),
    "DLSSPerfModeMP\@0;27441;8284 = " . ($tier == 1 ? 'Balanced' : 'Maximum Quality'),
    "ModelQuality\@0;15002;43096 = High Quality",
    "ShadowQuality\@0;3981;58629 = " . ($tier == 1 ? 'Low' : 'Medium'),
    "WorldStreamingQuality\@0;6770;11445 = High",
    "STLodSkip\@0;52787;7764 = 0",
    "TextureFilter\@0;63279;8284 = aniso 16x",
    "Resolution\@0;56178;35888 = 1600x900",
    "TextureQuality\@0;61129;7764 = 2",
    "VideoMemoryScaleMP\@0;59710;7707 = 0.480000",
    "MaxFpsInGame\@0;13305;58861 = 250",
  );
  write_file($live, $v3_raw);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $m3 = parse_kv(read_file($live));
  assert_eq($m3->{'AmbientLightingQuality@0'}, ($tier >= 2 && $ram >= 24 ? 'Medium' : 'Off'), "M$chip v3->v9 updates untouched AO Off->target");
  assert_eq($m3->{'ScreenSpaceShadowQuality@0'}, ($tier <= 1 ? 'Off' : 'Low'), "M$chip v3->v9 updates untouched SSS Off->target");
  assert_eq($m3->{'ReflectionProbeRelighting@0'}, '4', "M$chip v3->v9 upgrades untouched ReflectionProbeRelighting 1->4");
  assert_eq($m3->{'DLSSFrameGeneration@0'}, 'false', "M$chip v3->v9 keeps/sets FG false on T1/T2");
  assert_eq($m3->{'DLSSPerfModeMP@0'}, ($tier == 1 ? 'Balanced' : 'Maximum Quality'), "M$chip v3->v9 updates DLSSPerfModeMP");
  assert_eq($m3->{'WorldStreamingQuality@0'}, 'High', "M$chip v3->v9 keeps WorldStreamingQuality=High on >=16 GB");
  assert_eq($m3->{'STLodSkip@0'}, '0', "M$chip v3->v9 keeps STLodSkip=0 on >=16 GB");
  assert_eq($m3->{'TextureFilter@0'}, 'aniso 16x', "M$chip v3->v9 keeps TextureFilter=aniso 16x on >=16 GB");
  assert_eq($m3->{'Resolution@0'}, '1600x900', "M$chip v3->v9 preserves custom Resolution");
  assert_eq($m3->{'TextureQuality@0'}, '2', "M$chip v3->v9 preserves custom TextureQuality");
  assert_eq($m3->{'VideoMemoryScaleMP@0'}, '0.480000', "M$chip v3->v9 preserves custom VideoMemoryScaleMP");
  assert_eq($m3->{'MaxFpsInGame@0'}, '250', "M$chip v3->v9 preserves MaxFpsInGame");
  assert_eq(read_file($stamp9), $sig9, "M$chip v3->v9 writes v9 stamp");
  unlink($legacy3);

  # Non-destructive v2 -> v9 migration preserves custom graphics and volume while upgrading untouched v2 defaults.
  unlink($stamp9);
  my $legacy2 = "$pfx/.sil-mw4-preset-v2";
  write_file($legacy2, "mw4-v2:M${chip}:${ram}g:${gpu}g:t${tier}:${perf}p\n");
  write_file($live, $broken);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  (my $repaired_v2 = $repaired) =~ s/ReflectionProbeRelighting\@0;42543;9045 = 1/ReflectionProbeRelighting\@0;42543;9045 = 4/;
  $repaired_v2 =~ s/DofEnable\@0;29449;43096 = On/DofEnable\@0;29449;43096 = Off/;
  $repaired_v2 =~ s/ShaderQuality\@0;19450;7764 = Medium/ShaderQuality\@0;19450;7764 = Low/;
  assert_eq(read_file($live), $repaired_v2, "M$chip v2->v9 repairs legacy ShaderQuality/DoF/Reflection while preserving custom Resolution/TextureQuality/VRAM/SubdivisionLevel/ShadingQuality/SSR/Weather/AO/SSS");
  assert_eq(read_file($stamp9), $sig9, "M$chip v2->v9 writes v9 stamp");
  unlink($legacy2);

  # Session-1 -> Session-2 lock-out prevention (existing un-stamped prefix + .sil-mw4-initial-v1.json).
  unlink($stamp9, $profile);
  my $snap = "$pfx/.sil-mw4-initial-v1.json";
  my $raw_gfx = join("\r\n",
    "ShaderQuality\@0;19450;7764 = Default",
    "ShadingQuality\@0;14472;11445 = High",
    "Resolution\@0;56178;35888 = Auto:1920x1080",
    "ResolutionMultiplier\@0;64786;30730 = 59",
    "AATechniquePreferredMP\@0;47961;48403 = SMAA",
    "TextureQuality\@0;61129;7764 = 0",
    "SSRQuality\@0;63075;11445 = High",
    "ScreenSpaceShadowQuality\@0;42742;43096 = High",
    "AmbientLightingQuality\@0;20439;58629 = High",
    "WeatherGridVolumesQuality\@0;38459;58629 = High",
    "GPUUploadHeaps\@0;57752;20945 = true",
    "DofEnable\@0;29449;43096 = On",
    "RecommendedSet\@0;57752;48403 = false",
    "VRS\@0;57752;20945 = true",
    "HDR\@0;3781;43096 = Automatic",
  );
  my $raw_audio = "AudioMixPreset\@0;5555;35888 = treyarchMix\r\nVolume\@0;54363;21371 = 0.800000\r\n";
  write_file($snap, encode_json({
    graphics => {
      'ShaderQuality' => 'Default', 'ShadingQuality' => 'High',
      'Resolution' => 'Auto:1920x1080', 'ResolutionMultiplier' => '59',
      'AATechniquePreferredMP' => 'SMAA', 'TextureQuality' => '0',
      'SSRQuality@0' => 'Medium', 'ScreenSpaceShadowQuality' => 'High',
      'AmbientLightingQuality' => 'Medium', 'WeatherGridVolumesQuality' => 'High',
      'DofEnable' => 'On', 'GPUUploadHeaps' => 'true',
    },
    audio => { 'AudioMixPreset' => 'treyarchMix', 'Volume' => '0.800000' },
  }));
  # Simulate Session-1 player editing Resolution, TextureQuality, Volume, SSR, and AO (leaving SSS/Weather/DoF untouched).
  (my $edited_gfx = $raw_gfx) =~ s/Auto:1920x1080/2560x1440/;
  $edited_gfx =~ s/TextureQuality\@0;61129;7764 = 0/TextureQuality\@0;61129;7764 = 2/;
  (my $edited_audio = $raw_audio) =~ s/0\.800000/0.350000/;
  write_file($live, $edited_gfx);
  write_file($audio, $edited_audio);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $gkv = parse_kv(read_file($live));
  my $akv = parse_kv(read_file($audio));
  assert_eq($gkv->{'Resolution@0'}, '2560x1440', 'Session-1 custom resolution preserved');
  assert_eq($gkv->{'TextureQuality@0'}, '2', 'Session-1 custom texture quality preserved');
  assert_eq($gkv->{'ResolutionMultiplier@0'}, '100', 'untouched render scale upgraded');
  assert_eq($gkv->{'AATechniquePreferredMP@0'}, 'DLSS', 'untouched AA upgraded');
  assert_eq($gkv->{'SSRQuality@0'}, 'High', 'Session-1 player-edited SSRQuality preserved');
  assert_eq($gkv->{'ScreenSpaceShadowQuality@0'}, ($tier <= 1 ? 'Off' : 'Low'), 'untouched ScreenSpaceShadowQuality tuned per tier');
  assert_eq($gkv->{'AmbientLightingQuality@0'}, 'High', 'Session-1 player-edited AmbientLightingQuality preserved');
  assert_eq($gkv->{'WeatherGridVolumesQuality@0'}, 'Off', 'untouched WeatherGridVolumesQuality hardened to Off');
  assert_eq($gkv->{'GPUUploadHeaps@0'}, 'false', 'Session-1->2 lock-out prevented for GPUUploadHeaps');
  assert_eq($gkv->{'DofEnable@0'}, 'Off', 'untouched DofEnable tuned to Off in one-time preset');
  assert_eq($gkv->{'RecommendedSet@0'}, 'true', 'RecommendedSet locked true');
  assert_eq($akv->{'Volume@0'}, '0.350000', 'Session-1 custom volume preserved');
  assert_eq($akv->{'AudioMixPreset@0'}, 'headphones', 'untouched audio mix upgraded');
  assert_true(-f $stamp9 && -f $profile && !-e $snap, 'stamps written and snapshot cleaned up');

  # Rotated s.1.0.cod26.txt0 / g.cod26.1.0.l.txt0 repaired while .bak/.tmp stay untouched.
  unlink($live, $audio, $stamp9, $profile);
  my $rot_g = "$players/s.1.0.cod26.txt0";
  my $rot_a = "$players/player/g.cod26.1.0.l.txt0";
  write_file($rot_g, $raw_gfx);
  write_file("$rot_g.bak", $raw_gfx);
  write_file("$rot_g.tmp", $raw_gfx);
  write_file($rot_a, $raw_audio);
  write_file("$rot_a.bak", $raw_audio);
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $perf, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $rkv = parse_kv(read_file($rot_g));
  assert_eq($rkv->{'ShaderQuality@0'}, 'Low', 'rotated .txt0 ShaderQuality=Low');
  assert_eq($rkv->{'ShadingQuality@0'}, 'Low', 'rotated .txt0 ShadingQuality=Low across all tiers');
  assert_eq($rkv->{'SSRQuality@0'}, 'Off', 'rotated .txt0 initial preset tunes SSRQuality');
  assert_eq(read_file("$rot_g.bak"), $raw_gfx, 'rotated .txt0.bak untouched');
  assert_eq(read_file("$rot_g.tmp"), $raw_gfx, 'rotated .txt0.tmp untouched');
  assert_eq(read_file("$rot_a.bak"), $raw_audio, 'rotated audio .bak untouched');
  assert_true(!-e $live, 'existing .txt0 prevents fabricating duplicate s.1.0.cod26.txt');
  print "PASS M${chip} ${ram} GB hardened always_kv, MW4_LIGHTING_GUARD=0, v8/v7/v6/v5/v4/v3/v2->v9 migration, Session-1->2, and .txt0\n";
}

# Tier 3/4 (>=24 GB) non-destructive v7 -> v9 migration re-hardens untouched Weather (Low->Off) and
# SSR@0/@1 (Low->Off), keeps ShaderQuality=Low & ShadingQuality=Low, restores SubdivisionLevel (0->3) + Tessellation (0_Off->1_Near),
# upgrades ReflectionProbeRelighting (2->4), DLSSSharpnessMP (0.000000->0.300000)
# and VRAM scale (0.680000->0.750000), while preserving any custom user values.
{
  my $pfx = "$tmp/t3-v7-to-v9";
  my $players = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path($players);
  my $live = "$players/s.1.0.cod26.txt";
  write_file("$pfx/.sil-mw4-preset-v7", "mw4-v7:M3:36g:40g:s560:t3:12p:w8:v0.680000\n");
  write_file($live, join("\r\n",
    "ShaderQuality\@0;19450;7764 = Low",
    "SubdivisionLevel\@0;36080;58629 = 0 // 0 to 8",
    "Tessellation\@0;27349;11445 = 0_Off // one of 0_Off, 1_Near, 2_All",
    "ShadingQuality\@0;14472;11445 = Low",
    "WeatherGridVolumesQuality\@0;38459;58629 = Low // one of Off, Low, Medium, High, Ultra",
    "AmbientLightingQuality\@0;20439;58629 = Medium // one of Off, Low, Medium, High, Ultra",
    "SSRQuality\@0;63075;11445 = Low // one of Off, Low, Medium, High",
    "SSRQuality\@1;63075;43096 = Low // one of Off, Low, Medium, High",
    "DLSSSharpnessMP\@0;14317;40397 = 0.000000 // 0.000000 to 1.000000",
    "VideoMemoryScaleMP\@0;59710;7707 = 0.680000",
    "ReflectionProbeRelighting\@0;42543;9045 = 2 // 1 to 4",
  ));
  run_tune({}, $pfx, 1920, 1080, 36, 40, 12, 3, 3, 1, 1, 'auto', 1, 560);
  my $kv = parse_kv(read_file($live));
  assert_eq($kv->{'ShaderQuality@0'}, 'Low', 'T3 36GB v7->v9 keeps ShaderQuality=Low default');
  assert_eq($kv->{'SubdivisionLevel@0'}, '3', 'T3 36GB v7->v9 restores SubdivisionLevel 0->3');
  assert_eq($kv->{'Tessellation@0'}, '1_Near', 'T3 36GB v7->v9 restores Tessellation 0_Off->1_Near');
  assert_eq($kv->{'WeatherGridVolumesQuality@0'}, 'Off', 'T3 36GB v7->v9 re-hardens Weather Low->Off');
  assert_eq($kv->{'SSRQuality@0'}, 'Off', 'T3 36GB v7->v9 re-hardens SSR@0 Low->Off');
  assert_eq($kv->{'SSRQuality@1'}, 'Off', 'T3 36GB v7->v9 re-hardens SSR@1 Low->Off');
  assert_eq($kv->{'ShadingQuality@0'}, 'Low', 'T3 36GB v7->v9 keeps ShadingQuality=Low');
  assert_eq($kv->{'AmbientLightingQuality@0'}, 'Medium', 'T3 36GB v7->v9 keeps AO=Medium');
  assert_eq($kv->{'DLSSSharpnessMP@0'}, '0.300000', 'T3 36GB v7->v9 upgrades DLSSSharpnessMP 0.000000->0.300000');
  assert_eq($kv->{'VideoMemoryScaleMP@0'}, '0.750000', 'T3 36GB v7->v9 upgrades VRAM scale 0.68->0.75');
  assert_eq($kv->{'ReflectionProbeRelighting@0'}, '4', 'T3 36GB v7->v9 upgrades ReflectionProbeRelighting 2->4');
  assert_true(-f "$pfx/.sil-mw4-preset-v9", 'T3 36GB v7->v9 writes v9 stamp');

  # Custom T3/T4 values on v7 are NEVER overwritten during v7 -> v9 migration
  # (legacy ShaderQuality=Medium repairs to Low unless explicit MW4_SHADER_QUALITY is set).
  unlink("$pfx/.sil-mw4-preset-v9");
  write_file($live, join("\r\n",
    "ShaderQuality\@0;19450;7764 = Medium",
    "ShadingQuality\@0;14472;11445 = Low",
    "WeatherGridVolumesQuality\@0;38459;58629 = High // one of Off, Low, Medium, High, Ultra",
    "AmbientLightingQuality\@0;20439;58629 = Off // one of Off, Low, Medium, High, Ultra",
    "SSRQuality\@0;63075;11445 = High // one of Off, Low, Medium, High",
    "SSRQuality\@1;63075;43096 = Medium // one of Off, Low, Medium, High",
    "DLSSSharpnessMP\@0;14317;40397 = 0.500000 // 0.000000 to 1.000000",
  ));
  run_tune({}, $pfx, 1920, 1080, 36, 40, 12, 3, 3, 1, 1, 'auto', 1, 560);
  my $ckv = parse_kv(read_file($live));
  assert_eq($ckv->{'ShaderQuality@0'}, 'Low', 'T3 36GB v7->v9 repairs legacy ShaderQuality=Medium -> Low');
  assert_eq($ckv->{'WeatherGridVolumesQuality@0'}, 'High', 'T3 36GB v7->v9 preserves custom Weather=High');
  assert_eq($ckv->{'AmbientLightingQuality@0'}, 'Off', 'T3 36GB v7->v9 preserves custom AO=Off');
  assert_eq($ckv->{'SSRQuality@0'}, 'High', 'T3 36GB v7->v9 preserves custom SSR@0=High');
  assert_eq($ckv->{'SSRQuality@1'}, 'Medium', 'T3 36GB v7->v9 preserves custom SSR@1=Medium');
  assert_eq($ckv->{'DLSSSharpnessMP@0'}, '0.500000', 'T3 36GB v7->v9 preserves custom DLSSSharpnessMP=0.500000');
  print "PASS Tier 3/4 (>=24 GB) non-destructive v7->v9 Weather/SSR/ShaderQuality/Subdiv/Tess & custom-edit preservation\n";
}

# --- C. Full All-Mac Matrix: 5 GPU Tiers (T1a/T1b/T2/T3/T4) x RAM Buckets (8..128 GB) x P-core Workers (incl. M5 Pro Apple10) ---
my @skus = (
  # label,          chip, ram, gpu, pc, tier, score, exp_vram,   exp_tex, exp_tf,      exp_ws, exp_lod, exp_bul, exp_w,  exp_dlss,              exp_model,        exp_shad,   exp_sfilt, exp_sun, exp_terr,   exp_shdg, exp_vol,          exp_refl, exp_ao,   exp_sss, exp_wx, exp_ssr, exp_phys,         exp_wet, exp_mrk, exp_fg,  exp_http, exp_subdiv, exp_tess
  ['M1-8GB-T1a',      1,   8,   8,  4,  1,    80,   '0.550000', '2',     'aniso 8x',  'Low',  '1',     'false', '2',    'Maximum Performance', 'Medium Quality', 'Very_Low', 'Low',     '256',   'Very Low', 'Low',    'QUALITY_LOW',    'true',   'Off',    'Off',   'Off',  'Off',   'Low Quality',    'false', 'true',  'false', '1024',   '1',        '0_Off'],
  ['M1Pro-16GB-T1b',  1,  16,  16,  8,  1,   160,   '0.650000', '1',     'aniso 16x', 'High', '0',     'true',  '5',    'Balanced',            'Medium Quality', 'Very_Low', 'Low',     '256',   'Very Low', 'Low',    'QUALITY_LOW',    'true',   'Off',    'Off',   'Off',  'Off',   'Low Quality',    'false', 'true',  'false', '2048',   '2',        '0_Off'],
  ['M3Pro-18GB-T2',   3,  18,  18,  6,  2,   252,   '0.680000', '1',     'aniso 16x', 'High', '0',     'true',  '4',    'Maximum Quality',     'High Quality',   'Low',      'Low',     '512',   'Medium',   'Low',    'QUALITY_LOW',    'true',   'Low',    'Low',   'Off',  'Off',   'Low Quality',    'false', 'false', 'false', '2048',   '2',        '0_Off'],
  ['M4Pro-24GB-T2',   4,  24,  20, 10,  2,   320,   '0.700000', '0',     'aniso 16x', 'High', '0',     'true',  '7',    'Maximum Quality',     'High Quality',   'Medium',   'Medium',  '512',   'High',     'Low',    'QUALITY_MEDIUM', 'false',  'Medium', 'Low',   'Off',  'Off',   'Low Quality',    'false', 'false', 'false', '2048',   '3',        '1_Near'],
  ['M5Pro-24GB-T2',   5,  24,  20, 10,  2,   380,   '0.700000', '0',     'aniso 16x', 'High', '0',     'true',  '7',    'Maximum Quality',     'High Quality',   'Medium',   'Medium',  '512',   'High',     'Low',    'QUALITY_MEDIUM', 'false',  'Medium', 'Low',   'Off',  'Off',   'Low Quality',    'false', 'false', 'false', '2048',   '3',        '1_Near'],
  ['M3Max-36GB-T3',   3,  36,  40, 12,  3,   560,   '0.750000', '0',     'aniso 16x', 'High', '0',     'true',  '8',    'Maximum Quality',     'High Quality',   'Medium',   'Medium',  '1024',  'High',     'Low',    'QUALITY_MEDIUM', 'false',  'Medium', 'Low',   'Off',  'Off',   'Medium Quality', 'true',  'false', 'true',  '4096',   '3',        '1_Near'],
  ['M4Max-48GB-T4',   4,  48,  40, 12,  4,   640,   '0.800000', '0',     'aniso 16x', 'High', '0',     'true',  '8',    'Maximum Quality',     'High Quality',   'High',     'Medium',  '1024',  'High',     'Low',    'QUALITY_HIGH',   'false',  'Medium', 'Low',   'Off',  'Off',   'High Quality',   'true',  'false', 'true',  '4096',   '3',        '1_Near'],
  ['M5Ultra-128GB-T4',5, 128,  80, 16,  4,  1520,   '0.800000', '0',     'aniso 16x', 'High', '0',     'true',  '10',   'Maximum Quality',     'High Quality',   'High',     'Medium',  '1024',  'High',     'Low',    'QUALITY_HIGH',   'false',  'Medium', 'Low',   'Off',  'Off',   'High Quality',   'true',  'false', 'true',  '4096',   '3',        '1_Near'],
);

for my $s (@skus) {
  my ($lbl, $chip, $ram, $gpu, $pc, $tier, $score, $vram, $tex, $tf, $ws, $lod, $bul, $w, $dlss, $model, $shad, $sfilt, $sun, $terr, $shdg, $vol, $refl, $ao, $sss, $wx, $ssr, $phys, $wet, $mrk, $fg, $http, $subdiv, $tess) = @$s;
  my $pfx = "$tmp/sku-$lbl";
  my $pdir = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path("$pdir/12345");
  write_file("$pdir/12345/g.cod26.1.0.l.txt", "HTTPStreamUsageLimit\@0;57752;48403 = false\nHTTPStreamLimitMBytes\@0;29045;7764 = 0\n");
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $pc, $tier, $chip, 1, 1, 'auto', 1, $score);
  my $kv = parse_kv(read_file("$pdir/s.1.0.cod26.txt"));
  my $gkv = parse_kv(read_file("$pdir/12345/g.cod26.1.0.l.txt"));
  assert_eq($kv->{'ShaderQuality@0'}, 'Low', "$lbl ShaderQuality");
  assert_eq($kv->{'SubdivisionLevel@0'}, $subdiv, "$lbl SubdivisionLevel");
  assert_eq($kv->{'Tessellation@0'}, $tess, "$lbl Tessellation");
  assert_eq($kv->{'VideoMemoryScaleMP@0'}, $vram, "$lbl VRAM");
  assert_eq($kv->{'TextureQuality@0'}, $tex, "$lbl TextureQuality");
  assert_eq($kv->{'TextureFilter@0'}, $tf, "$lbl TextureFilter");
  assert_eq($kv->{'WorldStreamingQuality@0'}, $ws, "$lbl WorldStreamingQuality");
  assert_eq($kv->{'STLodSkip@0'}, $lod, "$lbl STLodSkip");
  assert_eq($kv->{'BulletImpacts@0'}, $bul, "$lbl BulletImpacts");
  assert_eq($kv->{'RendererWorkerCount@0'}, $w, "$lbl RendererWorkerCount");
  assert_eq($kv->{'DLSSPerfModeMP@0'}, $dlss, "$lbl DLSSPerfModeMP");
  assert_eq($kv->{'DLSSSharpnessMP@0'}, '0.300000', "$lbl DLSSSharpnessMP");
  assert_eq($kv->{'ModelQuality@0'}, $model, "$lbl ModelQuality");
  assert_eq($kv->{'ShadowQuality@0'}, $shad, "$lbl ShadowQuality");
  assert_eq($kv->{'ShadowFilteringQuality@0'}, $sfilt, "$lbl ShadowFilteringQuality");
  assert_eq($kv->{'StaticSunshadowClipmapResolution@0'}, $sun, "$lbl StaticSunshadowClipmapResolution");
  assert_eq($kv->{'TerrainQuality@0'}, $terr, "$lbl TerrainQuality");
  assert_eq($kv->{'ShadingQuality@0'}, $shdg, "$lbl ShadingQuality");
  assert_eq($kv->{'VolumetricQuality@0'}, $vol, "$lbl VolumetricQuality\@0");
  assert_eq($kv->{'VolumetricQuality@1'}, $vol, "$lbl VolumetricQuality\@1");
  assert_eq($kv->{'ReflectionProbeHalfResolution@0'}, $refl, "$lbl ReflectionProbeHalfResolution");
  assert_eq($kv->{'ReflectionProbeRelighting@0'}, '4', "$lbl ReflectionProbeRelighting");
  assert_eq($kv->{'AmbientLightingQuality@0'}, $ao, "$lbl AmbientLightingQuality");
  assert_eq($kv->{'ScreenSpaceShadowQuality@0'}, $sss, "$lbl ScreenSpaceShadowQuality");
  assert_eq($kv->{'WeatherGridVolumesQuality@0'}, $wx, "$lbl WeatherGridVolumesQuality");
  assert_eq($kv->{'SSRQuality@0'}, $ssr, "$lbl SSRQuality\@0");
  assert_eq($kv->{'SSRQuality@1'}, $ssr, "$lbl SSRQuality\@1");
  assert_eq($kv->{'DeferredPhysics@0'}, $phys, "$lbl DeferredPhysics");
  assert_eq($kv->{'WaterWaveWetness@0'}, $wet, "$lbl WaterWaveWetness");
  assert_eq($kv->{'MarksEntsPlayerOnly@0'}, $mrk, "$lbl MarksEntsPlayerOnly");
  assert_eq($kv->{'IntelXeLL@1'}, 'false', "$lbl IntelXeLL\@1");
  assert_eq($kv->{'OfflineGameUpdaterUsage@0'}, 'minimum', "$lbl OfflineGameUpdaterUsage");
  assert_eq($kv->{'SustainabilityReduceQualityIdle@0'}, 'off', "$lbl SustainabilityReduceQualityIdle\@0");
  assert_eq($kv->{'SustainabilityReduceQualityIdle@1'}, 'off', "$lbl SustainabilityReduceQualityIdle\@1");
  assert_eq($kv->{'DofEnable@0'}, 'Off', "$lbl DofEnable");
  assert_eq($kv->{'DofWeaponDisable@0'}, 'true', "$lbl DofWeaponDisable");
  assert_eq($kv->{'DofWorldDisable@0'}, 'true', "$lbl DofWorldDisable");
  assert_eq($kv->{'DepthOfFieldQuality@0'}, 'Low', "$lbl DepthOfFieldQuality");
  assert_eq($kv->{'DLSSFrameGeneration@0'}, $fg, "$lbl DLSSFrameGeneration");
  assert_eq($gkv->{'HTTPStreamLimitMBytes@0'}, $http, "$lbl HTTPStreamLimitMBytes");
}

# Metal 3 (mtl4=0) and MetalFX off (mfx=0) force DLSSFrameGeneration=false even on Tier 3 >=24 GB Macs,
# while explicit MW4_DLSS_FG=1/0 overrides auto policy when Metal 4 + MetalFX are available.
for my $case (['mtl3', 36, 40, 12, 3, 3, 560, 0, 1, 'auto', 'false'],
              ['nomfx', 36, 40, 12, 3, 3, 560, 1, 0, 'auto', 'false'],
              ['t3-fg0', 36, 40, 12, 3, 3, 560, 1, 1, '0', 'false'],
              ['t1-fg1', 16, 16, 8, 1, 1, 160, 1, 1, '1', 'true'],
              ['t1-fg1-mtl3', 16, 16, 8, 1, 1, 160, 0, 1, '1', 'false']) {
  my ($tag, $ram, $gpu, $pc, $tier, $chip, $score, $mtl4, $mfx, $fg_arg, $want_fg) = @$case;
  my $pfx = "$tmp/fg-$tag";
  make_path("$pfx/drive_c/users/player");
  run_tune({}, $pfx, 1920, 1080, $ram, $gpu, $pc, $tier, $chip, $mtl4, $mfx, $fg_arg, 1, $score);
  my $kv = parse_kv(read_file("$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"));
  assert_eq($kv->{'DLSSFrameGeneration@0'}, $want_fg, "FG gate case=$tag");
}
print "PASS M1-M5+ 5-tier GPU x 7-bucket RAM x P-core worker matrix (8 GB through 128 GB) + Metal 3/no-MFX/explicit FG gates\n";

# --- D. Invariant #5 VRAM Safety Ceilings, Overrides, Inline Validation, MetalFX Round-Trip, Multi-FG Lock, MW4_RES Sync ---
{
  # VRAM safety ceilings: <=12->0.55, 16->0.65, 18->0.68, >=24 uncapped, perf_tune=0 uncapped.
  for my $vc ([8, 1, '0.550000'], [16, 1, '0.650000'], [18, 1, '0.680000'], [24, 1, '0.900000'], [16, 0, '0.900000']) {
    my ($ram, $pt, $want) = @$vc;
    my $pfx = "$tmp/vram-${ram}-${pt}";
    my $pdir = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
    make_path($pdir);
    write_file("$pfx/.sil-mw4-preset-v9", "mw4-v9:M4:${ram}g:20g:s320:t2:10p:w7:v0.650000\n");
    write_file("$pdir/s.1.0.cod26.txt", "VideoMemoryScaleMP\@0;59710;7707 = 0.900000 // 0.000000 to 2.000000\nMaxFpsInGame\@0;13305;58861 = 250 // 30 to 300\n");
    run_tune({}, $pfx, 1920, 1080, $ram, 20, 10, 2, 4, 1, 1, 'auto', $pt, 320);
    my $kv = parse_kv(read_file("$pdir/s.1.0.cod26.txt"));
    assert_eq($kv->{'VideoMemoryScaleMP@0'}, $want, "VRAM cap ram=$ram pt=$pt");
    assert_eq($kv->{'MaxFpsInGame@0'}, '250', "MaxFpsInGame untouched ram=$ram pt=$pt");
  }

  # Explicit MW4_WORKERS and MW4_VRAM_SCALE overrides.
  my $pfx_ov = "$tmp/ov-workers-vram";
  make_path("$pfx_ov/drive_c/users/player");
  run_tune({ MW4_WORKERS => '9', MW4_VRAM_SCALE => '0.78' }, $pfx_ov, 1920, 1080, 36, 40, 12, 3, 3, 1, 1, 'auto', 1, 560);
  my $ovkv = parse_kv(read_file("$pfx_ov/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"));
  assert_eq($ovkv->{'RendererWorkerCount@0'}, '9', 'MW4_WORKERS override');
  assert_eq($ovkv->{'VideoMemoryScaleMP@0'}, '0.780000', 'MW4_VRAM_SCALE override');

  # Inline // one of & // min to max validation rejects incompatible values without corrupting config.
  my $pfx_val = "$tmp/inline-validate";
  my $vp = "$pfx_val/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path($vp);
  write_file("$pfx_val/.sil-mw4-preset-v9", "mw4-v9:M1:16g:16g:s160:t1:8p:w5:v0.650000\n");
  write_file("$vp/s.1.0.cod26.txt", join("\n",
    "ShaderQuality\@0;19450;7764 = CustomOnly // one of CustomOnly, WeirdOnly",
    "ReflectionProbeRelighting\@0;42543;9045 = 2 // 1 to 3",
    "DLSSFrameGeneration\@0;57752;48403 = true",
    "DLSSFrameGenerationmulti\@0;61843;11445 = 3 // 1 to 3",
    "DLSSFrameGenerationmulti\@1;21286;11445 = 4 // 1 to 5",
    "DLSSFrameGenerationmultiType\@0;23977;20945 = Dynamic Auto // one of Fixed, Dynamic Auto, Dynamic Manual",
  ) . "\n");
  run_tune({ MW4_SHADER_QUALITY => 'Low', MW4_REFLECTION_STAGES => '4' }, $pfx_val, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  my $vkv = parse_kv(read_file("$vp/s.1.0.cod26.txt"));
  assert_eq($vkv->{'ShaderQuality@0'}, 'CustomOnly', 'enum validator refuses value not in // one of');
  assert_eq($vkv->{'ReflectionProbeRelighting@0'}, '2', 'range validator refuses value outside // 1 to 3');
  assert_eq($vkv->{'DLSSFrameGenerationmulti@0'}, '1', 'active FG locks multi@0=1');
  assert_eq($vkv->{'DLSSFrameGenerationmulti@1'}, '1', 'active FG locks multi@1=1');
  assert_eq($vkv->{'DLSSFrameGenerationmultiType@0'}, 'Fixed', 'active FG locks multiType=Fixed');

  # MetalFX off -> on round-trip restoration (.sil-mw4-mfx-fallback) + explicit MW4_RES change sync (.sil-mw4-res-v1).
  my $pfx_rt = "$tmp/mfx-res-rt";
  my $rp = "$pfx_rt/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path($rp);
  run_tune({ MW4_RES => '1920x1080' }, $pfx_rt, 1920, 1080, 24, 20, 10, 2, 4, 1, 1, 'auto', 1, 320);
  my $rcfg = "$rp/s.1.0.cod26.txt";
  assert_eq(parse_kv(read_file($rcfg))->{'AATechniquePreferredMP@0'}, 'DLSS', 'initial MetalFX on -> DLSS');
  # Turn MetalFX off -> switches to SMAA & writes fallback marker.
  run_tune({ MW4_RES => '1920x1080' }, $pfx_rt, 1920, 1080, 24, 20, 10, 2, 4, 1, 0, 'auto', 1, 320);
  assert_eq(parse_kv(read_file($rcfg))->{'AATechniquePreferredMP@0'}, 'SMAA', 'MetalFX off -> SMAA');
  assert_true(-f "$pfx_rt/.sil-mw4-mfx-fallback", 'MetalFX fallback marker created');
  # Turn MetalFX back on -> restores DLSS and removes marker.
  run_tune({ MW4_RES => '1920x1080' }, $pfx_rt, 1920, 1080, 24, 20, 10, 2, 4, 1, 1, 'auto', 1, 320);
  assert_eq(parse_kv(read_file($rcfg))->{'AATechniquePreferredMP@0'}, 'DLSS', 'MetalFX off->on restores DLSS');
  assert_true(!-e "$pfx_rt/.sil-mw4-mfx-fallback", 'MetalFX fallback marker cleaned');
  # User changes resolution in-game with same MW4_RES -> preserved; changing MW4_RES -> syncs new size!
  (my $in_game = read_file($rcfg)) =~ s/Resolution\@0;56178;35888 = 1920x1080/Resolution\@0;56178;35888 = 1600x900/;
  write_file($rcfg, $in_game);
  run_tune({ MW4_RES => '1920x1080' }, $pfx_rt, 1920, 1080, 24, 20, 10, 2, 4, 1, 1, 'auto', 1, 320);
  assert_eq(parse_kv(read_file($rcfg))->{'Resolution@0'}, '1600x900', 'unchanged MW4_RES preserves in-game edit');
  run_tune({ MW4_RES => '2560x1440' }, $pfx_rt, 2560, 1440, 24, 20, 10, 2, 4, 1, 1, 'auto', 1, 320);
  my $sync_kv = parse_kv(read_file($rcfg));
  assert_eq($sync_kv->{'Resolution@0'}, '2560x1440', 'changed MW4_RES syncs Resolution');
  assert_eq($sync_kv->{'WindowWidth@0'}, '2560', 'changed MW4_RES syncs WindowWidth');
  assert_eq($sync_kv->{'WindowHeight@0'}, '1440', 'changed MW4_RES syncs WindowHeight');
  assert_eq($sync_kv->{'WindowMaximized@0'}, 'false', 'changed MW4_RES sets WindowMaximized=false');
  print "PASS VRAM safety ceilings, overrides, inline enum/range validation, multi-FG lock, MetalFX round-trip, and MW4_RES sync\n";
}

# --- E. Non-destructive Thermal + HTTPStream Upgrade on Existing Stamped Prefix (never touches MaxFpsInGame) ---
{
  my $pfx = "$tmp/mw4-thermal-upgrade";
  my $players = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path("$players/12345");
  write_file("$pfx/.sil-mw4-preset-v2", "mw4-v2:M1:16g:16g:t1:8p\n");
  write_file("$pfx/.sil-mw4-profile-preset-v1", "mw4-profile-v1:M1:16g:16g:t1:8p\n");
  my $live = "$players/s.1.0.cod26.txt";
  my $gfile = "$players/12345/g.cod26.1.0.l.txt";
  write_file($live, join("\r\n",
    "CapFps\@0;57752;20945 = false",
    "MaxFpsInGame\@0;13305;58861 = 250 // 30 to 300",
    "MaxFpsInMenu\@0;13305;27917 = 120 // 30 to 300",
    "MaxFpsOutOfFocus\@0;35936;15032 = 30 // 5 to 300",
    "ShaderQuality\@0;19450;7764 = Low",
    "ShadingQuality\@0;14472;11445 = Low",
  ));
  write_file($gfile, join("\r\n",
    "HTTPStreamUsageLimit\@0;57752;48403 = false",
    "HTTPStreamLimitMBytes\@0;29045;7764 = 0",
  ));
  run_tune({}, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  my $got = read_file($live);
  my $got_g = read_file($gfile);
  assert_true($got =~ /CapFps\@0;57752;20945 = true/, 'CapFps upgraded');
  assert_true($got =~ /MaxFpsInGame\@0;13305;58861 = 250/, 'MaxFpsInGame untouched');
  assert_true($got =~ /MaxFpsInMenu\@0;13305;27917 = 60/, 'MaxFpsInMenu upgraded');
  assert_true($got =~ /MaxFpsOutOfFocus\@0;35936;15032 = 5/, 'MaxFpsOutOfFocus upgraded');
  assert_true($got_g =~ /HTTPStreamUsageLimit\@0;57752;48403 = true/, 'HTTPStreamUsageLimit upgraded');
  assert_true($got_g =~ /HTTPStreamLimitMBytes\@0;29045;7764 = 2048/, 'HTTPStreamLimitMBytes upgraded');
  # User changing MaxFpsInMenu back to 120 after stamp must persist.
  $got =~ s/MaxFpsInMenu\@0;13305;27917 = 60/MaxFpsInMenu\@0;13305;27917 = 120/;
  write_file($live, $got);
  run_tune({}, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  assert_true(read_file($live) =~ /MaxFpsInMenu\@0;13305;27917 = 120/, 'custom MaxFpsInMenu persists after thermal stamp');

  # One-time non-destructive HD Texture Quality repair on >=16 GB + Launch-1 missing HTTPStreamUsageLimit append.
  my $pfx_hd = "$tmp/mw4-hd-tex-repair";
  my $hd_p = "$pfx_hd/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path("$hd_p/999");
  write_file("$pfx_hd/.sil-mw4-preset-v9", "mw4-v9:M4:24g:20g:s320:t2:10p:w7:v0.700000\n");
  write_file("$pfx_hd/.sil-mw4-profile-preset-v1", "mw4-profile-v1:M4:24g:20g:t2:10p\n");
  write_file("$hd_p/s.1.0.cod26.txt", join("\n",
    "ShaderQuality\@0;19450;7764 = Low",
    "TextureQuality\@0;61129;7764 = 3 // 0 to 3",
    "WorldStreamingQuality\@0;6770;11445 = Low // one of Low, High",
    "TextureFilter\@0;63279;8284 = aniso 4x // one of aniso 4x, aniso 8x, aniso 16x",
  ) . "\n");
  # Minimal Launch-1 profile config missing HTTPStreamUsageLimit & HTTPStreamLimitMBytes lines.
  write_file("$hd_p/999/g.cod26.1.0.l.txt", "Volume\@0;54363;21371 = 0.750000\r\n");
  run_tune({ MW4_HD_TEXTURES => 'cache', MW4_TEXTURE_QUALITY => 'auto' }, $pfx_hd, 2560, 1440, 24, 20, 10, 2, 4, 1, 1, 'auto', 1, 320);
  my $hdkv = parse_kv(read_file("$hd_p/s.1.0.cod26.txt"));
  my $hdgk = parse_kv(read_file("$hd_p/999/g.cod26.1.0.l.txt"));
  assert_eq($hdkv->{'TextureQuality@0'}, '0', 'HD tex repair lifts stale TextureQuality=3 -> 0 on 24 GB');
  assert_eq($hdkv->{'WorldStreamingQuality@0'}, 'High', 'HD tex repair lifts WorldStreamingQuality Low->High');
  assert_eq($hdkv->{'TextureFilter@0'}, 'aniso 16x', 'HD tex repair lifts TextureFilter aniso 4x->16x');
  assert_true(-f "$pfx_hd/.sil-mw4-hd-tex-repair-v1", 'HD tex repair stamps .sil-mw4-hd-tex-repair-v1');
  assert_eq($hdgk->{'HTTPStreamUsageLimit@0'}, 'false', 'Launch-1 missing HTTPStreamUsageLimit appended as false');
  assert_eq($hdgk->{'HTTPStreamLimitMBytes@0'}, '32768', 'Launch-1 missing HTTPStreamLimitMBytes appended');
  # Subsequent user edit to TextureQuality=2 persists (repair is strictly one-time).
  (my $hd_edit = read_file("$hd_p/s.1.0.cod26.txt")) =~ s/TextureQuality\@0;61129;7764 = 0/TextureQuality\@0;61129;7764 = 2/;
  write_file("$hd_p/s.1.0.cod26.txt", $hd_edit);
  run_tune({ MW4_HD_TEXTURES => 'cache', MW4_TEXTURE_QUALITY => 'auto' }, $pfx_hd, 2560, 1440, 24, 20, 10, 2, 4, 1, 1, 'auto', 1, 320);
  assert_eq(parse_kv(read_file("$hd_p/s.1.0.cod26.txt"))->{'TextureQuality@0'}, '2', 'post-repair user edit to TextureQuality=2 persists');
  print "PASS non-destructive thermal/HTTPStream upgrades, HD texture quality one-time repair, Launch-1 HTTPStream append, and untouched MaxFpsInGame\n";
}
PL

# 2. Verify mw4_snapshot_fresh_defaults (pure perl, zero python3) captures rotated .txt0 files and ignores .bak.
sed -n '/^mw4_snapshot_fresh_defaults() {/,/^}$/p' "$kit/mw4.sh" > "$tmp/snap.sh"
test -s "$tmp/snap.sh"
snap_pfx="$tmp/snap-prefix"
snap_players="$snap_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
mkdir -p "$snap_players/player"
printf 'ShaderQuality@0;19450;7764 = Default\r\n' > "$snap_players/s.1.0.cod26.txt0"
printf 'ShaderQuality@0;19450;7764 = BackupOnly\r\n' > "$snap_players/s.1.0.cod26.txt0.bak"
printf 'Volume@0;54363;21371 = 0.800000\r\n' > "$snap_players/player/g.cod26.1.0.l.txt0"
printf 'Volume@0;54363;21371 = 0.100000\r\n' > "$snap_players/player/g.cod26.1.0.l.txt0.bak"
PATH="$tmp/noclt:/usr/bin:/bin" /bin/bash -eu -c '. "'"$tmp/snap.sh"'"; mw4_snapshot_fresh_defaults "'"$snap_pfx"'" 1'
/usr/bin/perl -MJSON::PP=decode_json -e '
  open my $fh, "<:raw", $ARGV[0] or die $!;
  local $/; my $d = decode_json(<$fh>);
  die "bad gfx" unless $d->{graphics}{ShaderQuality} eq "Default";
  die "bad audio" unless $d->{audio}{Volume} eq "0.800000";
' "$snap_pfx/.sil-mw4-initial-v1.json"
echo 'PASS MW4 fresh-defaults snapshot captures rotated .txt0 files, ignores .bak, and needs zero python3'

# 3. Verify GPTK 4 / CrossArchitecture integrity, DLL engine signature hashing, MetalFX check,
#    GPTK 4 < 4.0b4 warning on macOS 27.3+, pure-awk launch-arg detection, Randgrid sc logging,
#    and pure-perl codCrashHandler diagnostic surfacing — all under shadowed no-CLT PATH.
sed -n '/^mw4_macos_version() {/,/^mw4_ensure_crossarch_engine() /p' "$kit/mw4.sh" | sed '$d' > "$tmp/mw4-helpers.sh"
sed -n '/^mw4_detect_launch_args() {/,/^}$/p' "$kit/mw4.sh" >> "$tmp/mw4-helpers.sh"
sed -n '/^mw4_sc_run() {/,/^mw4_tune_profiles() {/p' "$kit/mw4.sh" | sed '$d' >> "$tmp/mw4-helpers.sh"
test -s "$tmp/mw4-helpers.sh"

PATH="$tmp/noclt:/usr/bin:/bin" /bin/bash -eu -c '
  tmp="'"$tmp"'"
  kit="'"$kit"'"
  home="$tmp/sil-home"
  mw4_logs="$home/logs/mw4"
  mw4_ca_prefix="$home/prefix-mw4-crossarch"
  mw4_ca_wine_sha256="deadbeef"
  mw4_ca_overlay="$tmp/overlay.tar.xz"
  mw4_gptk4_dir="$home/cache/gptk4"
  mw4_gptk4_fw="$mw4_gptk4_dir/D3DMetal.framework"
  mw4_gptk4_ca_fw="$mw4_gptk4_dir/CrossArchitecture.framework"
  mkdir -p "$mw4_logs" "$mw4_ca_prefix/drive_c/windows/system32" \
    "$mw4_gptk4_fw/Versions/A" "$mw4_gptk4_ca_fw/Versions/A" \
    "$mw4_gptk4_dir/external" "$mw4_gptk4_dir/wine/aarch64-unix" \
    "$mw4_gptk4_dir/wine/aarch64-windows"
  step() { printf "==> %s\n" "$*"; }
  die() { printf "ERROR: %s\n" "$*" >&2; exit 1; }
  . "$kit/tools/digest.sh"
  . "'"$tmp/mw4-helpers.sh"'"

  printf "overlay-v1\n" > "$mw4_ca_overlay"
  printf "D3DMetal-4.0b4\n" > "$mw4_gptk4_dir/VERSION"
  printf "d3dmetal-bin\n" > "$mw4_gptk4_fw/Versions/A/D3DMetal"
  printf "ca-bin-v1\n" > "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture"
  printf "d3dshared\n" > "$mw4_gptk4_dir/external/libd3dshared.dylib"
  printf "ca-so\n" > "$mw4_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
  for dll in libcrossarchitecture.dll d3d12.dll d3d12core.dll dxgi.dll nvapi64.dll nvngx-on-metalfx.dll; do
    printf "%s-v1\n" "$dll" > "$mw4_gptk4_dir/wine/aarch64-windows/$dll"
  done
  cp "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$mw4_ca_prefix/drive_c/windows/system32/nvngx.dll"
  cp "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$mw4_ca_prefix/drive_c/windows/system32/_nvngx.dll"

  MW4_OS_VERSION=27.3 mw4_has_gptk4_crossarch
  mw4_has_metalfx_dll "$mw4_gptk4_dir" "$mw4_ca_prefix/drive_c/windows/system32"

  # mw4_check_platform honors MW4_OS_VERSION override.
  if ( MW4_OS_VERSION=26.4 mw4_check_platform ) >/dev/null 2>&1; then
    echo "FAIL: mw4_check_platform should reject MW4_OS_VERSION=26.4" >&2
    exit 1
  fi

  # Pure-awk mw4_detect_launch_args parses !start_sp26.bat and falls back cleanly.
  mkdir -p "$tmp/bat-test"
  printf "@echo off\r\nREM sp26-cod.exe ignore\r\nstart \"\" \"sp26\\sp26-cod.exe\" tok_alpha \"tok_beta\" %%*\r\n" > "$tmp/bat-test/!start_sp26.bat"
  bat_args=$(mw4_detect_launch_args "$tmp/bat-test" | tr "\n" " ")
  test "$bat_args" = "tok_alpha tok_beta "
  test "$(mw4_detect_launch_args "$tmp/no-bat")" = "hdeyguxs3zaumvlgvybm2vyc"

  # Missing CrossArchitecture binary, dxgi.dll, or d3d12core.dll must fail CrossArch readiness.
  for req in \
    "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture" \
    "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
  do
    mv "$req" "$req.hide"
    if MW4_OS_VERSION=27.3 mw4_has_gptk4_crossarch; then
      echo "FAIL: mw4_has_gptk4_crossarch passed without $req" >&2
      exit 1
    fi
    mv "$req.hide" "$req"
  done

  # Changing any hashed GPTK 4 DLL or CrossArchitecture binary must refresh the engine signature.
  sig0=$(mw4_crossarch_engine_sig)
  for f in \
    "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture" \
    "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/nvapi64.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  do
    cp "$f" "$f.orig"
    printf "updated\n" >> "$f"
    sig1=$(mw4_crossarch_engine_sig)
    test "$sig1" != "$sig0"
    mv "$f.orig" "$f"
  done
  rm -f "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  sig_no_mfx=$(mw4_crossarch_engine_sig)
  test "$sig_no_mfx" != "$sig0"
  if mw4_has_metalfx_dll "$mw4_gptk4_dir" "$mw4_ca_prefix/drive_c/windows/system32"; then
    echo "FAIL: mw4_has_metalfx_dll should fail when nvngx-on-metalfx.dll is missing" >&2
    exit 1
  fi
  echo "PASS MW4 GPTK 4 CrossArch readiness, DLL engine signature hashing, pure-awk launch args, and MetalFX guard"

  # GPTK 4 < 4.0b4 warning on macOS >= 27.3 only.
  wlog="$home/logs/mw4.log"
  : > "$wlog"
  for old_v in D3DMetal-4.0b1 D3DMetal-4.0b2 D3DMetal-4.0b3; do
    out=$(mw4_gptk4_warn_if_old "$old_v" "$wlog" "27.3")
    printf "%s\n" "$out" | grep -q "==> Warning: Imported Apple GPTK 4 (${old_v}) is older than 4.0b4 on macOS 27.3"
  done
  grep -q "D3DMetal-4.0b3" "$wlog"
  : > "$wlog"
  for ok_case in "D3DMetal-4.0b3:27.2.1" "D3DMetal-4.0b4:27.3" "D3DMetal-4.0b5:27.3" "D3DMetal-4.0:27.3" "D3DMetal-4.1b1:27.4"; do
    v="${ok_case%%:*}"
    osv="${ok_case##*:}"
    if mw4_gptk4_warn_if_old "$v" "$wlog" "$osv" >/dev/null; then
      echo "FAIL: unexpected warning for $ok_case" >&2
      exit 1
    fi
  done
  test ! -s "$wlog"
  echo "PASS MW4 GPTK 4 version warning triggers only for < 4.0b4 on macOS 27.3+"

  # Non-silent Randgrid sc logging (fresh, warm fast-path, already-running, and failure paths).
  fake_wine="'"$tmp"'/fake-wine.sh"
  sc_calls="'"$tmp"'/sc-calls.log"
  cat > "$fake_wine" <<'\''SH'\''
#!/bin/bash
shift # drop "sc"
verb=$1 svc=$2
printf "%s\n" "$verb" >> "'"$tmp"'/sc-calls.log"
case "$FAKE_SC_MODE:$verb" in
  ok:query)
    if [ -f "'"$tmp"'/svc-running" ]; then
      printf "        STATE              : 4  RUNNING\r\n"
      exit 0
    fi
    printf "0024:err:sc:main failed to open service 1060\r\n" >&2
    exit 1
    ;;
  ok:create) exit 0 ;;
  ok:start) touch "'"$tmp"'/svc-running"; exit 0 ;;
  warm:query)
    printf "        STATE              : 1  STOPPED\r\n"
    exit 0
    ;;
  warm:start)
    printf "        STATE              : 4  RUNNING\r\n"
    exit 0
    ;;
  running:query)
    printf "        STATE              : 4  RUNNING\r\n"
    exit 0
    ;;
  fail:query)
    printf "        STATE              : 1  STOPPED\r\n"
    exit 0
    ;;
  fail:start)
    printf "0024:err:sc:main StartService failed 1053\r\n" >&2
    exit 29
    ;;
  *)
    printf "UNEXPECTED sc verb: %s:%s\n" "$FAKE_SC_MODE" "$verb" >&2
    exit 99
    ;;
esac
SH
  chmod +x "$fake_wine"
  : > "$wlog"; : > "$sc_calls"
  rm -f "'"$tmp"'/svc-running"
  FAKE_SC_MODE=ok MW4_SC_POLL_DELAY=0.01 mw4_start_randgrid "$fake_wine" "$wlog" "atvi-randgrid_sr_offline" "C:\\mw4\\Randgrid.sys"
  grep -q "sc create atvi-randgrid_sr_offline rc=0" "$wlog"
  grep -q "STATE=4 RUNNING" "$wlog"
  # Warm fast-path: skips broken sc config (rc=103) and returns immediately when sc start prints RUNNING.
  : > "$wlog"; : > "$sc_calls"
  FAKE_SC_MODE=warm MW4_SC_POLL_DELAY=0.01 mw4_start_randgrid "$fake_wine" "$wlog" "atvi-randgrid_sr_offline" "C:\\mw4\\Randgrid.sys"
  test "$(tr "\n" " " < "$sc_calls")" = "query start "
  ! grep -q "sc config" "$wlog"
  grep -q "sc start atvi-randgrid_sr_offline rc=0 (STATE=4 RUNNING)" "$wlog"
  # Already RUNNING: returns immediately after a single sc query (no config, no start).
  : > "$wlog"; : > "$sc_calls"
  FAKE_SC_MODE=running MW4_SC_POLL_DELAY=0.01 mw4_start_randgrid "$fake_wine" "$wlog" "atvi-randgrid_sr_offline" "C:\\mw4\\Randgrid.sys"
  test "$(tr "\n" " " < "$sc_calls")" = "query "
  : > "$wlog"; : > "$sc_calls"
  if FAKE_SC_MODE=fail MW4_SC_POLL_DELAY=0.01 mw4_start_randgrid "$fake_wine" "$wlog" "atvi-randgrid_sr_offline" "C:\\mw4\\Randgrid.sys"; then
    echo "FAIL: expected failing Randgrid start to return non-zero" >&2
    exit 1
  fi
  ! grep -q "sc config" "$wlog"
  grep -q "StartService failed 1053" "$wlog"
  grep -q "Warning: Randgrid service atvi-randgrid_sr_offline did not report RUNNING" "$wlog"
  echo "PASS MW4 logs Randgrid sc status, skips redundant sc config/poll on warm start, and reports errors cleanly"

  # Pure-perl codCrashHandler diagnostic surfacing (datafile.json, crashhandler.log fallback, mtime filter, symlink safety).
  now=$(date +%s)
  temp_cod="$mw4_ca_prefix/drive_c/users/player/AppData/Local/Temp/Activision/Call of Duty"
  mkdir -p "$temp_cod/old-run" "$temp_cod/new-df"
  printf "{\"sys_error\": 9999, \"exception_code\": 3221225477}\n" > "$temp_cod/old-run/datafile.json"
  touch -t 202001010000 "$temp_cod/old-run/datafile.json"
  test -z "$(mw4_summarize_crash "$mw4_ca_prefix" "$now")"

  # Symlink escaping prefix must be ignored.
  printf "{\"sys_error\": 1337}\n" > "'"$tmp"'/outside.json"
  ln -s "'"$tmp"'/outside.json" "$temp_cod/new-df/datafile.json"
  test -z "$(mw4_summarize_crash "$mw4_ca_prefix" "$now")"
  rm -f "$temp_cod/new-df/datafile.json"

  cat > "$temp_cod/new-df/datafile.json" <<'\''JSON'\''
{
  "sys_error": 6068,
  "exception_code": 3221225477,
  "popup_exception_message": "Allow Steam to Verify the integrity of your game files the next time you start the game.\nThis process will take a few minutes but it might solve your current issue.\r\n\r\nTo contact customer service support, go to https://support.activision.com\r\n\r\nError Code: 0xC0000005 (0x00000000) N\nLocation: 0x0000000140123456\nModule: sp26-cod.exe"
}
JSON
  summary=$(mw4_summarize_crash "$mw4_ca_prefix" "$now")
  printf "%s\n" "$summary" | grep -q "sys_error=6068"
  printf "%s\n" "$summary" | grep -q "ExceptionCode=0xC0000005"
  printf "%s\n" "$summary" | grep -q "Error Code: 0xC0000005"
  printf "%s\n" "$summary" | grep -q "Module: sp26-cod.exe"
  ! printf "%s\n" "$summary" | grep -q "Allow Steam to Verify"

  # Fallback to crashhandler.log when datafile.json is absent.
  rm -f "$temp_cod/new-df/datafile.json"
  cat > "$temp_cod/new-df/crashhandler.log" <<'\''LOG'\''
[04:26:22(021ms) UTC][   INFO][        CMDLINE]: Argument [--exception_info_addr] has been set to : 140697186976064
[04:26:23(100ms) UTC][  ERROR][           CORE]: Fatal DirectX device removed (DEV ERROR 6068)
LOG
  summary2=$(mw4_summarize_crash "$mw4_ca_prefix" "$now")
  printf "%s\n" "$summary2" | grep -q "DEV ERROR 6068"
  ! printf "%s\n" "$summary2" | grep -q "CMDLINE"
  echo "PASS MW4 surfaces codCrashHandler datafile.json / crashhandler.log summaries safely (zero python3)"
'

# 4. Wiring checks for crash-handler reaping, engine shlock/swap, launch lock, symlink guards, Sony Hidraw PIDs, CurrentBuild.
grep -q 'mw4_reap_crash_handlers' "$kit/mw4.sh"
grep -q 'degrading D3DM_ENABLE_METALFX=0' "$kit/mw4.sh"
grep -q 'sil_ca_swap_engine' "$kit/mw4.sh"
grep -q 'sil_ca_acquire_lock "\$mw4_ca_cache/launch\.pid"' "$kit/mw4.sh"
grep -q 'mw4_check_runtime_symlinks' "$kit/mw4.sh"
grep -q '"CurrentBuild"="19045"' "$kit/mw4.sh"
grep -q 'winebus\.sys winehid\.sys hidclass\.sys hidparse\.sys' "$kit/mw4.sh"
grep -q 'Devices\\054c/05c5' "$kit/mw4.sh"
grep -q 'Devices\\054c/0268' "$kit/mw4.sh"
echo 'PASS MW4 crash-handler reaping, MetalFX fallback, engine shlock/swap, launch lock, Sony Hidraw PIDs, and CurrentBuild wired'

# 5. Regression guard for M1-M5+ (Apple7-Apple10+) shader & graphics defaults +
#    sil_dx12_detect_hw chip_family/has_dynamic_caching verification:
#    - M1-M4 (Apple7-Apple9, chip_gen=1..4) default to SIL_SAMPLE_NAN_STAGE_MASK=0x100 (.snm100)
#      when D3DM_SAMPLE_NAN_TO_ZERO=1 and eff_m4_opt=1; M5+ (chip_gen >= 5) and chip_gen=0 leave snm=<unset>;
#    - All chips keep HW RTZ rtz=1 (free HW RTZ on all M1-M5 per AGXCompilerCore field_7d8=1);
#    - Hook 8 SIL_EFT_W3D_FIX=1 (.eft2) + Hook 9 SIL_FOG_SAN_FIX=1 (.fsan1) gated on eff_mw4_rt=1 & LC_UUID;
#    - All chips keep coh=<unset>, pi=0, rgb32=1, sbm=0x100, ffn=1, MW4-native-opt;
#    - MW4_CAP_FIX=0 exports SIL_CAP_FIX=0 (unset by default when armed, cleared on runtime opt-out);
#    - MW4_D3DM_FAST_IR=1 and explicit RTZ/SBM/SNM/COH/YLD/EFT/FSAN overrides isolate DIRHELPER_USER_DIR_SUFFIX cleanly.
/bin/bash -eu -c '
  . "'"$kit"'/tools/dx12-common.sh"
  for row in "1:Apple M1 Pro:Apple7:0" "2:Apple M2 Max:Apple8:0" "3:Apple M3 Pro:Apple9:1" "4:Apple M4 Pro:Apple9:1" "5:Apple M5 Pro:Apple10:1" "6:Apple M6 Ultra:Apple11:1"; do
    IFS=: read -r exp_gen brand exp_fam exp_dc <<< "$row"
    fakebin="'"$tmp"'/hw-m${exp_gen}"
    mkdir -p "$fakebin"
    cat > "$fakebin/sysctl" <<SH
#!/bin/sh
case "\$2" in
  hw.memsize) echo 25769803776 ;;
  hw.perflevel0.physicalcpu) echo 10 ;;
  hw.nperflevels) echo 2 ;;
  machdep.cpu.brand_string) echo "$brand" ;;
  *) exit 1 ;;
esac
SH
    cat > "$fakebin/ioreg" <<SH
#!/bin/sh
echo "      \"gpu-core-count\" = 20"
SH
    chmod +x "$fakebin/sysctl" "$fakebin/ioreg"
    PATH="$fakebin:/usr/bin:/bin" sil_dx12_detect_hw 640
    test "$chip_gen" = "$exp_gen"
    test "$chip_family" = "$exp_fam"
    test "$has_dynamic_caching" = "$exp_dc"
  done
  test "$(sil_dx12_norm_mask 0x7a8 compat_set)" = "7a8"
  test "$(sil_dx12_norm_mask 0x128 compat_set)" = "128"
  test "$(sil_dx12_norm_mask -1 compat_set)" = "0"
'
echo 'PASS sil_dx12_detect_hw chip_family (Apple7..Apple11), has_dynamic_caching (M1-M6), and compat_set mask verified'

sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  export DIRHELPER_USER_DIR_SUFFIX=/p' "$kit/mw4.sh" > "$tmp/mw4-nan-rtz-env.sh"
test -s "$tmp/mw4-nan-rtz-env.sh"
mkdir -p "$tmp/nan-kit/payload/mw4" \
  "$tmp/nan-eng-ok/lib/external/D3DMetal.framework/Resources" \
  "$tmp/nan-eng-bad/lib/external/D3DMetal.framework/Resources"
: > "$tmp/nan-kit/payload/mw4/libmw4-runtime-arm64.dylib"
PATH="$tmp/noclt:/usr/bin:/bin" /usr/bin/perl -e '
  sub mkfat {
    my ($p, $x86, $arm) = @_;
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("NN", 0xCAFEBABE, 2);
    print $fh pack("NNNNN", 0x01000007, 3, 64, 56, 3);
    print $fh pack("NNNNN", 0x0100000C, 0, 128, 56, 3);
    print $fh ("\0" x 16);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  }
  mkfat("$ARGV[0]/nan-eng-ok/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "FB83BFE5000000000000000000000000", "2C8A7377716C33F79B43A553F437692A");
  mkfat("$ARGV[0]/nan-eng-bad/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "2C8A7377716C33F79B43A553F437692A", "DEADBEEF000040008000000000000001");
' "$tmp"
run_mw4_shader_env() {
  local chip=$1
  shift
  PATH="$tmp/noclt:/usr/bin:/bin" env -i PATH="$tmp/noclt:/usr/bin:/bin" "$@" /bin/bash -eu -c '
    . "'"$kit"'/tools/dx12-common.sh"
    chip_gen='"$chip"' mem_gb=16 gpu_tier=1 gptk4_ver=D3DMetal-4.0b4 mw4_ca_engine="${TEST_ENG:-'"$tmp/nan-eng-ok"'}"
    kit="'"$tmp/nan-kit"'" ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto
    f() {
      . "'"$tmp/mw4-nan-rtz-env.sh"'"
      printf "nan=%s,%s pi=%s rgb32=%s rtz=%s sbm=%s ffn=%s coh=%s ov=%s snm=%s cap=%s eft=%s fsan=%s wu=%s cache=%s\n" \
        "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" "$D3DM_POSITION_INVARIANCE" \
        "$D3DM_SUPPORT_RGB32_TYPED_BUFFERS" "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" \
        "${SIL_BC_STAGE_MASK-<unset>}" "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" "${SIL_IR_COHERENT_MASK-<unset>}" \
        "$D3DM_EXE_OVERRIDE" "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" "${SIL_CAP_FIX-<unset>}" \
        "${SIL_EFT_W3D_FIX-<unset>}" "${SIL_FOG_SAN_FIX-<unset>}" "${MW4_WATER_UNALIAS-<unset>}" \
        "$DIRHELPER_USER_DIR_SUFFIX"
    }
    f
  '
}
m0_def=$(run_mw4_shader_env 0 MW4_OS_BUILD=26C62)
m1_def=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62)
m2_def=$(run_mw4_shader_env 2 MW4_OS_BUILD=26C62)
m3_def=$(run_mw4_shader_env 3 MW4_OS_BUILD=26C62)
m4_def=$(run_mw4_shader_env 4 MW4_OS_BUILD=26C62)
m5_def=$(run_mw4_shader_env 5 MW4_OS_BUILD=26C62)
m1_snm_auto=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=auto)
m2_snm_auto=$(run_mw4_shader_env 2 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=auto)
m5_snm_auto=$(run_mw4_shader_env 5 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=auto)
m1_fast=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_D3DM_FAST_IR=1)
m1_rtz0=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=0)
m1_rtz_off=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_D3DM_FORCE_RTZ_TEXWRITE=off D3DM_FORCE_RTZ_TEXWRITE=1)
m1_snm=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=0x104)
m5_snm_100=$(run_mw4_shader_env 5 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=0x100)
m1_snm_off=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100)
m1_snm_dis=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_SAMPLE_NAN_STAGE_MASK=disabled)
m1_sbm0=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_STAGE_BC=0)
m1_cap0=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_CAP_FIX=0)
m1_cap1=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_CAP_FIX=1)
m1_cap_rt0=$(run_mw4_shader_env 1 MW4_OS_BUILD=26C62 MW4_RUNTIME_GUARD=0 MW4_CAP_FIX=0 SIL_CAP_FIX=0)
m4_fsan0=$(run_mw4_shader_env 4 MW4_OS_BUILD=26C62 MW4_FOG_SAN_FIX=0)
m4_eft0=$(run_mw4_shader_env 4 MW4_OS_BUILD=26C62 MW4_EFT_W3D_FIX=0)
m4_bad_uuid=$(run_mw4_shader_env 4 MW4_OS_BUILD=26C62 TEST_ENG="$tmp/nan-eng-bad")
m4_no_ir=$(run_mw4_shader_env 4 MW4_OS_BUILD=26C62 TEST_ENG="$tmp/nan-eng-missing")
m4_yld0=$(run_mw4_shader_env 4 MW4_OS_BUILD=26C62 MW4_IR_ENABLE_YIELD=0)
m5_coh_on=$(run_mw4_shader_env 5 MW4_OS_BUILD=26C62 MW4_IR_COHERENT_MASK=0x100)
m5_coh_off=$(run_mw4_shader_env 5 MW4_OS_BUILD=26C62 MW4_IR_COHERENT_MASK=off SIL_IR_COHERENT_MASK=0x100)
test "$m0_def" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=<unset> cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_def" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m2_def" = "$m1_def"
test "$m3_def" = "$m1_def"
test "$m4_def" = "$m1_def"
test "$m5_def" = "$m0_def"
test "$m1_snm_auto" = "$m1_def"
test "$m2_snm_auto" = "$m1_def"
test "$m5_snm_auto" = "$m5_def"
test "$m1_fast" = "nan=0,0 pi=0 rgb32=0 rtz=<unset> sbm=<unset> ffn=1 coh=<unset> ov=MW4-native-opt snm=<unset> cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc0.nan00.pi0.rgb0.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_rtz0" = "nan=1,1 pi=0 rgb32=1 rtz=0 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz0.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_rtz_off" = "nan=1,1 pi=0 rgb32=1 rtz=<unset> sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_snm" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x104 cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm104.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m5_snm_100" = "$m1_def"
test "$m1_snm_off" = "$m0_def"
test "$m1_snm_dis" = "$m0_def"
test "$m1_sbm0" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=<unset> ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_cap0" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=0 eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_cap1" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=1 eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m1_cap_rt0" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=<unset> ffn=<unset> coh=<unset> ov=gotg.exe snm=<unset> cap=<unset> eft=<unset> fsan=<unset> wu=<unset> cache=io.siliconium.mw4.crossarch.mtl1.bc1.nan11.pi0.rgb1.rtz1.g40b4.os26C62"
test "$m4_fsan0" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=1 fsan=0 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.eft2.ovMW4nativeopt.g40b4.os26C62"
test "$m4_eft0" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=0 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m4_bad_uuid" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=0 fsan=0 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.ovMW4nativeopt.g40b4.os26C62"
test "$m4_no_ir" = "$m4_bad_uuid"
test "$m4_yld0" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=<unset> ov=MW4-native-opt snm=0x100 cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.snm100.pi0.rgb1.rtz1.ffn1.yld0.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m5_coh_on" = "nan=1,1 pi=0 rgb32=1 rtz=1 sbm=0x100 ffn=1 coh=0x100 ov=MW4-native-opt snm=<unset> cap=<unset> eft=1 fsan=1 wu=msaa cache=io.siliconium.mw4.crossarch.mtl1.bc1.sbm100.nan11.pi0.rgb1.rtz1.ffn1.coh100.eft2.fsan1.ovMW4nativeopt.g40b4.os26C62"
test "$m5_coh_off" = "$m5_def"
test "$(printf '%s\n' "$m0_def" "$m1_def" "$m1_rtz0" "$m1_fast" "$m1_rtz_off" "$m1_snm" "$m1_sbm0" "$m4_fsan0" "$m4_eft0" "$m4_bad_uuid" "$m4_yld0" "$m5_coh_on" | awk -F'cache=' '{print $2}' | sort -u | wc -l | tr -d ' ')" -eq 12
echo 'PASS MW4 M1-M4 snm=0x100 default (.snm100) + M1-M5 HW RTZ=1 + Hook 8/9 eft2/fsan1 (fail-closed on mismatched/missing IR UUID) + MW4_CAP_FIX/MW4_WATER_UNALIAS forwarding + isolated cache tags verified'
