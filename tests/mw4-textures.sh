#!/bin/bash
# End-to-end offline verification suite for MW4 High-Res Textures, native C shims,
# resolution/quality overrides, storage-cleanup accounting, and uninstall safety.
# Uses strictly isolated temp directories and loopback sockets (zero network, zero real prefix/game edits).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}

if [ "$(uname -m)" != "arm64" ]; then
  echo "SKIP: MW4 High-Res Textures suite requires Apple Silicon arm64"
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mw4-tex-test.XXXXXX")
bg_pids=""
add_bg_pid() {
  [ -n "${1:-}" ] && bg_pids="${bg_pids:+$bg_pids }$1"
}
cleanup() {
  local p
  for p in $bg_pids; do
    kill -TERM "$p" 2>/dev/null || true
  done
  for p in $bg_pids; do
    wait "$p" 2>/dev/null || true
  done
  chmod -R u+w "$tmp" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

wait_for_port_file() {   # <file> <pid> [max_tenths]
  local pf=$1 pid=$2 tries=${3:-60} i=0 val=""
  while [ "$i" -lt "$tries" ]; do
    if [ -f "$pf" ] && [ ! -L "$pf" ]; then
      val=$(tr -dc '0-9' < "$pf" 2>/dev/null || true)
      if [ -n "$val" ] && [ "$val" -ge 1 ] && [ "$val" -le 65535 ]; then
        printf '%s\n' "$val"
        return 0
      fi
    fi
    kill -0 "$pid" 2>/dev/null || return 1
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

check_macho_hygiene() {   # <binary> <label>
  local bin=$1 lbl=$2 bad_minos bad_libs
  [ -f "$bin" ] || fail "$lbl missing: $bin"
  lipo -verify_arch arm64 "$bin" || fail "$lbl is not arm64"
  codesign --verify --strict "$bin" || fail "$lbl failed strict codesign"
  bad_minos=$(otool -l "$bin" | awk '
    $1 == "cmd" { cmd = $2 }
    cmd == "LC_BUILD_VERSION" && $1 == "minos" {
      split($2, v, /[.]/)
      if (v[1] > 15 || (v[1] == 15 && (v[2] > 0 || v[3] > 0))) print $2
    }')
  [ -z "$bad_minos" ] || fail "$lbl minos too new ($bad_minos)"
  bad_libs=$(otool -L "$bin" | awk 'NR > 1 { print $1 }' | grep -Ev '^(/System/Library/|/usr/lib/|@rpath/|@executable_path/|@loader_path/)' || true)
  [ -z "$bad_libs" ] || fail "$lbl links non-system libs: $bad_libs"
  if LC_ALL=C grep -aFq "$HOME/" "$bin"; then
    fail "$lbl leaked build-machine HOME path"
  fi
}

# ==============================================================================
# LAYER 1: Native ARM64 MW4Textures Helper (inspect, validate-mirror, clear-cache, proxy)
# ==============================================================================
echo "==> Layer 1: MW4Textures native helper (inspect, validate-mirror, clear-cache, live loopback proxy)"

helper_bin=""
if [ -n "${MW4_TEXTURES_BIN:-}" ] && [ -x "$MW4_TEXTURES_BIN" ]; then
  helper_bin="$MW4_TEXTURES_BIN"
elif [ -n "${KIT:-}" ] && [ -x "$kit/../../Helpers/MW4Textures" ]; then
  helper_bin="$kit/../../Helpers/MW4Textures"
elif [ -x "$root/dist/Siliconium.app/Contents/Helpers/MW4Textures" ]; then
  dist_helper="$root/dist/Siliconium.app/Contents/Helpers/MW4Textures"
  dist_fresh=1
  for sf in "$root"/app/MW4Textures/*.swift; do
    if [ -f "$sf" ] && [ "$sf" -nt "$dist_helper" ]; then
      dist_fresh=0
      break
    fi
  done
  if [ "$dist_fresh" = 1 ]; then
    helper_bin="$dist_helper"
  fi
fi
if [ -z "$helper_bin" ]; then
  [ -f "$root/app/MW4Textures/main.swift" ] || fail "missing app/MW4Textures Swift sources"
  helper_bin="$tmp/MW4Textures"
  swiftc -O -target arm64-apple-macosx15.0 \
    -file-prefix-map "$root=." \
    -lsqlite3 \
    -o "$helper_bin" \
    "$root/app/MW4Textures/main.swift" \
    "$root/app/MW4Textures/Inspect.swift" \
    "$root/app/MW4Textures/CacheDB.swift" \
    "$root/app/MW4Textures/ProxyServer.swift"
  codesign -fs - "$helper_bin" 2>/dev/null
fi
check_macho_hygiene "$helper_bin" "MW4Textures"
echo "PASS MW4Textures binary hygiene (arm64, minos <= 15.0, system libs only, strict codesign, zero HOME leaks)"

# 1A. inspect on synthetic OWN_MW4_DIR with KAPI type-4 CDN catalog, 0-byte stub, xpak_cache shard pair, Goldberg offline=1
syn_game="$tmp/syn-game"
syn_cache="$tmp/syn-managed-cache"
mkdir -p "$syn_game/sp26/steam_settings" "$syn_game/xpak_cache" "$syn_cache"

# Build synthetic KAPI type-4 sp26/sp26_cdn.xpak:
#   Header: "KAPI" + zero padding to 0x8000 bytes
#   Record 1 (<= 4 MiB raw): id=0x01, wire=1000, flag=0, raw=2 MiB -> Standard + High + Ultra
#   Record 2 (4..8 MiB raw): id=0x02, wire=2000, flag=1, raw=6 MiB -> High + Ultra
#   Record 3 (> 8 MiB raw):  id=0x03, wire=3000, flag=0, raw=12 MiB -> Ultra only
#   Duplicate of Record 1 (must be deduplicated) + all-zero padding record (ignored)
# Expected totals: totalChunks=3, standardBytes=1000, highBytes=3000, ultraBytes=6000
/usr/bin/perl -e '
  use strict; use warnings;
  my ($out) = @ARGV;
  open my $fh, ">:raw", $out or die "open($out): $!";
  print {$fh} "KAPI" . ("\0" x (0x8000 - 4));
  my @recs = (
    [1, (1000 << 1) | 0, 0, 2 * 1024 * 1024],
    [2, (2000 << 1) | 1, 0, 6 * 1024 * 1024],
    [3, (3000 << 1) | 0, 0, 12 * 1024 * 1024],
    [1, (1000 << 1) | 0, 0, 2 * 1024 * 1024], # duplicate
    [0, 0, 0, 0],                             # zero pad
  );
  for my $r (@recs) {
    print {$fh} pack("Q<L<L<L<", @$r);
  }
  close $fh;
' "$syn_game/sp26/sp26_cdn.xpak"

# 0-byte stub (must be ignored for chunk parsing and counted in cdnStubCount)
: > "$syn_game/sp26/ww_sp26_cdn_stub.xpak"

# Synthetic xpak_cache shard pair (1024 + 4096 = 5120 bytes, 1 shard)
dd if=/dev/zero of="$syn_game/xpak_cache/cache_0_2.xpak" bs=1024 count=1 >/dev/null 2>&1
dd if=/dev/zero of="$syn_game/xpak_cache/cache_0_2.xpakdata" bs=1024 count=4 >/dev/null 2>&1

# Synthetic Goldberg configs.main.ini with offline=1
printf '[main::connectivity]\r\noffline=1\r\n' > "$syn_game/sp26/steam_settings/configs.main.ini"

inspect_json=$("$helper_bin" inspect --game-dir "$syn_game" --cache-dir "$syn_cache")
/usr/bin/perl -MJSON::PP=decode_json -e '
  use strict; use warnings;
  my $d = decode_json($ARGV[0]);
  sub eq_num { my ($k, $w) = @_; die "FAIL $k: got=$d->{$k} want=$w\n" unless defined $d->{$k} && $d->{$k} == $w; }
  sub eq_bool { my ($k, $w) = @_; my $g = $d->{$k} ? 1 : 0; die "FAIL $k: got=$g want=$w\n" unless $g == $w; }
  eq_num("schemaVersion", 1);
  eq_bool("gameDirExists", 1);
  eq_num("cdnCatalogCount", 1);
  eq_num("cdnStubCount", 1);
  eq_num("totalChunks", 3);
  eq_num("standardBytes", 1000);
  eq_num("highBytes", 3000);
  eq_num("ultraBytes", 6000);
  eq_bool("goldbergIniPresent", 1);
  eq_bool("goldbergOffline", 1);
  eq_bool("goldbergBackupPresent", 0);
  eq_bool("symlinksSupported", 1);
  eq_bool("isReadOnly", 0);
  eq_bool("xpakCacheExists", 1);
  eq_num("xpakShardCount", 1);
  eq_num("xpakCacheBytes", 5120);
  eq_bool("xpakCacheIsSymlink", 0);
  eq_bool("sp26XpakCacheExists", 0);
  die "FAIL mirrorKind: $d->{mirrorKind}\n" unless $d->{mirrorKind} eq "none";
' "$inspect_json"
echo "PASS MW4Textures inspect parses KAPI type-4 catalogs, ignores 0-byte stubs, counts xpak_cache shards, detects Goldberg offline=1 and symlinksSupported"

# 1B. validate-mirror on xpak-cache, ccs-mirror, and invalid directory
vm_xpak=$("$helper_bin" validate-mirror --dir "$syn_game/xpak_cache")
/usr/bin/perl -MJSON::PP=decode_json -e '
  my $d = decode_json($ARGV[0]);
  die "bad xpak-cache kind: $d->{kind}" unless $d->{kind} eq "xpak-cache" && $d->{valid} && $d->{shards} == 1 && $d->{bytes} == 5120;
' "$vm_xpak"

bad_mirror="$tmp/bad-mirror"
mkdir -p "$bad_mirror"
printf 'unrelated\n' > "$bad_mirror/readme.txt"
vm_bad=$("$helper_bin" validate-mirror --dir "$bad_mirror")
/usr/bin/perl -MJSON::PP=decode_json -e '
  my $d = decode_json($ARGV[0]);
  die "bad invalid mirror: $d->{kind}" unless $d->{kind} eq "invalid" && !$d->{valid};
' "$vm_bad"

# 1C. clear-cache safety guard: REFUSE unmarked non-empty dir & symlinks, SUCCEED on valid marked cache
unmarked_dir="$tmp/unmarked-user-dir"
mkdir -p "$unmarked_dir/objects/ab"
printf 'precious user data\n' > "$unmarked_dir/precious.txt"
printf 'precious object\n' > "$unmarked_dir/objects/ab/keep.bin"
cc_rc=0
cc_out=$("$helper_bin" clear-cache --cache-dir "$unmarked_dir" 2>&1) || cc_rc=$?
[ "$cc_rc" -ne 0 ] || fail "clear-cache MUST refuse unmarked non-empty directory"
/usr/bin/perl -MJSON::PP=decode_json -e '
  my $d = decode_json($ARGV[0]);
  die "expected ok=false" if $d->{ok};
' "$cc_out"
test -f "$unmarked_dir/precious.txt" || fail "clear-cache deleted file in unmarked dir"
test -f "$unmarked_dir/objects/ab/keep.bin" || fail "clear-cache deleted nested file in unmarked dir"

marked_dir="$tmp/marked-cache"
mkdir -p "$marked_dir/objects/ab" "$marked_dir/side/0123456789abcdef0123456789abcdef"
: > "$marked_dir/.siliconium-mw4-texcache"
printf '1234567890abcdef' > "$marked_dir/objects/ab/00000000000000ab_00000010_0"
printf 'sidepayload' > "$marked_dir/side/0123456789abcdef0123456789abcdef/test.bin"
printf 'sqlite-dummy' > "$marked_dir/index.sqlite"
# Also plant a symlink to an outside victim inside marked cache — clear-cache must NOT delete the victim!
victim_file="$tmp/clear-victim.txt"
printf 'DO NOT DELETE\n' > "$victim_file"
ln -s "$victim_file" "$marked_dir/objects/ab/escape-link"
# Symlinked root itself must be refused
ln -s "$marked_dir" "$tmp/marked-cache-link"
sym_rc=0
"$helper_bin" clear-cache --cache-dir "$tmp/marked-cache-link" >/dev/null 2>&1 || sym_rc=$?
[ "$sym_rc" -ne 0 ] || fail "clear-cache MUST refuse symlinked root"

cc_ok=$("$helper_bin" clear-cache --cache-dir "$marked_dir")
/usr/bin/perl -MJSON::PP=decode_json -e '
  my $d = decode_json($ARGV[0]);
  die "expected ok=true" unless $d->{ok} && $d->{removedFiles} >= 3 && $d->{removedBytes} > 0;
' "$cc_ok"
test ! -e "$marked_dir/objects/ab/00000000000000ab_00000010_0" || fail "marked object not removed"
test ! -e "$marked_dir/index.sqlite" || fail "marked index.sqlite not removed"
test -f "$victim_file" || fail "clear-cache followed symlink and deleted outside victim!"
test -f "$marked_dir/.siliconium-mw4-texcache" || fail "ownership marker not preserved after clear-cache"
echo "PASS MW4Textures clear-cache refuses unmarked dirs & symlink roots, cleans marked cache safely without traversing symlinks"

# 1D. Live offline end-to-end loopback proxy test using stock /usr/bin/perl IO::Socket::INET mock upstream
mock_port_file="$tmp/mock-upstream.port"
mock_hits_log="$tmp/mock-upstream.hits"
cat > "$tmp/mock-upstream.pl" <<'PL'
use strict;
use warnings;
use IO::Socket::INET;
use Digest::MD5 qw(md5_hex);

my ($port_file, $hits_log) = @ARGV;
my $srv = IO::Socket::INET->new(
  LocalAddr => '127.0.0.1',
  LocalPort => 0,
  Proto     => 'tcp',
  Listen    => 16,
  ReuseAddr => 1,
) or die "mock listen failed: $!";

my $port = $srv->sockport();
open my $pf, '>', $port_file or die $!;
print {$pf} "$port\n";
close $pf;

my $good_body = '0123456789ABCDEF';
my $good_md5  = md5_hex($good_body);
my $bad_body  = 'BADPAYLOAD123456';
my $side_body = 'SILICONIUM_SIDE_FILE_DATA';
my $side_md5  = md5_hex($side_body);
my $prefixed_side_body = 'PREFIXED_TR_SIDE_PAYLOAD';
my $prefixed_side_md5  = md5_hex($prefixed_side_body);

$SIG{TERM} = sub { exit 0 };
$SIG{INT}  = sub { exit 0 };

while (my $cli = $srv->accept()) {
  binmode($cli, ':raw');
  my $req = '';
  while (my $line = <$cli>) {
    $req .= $line;
    last if $line eq "\r\n" || $line eq "\n";
  }
  if ($req =~ /^(GET|HEAD)\s+(\S+)\s+HTTP\/1\.[01]/i) {
    my ($method, $path) = (uc($1), $2);
    if (open my $hf, '>>', $hits_log) {
      print {$hf} "$method $path\n";
      close $hf;
    }
    if ($path eq '/pc/iw9_3/23/ab/00000000000000ab_00000010_0') {
      my $hdr = "HTTP/1.1 200 OK\r\n"
              . "Content-Length: " . length($good_body) . "\r\n"
              . "ETag: \"$good_md5\"\r\n"
              . "x-amz-meta-cod-key: deadbeefcafebabe\r\n"
              . "Connection: close\r\n\r\n";
      print {$cli} $hdr;
      print {$cli} $good_body if $method eq 'GET';
    } elsif ($path eq '/tr/0123456789abcdef0123456789abcdef/test.bin') {
      my $hdr = "HTTP/1.1 200 OK\r\n"
              . "Content-Length: " . length($side_body) . "\r\n"
              . "ETag: \"$side_md5\"\r\n"
              . "x-amz-meta-custom: sideval\r\n"
              . "Connection: close\r\n\r\n";
      print {$cli} $hdr;
      print {$cli} $side_body if $method eq 'GET';
    } elsif ($path eq '/pc/iw9_3/23/tr/0123456789abcdef0123456789abcdef/00000000000000ab_00000010_1') {
      my $hdr = "HTTP/1.1 200 OK\r\n"
              . "Content-Length: " . length($prefixed_side_body) . "\r\n"
              . "ETag: \"$prefixed_side_md5\"\r\n"
              . "x-amz-meta-cod-key: feedfacecafebeef\r\n"
              . "Connection: close\r\n\r\n";
      print {$cli} $hdr;
      print {$cli} $prefixed_side_body if $method eq 'GET';
    } elsif ($path eq '/pc/iw9_3/23/cd/00000000000000cd_00000010_0') {
      # Intentionally wrong MD5 ETag to verify proxy rejects & NEVER caches corrupt payloads
      my $hdr = "HTTP/1.1 200 OK\r\n"
              . "Content-Length: " . length($bad_body) . "\r\n"
              . "ETag: \"00000000000000000000000000000000\"\r\n"
              . "x-amz-meta-cod-key: 1122334455667788\r\n"
              . "Connection: close\r\n\r\n";
      print {$cli} $hdr;
      print {$cli} $bad_body if $method eq 'GET';
    } else {
      print {$cli} "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    }
  }
  close $cli;
}
PL
/usr/bin/perl "$tmp/mock-upstream.pl" "$mock_port_file" "$mock_hits_log" &
mock_pid=$!
add_bg_pid "$mock_pid"
mock_port=$(wait_for_port_file "$mock_port_file" "$mock_pid") || fail "mock upstream failed to bind"

# Build read-only ccs-mirror fixture (valid chunk + symlink escape inside objects/)
mirror_dir="$tmp/ccs-mirror"
mkdir -p "$mirror_dir/objects/ef" "$mirror_dir/objects/ee"
printf 'MIRRORCHUNK12345' > "$mirror_dir/objects/ef/00000000000000ef_00000010_0"
mirror_ef_md5=$(/usr/bin/perl -MDigest::MD5=md5_hex -e 'print md5_hex("MIRRORCHUNK12345")')
/usr/bin/sqlite3 "$mirror_dir/index.sqlite" "
  CREATE TABLE chunks (key TEXT PRIMARY KEY, rel_path TEXT, size INTEGER, etag TEXT, meta_json TEXT);
  INSERT INTO chunks VALUES (
    '00000000000000ef_00000010_0',
    'objects/ef/00000000000000ef_00000010_0',
    16,
    '\"$mirror_ef_md5\"',
    '{\"x-amz-meta-cod-key\":\"cafebabedeadbeef\"}'
  );
"
printf 'SECRET_OUTSIDE!!' > "$tmp/secret-16bytes.bin"
ln -s "$tmp/secret-16bytes.bin" "$mirror_dir/objects/ee/00000000000000ee_00000010_0"

# Also validate-mirror recognizes ccs-mirror
vm_ccs=$("$helper_bin" validate-mirror --dir "$mirror_dir")
/usr/bin/perl -MJSON::PP=decode_json -e '
  my $d = decode_json($ARGV[0]);
  die "bad ccs-mirror: $d->{kind}" unless $d->{kind} eq "ccs-mirror" && $d->{valid} && $d->{chunks} >= 1;
' "$vm_ccs"

# Start MW4Textures proxy pointed at mock upstream + read-only mirror
proxy_cache="$tmp/proxy-cache"
proxy_port_file="$tmp/proxy.port"
proxy_pid_file="$tmp/proxy.pid"
proxy_log="$tmp/proxy.log"
"$helper_bin" proxy \
  --cache-dir "$proxy_cache" \
  --limit-gb 1 \
  --mirror-dir "$mirror_dir" \
  --port-file "$proxy_port_file" \
  --pid-file "$proxy_pid_file" \
  --upstream-override "http://127.0.0.1:$mock_port" \
  >"$proxy_log" 2>&1 &
proxy_pid=$!
add_bg_pid "$proxy_pid"
proxy_port=$(wait_for_port_file "$proxy_port_file" "$proxy_pid") || {
  cat "$proxy_log" >&2 || true
  fail "MW4Textures proxy failed to start"
}
test -f "$proxy_cache/.siliconium-mw4-texcache" || fail "proxy did not write .siliconium-mw4-texcache"

# Run raw HTTP/1.1 verification against proxy BEFORE and AFTER stopping mock upstream
cat > "$tmp/http-check.pl" <<'PL'
use strict;
use warnings;
use IO::Socket::INET;
use Digest::MD5 qw(md5_hex);

my ($phase, $port) = @ARGV;

sub req {
  my ($method, $path, $extra_hdrs) = @_;
  $extra_hdrs //= {};
  my $s = IO::Socket::INET->new(
    PeerAddr => '127.0.0.1',
    PeerPort => $port,
    Proto    => 'tcp',
    Timeout  => 10,
  ) or die "connect proxy:$port failed: $!";
  binmode($s, ':raw');
  my $raw_req = "$method $path HTTP/1.1\r\nHost: cod-assets.cdn.callofduty.com\r\nConnection: close\r\n";
  for my $k (sort keys %$extra_hdrs) {
    $raw_req .= "$k: $extra_hdrs->{$k}\r\n";
  }
  $raw_req .= "\r\n";
  print {$s} $raw_req;
  local $/;
  my $resp = <$s>;
  close $s;
  die "empty response for $method $path" unless defined $resp && $resp =~ /\r\n\r\n/;
  my ($hraw, $body) = split /\r\n\r\n/, $resp, 2;
  my @hlines = split /\r\n/, $hraw;
  my $status_line = shift @hlines;
  my ($code) = ($status_line =~ /^HTTP\/1\.[01]\s+(\d{3})/) or die "bad status: $status_line";
  my %hdrs;
  for my $hl (@hlines) {
    if ($hl =~ /^([^:]+):\s*(.*)$/) {
      $hdrs{lc($1)} = $2;
    }
  }
  return ($code, \%hdrs, $body);
}

sub assert_eq {
  my ($g, $w, $m) = @_;
  die "ASSERT FAILED ($m): got=[$g] want=[$w]\n" unless defined($g) && $g eq $w;
}

my $good_body = '0123456789ABCDEF';
my $good_md5  = md5_hex($good_body);
my $side_body = 'SILICONIUM_SIDE_FILE_DATA';
my $prefixed_side_body = 'PREFIXED_TR_SIDE_PAYLOAD';
my $mirror_body = 'MIRRORCHUNK12345';
my $mirror_md5  = md5_hex($mirror_body);

if ($phase eq 'online') {
  # (a) GET chunk from upstream -> 200, exact body, ETag, x-amz-meta-cod-key
  my ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0');
  assert_eq($c, '200', 'GET chunk status');
  assert_eq($b, $good_body, 'GET chunk body');
  assert_eq($h->{'etag'}, "\"$good_md5\"", 'GET chunk ETag');
  assert_eq($h->{'x-amz-meta-cod-key'}, 'deadbeefcafebabe', 'GET chunk cod-key');

  # (b) HEAD chunk -> 200, Content-Length, x-amz-meta-cod-key, empty body
  ($c, $h, $b) = req('HEAD', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0');
  assert_eq($c, '200', 'HEAD chunk status');
  assert_eq($h->{'content-length'}, '16', 'HEAD chunk Content-Length');
  assert_eq($h->{'x-amz-meta-cod-key'}, 'deadbeefcafebabe', 'HEAD chunk cod-key');
  assert_eq(length($b), 0, 'HEAD chunk empty body');

  # (c) Range: bytes=0-7 -> 206 Partial Content + Content-Range + exact slice
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0', { Range => 'bytes=0-7' });
  assert_eq($c, '206', 'Range status');
  assert_eq($h->{'content-range'}, 'bytes 0-7/16', 'Range Content-Range');
  assert_eq($b, '01234567', 'Range slice body');

  # If-Range matching ETag -> 206; mismatched ETag -> full 200
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0',
    { Range => 'bytes=8-15', 'If-Range' => "\"$good_md5\"" });
  assert_eq($c, '206', 'If-Range match -> 206');
  assert_eq($b, '89ABCDEF', 'If-Range match slice');
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0',
    { Range => 'bytes=8-15', 'If-Range' => '"ffffffffffffffffffffffffffffffff"' });
  assert_eq($c, '200', 'If-Range mismatch -> 200');
  assert_eq($b, $good_body, 'If-Range mismatch full body');

  # Out-of-bounds Range -> 416
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0', { Range => 'bytes=100-200' });
  assert_eq($c, '416', 'Invalid Range 416');

  # Side file GET -> 200 + cached (both root /tr/ and sp26-cod.exe /pc/iw9_3/23/tr/ forms)
  ($c, $h, $b) = req('GET', '/tr/0123456789abcdef0123456789abcdef/test.bin');
  assert_eq($c, '200', 'GET side file status');
  assert_eq($b, $side_body, 'GET side file body');
  assert_eq($h->{'x-amz-meta-custom'}, 'sideval', 'GET side file meta');

  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/tr/0123456789abcdef0123456789abcdef/00000000000000ab_00000010_1');
  assert_eq($c, '200', 'GET prefixed /pc/iw9_3/23/tr/ side file status');
  assert_eq($b, $prefixed_side_body, 'GET prefixed /pc/iw9_3/23/tr/ side file body');
  assert_eq($h->{'x-amz-meta-cod-key'}, 'feedfacecafebeef', 'GET prefixed /pc/iw9_3/23/tr/ cod-key');

  # (e) Path traversal -> 404
  for my $bad_path (
    '/pc/iw9_3/../../etc/passwd',
    '/tr/0123456789abcdef0123456789abcdef/../../etc/passwd',
    '/pc/iw9_3/23/tr/0123456789abcdef0123456789abcdef/../../etc/passwd',
    '/etc/passwd'
  ) {
    ($c, $h, $b) = req('GET', $bad_path);
    assert_eq($c, '404', "path traversal rejected ($bad_path)");
  }

  # (g) Corrupt MD5 from upstream -> rejected (502) and NOT cached
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/cd/00000000000000cd_00000010_0');
  assert_eq($c, '502', 'corrupt MD5 rejected with 502');
} elsif ($phase eq 'offline') {
  # (d) With mock upstream STOPPED, cached chunk & side file MUST still serve from SQLite cache!
  my ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ab/00000000000000ab_00000010_0');
  assert_eq($c, '200', 'offline replay chunk status');
  assert_eq($b, $good_body, 'offline replay chunk body');
  assert_eq($h->{'etag'}, "\"$good_md5\"", 'offline replay chunk ETag');
  assert_eq($h->{'x-amz-meta-cod-key'}, 'deadbeefcafebabe', 'offline replay chunk cod-key');

  ($c, $h, $b) = req('GET', '/tr/0123456789abcdef0123456789abcdef/test.bin');
  assert_eq($c, '200', 'offline replay side status');
  assert_eq($b, $side_body, 'offline replay side body');

  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/tr/0123456789abcdef0123456789abcdef/00000000000000ab_00000010_1');
  assert_eq($c, '200', 'offline replay prefixed /pc/iw9_3/23/tr/ status');
  assert_eq($b, $prefixed_side_body, 'offline replay prefixed /pc/iw9_3/23/tr/ body');
  assert_eq($h->{'x-amz-meta-cod-key'}, 'feedfacecafebeef', 'offline replay prefixed /pc/iw9_3/23/tr/ cod-key');

  # Verify keep-alive supports > 128 requests (1024) on a single persistent TCP socket
  # and emits Connection: close on the final (1024th) response before closing the socket.
  {
    my $ks = IO::Socket::INET->new(
      PeerAddr => '127.0.0.1',
      PeerPort => $port,
      Proto    => 'tcp',
      Timeout  => 10,
    ) or die "keep-alive connect failed: $!";
    binmode($ks, ':raw');
    my $ka_max = 1024;
    for my $i (1 .. $ka_max) {
      print {$ks} "HEAD /pc/iw9_3/23/ab/00000000000000ab_00000010_0 HTTP/1.1\r\n"
                . "Host: cod-assets.cdn.callofduty.com\r\n"
                . "Connection: keep-alive\r\n\r\n"
        or die "keep-alive write failed at req #$i: $!";
      my $hraw = '';
      while (my $line = <$ks>) {
        $hraw .= $line;
        last if $line eq "\r\n";
      }
      die "keep-alive empty/EOF response at req #$i" unless $hraw =~ /^HTTP\/1\.1 200 /;
      my ($conn) = ($hraw =~ /^Connection:\s*(\S+)/mi);
      $conn = lc($conn // '');
      if ($i < $ka_max) {
        assert_eq($conn, 'keep-alive', "keep-alive header at req #$i");
      } else {
        assert_eq($conn, 'close', "final keep-alive req #$i must emit Connection: close");
      }
    }
    my $eof_buf = '';
    my $n = sysread($ks, $eof_buf, 16);
    die "expected clean EOF after final Connection: close response (got n=" . ($n // 'undef') . ")"
      if defined($n) && $n > 0;
    close $ks;
  }

  # Corrupt chunk must still fail (never cached!)
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/cd/00000000000000cd_00000010_0');
  assert_eq($c, '502', 'corrupt chunk was never cached');

  # (f) Read-only mirror serving works offline + preserves mirror cod-key
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ef/00000000000000ef_00000010_0');
  assert_eq($c, '200', 'mirror chunk status');
  assert_eq($b, $mirror_body, 'mirror chunk body');
  assert_eq($h->{'etag'}, "\"$mirror_md5\"", 'mirror chunk ETag');
  assert_eq($h->{'x-amz-meta-cod-key'}, 'cafebabedeadbeef', 'mirror chunk cod-key');

  # Symlink escape inside mirror MUST be rejected (O_NOFOLLOW) and NEVER leak secret!
  ($c, $h, $b) = req('GET', '/pc/iw9_3/23/ee/00000000000000ee_00000010_0');
  die "symlink escape in mirror returned 200!" if $c eq '200';
  die "symlink escape leaked secret body!" if defined($b) && index($b, 'SECRET_OUTSIDE') >= 0;
}
PL

/usr/bin/perl "$tmp/http-check.pl" online "$proxy_port"
test ! -e "$proxy_cache/objects/cd/00000000000000cd_00000010_0" || fail "corrupt MD5 chunk was written to disk"

# Stop mock upstream, then prove write-through SQLite cache + read-only mirror serve 100% offline
kill -TERM "$mock_pid" 2>/dev/null || true
wait "$mock_pid" 2>/dev/null || true

/usr/bin/perl "$tmp/http-check.pl" offline "$proxy_port"

# Confirm upstream was hit only ONCE for the cached chunk and ONCE for the prefixed /pc/iw9_3/23/tr/ side file
ab_hits=$(grep -c '/pc/iw9_3/23/ab/00000000000000ab_00000010_0' "$mock_hits_log" || true)
[ "$ab_hits" -eq 1 ] || fail "expected exactly 1 upstream fetch for cached chunk (got $ab_hits)"
tr_hits=$(grep -c '/pc/iw9_3/23/tr/0123456789abcdef0123456789abcdef/00000000000000ab_00000010_1' "$mock_hits_log" || true)
[ "$tr_hits" -eq 1 ] || fail "expected exactly 1 upstream fetch for prefixed /pc/iw9_3/23/tr/ side file (got $tr_hits)"

# Stop proxy cleanly with SIGTERM
kill -TERM "$proxy_pid" 2>/dev/null || true
wait "$proxy_pid" 2>/dev/null || true

# Verify strict Host allowlist (403 Forbidden for non-CDN Host when --upstream-override is NOT set)
allow_port_file="$tmp/allow-proxy.port"
"$helper_bin" proxy --cache-dir "$proxy_cache" --limit-gb 1 --port-file "$allow_port_file" >"$tmp/allow-proxy.log" 2>&1 &
allow_pid=$!
add_bg_pid "$allow_pid"
allow_port=$(wait_for_port_file "$allow_port_file" "$allow_pid") || fail "allowlist proxy failed to start"
/usr/bin/perl -MIO::Socket::INET -e '
  my ($port) = @ARGV;
  my $s = IO::Socket::INET->new(PeerAddr => "127.0.0.1", PeerPort => $port, Proto => "tcp", Timeout => 5) or die $!;
  print {$s} "GET /pc/iw9_3/23/aa/00000000000000aa_00000010_0 HTTP/1.1\r\nHost: evil.example.com\r\nConnection: close\r\n\r\n";
  local $/; my $r = <$s>; close $s;
  die "expected 403 Forbidden for non-CDN Host, got: $r" unless $r =~ /^HTTP\/1\.1 403 /;
' "$allow_port"
kill -TERM "$allow_pid" 2>/dev/null || true
wait "$allow_pid" 2>/dev/null || true
echo "PASS MW4Textures live loopback proxy (GET/HEAD/Range/416, deduplicated offline SQLite replay, side files, traversal 404, host allowlist 403, corrupt MD5 rejection, read-only mirror + O_NOFOLLOW escape guard)"

# 1E. Real-world voidfnc-schema mirror hardening: status=1 filtering + CRLF header-injection guard
vf_mirror="$tmp/voidfnc-mirror"
mkdir -p "$vf_mirror/objects/11" "$vf_mirror/objects/99"
printf 'VOIDFNCCHUNK0011' > "$vf_mirror/objects/11/0000000000000011_00000010_0"
vf_11_md5=$(/usr/bin/perl -MDigest::MD5=md5_hex -e 'print md5_hex("VOIDFNCCHUNK0011")')
/usr/bin/sqlite3 "$vf_mirror/index.sqlite" "
  CREATE TABLE chunks (id INTEGER, wire INTEGER, flag INTEGER, status INTEGER, etag TEXT, cod_key TEXT);
  INSERT INTO chunks VALUES (17, 16, 0, 1, '$vf_11_md5', 'aabbccddeeff0011');
  INSERT INTO chunks VALUES (34, 16, 0, 0, '00000000000000000000000000000000', 'pending1');
  INSERT INTO chunks VALUES (51, 16, 0, 0, '00000000000000000000000000000000', 'pending2');
"
vm_vf=$("$helper_bin" validate-mirror --dir "$vf_mirror")
/usr/bin/perl -MJSON::PP=decode_json -e '
  my $d = decode_json($ARGV[0]);
  die "voidfnc validate-mirror mismatch: chunks=$d->{chunks} bytes=$d->{bytes} kind=$d->{kind}\n"
    unless $d->{kind} eq "ccs-mirror" && $d->{valid} && $d->{chunks} == 1 && $d->{bytes} == 16;
' "$vm_vf"

# Add a second status=1 chunk with signed-negative 64-bit id (0xffffffffffffff99 = -103) and CRLF-poisoned cod_key
printf 'CRLFPOISONED0099' > "$vf_mirror/objects/99/ffffffffffffff99_00000010_0"
vf_99_md5=$(/usr/bin/perl -MDigest::MD5=md5_hex -e 'print md5_hex("CRLFPOISONED0099")')
/usr/bin/sqlite3 "$vf_mirror/index.sqlite" "
  INSERT INTO chunks VALUES (-103, 16, 0, 1, '$vf_99_md5', 'deadbeef' || char(13) || char(10) || 'X-Injected: evil');
"

vf_cache="$tmp/vf-proxy-cache"
vf_port_file="$tmp/vf-proxy.port"
"$helper_bin" proxy --cache-dir "$vf_cache" --limit-gb 1 --mirror-dir "$vf_mirror" --offline-only --port-file "$vf_port_file" >"$tmp/vf-proxy.log" 2>&1 &
vf_pid=$!
add_bg_pid "$vf_pid"
vf_port=$(wait_for_port_file "$vf_port_file" "$vf_pid") || {
  cat "$tmp/vf-proxy.log" >&2 || true
  fail "voidfnc mirror proxy failed to start"
}
/usr/bin/perl -MIO::Socket::INET -e '
  use strict; use warnings;
  my ($port, $md5_11, $md5_99) = @ARGV;
  sub fetch {
    my ($path) = @_;
    my $s = IO::Socket::INET->new(PeerAddr => "127.0.0.1", PeerPort => $port, Proto => "tcp", Timeout => 5) or die $!;
    binmode($s, ":raw");
    print {$s} "GET $path HTTP/1.1\r\nHost: cod-assets.cdn.callofduty.com\r\nConnection: close\r\n\r\n";
    local $/; my $raw = <$s>; close $s;
    die "empty response for $path" unless defined $raw && $raw =~ /\r\n\r\n/;
    my ($hraw, $body) = split /\r\n\r\n/, $raw, 2;
    my @lines = split /\r\n/, $hraw;
    my $st = shift @lines;
    my %h;
    for my $l (@lines) { $h{lc($1)} = $2 if $l =~ /^([^:]+):\s*(.*)$/; }
    return ($st, $hraw, \%h, $body);
  }
  my ($st1, $hr1, $h1, $b1) = fetch("/pc/iw9_3/23/11/0000000000000011_00000010_0");
  die "voidfnc status=1 failed: $st1" unless $st1 =~ /^HTTP\/1\.1 200 /;
  die "voidfnc body mismatch" unless $b1 eq "VOIDFNCCHUNK0011";
  die "voidfnc etag mismatch: $h1->{etag}" unless ($h1->{etag} // "") eq "\"$md5_11\"";
  die "voidfnc cod-key mismatch: " . ($h1->{"x-amz-meta-cod-key"} // "<missing>")
    unless ($h1->{"x-amz-meta-cod-key"} // "") eq "aabbccddeeff0011";

  my ($st2, $hr2, $h2, $b2) = fetch("/pc/iw9_3/23/99/ffffffffffffff99_00000010_0");
  die "crlf chunk failed: $st2" unless $st2 =~ /^HTTP\/1\.1 200 /;
  die "crlf body mismatch (response split?)" unless $b2 eq "CRLFPOISONED0099";
  die "crlf etag mismatch" unless ($h2->{etag} // "") eq "\"$md5_99\"";
  die "CRLF header injection leaked X-Injected header!\n$hr2" if $hr2 =~ /x-injected/i;
  die "CRLF-poisoned x-amz-meta-cod-key was not dropped!\n$hr2" if exists $h2->{"x-amz-meta-cod-key"};
' "$vf_port" "$vf_11_md5" "$vf_99_md5"
kill -TERM "$vf_pid" 2>/dev/null || true
wait "$vf_pid" 2>/dev/null || true
echo "PASS MW4Textures voidfnc-schema mirror status=1 filtering, signed 64-bit id lookup, and CRLF header-injection guard"

# ==============================================================================
# LAYER 2: Native C Shims (libmw4-wineserver-net-arm64.dylib & libmw4-runtime-arm64.dylib)
# ==============================================================================
echo "==> Layer 2: Native C shims (wineserver-net connect interposer & runtime getaddrinfo sentinel)"

ws_net_dylib="$kit/payload/mw4/libmw4-wineserver-net-arm64.dylib"
rt_dylib="$kit/payload/mw4/libmw4-runtime-arm64.dylib"
check_macho_hygiene "$ws_net_dylib" "libmw4-wineserver-net-arm64.dylib"
check_macho_hygiene "$rt_dylib" "libmw4-runtime-arm64.dylib"

# Verify source compiles cleanly with -Wall -Wextra -Werror
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmw4-wineserver-net-arm64.dylib" \
  -o "$tmp/rebuilt-ws-net.dylib" "$root/kit/tools/mw4-wineserver-net-arm64.c"
codesign -fs - "$tmp/rebuilt-ws-net.dylib" 2>/dev/null

# Ephemeral loopback TCP echo server for wineserver-net shim connect() tests
echo_port_file="$tmp/echo.port"
cat > "$tmp/echo-srv.pl" <<'PL'
use strict;
use warnings;
use IO::Socket::INET;
my ($pf) = @ARGV;
my $srv = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', Listen => 16, ReuseAddr => 1) or die $!;
open my $fh, '>', $pf or die $!;
print {$fh} $srv->sockport(), "\n";
close $fh;
$SIG{TERM} = sub { exit 0 };
while (my $c = $srv->accept()) {
  print {$c} "SHIM_LOOPBACK_OK\n";
  close $c;
}
PL
/usr/bin/perl "$tmp/echo-srv.pl" "$echo_port_file" &
echo_pid=$!
add_bg_pid "$echo_pid"
echo_port=$(wait_for_port_file "$echo_port_file" "$echo_pid") || fail "echo listener failed to bind"

cat > "$tmp/ws-net-probe.c" <<'C'
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static int check_banner(int fd) {
    char buf[64];
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    if (n <= 0) return -1;
    buf[n] = '\0';
    return strstr(buf, "SHIM_LOOPBACK_OK") ? 0 : -2;
}

static int connect_v4(const char *ip, uint16_t port, int want_ok) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 10;
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_len = sizeof(sa);
    sa.sin_family = AF_INET;
    sa.sin_port = htons(port);
    inet_pton(AF_INET, ip, &sa.sin_addr);
    int rc = connect(fd, (struct sockaddr *)&sa, sizeof(sa));
    if (want_ok) {
        if (rc != 0 || check_banner(fd) != 0) { close(fd); return 11; }
    } else {
        if (rc == 0) { close(fd); return 12; }
    }
    close(fd);
    return 0;
}

static int connect_v6_mapped_v6only(const char *v6addr, uint16_t port, int want_ok) {
    int fd = socket(AF_INET6, SOCK_STREAM, 0);
    if (fd < 0) return 20;
    int one = 1;
    if (setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, sizeof(one)) != 0) {
        close(fd);
        return 21;
    }
    struct sockaddr_in6 sa6;
    memset(&sa6, 0, sizeof(sa6));
    sa6.sin6_len = sizeof(sa6);
    sa6.sin6_family = AF_INET6;
    sa6.sin6_port = htons(port);
    inet_pton(AF_INET6, v6addr, &sa6.sin6_addr);
    int rc = connect(fd, (struct sockaddr *)&sa6, sizeof(sa6));
    if (want_ok) {
        if (rc != 0 || check_banner(fd) != 0) {
            fprintf(stderr, "v6 connect(%s:%u) failed errno=%d\n", v6addr, port, errno);
            close(fd);
            return 22;
        }
    } else {
        if (rc == 0) {
            fprintf(stderr, "v6 connect(%s:%u) unexpectedly succeeded\n", v6addr, port);
            close(fd);
            return 23;
        }
    }
    close(fd);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3) return 1;
    const char *mode = argv[1];
    uint16_t port = (uint16_t)atoi(argv[2]);
    if (strcmp(mode, "noop") == 0) {
        if (connect_v4("127.0.0.1", port, 1) != 0) return 2;
        if (connect_v6_mapped_v6only("::ffff:127.0.0.1", port, 0) != 0) return 3;
        return 0;
    }
    if (strcmp(mode, "netfix") == 0) {
        if (connect_v6_mapped_v6only("::ffff:127.0.0.1", port, 1) != 0) return 4;
        return 0;
    }
    if (strcmp(mode, "proxy") == 0) {
        if (connect_v4("127.0.26.1", 80, 1) != 0) return 5;
        if (connect_v6_mapped_v6only("::ffff:127.0.26.1", 80, 1) != 0) return 6;
        if (connect_v4("127.0.0.1", port, 1) != 0) return 7;
        return 0;
    }
    return 99;
}
C
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/ws-net-probe" "$tmp/ws-net-probe.c"
codesign -fs - "$tmp/ws-net-probe" 2>/dev/null

# Baseline (without shim): v6-only ::ffff:127.0.0.1 fails on macOS XNU
"$tmp/ws-net-probe" noop "$echo_port" || fail "baseline macOS v6only check failed"
# Test 1: shim loaded with env unset -> pass-through no-op
env -u MW4_WS_NET_FIX -u MW4_CDN_PROXY_PORT DYLD_INSERT_LIBRARIES="$ws_net_dylib" "$tmp/ws-net-probe" noop "$echo_port" \
  || fail "libmw4-wineserver-net-arm64.dylib was not a no-op with env unset"
# Test 2: MW4_WS_NET_FIX=1 -> AF_INET6 IPV6_V6ONLY=1 connect(::ffff:127.0.0.1:<port>) succeeds!
env -u MW4_CDN_PROXY_PORT MW4_WS_NET_FIX=1 DYLD_INSERT_LIBRARIES="$ws_net_dylib" "$tmp/ws-net-probe" netfix "$echo_port" \
  || fail "MW4_WS_NET_FIX=1 failed to unblock AF_INET6 IPV6_V6ONLY=1 mapped connect"
# Test 3: MW4_CDN_PROXY_PORT=<port> -> 127.0.26.1:80 AND ::ffff:127.0.26.1:80 BOTH redirect to <port>!
MW4_CDN_PROXY_PORT="$echo_port" DYLD_INSERT_LIBRARIES="$ws_net_dylib" "$tmp/ws-net-probe" proxy "$echo_port" \
  || fail "MW4_CDN_PROXY_PORT failed to redirect IPv4/IPv6 sentinel 127.0.26.1:80"
kill -TERM "$echo_pid" 2>/dev/null || true
wait "$echo_pid" 2>/dev/null || true
echo "PASS libmw4-wineserver-net-arm64.dylib (env-unset no-op, MW4_WS_NET_FIX=1 v6only dual-stack fix, IPv4 & IPv6 127.0.26.1:80 redirect)"

# Test libmw4-runtime-arm64.dylib getaddrinfo sentinel interposition
cat > "$tmp/gai-probe.c" <<'C'
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>

static int check_resolve(const char *host, int family, const char *want_ip) {
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = family;
    hints.ai_socktype = SOCK_STREAM;
    int rc = getaddrinfo(host, "80", &hints, &res);
    if (rc != 0 || !res) {
        fprintf(stderr, "getaddrinfo(%s, fam=%d) failed: %s\n", host, family, gai_strerror(rc));
        return 1;
    }
    char buf[INET6_ADDRSTRLEN] = {0};
    if (res->ai_family == AF_INET) {
        struct sockaddr_in *sin = (struct sockaddr_in *)res->ai_addr;
        inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf));
        if (ntohs(sin->sin_port) != 80) { freeaddrinfo(res); return 2; }
    } else if (res->ai_family == AF_INET6) {
        struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)res->ai_addr;
        inet_ntop(AF_INET6, &sin6->sin6_addr, buf, sizeof(buf));
        if (ntohs(sin6->sin6_port) != 80) { freeaddrinfo(res); return 3; }
    } else {
        freeaddrinfo(res);
        return 4;
    }
    freeaddrinfo(res);
    if (want_ip && strcasecmp(buf, want_ip) != 0) {
        fprintf(stderr, "getaddrinfo(%s, fam=%d) got=%s want=%s\n", host, family, buf, want_ip);
        return 5;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    if (strcmp(argv[1], "off") == 0) {
        return check_resolve("localhost", AF_INET, "127.0.0.1");
    }
    if (strcmp(argv[1], "on") == 0) {
        const char *hosts[] = {
            "cod-assets.cdn.callofduty.com",
            "COD-ASSETS.CDN.CALLOFDUTY.COM.",
            "cod-assets.cdn.blizzard.com",
            "cod-assets.cdn.blizzard.com.",
        };
        for (size_t i = 0; i < sizeof(hosts) / sizeof(hosts[0]); i++) {
            if (check_resolve(hosts[i], AF_UNSPEC, "127.0.26.1") != 0) return 10;
            if (check_resolve(hosts[i], AF_INET,   "127.0.26.1") != 0) return 11;
            if (check_resolve(hosts[i], AF_INET6,  "::ffff:127.0.26.1") != 0) return 12;
        }
        /* Non-CDN host must remain normal localhost */
        if (check_resolve("localhost", AF_INET, "127.0.0.1") != 0) return 13;
        return 0;
    }
    return 99;
}
C
# Name probe binary mw4-runtime-test so it matches mw4-runtime-arm64's test allowlist if needed
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/mw4-runtime-test" "$tmp/gai-probe.c"
codesign -fs - "$tmp/mw4-runtime-test" 2>/dev/null

env -u MW4_CDN_PROXY_PORT MW4_RUNTIME_GUARD=0 DYLD_INSERT_LIBRARIES="$rt_dylib" "$tmp/mw4-runtime-test" off \
  || fail "libmw4-runtime-arm64 getaddrinfo pass-through failed"
MW4_CDN_PROXY_PORT=12345 MW4_RUNTIME_GUARD=0 DYLD_INSERT_LIBRARIES="$rt_dylib" "$tmp/mw4-runtime-test" on \
  || fail "libmw4-runtime-arm64 getaddrinfo sentinel failed for CDN hostnames"
echo "PASS libmw4-runtime-arm64.dylib getaddrinfo sentinel (pass-through when unset, both CoD & Blizzard CDNs -> 127.0.26.1 / ::ffff:127.0.26.1, libc freeaddrinfo clean)"

# ==============================================================================
# LAYER 3: kit/mw4.sh, crossarch-engine.sh, storage-cleanup.py, uninstall.sh
# ==============================================================================
echo "==> Layer 3: kit/mw4.sh, crossarch-engine.sh, storage-cleanup.py, uninstall.sh"

# 3A. Zero python3 in kit/mw4.sh + shadowed no-CLT PATH
if awk '{ s = $0; sub(/#.*/, "", s) } s ~ /python3/ { print NR ": " $0; found=1 } END { exit !found }' "$kit/mw4.sh"; then
  fail "kit/mw4.sh must have ZERO python3 invocations"
fi
mkdir -p "$tmp/noclt"
cat > "$tmp/noclt/python3" <<'SH'
#!/bin/sh
echo "FAIL: python3 must not be invoked by kit/mw4.sh helpers" >&2
exit 99
SH
chmod +x "$tmp/noclt/python3"
echo "PASS kit/mw4.sh has zero python3 invocations"

# 3B. Config tuner tests: defaults (HD off), HD cache/live HTTPStream + restore, upscaling & texture quality overrides, MW4_RES Auto re-sync
sed -n '/^# MW4_TUNE_PERL_BEGIN$/,/^# MW4_TUNE_PERL_END$/p' "$kit/mw4.sh" > "$tmp/tune.pl"
test -s "$tmp/tune.pl"

PATH="$tmp/noclt:/usr/bin:/bin" /usr/bin/perl - "$tmp" <<'PL'
use strict;
use warnings;
use File::Path qw(make_path);

my $tmp = $ARGV[0];
my $tune_pl = "$tmp/tune.pl";

sub read_file {
  my ($p) = @_;
  open my $fh, '<:raw', $p or die "open($p): $!";
  local $/; my $d = <$fh>; close $fh;
  return $d;
}
sub write_file {
  my ($p, $d) = @_;
  open my $fh, '>:raw', $p or die "write($p): $!";
  print {$fh} $d or die $!;
  close $fh;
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
sub run_tune {
  my ($env_ref, @args) = @_;
  local %ENV = (%ENV,
    MW4_HD_TEXTURES => 'off',
    MW4_HD_STREAM_LIMIT_MB => '',
    MW4_UPSCALING_QUALITY => 'auto',
    MW4_TEXTURE_QUALITY => 'auto',
    MW4_RES => '',
    MW4_REFLECTION_STAGES => '',
    MW4_LIGHTING_GUARD => '1',
    MW4_AIM_INPUT => 'auto',
    SIL_CONTROLLER_CONNECTED => '0',
    MW4_WORKERS => '',
    MW4_VRAM_SCALE => '',
    %$env_ref);
  my $rc = system('/usr/bin/perl', $tune_pl, @args);
  die "tune.pl failed rc=$rc" if $rc != 0;
}
sub assert_eq {
  my ($g, $w, $m) = @_;
  die "ASSERT FAILED ($m): got=[$g] want=[$w]\n" unless defined($g) && $g eq $w;
}

# 1. Default MW4_HD_TEXTURES=off keeps HTTPStreamUsageLimit=true + 1024/2048/4096 and exact v9 defaults
for my $case ([8, '1024', '2', 'Maximum Performance'], [16, '2048', '1', 'Balanced'], [36, '4096', '0', 'Maximum Quality']) {
  my ($ram, $exp_mb, $exp_tex, $exp_dlss) = @$case;
  my $tier = $ram >= 36 ? 3 : 1;
  my $score = $ram >= 36 ? 560 : ($ram >= 16 ? 160 : 80);
  my $pfx = "$tmp/tune-def-$ram";
  my $pdir = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path("$pdir/1001");
  write_file("$pdir/1001/g.cod26.1.0.l.txt", "HTTPStreamUsageLimit\@0;57752;48403 = false\nHTTPStreamLimitMBytes\@0;29045;7764 = 0\n");
  run_tune({}, $pfx, 1920, 1080, $ram, 16, 8, $tier, 1, 1, 1, 'auto', 1, $score);
  my $kv  = parse_kv(read_file("$pdir/s.1.0.cod26.txt"));
  my $gkv = parse_kv(read_file("$pdir/1001/g.cod26.1.0.l.txt"));
  assert_eq($gkv->{'HTTPStreamUsageLimit@0'}, 'true', "off $ram GB HTTPStreamUsageLimit=true");
  assert_eq($gkv->{'HTTPStreamLimitMBytes@0'}, $exp_mb, "off $ram GB HTTPStreamLimitMBytes=$exp_mb");
  assert_eq($kv->{'TextureQuality@0'}, $exp_tex, "auto $ram GB TextureQuality=$exp_tex");
  assert_eq($kv->{'DLSSPerfModeMP@0'}, $exp_dlss, "auto $ram GB DLSSPerfModeMP=$exp_dlss");
}

# 2. MW4_HD_TEXTURES=cache -> HTTPStreamUsageLimit=false, HTTPStreamLimitMBytes=32768 (or custom);
#    reverting to off restores HTTPStreamUsageLimit=true + 2048!
{
  my $pfx = "$tmp/tune-hd-toggle";
  my $pdir = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path("$pdir/1001");
  my $gfile = "$pdir/1001/g.cod26.1.0.l.txt";
  write_file($gfile, "HTTPStreamUsageLimit\@0;57752;48403 = true\nHTTPStreamLimitMBytes\@0;29045;7764 = 2048\n");
  run_tune({ MW4_HD_TEXTURES => 'cache' }, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  my $gkv = parse_kv(read_file($gfile));
  assert_eq($gkv->{'HTTPStreamUsageLimit@0'}, 'false', 'HD cache sets HTTPStreamUsageLimit=false');
  assert_eq($gkv->{'HTTPStreamLimitMBytes@0'}, '32768', 'HD cache sets HTTPStreamLimitMBytes=32768');

  run_tune({ MW4_HD_TEXTURES => 'cache', MW4_HD_STREAM_LIMIT_MB => '16384' }, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  $gkv = parse_kv(read_file($gfile));
  assert_eq($gkv->{'HTTPStreamLimitMBytes@0'}, '16384', 'HD cache honors custom MW4_HD_STREAM_LIMIT_MB=16384');

  run_tune({ MW4_HD_TEXTURES => 'off' }, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  $gkv = parse_kv(read_file($gfile));
  assert_eq($gkv->{'HTTPStreamUsageLimit@0'}, 'true', 'reverting HD->off restores HTTPStreamUsageLimit=true');
  assert_eq($gkv->{'HTTPStreamLimitMBytes@0'}, '2048', 'reverting HD->off restores HTTPStreamLimitMBytes=2048');
}

# 3. MW4_UPSCALING_QUALITY=Balanced + MW4_TEXTURE_QUALITY=0 overrides (and MetalFX=0 ignores upscaling override)
{
  my $pfx = "$tmp/tune-overrides";
  my $pdir = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path($pdir);
  run_tune({ MW4_UPSCALING_QUALITY => 'Balanced', MW4_TEXTURE_QUALITY => '0' },
           $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  my $kv = parse_kv(read_file("$pdir/s.1.0.cod26.txt"));
  assert_eq($kv->{'DLSSPerfModeMP@0'}, 'Balanced', 'MW4_UPSCALING_QUALITY=Balanced writes DLSSPerfModeMP');
  assert_eq($kv->{'TextureQuality@0'}, '0', 'MW4_TEXTURE_QUALITY=0 writes TextureQuality=0');

  # When MetalFX is off (ca_mfx=0), MW4_UPSCALING_QUALITY does not force DLSSPerfModeMP
  my $pfx2 = "$tmp/tune-nomfx";
  make_path("$pfx2/drive_c/users/player");
  run_tune({ MW4_UPSCALING_QUALITY => 'Native Resolution', MW4_TEXTURE_QUALITY => 'auto' },
           $pfx2, 1920, 1080, 16, 16, 8, 1, 1, 1, 0, 'auto', 1, 160);
  my $kv2 = parse_kv(read_file("$pfx2/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod26.txt"));
  assert_eq($kv2->{'DLSSPerfModeMP@0'}, 'Balanced', 'MetalFX=0 preserves default T1b DLSSPerfModeMP');
  assert_eq($kv2->{'TextureQuality@0'}, '1', 'auto preserves 16 GB v9 TextureQuality=1');
}

# 4. MW4_RES Auto re-sync: explicit 2560 1440 -> revert to "" re-syncs back to planned 1920x1080
{
  my $pfx = "$tmp/tune-res-resync";
  my $pdir = "$pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players";
  make_path($pdir);
  run_tune({ MW4_RES => '2560 1440' }, $pfx, 2560, 1440, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  assert_eq(parse_kv(read_file("$pdir/s.1.0.cod26.txt"))->{'Resolution@0'}, '2560x1440', 'explicit MW4_RES=2560 1440');
  run_tune({ MW4_RES => '' }, $pfx, 1920, 1080, 16, 16, 8, 1, 1, 1, 1, 'auto', 1, 160);
  my $kv = parse_kv(read_file("$pdir/s.1.0.cod26.txt"));
  assert_eq($kv->{'Resolution@0'}, '1920x1080', 'reverting MW4_RES="" re-syncs Resolution back to 1920x1080');
  assert_eq($kv->{'WindowWidth@0'}, '1920', 'reverting MW4_RES="" re-syncs WindowWidth');
  assert_eq($kv->{'WindowHeight@0'}, '1080', 'reverting MW4_RES="" re-syncs WindowHeight');
  die "res stamp not removed" if -e "$pfx/.sil-mw4-res-v1";
}
PL
echo "PASS mw4_tune_profiles verifies HD off defaults, HD cache HTTPStream toggle+restore, upscaling/texture overrides, and MW4_RES Auto re-sync"

# 3C. Helper isolation tests: mw4_start_wineserver, Goldberg backup+exact restore, reversible xpak_cache links, real dir protection, exFAT skip
sed -n '/^# MW4_HD_TEXTURES_BEGIN$/,/^# MW4_HD_TEXTURES_END$/p' "$kit/mw4.sh" > "$tmp/hd-helpers.sh"
sed -n '/^mw4_start_wineserver() {/,/^}$/p' "$kit/mw4.sh" >> "$tmp/hd-helpers.sh"
test -s "$tmp/hd-helpers.sh"

PATH="$tmp/noclt:/usr/bin:/bin" /bin/bash -eu -c '
  tmp="'"$tmp"'"
  kit="'"$kit"'"
  home="$tmp/kit-home"
  mw4_ca_cache="$home/cache/mw4-crossarch"
  mw4_logs="$home/logs/mw4"
  mkdir -p "$mw4_ca_cache" "$mw4_logs"
  step() { printf "==> %s\n" "$*"; }
  . "$kit/tools/crossarch-engine.sh"
  . "'"$tmp/hd-helpers.sh"'"

  # 1. mw4_start_wineserver: MW4_HD_TEXTURES=off must NOT inject libmw4-wineserver-net-arm64.dylib;
  #    MW4_HD_TEXTURES=cache MUST inject both msync + wineserver-net shims with MW4_WS_NET_FIX=1 & MW4_CDN_PROXY_PORT.
  ws_log="$tmp/ws-env.log"
  fake_ws() {
    printf "dyld=%s|fix=%s|port=%s|arg=%s\n" \
      "${DYLD_INSERT_LIBRARIES-<unset>}" "${MW4_WS_NET_FIX-<unset>}" "${MW4_CDN_PROXY_PORT-<unset>}" "$1" > "$ws_log"
  }
  WINESERVER=fake_ws MW4_HD_TEXTURES=off mw4_start_wineserver
  out_off=$(cat "$ws_log")
  case "$out_off" in
    *libmw4-wineserver-net-arm64.dylib*) echo "FAIL: net shim injected when HD=off: $out_off" >&2; exit 1 ;;
    *libmw4-msync-vmmap.dylib*"|fix=<unset>|port=<unset>|arg=-p60") ;;
    *) echo "FAIL: unexpected wineserver env when HD=off: $out_off" >&2; exit 1 ;;
  esac

  WINESERVER=fake_ws MW4_HD_TEXTURES=cache MW4_CDN_PROXY_PORT=43210 mw4_start_wineserver
  out_on=$(cat "$ws_log")
  case "$out_on" in
    *libmw4-msync-vmmap.dylib*:*libmw4-wineserver-net-arm64.dylib*"|fix=1|port=43210|arg=-p60") ;;
    *) echo "FAIL: unexpected wineserver env when HD=cache: $out_on" >&2; exit 1 ;;
  esac

  # 2. Default MW4_HD_TEXTURES=off must NOT touch OWN_MW4_DIR at all
  gdir="$tmp/own-mw4"
  sdir="$gdir/sp26"
  mkdir -p "$sdir/steam_settings"
  orig_ini=$(printf "[main::connectivity]\r\noffline=1\r\n# keep comment\r\n")
  printf "%s" "$orig_ini" > "$sdir/steam_settings/configs.main.ini"
  MW4_HD_TEXTURES=off MW4_HD_GOLDBERG_NET=0 MW4_HD_LINK_XPAK_CACHE=0 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test ! -e "$sdir/steam_settings/configs.main.ini.siliconium-bak"
  test ! -e "$gdir/xpak_cache"
  test ! -e "$sdir/xpak_cache"
  test "$(cat "$sdir/steam_settings/configs.main.ini")" = "$orig_ini"

  # 3. Goldberg opt-in creates .siliconium-bak, sets offline=0 & disable_lan_only=1, and restores EXACT original bytes on disable
  cp "$sdir/steam_settings/configs.main.ini" "$tmp/orig-goldberg.ini"
  MW4_HD_TEXTURES=live MW4_HD_GOLDBERG_NET=1 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test -f "$sdir/steam_settings/configs.main.ini.siliconium-bak"
  cmp -s "$tmp/orig-goldberg.ini" "$sdir/steam_settings/configs.main.ini.siliconium-bak"
  grep -q "^offline=0" "$sdir/steam_settings/configs.main.ini"
  grep -q "^disable_lan_only=1" "$sdir/steam_settings/configs.main.ini"
  # Re-applying must NOT overwrite existing .siliconium-bak
  MW4_HD_TEXTURES=live MW4_HD_GOLDBERG_NET=1 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  cmp -s "$tmp/orig-goldberg.ini" "$sdir/steam_settings/configs.main.ini.siliconium-bak"
  # Disabling MW4_HD_GOLDBERG_NET=0 restores exact original bytes (including CRLF) and removes backup
  MW4_HD_TEXTURES=live MW4_HD_GOLDBERG_NET=0 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test ! -e "$sdir/steam_settings/configs.main.ini.siliconium-bak"
  cmp -s "$tmp/orig-goldberg.ini" "$sdir/steam_settings/configs.main.ini"

  # 4. Reversible xpak_cache symlinks: creates tracked symlinks, cleans ONLY ours on disable, preserves user symlink & real dir
  hd_cache="$home/cache/mw4-hd-textures"
  MW4_HD_TEXTURES=live MW4_HD_LINK_XPAK_CACHE=1 MW4_HD_CACHE_DIR="$hd_cache" mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test -L "$gdir/xpak_cache" && test "$(readlink "$gdir/xpak_cache")" = "$hd_cache/xpak_cache"
  test -L "$sdir/xpak_cache" && test "$(readlink "$sdir/xpak_cache")" = "$hd_cache/xpak_cache"
  test -f "$hd_cache/.siliconium-mw4-texcache"
  # Disable removes ONLY Siliconium symlinks
  MW4_HD_TEXTURES=live MW4_HD_LINK_XPAK_CACHE=0 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test ! -L "$gdir/xpak_cache" && test ! -L "$sdir/xpak_cache"

  # Existing real xpak_cache directory is NEVER overwritten or deleted!
  mkdir -p "$gdir/xpak_cache"
  printf "real shard\n" > "$gdir/xpak_cache/cache_0_2.xpak"
  MW4_HD_TEXTURES=live MW4_HD_LINK_XPAK_CACHE=1 MW4_HD_CACHE_DIR="$hd_cache" mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test -d "$gdir/xpak_cache" && test ! -L "$gdir/xpak_cache"
  test -f "$gdir/xpak_cache/cache_0_2.xpak"
  test -L "$sdir/xpak_cache" && test "$(readlink "$sdir/xpak_cache")" = "../xpak_cache"
  MW4_HD_TEXTURES=off MW4_HD_LINK_XPAK_CACHE=0 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test -d "$gdir/xpak_cache" && test ! -L "$gdir/xpak_cache" && test -f "$gdir/xpak_cache/cache_0_2.xpak"
  test ! -L "$sdir/xpak_cache"

  # Non-Siliconium user symlink is NEVER removed on disable
  rm -rf "$gdir/xpak_cache"
  mkdir -p "$tmp/user-xpak"
  ln -s "$tmp/user-xpak" "$sdir/xpak_cache"
  MW4_HD_TEXTURES=live MW4_HD_LINK_XPAK_CACHE=1 MW4_HD_CACHE_DIR="$hd_cache" mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test -L "$sdir/xpak_cache" && test "$(readlink "$sdir/xpak_cache")" = "$tmp/user-xpak"
  MW4_HD_TEXTURES=off MW4_HD_LINK_XPAK_CACHE=0 mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log"
  test -L "$sdir/xpak_cache" && test "$(readlink "$sdir/xpak_cache")" = "$tmp/user-xpak"
  rm -f "$sdir/xpak_cache"

  # exFAT volume check skips xpak_cache symlink cleanly without error
  SIL_MW4_TEST_FS_TYPE=exfat MW4_HD_TEXTURES=live MW4_HD_LINK_XPAK_CACHE=1 MW4_HD_CACHE_DIR="$hd_cache" mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log" >/dev/null
  test ! -e "$gdir/xpak_cache" && test ! -L "$gdir/xpak_cache"

  # 5. mw4_prepare_hd_textures proxy start/stop lifecycle + graceful missing-helper fallback
  MW4_HD_TEXTURES=cache MW4_TEXTURES_BIN="$tmp/nonexistent-helper" MW4_HD_CACHE_DIR="$hd_cache" \
    mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log" >/dev/null
  test -z "${MW4_CDN_PROXY_PORT:-}"

  MW4_HD_TEXTURES=cache MW4_TEXTURES_BIN="'"$helper_bin"'" MW4_HD_CACHE_DIR="$hd_cache" MW4_HD_CACHE_LIMIT_GB=16 \
    mw4_prepare_hd_textures "$gdir" "$sdir" "$mw4_logs/test.log" >/dev/null
  test -n "${MW4_CDN_PROXY_PORT:-}" && test -n "${mw4_hd_proxy_pid:-}"
  kill -0 "$mw4_hd_proxy_pid"
  live_pid="$mw4_hd_proxy_pid"
  mw4_stop_hd_textures
  test -z "${MW4_CDN_PROXY_PORT:-}"
  ! kill -0 "$live_pid" 2>/dev/null
'
echo "PASS kit/mw4.sh HD helpers (default-off zero-touch, wineserver shim gating, Goldberg atomic .siliconium-bak restore, reversible xpak_cache symlinks, real-dir & user-symlink protection, exFAT skip)"

# 3D. storage-cleanup.py includes cache/mw4-hd-textures and NEVER touches OWN_MW4_DIR
sc_home="$tmp/sc-home"
sc_sil="$sc_home/Library/Application Support/Siliconium"
sc_dcache="$tmp/sc-dcache"
sc_dtemp="$tmp/sc-dtemp"
sc_game="$tmp/sc-own-mw4"
mkdir -p "$sc_home/.Trash" "$sc_sil/cache/mw4-hd-textures/objects/ab" "$sc_sil/prefix-mw4-crossarch" "$sc_dcache" "$sc_dtemp" "$sc_game/sp26"
dd if=/dev/zero of="$sc_sil/cache/mw4-hd-textures/objects/ab/00000000000000ab_00000010_0" bs=1024 count=64 >/dev/null 2>&1
: > "$sc_sil/cache/mw4-hd-textures/.siliconium-mw4-texcache"
printf 'precious mw4 game file\n' > "$sc_game/sp26/sp26-cod.exe"
cat > "$sc_sil/settings.conf" <<EOF
OWN_MW4_DIR=$sc_game
MW4_HD_TEXTURES=cache
EOF

sc_json=$(env HOME="$sc_home" SIL_HOME="$sc_sil" SIL_DARWIN_CACHE_DIR="$sc_dcache" SIL_DARWIN_TEMP_DIR="$sc_dtemp" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" SIL_STORAGE_TEST_ACTIVE_GAMES=none \
  /usr/bin/python3 -IB "$kit/tools/storage-cleanup.py" --scan --json)
/usr/bin/python3 - "$sc_json" "$sc_game" <<'PY'
import json, sys
rep = json.loads(sys.argv[1])
own_dir = sys.argv[2]
items = {it["name"]: it for it in rep["items"]}
assert "cache/mw4-hd-textures" in items, "storage-cleanup.py missing cache/mw4-hd-textures"
it = items["cache/mw4-hd-textures"]
assert it["game_id"] == "mw4", f"unexpected game_id: {it}"
assert it["bytes"] >= 65536, f"unexpected bytes: {it}"
for item in rep["items"]:
    assert not item["path"].startswith(own_dir), f"OWN_MW4_DIR leaked into storage-cleanup items: {item['path']}"
PY
test -f "$sc_game/sp26/sp26-cod.exe" || fail "storage-cleanup touched OWN_MW4_DIR"
echo "PASS storage-cleanup.py accounts for cache/mw4-hd-textures under mw4 and never touches OWN_MW4_DIR"

# 3E. uninstall.sh mw4 restores Goldberg backup, removes Siliconium xpak_cache symlink, preserves OWN_MW4_DIR & cache/mw4-hd-textures
un_home="$tmp/un-home"
un_sil="$un_home/Library/Application Support/Siliconium"
un_game="$tmp/un-own-mw4"
mkdir -p "$un_home/.Trash" "$un_sil/cache/mw4-crossarch" "$un_sil/cache/mw4-hd-textures/objects/ab" \
  "$un_sil/prefix-mw4-crossarch" "$un_sil/logs/mw4" "$un_game/sp26/steam_settings"
printf '[main::connectivity]\noffline=0\n' > "$un_game/sp26/steam_settings/configs.main.ini"
printf '[main::connectivity]\noffline=1\n' > "$un_game/sp26/steam_settings/configs.main.ini.siliconium-bak"
printf '%s\n' "$un_game/sp26/steam_settings/configs.main.ini" > "$un_sil/cache/mw4-crossarch/hd-goldberg-ini.path"
ln -s "$un_sil/cache/mw4-hd-textures/xpak_cache" "$un_game/sp26/xpak_cache"
printf '%s\t%s\n' "$un_game/sp26/xpak_cache" "$un_sil/cache/mw4-hd-textures/xpak_cache" > "$un_sil/cache/mw4-crossarch/hd-xpak-links.tsv"
printf 'keep cached chunk\n' > "$un_sil/cache/mw4-hd-textures/objects/ab/chunk.bin"
printf 'keep game exe\n' > "$un_game/sp26/sp26-cod.exe"
cat > "$un_sil/settings.conf" <<EOF
OWN_MW4_DIR=$un_game
MW4_HD_TEXTURES=cache
MW4_UPSCALING_QUALITY=Balanced
EOF

HOME="$un_home" SIL_HOME="$un_sil" STORAGE_AUTO_CLEAN_UNINSTALL=0 /bin/bash "$kit/uninstall.sh" mw4 >/dev/null
test ! -L "$un_game/sp26/xpak_cache" || fail "uninstall.sh mw4 did not remove tracked xpak_cache symlink"
test ! -e "$un_game/sp26/steam_settings/configs.main.ini.siliconium-bak" || fail "uninstall.sh mw4 did not restore Goldberg backup"
grep -qx 'offline=1' "$un_game/sp26/steam_settings/configs.main.ini" || fail "uninstall.sh mw4 restored wrong Goldberg content"
test -f "$un_game/sp26/sp26-cod.exe" || fail "uninstall.sh mw4 touched OWN_MW4_DIR game files"
test -f "$un_sil/cache/mw4-hd-textures/objects/ab/chunk.bin" || fail "uninstall.sh mw4 deleted cache/mw4-hd-textures"
grep -qx "OWN_MW4_DIR=$un_game" "$un_sil/settings.conf" || fail "uninstall.sh mw4 forgot OWN_MW4_DIR"
! grep -q '^MW4_HD_TEXTURES=' "$un_sil/settings.conf" || fail "uninstall.sh mw4 did not reset MW4_HD_TEXTURES"
echo "PASS uninstall.sh mw4 cleans tracked xpak_cache symlink, restores Goldberg backup, resets MW4_* settings, and preserves OWN_MW4_DIR + cache/mw4-hd-textures"

# ==============================================================================
# LAYER 4: Swift Model & Diagnostics (SteamRIP empty xpak_cache, MW4_RES native/4K,
#          MW4EffectiveResolution, MW4ProfileTextureDiagnostics)
# ==============================================================================
echo "==> Layer 4: Swift MW4TexturesInspection, MW4Graphics (native/4K), MW4EffectiveResolution & Profile Diagnostics"

steamrip_game="$tmp/steamrip-empty-xpak"
mkdir -p "$steamrip_game/xpak_cache" "$steamrip_game/sp26"
# Simulate SteamRIP's 32 empty KAPI header stubs (557056 B each) + 0-byte cache_0_2.xpakdata + xpak_settings.bin
for idx in 0 1 2 3; do
  dd if=/dev/zero of="$steamrip_game/xpak_cache/cache_${idx}_2.xpak" bs=1024 count=544 >/dev/null 2>&1
done
: > "$steamrip_game/xpak_cache/cache_0_2.xpakdata"
dd if=/dev/zero of="$steamrip_game/xpak_cache/xpak_settings.bin" bs=1024 count=32 >/dev/null 2>&1
steamrip_inspect_json=$("$helper_bin" inspect --game-dir "$steamrip_game" --cache-dir "$syn_cache")

real_xpak_game="$tmp/real-populated-xpak"
mkdir -p "$real_xpak_game/xpak_cache" "$real_xpak_game/sp26"
dd if=/dev/zero of="$real_xpak_game/xpak_cache/cache_0_2.xpak" bs=1024 count=16 >/dev/null 2>&1
dd if=/dev/zero of="$real_xpak_game/xpak_cache/cache_0_2.xpakdata" bs=1024 count=4 >/dev/null 2>&1
real_inspect_json=$("$helper_bin" inspect --game-dir "$real_xpak_game" --cache-dir "$syn_cache")

diag_prefix="$tmp/mw4-profile-prefix"
diag_players="$diag_prefix/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
mkdir -p "$diag_players/76561198000000001"
cat > "$diag_players/s.1.0.cod26.txt" <<'TXT'
TextureQuality@0;61129;7764 = 3 // 0 to 3
TextureFilter@0;63279;8284 = aniso 4x
WorldStreamingQuality@0;6770;11445 = Low
TXT
cat > "$diag_players/76561198000000001/g.cod26.1.0.l.txt" <<'TXT'
HTTPStreamLimitMBytes@0;29045;7764 = 2048
HTTPStreamUsageLimit@0;57752;48403 = true
TXT

cat > "$tmp/mw4-swift-check.swift" <<'SWIFT'
import Foundation

@main
struct MW4SwiftCheck {
    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count == 6, "expected 5 arguments")
        let steamripDir = args[1]
        let steamripJSON = Data(args[2].utf8)
        let realDir = args[3]
        let realJSON = Data(args[4].utf8)
        let diagPrefix = URL(fileURLWithPath: args[5])

        // 1. SteamRIP empty 0-byte .xpakdata + KAPI headers MUST NOT trigger hasRealNonEmptyXpakCache
        let steamripInsp = try JSONDecoder().decode(MW4TexturesInspection.self, from: steamripJSON)
            .withMeasuredXpakPayload(inGameDir: steamripDir)
        precondition(steamripInsp.xpakCacheExists, "expected xpakCacheExists=true")
        precondition(steamripInsp.xpakCacheBytes > 0, "expected non-zero header stub bytes")
        precondition(steamripInsp.xpakDataPayloadBytes == 0, "expected 0 payload bytes for SteamRIP empty stubs")
        precondition(!steamripInsp.hasRealNonEmptyXpakCache, "SteamRIP empty stubs must NOT block xpak_cache linking")

        // 2. Real populated .xpakdata (>0 bytes) MUST trigger hasRealNonEmptyXpakCache
        let realInsp = try JSONDecoder().decode(MW4TexturesInspection.self, from: realJSON)
            .withMeasuredXpakPayload(inGameDir: realDir)
        precondition(realInsp.xpakDataPayloadBytes == 4096, "expected 4096 payload bytes")
        precondition(realInsp.hasRealNonEmptyXpakCache, "real populated xpak_cache must remain protected")

        // 3. MW4_RES=native and MW4_RES="3840 2160" Swift settings/model support
        precondition(MW4Graphics.presetResolutionValues.contains("3840 2160"), "missing 4K preset")
        precondition(MW4Graphics.presetResolutionValues.contains("native"), "missing native Retina preset")
        var settings: [String: String] = ["MW4_RES": "native"]
        var g = MW4Graphics(settings)
        precondition(g.resolution == "native", "MW4_RES=native did not load")
        var outNative: [String: String] = [:]
        g.save(to: &outNative)
        precondition(outNative["MW4_RES"] == "native", "MW4_RES=native did not save")

        settings["MW4_RES"] = "3840 2160"
        g = MW4Graphics(settings)
        precondition(g.resolution == "3840 2160", "MW4_RES=3840 2160 did not load")
        var out4K: [String: String] = [:]
        g.save(to: &out4K)
        precondition(out4K["MW4_RES"] == "3840 2160", "MW4_RES=3840 2160 did not save")

        // 4. MW4EffectiveResolution math (M4 Pro 20c Tier 2 + 4K HiDPI + 14" Retina + Native SMAA)
        let m4Pro = MW4HardwareProfile(memoryGB: 48, gpuCores: 20, chipGen: 4)
        precondition(m4Pro.gpuScore == 320 && m4Pro.gpuTier == 2, "M4 Pro 20c tier mismatch")

        let auto4K = MW4EffectiveResolution.compute(
            resolutionSetting: "",
            metalFX: "auto",
            upscalingQuality: .auto,
            desktopPointWidth: 1920,
            desktopPointHeight: 1080,
            desktopPixelWidth: 3840,
            desktopPixelHeight: 2160,
            hardware: m4Pro
        )
        precondition(auto4K.outputWidth == 2560 && auto4K.outputHeight == 1440, "Auto 4K HiDPI output mismatch")
        precondition(auto4K.internalWidth == 1707 && auto4K.internalHeight == 960, "Auto 4K HiDPI internal mismatch")
        precondition(auto4K.scalePercent == 67, "Auto M4 Pro should default to 67% MetalFX Quality")
        precondition(auto4K.summaryLine == "Output: 2560 x 1440 -> Internal render: 1707 x 960 (67% MetalFX Quality)",
                     "unexpected summaryLine: \(auto4K.summaryLine)")

        let retinaNative = MW4EffectiveResolution.compute(
            resolutionSetting: "native",
            metalFX: "1",
            upscalingQuality: .nativeResolution,
            desktopPointWidth: 1512,
            desktopPointHeight: 982,
            desktopPixelWidth: 3024,
            desktopPixelHeight: 1964,
            hardware: m4Pro
        )
        precondition(retinaNative.outputWidth == 3024 && retinaNative.outputHeight == 1964, "Retina native output mismatch")
        precondition(retinaNative.internalWidth == 3024 && retinaNative.internalHeight == 1964, "Retina native internal mismatch")
        precondition(retinaNative.summaryLine == "Output: 3024 x 1964 (Retina) -> Internal render: 3024 x 1964 (100% Native)",
                     "unexpected Retina summaryLine: \(retinaNative.summaryLine)")

        let smaa4K = MW4EffectiveResolution.compute(
            resolutionSetting: "3840 2160",
            metalFX: "0",
            upscalingQuality: .auto,
            desktopPointWidth: 1920,
            desktopPointHeight: 1080,
            desktopPixelWidth: 3840,
            desktopPixelHeight: 2160,
            hardware: m4Pro
        )
        precondition(smaa4K.outputWidth == 3840 && smaa4K.outputHeight == 2160, "4K SMAA output mismatch")
        precondition(smaa4K.internalWidth == 3840 && smaa4K.internalHeight == 2160 && smaa4K.scalePercent == 100,
                     "4K SMAA must be 100% internal scale")

        // M1 Pro 16GB T1b -> Balanced + 14" Retina MBP Automatic 1920x1246 (aspect-preserving); M4 Pro T2 -> 2560x1662; M5 Pro 20c -> T2 Maximum Quality
        let m1Pro = MW4HardwareProfile(memoryGB: 16, gpuCores: 16, chipGen: 1)
        precondition(m1Pro.gpuScore == 160 && m1Pro.gpuTier == 1, "M1 Pro 16c tier mismatch")
        let autoM1Retina = MW4EffectiveResolution.compute(
            resolutionSetting: "",
            metalFX: "auto",
            upscalingQuality: .auto,
            desktopPointWidth: 1512,
            desktopPointHeight: 982,
            desktopPixelWidth: 3024,
            desktopPixelHeight: 1964,
            hardware: m1Pro
        )
        precondition(autoM1Retina.outputWidth == 1920 && autoM1Retina.outputHeight == 1246, "M1 Pro 14\" Retina Auto output mismatch")
        precondition(autoM1Retina.scalePercent == 58 && autoM1Retina.modeLabel == "MetalFX Balanced", "M1 Pro 16GB should default to Balanced")

        let autoM4Retina = MW4EffectiveResolution.compute(
            resolutionSetting: "",
            metalFX: "auto",
            upscalingQuality: .auto,
            desktopPointWidth: 1512,
            desktopPointHeight: 982,
            desktopPixelWidth: 3024,
            desktopPixelHeight: 1964,
            hardware: m4Pro
        )
        precondition(autoM4Retina.outputWidth == 2560 && autoM4Retina.outputHeight == 1662, "M4 Pro 14\" Retina Auto output mismatch")
        precondition(autoM4Retina.scalePercent == 67 && autoM4Retina.modeLabel == "MetalFX Quality", "M4 Pro should default to Maximum Quality")

        let m5Pro = MW4HardwareProfile(memoryGB: 24, gpuCores: 20, chipGen: MW4HardwareProfile.parseChipGen(from: "Apple M5 Pro"))
        precondition(m5Pro.chipGen == 5 && m5Pro.gpuWeight == 19 && m5Pro.gpuScore == 380 && m5Pro.gpuTier == 2, "M5 Pro 20c scoring mismatch")
        let autoM5Pro = MW4EffectiveResolution.compute(
            resolutionSetting: "NATIVE",
            metalFX: "auto",
            upscalingQuality: .auto,
            desktopPointWidth: 1920,
            desktopPointHeight: 1080,
            desktopPixelWidth: 3840,
            desktopPixelHeight: 2160,
            hardware: m5Pro
        )
        precondition(autoM5Pro.outputWidth == 3840 && autoM5Pro.outputHeight == 2160 && autoM5Pro.outputTag == "Retina", "case-insensitive NATIVE mismatch")
        precondition(autoM5Pro.scalePercent == 67 && autoM5Pro.modeLabel == "MetalFX Quality", "M5 Pro should default to Maximum Quality")

        // 5. MW4ProfileTextureDiagnostics reads TextureQuality & HTTPStreamUsageLimit safely
        let prof = MW4ProfileTextureDiagnostics.inspectProfile(prefixDir: diagPrefix)
        precondition(prof.graphicsConfigFound && prof.textureQualityRaw == 3 && prof.isLowTextureQuality,
                     "expected TextureQuality=3 detection")
        precondition(prof.audioConfigFound && prof.httpStreamUsageLimit == true && prof.httpStreamLimitMB == 2048,
                     "expected HTTPStreamUsageLimit=true (2048 MB) detection")
    }
}
SWIFT

swiftc -O -target arm64-apple-macosx15.0 \
  "$root/app/Sources/Siliconium/GameCatalog.swift" \
  "$root/app/Sources/Siliconium/IW8GraphicsConfig.swift" \
  "$tmp/mw4-swift-check.swift" \
  -o "$tmp/mw4-swift-check"
"$tmp/mw4-swift-check" \
  "$steamrip_game" "$steamrip_inspect_json" \
  "$real_xpak_game" "$real_inspect_json" \
  "$diag_prefix"
echo "PASS Swift MW4TexturesInspection (SteamRIP empty xpak_cache guard), MW4_RES native/4K round-trip, MW4EffectiveResolution & MW4ProfileTextureDiagnostics"

echo "ALL MW4 HIGH-RES TEXTURES TESTS PASSED"
