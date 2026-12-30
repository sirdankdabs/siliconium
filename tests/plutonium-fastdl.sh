#!/bin/bash
# Offline unit, security, and mock end-to-end tests for Universal Native FastDL & Instant Join.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
mock_pid=
cleanup() {
  if [ -n "${mock_pid:-}" ]; then
    kill "$mock_pid" 2>/dev/null || true
    wait "$mock_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

# 1. Start disposable local mock UDP (safe_probe_bounce, vanilla, silent) + HTTP FastDL servers.
/usr/bin/python3 -I - "$tmp" <<'PY' > "$tmp/mock.env" &
import hashlib, http.server, json, os, socket, socketserver, struct, sys, threading, urllib.parse, zlib

tmp = sys.argv[1]
web_root = os.path.join(tmp, "fastdl_web")
os.makedirs(web_root, exist_ok=True)

# Construct a valid 316-byte HMW XPakHeader with non-zero SHA-256 at offset 28..60
hmw_pak_payload = os.urandom(8192)
hmw_pak_hash_bytes = hashlib.sha256(hmw_pak_payload).digest()
hmw_pak_header = b"S1ffu100" + struct.pack("<I", 66) + (b"\x00" * 16) + hmw_pak_hash_bytes + (b"\x00" * 256)
hmw_pak_bytes = hmw_pak_header + hmw_pak_payload

iw4_mod_ff = b"IWffu100" + os.urandom(24576)
iw4_img_iwd = b"PK\x03\x04" + os.urandom(16384)
iw4_map_ff = b"IWffu100" + os.urandom(12288)
boiii_zone_ff = b"TAff0000" + os.urandom(20480)
boiii_ws_json = b'{"Title":"Buried","PublisherID":"3834911098"}\n'
boiii_bad_dll = b"MZ_SHOULD_NOT_DOWNLOAD"
hmw_map_ff = b"S1ffu100" + os.urandom(16384)
hmw_load_ff = b"S1ffu100" + os.urandom(8192)

boiii_manifest = json.dumps([
    ["zone/zm_buried.ff", len(boiii_zone_ff), hashlib.sha1(boiii_zone_ff).hexdigest()],
    ["zone/workshop.json", len(boiii_ws_json), hashlib.sha1(boiii_ws_json).hexdigest()],
    ["evil.dll", len(boiii_bad_dll), hashlib.sha1(boiii_bad_dll).hexdigest()],
]).encode("utf-8")

files_spec = {
    "mods/test mod/mod.ff": b"IWffu100" + os.urandom(65536),
    "mods/test mod/sub (1)/pack v1..0.0.iwd": b"PK\x03\x04" + os.urandom(49152),
    "mods/test mod/mod.json": b'{"name":"Test Mod","version":"1.0"}\n',
    "mods/test mod/voice.all.sabl": b"SABL" + os.urandom(16384),
    "mods/test mod/movie.bik": b"BIKi" + os.urandom(8192),
    "usermaps/mp_custom/mp_custom.ff": b"IWffu100" + os.urandom(32768),
    "mods/keepmod/mod.ff": b"CORRUPTED_BY_CDN_MISMATCH",
    # IW4X FastDL tree
    "iw4x/mods/rivals/mod.ff": iw4_mod_ff,
    "iw4x/mods/rivals/images.iwd": iw4_img_iwd,
    "iw4x/usermaps/mp_custom/mp_custom.ff": iw4_map_ff,
    # BOIII / Ezz FastDL tree
    "t7/usermaps/zm_buried/manifest.json": boiii_manifest,
    "t7/usermaps/zm_buried/zone/zm_buried.ff": boiii_zone_ff,
    "t7/usermaps/zm_buried/zone/workshop.json": boiii_ws_json,
    "t7/usermaps/zm_buried/evil.dll": boiii_bad_dll,
    # Horizon MW FastDL tree
    "hmw/hmw-usermaps/mp_rust/mp_rust.ff": hmw_map_ff,
    "hmw/hmw-usermaps/mp_rust/mp_rust_load.ff": hmw_load_ff,
    "hmw/hmw-usermaps/mp_rust/mp_rust.pak": hmw_pak_bytes,
}

crcs = {}
for rel, data in files_spec.items():
    full = os.path.join(web_root, *rel.split("/"))
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "wb") as f:
        f.write(data)
    crcs[rel] = zlib.crc32(data) & 0xFFFFFFFF

class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=web_root, **kwargs)
    def log_message(self, format, *args):
        pass

class ThreadedHTTP(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True

httpd = ThreadedHTTP(("127.0.0.1", 0), QuietHandler)
http_port = httpd.server_address[1]
threading.Thread(target=httpd.serve_forever, daemon=True).start()

# Mock UDP server A: safe_probe_bounce (1st moddl_list empty, 2nd returns full 6-file manifest)
sock_bounce = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_bounce.bind(("127.0.0.1", 0))
port_bounce = sock_bounce.getsockname()[1]

# Mock UDP server B: vanilla with non-empty sv_wwwBaseURL
sock_vanilla = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_vanilla.bind(("127.0.0.1", 0))
port_vanilla = sock_vanilla.getsockname()[1]

# Mock UDP server C: silent (simulates T5MP DTLS or firewalled server)
sock_silent = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_silent.bind(("127.0.0.1", 0))
port_silent = sock_silent.getsockname()[1]

# Mock UDP server D: CRC mismatch server (advertises expected CRC != served bytes)
sock_badcrc = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_badcrc.bind(("127.0.0.1", 0))
port_badcrc = sock_badcrc.getsockname()[1]

def serve_bounce():
    hits = 0
    mod_entries = [
        "mods/test mod/mod.ff",
        "mods/test mod/sub (1)/pack v1..0.0.iwd",
        "mods/test mod/mod.json",
        "mods/test mod/voice.all.sabl",
        "mods/test mod/movie.bik",
        "usermaps/mp_custom/mp_custom.ff",
    ]
    parts = [f'"{p}" {crcs[p]}' for p in mod_entries]
    full_reply = (
        f'moddl_list_r "http://127.0.0.1:{http_port}" "mods\\test mod" {len(mod_entries)} '
        + " ".join(parts) + " 0"
    ).encode("utf-8")
    while True:
        data, addr = sock_bounce.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffgetinfo"):
            resp = b"\xff\xff\xff\xffinfoResponse\n\\hostname\\^2Mock ^7Bounce Server\\mapname\\mp_custom\\gametype\\war\\game\\mods/test mod\\mod\\1\x00"
            sock_bounce.sendto(resp, addr)
        elif data.startswith(b"\xff\xff\xff\xffmoddl_list"):
            hits += 1
            if hits == 1:
                sock_bounce.sendto(b'\xff\xff\xff\xffmoddl_list_r "" "" 0\x00', addr)
            else:
                sock_bounce.sendto(b"\xff\xff\xff\xff" + full_reply, addr)

def serve_vanilla():
    while True:
        data, addr = sock_vanilla.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffmoddl_list"):
            resp = f'moddl_list_r "http://127.0.0.1:{http_port}/" "" 0 0'.encode("utf-8")
            sock_vanilla.sendto(b"\xff\xff\xff\xff" + resp, addr)
        elif data.startswith(b"\xff\xff\xff\xffgetinfo"):
            sock_vanilla.sendto(b"\xff\xff\xff\xffinfoResponse\n\\hostname\\^5Vanilla Server\\mapname\\mp_dome\\gametype\\war\\mod\\0\x00", addr)

def serve_badcrc():
    while True:
        data, addr = sock_badcrc.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffmoddl_list"):
            # Expected CRC is intentionally wrong (123456789 != CRC32(CORRUPTED_BY_CDN_MISMATCH))
            resp = f'moddl_list_r "http://127.0.0.1:{http_port}/" "mods/keepmod" 1 "mods/keepmod/mod.ff" 123456789'.encode("utf-8")
            sock_badcrc.sendto(b"\xff\xff\xff\xff" + resp, addr)

# Mock IW4X server: TCP HTTP (/list & /map) + UDP (getinfo) bound on the SAME port
iw4_list_json = json.dumps([
    {"name": "mod.ff", "size": len(iw4_mod_ff), "hash": hashlib.sha256(iw4_mod_ff).hexdigest().upper()},
    {"name": "images.iwd", "size": len(iw4_img_iwd), "hash": hashlib.sha256(iw4_img_iwd).hexdigest().upper()},
    {"name": "../escape.iwd", "size": 10, "hash": "0" * 64},
]).encode("utf-8")
iw4_map_json = json.dumps([
    {"name": "mp_custom.ff", "size": len(iw4_map_ff), "hash": hashlib.sha256(iw4_map_ff).hexdigest().upper()},
]).encode("utf-8")

class IW4XHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/list":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(iw4_list_json)))
            self.end_headers()
            self.wfile.write(iw4_list_json)
        elif self.path == "/map":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(iw4_map_json)))
            self.end_headers()
            self.wfile.write(iw4_map_json)
        else:
            self.send_error(404)
    def log_message(self, format, *args):
        pass

iw4_httpd = ThreadedHTTP(("127.0.0.1", 0), IW4XHandler)
port_iw4 = iw4_httpd.server_address[1]
threading.Thread(target=iw4_httpd.serve_forever, daemon=True).start()
sock_iw4 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_iw4.bind(("127.0.0.1", port_iw4))

# Mock BOIII UDP server
sock_boiii = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_boiii.bind(("127.0.0.1", 0))
port_boiii = sock_boiii.getsockname()[1]

# Mock Horizon MW UDP server
sock_hmw = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_hmw.bind(("127.0.0.1", 0))
port_hmw = sock_hmw.getsockname()[1]

# Mock CoD4X UDP server
sock_cod4x = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock_cod4x.bind(("127.0.0.1", 0))
port_cod4x = sock_cod4x.getsockname()[1]

def serve_iw4():
    reply = (
        f"\xff\xff\xff\xffinfoResponse\n\\hostname\\^1Mock IW4X Rivals\\gamename\\IW4\\fs_game\\mods/rivals"
        f"\\mapname\\mp_custom\\isPrivate\\0\\wwwDownload\\1\\wwwUrl\\http://127.0.0.1:{http_port}/iw4x/"
    ).encode("latin1")
    while True:
        data, addr = sock_iw4.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffgetinfo"):
            sock_iw4.sendto(reply, addr)

def serve_boiii():
    reply = (
        f"\xff\xff\xff\xffinfoResponse\n\\hostname\\^5Mock BOIII FastDL\\gamename\\T7\\mapname\\zm_buried"
        f"\\usermapId\\3834911098\\modName\\usermaps\\sv_wwwBaseURL\\http://127.0.0.1:{http_port}/t7/"
    ).encode("latin1")
    while True:
        data, addr = sock_boiii.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffgetinfo"):
            sock_boiii.sendto(reply, addr)

def serve_hmw():
    map_crc_le = struct.pack("<I", crcs["hmw/hmw-usermaps/mp_rust/mp_rust.ff"]).hex().upper()
    load_crc_le = struct.pack("<I", crcs["hmw/hmw-usermaps/mp_rust/mp_rust_load.ff"]).hex().upper()
    pak_hex = hmw_pak_hash_bytes.hex().upper()
    reply = (
        f"\xff\xff\xff\xffinfoResponse\n\\hostname\\^3Mock HMW Custom\\gamename\\HMW\\mapname\\mp_rust"
        f"\\sv_wwwBaseUrl\\http://127.0.0.1:{http_port}/hmw\\usermap_hash\\{map_crc_le}"
        f"\\usermap_load_hash\\{load_crc_le}\\usermap_pak_hash\\{pak_hex}\\fs_game\\"
    ).encode("latin1")
    while True:
        data, addr = sock_hmw.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffgetinfo"):
            sock_hmw.sendto(reply, addr)

def serve_cod4x():
    info_reply = b"\xff\xff\xff\xffinfoResponse\n\\hostname\\^2Mock CoD4X Promod\\game\\Mods/promodlive\\mod\\1\\mapname\\mp_crash"
    stat_reply = b"\xff\xff\xff\xffstatusResponse\n\\fs_game\\Mods/promodlive\\sv_hostname\\^2Mock CoD4X Promod\\mapname\\mp_crash"
    while True:
        data, addr = sock_cod4x.recvfrom(65535)
        if data.startswith(b"\xff\xff\xff\xffgetinfo"):
            sock_cod4x.sendto(info_reply, addr)
        elif data.startswith(b"\xff\xff\xff\xffgetstatus"):
            sock_cod4x.sendto(stat_reply, addr)

threading.Thread(target=serve_bounce, daemon=True).start()
threading.Thread(target=serve_vanilla, daemon=True).start()
threading.Thread(target=serve_badcrc, daemon=True).start()
threading.Thread(target=serve_iw4, daemon=True).start()
threading.Thread(target=serve_boiii, daemon=True).start()
threading.Thread(target=serve_hmw, daemon=True).start()
threading.Thread(target=serve_cod4x, daemon=True).start()

print(f"HTTP_PORT={http_port}")
print(f"BOUNCE_PORT={port_bounce}")
print(f"VANILLA_PORT={port_vanilla}")
print(f"SILENT_PORT={port_silent}")
print(f"BADCRC_PORT={port_badcrc}")
print(f"IW4_PORT={port_iw4}")
print(f"BOIII_PORT={port_boiii}")
print(f"HMW_PORT={port_hmw}")
print(f"COD4X_PORT={port_cod4x}")
print(f"CRC_MOD_FF={crcs['mods/test mod/mod.ff']}")
print(f"CRC_MOD_JSON={crcs['mods/test mod/mod.json']}")
print("READY=1", flush=True)

threading.Event().wait()
PY
mock_pid=$!

for _ in $(seq 1 50); do
  if grep -q '^READY=1$' "$tmp/mock.env" 2>/dev/null; then break; fi
  sleep 0.1
done
grep -q '^READY=1$' "$tmp/mock.env" || { echo "FAIL: mock servers did not start" >&2; exit 1; }
# shellcheck disable=SC1090
. "$tmp/mock.env"

# 2. Compile and run Swift unit + security + end-to-end tests against PlutoniumFastDL.swift.
cat > "$tmp/fastdl_test.swift" <<'SWIFT'
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    func showToast(_ message: String) { _ = message }
    func canJoinServer(for game: Game) -> Bool { _ = game; return true }
    func joinServer(_ server: LiveServerInfo, for game: Game) { _ = (server, game) }
}

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
struct PlutoniumFastDLTestRunner {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        let tmpDir = URL(fileURLWithPath: env["TEST_TMP"]!, isDirectory: true)
        let httpPort = env["HTTP_PORT"]!
        let bouncePort = env["BOUNCE_PORT"]!
        let vanillaPort = env["VANILLA_PORT"]!
        let silentPort = env["SILENT_PORT"]!
        let badCRCPort = env["BADCRC_PORT"]!
        let expectedModFFCRC = UInt32(env["CRC_MOD_FF"]!)!
        let expectedModJSONCRC = UInt32(env["CRC_MOD_JSON"]!)!

        // 1. CRC-32 sanity
        check(PlutoniumCRC32.compute(Data("hello".utf8)) == 907_060_870, "IEEE CRC32 of 'hello'")
        check(PlutoniumCRC32.update(PlutoniumCRC32.compute(Data("hel".utf8)), with: Data("lo".utf8)) == 907_060_870,
              "Incremental CRC32 matches single-shot")

        // 2. Real-world moddl_list_r wire parsing (IW5, T4MP backslash, T4SP spaces + v1..0.0, T5SP .bik, T6 .sabl/.ipak)
        let iw5Pkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("moddl_list_r \"http://us.snrservers.com:81/iw5/\" \"mods/snrservers-v4\" 2 \"mods/snrservers-v4/mod.ff\" 4143749859 \"mods/snrservers-v4/snr1.iwd\" 2806156517\0".utf8)
        guard let iw5 = PlutoniumFastDLParser.parseModDLListResponse(iw5Pkt) else {
            check(false, "IW5 moddl_list_r parse failed"); return
        }
        check(iw5.fsGame == "mods/snrservers-v4" && iw5.files.count == 2 && iw5.trailingFlag == nil && iw5.launchableFsGame == "mods/snrservers-v4",
              "IW5 moddl_list_r fields")

        let t4mpPkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("moddl_list_r \"http://199.47.146.173/T4/\" \"mods\\mp_infected_munnopoly\" 2 \"mods/mp_infected_munnopoly/mod.ff\" 1146588651 \"mods/mp_infected_munnopoly/zz_icons.iwd\" 4110739833 1".utf8)
        guard let t4mp = PlutoniumFastDLParser.parseModDLListResponse(t4mpPkt) else {
            check(false, "T4MP backslash fs_game parse failed"); return
        }
        check(t4mp.fsGame == "mods/mp_infected_munnopoly" && t4mp.trailingFlag == 1 && t4mp.files.count == 2,
              "T4MP backslash normalized & trailer parsed")

        let t4spPkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("moddl_list_r \"http://5.161.179.25:10000/\" \"mods/zm_gulag\" 3 \"mods/zm_gulag/harrybos mysterybox pack v1..0.0.iwd\" 659684613 \"mods/zm_gulag/Estate of the Dead (Snowy)/mod.ff\" 3209647202 \"mods/zm_gulag/mod.arena\" 1178573855".utf8)
        guard let t4sp = PlutoniumFastDLParser.parseModDLListResponse(t4spPkt) else {
            check(false, "T4SP complex filenames parse failed"); return
        }
        if case .success(let v) = PlutoniumFastDLValidator.validateManifest(t4sp, serverIP: "5.161.179.25") {
            check(v.manifest.files.count == 3, "T4SP spaces, parens, depth-4, v1..0.0.iwd all accepted safely")
        } else {
            check(false, "T4SP valid manifest rejected")
        }

        let t6Pkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("moddl_list_r \"https://cdn.brad.stream/t6\" \"mods/dlc5\" 5 \"mods/dlc5/mod.ff\" 1 \"mods/dlc5/mod.json\" 2 \"mods/dlc5/a.all.sabl\" 3 \"mods/dlc5/b.all.sabs\" 4 \"usermaps/zm_cosmodrome/zm_cosmodrome.ff\" 5 0".utf8)
        guard let t6 = PlutoniumFastDLParser.parseModDLListResponse(t6Pkt),
              case .success(let t6v) = PlutoniumFastDLValidator.validateManifest(t6, serverIP: "95.170.30.80") else {
            check(false, "T6 HTTPS + .sabl/.sabs/mod.json/usermaps failed"); return
        }
        check(t6v.manifest.files.count == 5 && t6v.baseURL?.scheme == "https", "T6 HTTPS manifest validated")

        let t5BikPkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("moddl_list_r \"http://198.251.81.213:11000\" \"mods/zm_custom\" 2 \"mods/zm_custom/intro.bik\" 11 \"mods/zm_custom/x.ipak\" 22 0".utf8)
        guard let t5Bik = PlutoniumFastDLParser.parseModDLListResponse(t5BikPkt),
              case .success = PlutoniumFastDLValidator.validateManifest(t5Bik, serverIP: "198.251.81.213") else {
            check(false, "T5/T6 .bik + .ipak validation failed"); return
        }

        let truncPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("moddl_list_r \"http://1.2.3.4/\" \"mods/a\" 3 \"mods/a/mod.ff\" 123".utf8)
        check(PlutoniumFastDLParser.parseModDLListResponse(truncPkt) == nil, "Truncated moddl_list_r rejected")

        let statusPkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("statusResponse\n\\fs_game\\mods/test\\mapname\\nazi_zombie_factory\\gamename\\PT4SP\n10 55 \"Player1\"\n".utf8)
        guard let parsedStatus = PlutoniumFastDLParser.parseInfoOrStatusResponse(statusPkt) else {
            check(false, "statusResponse parse failed"); return
        }
        check(parsedStatus.kv["fs_game"] == "mods/test" && parsedStatus.kv["gamename"] == "PT4SP",
              "statusResponse ignores player lines cleanly")

        // 3. Security rejection matrix
        let badPaths = [
            "../evil.ff",
            "mods/../evil.ff",
            "mods/a/../../evil.ff",
            "mods/a/..",
            "mods/a/.",
            "/etc/passwd",
            "\\Windows\\System32\\evil.ff",
            "C:\\mods\\a\\mod.ff",
            "mods/a//mod.ff",
            "mods/a/.hidden.ff",
            "mods/a/mod.ff ",
            "mods/a/mod.ff.",
            "mods/a/evil.exe",
            "mods/a/evil.dll",
            "mods/a/evil.dylib",
            "mods/a/evil.sh",
            "mods/a/evil.bat",
            "mods/a/config_mp.cfg",
            "mods/a/settings.json",
            "raw/evil.ff",
            "players/config_mp.cfg",
            "mods/other_mod/mod.ff", // cross-mod overwrite when fs_game == mods/a
            "mods/a/b/c/d/e/too_deep.ff",
            "mods/a/bad\0null.ff",
            "mods/a/bad\nline.ff",
        ]
        for bp in badPaths {
            check(PlutoniumFastDLValidator.validateRelativeFilePath(bp, expectedFsGame: "mods/a") == nil,
                  "Unsafe path rejected: \(bp)")
        }

        // Launcher-safe fs_game checks (plutonium-launcher-win32.exe sub_47c240 rules)
        check(PlutoniumFastDLValidator.isLauncherSafeFsGame("mods/survival"), "Simple fs_game launcher-safe")
        check(PlutoniumFastDLValidator.isLauncherSafeFsGame("mods/Super Mario 64 Zombies"), "Spaced fs_game launcher-safe")
        check(!PlutoniumFastDLValidator.isLauncherSafeFsGame("mods/100+maps"), "Plus in fs_game blocked from launchArgs")
        check(!PlutoniumFastDLValidator.isLauncherSafeFsGame("mods/bad;quit"), "Semicolon in fs_game blocked")
        check(!PlutoniumFastDLValidator.isLauncherSafeFsGame("mods/bad\"quote"), "Quote in fs_game blocked")

        // SSRF URL validation checks
        let badPublicURLs = [
            "http://127.0.0.1/iw5/",
            "http://localhost:8080/iw5/",
            "http://169.254.169.254/latest/meta-data/",
            "http://10.0.0.1/iw5/",
            "http://192.168.1.1/iw5/",
            "http://172.16.0.1/iw5/",
            "http://[::1]/iw5/",
            "file:///etc/passwd",
            "ftp://cdn.example.com/iw5/",
            "http://user:pass@cdn.example.com/iw5/",
        ]
        for u in badPublicURLs {
            check(PlutoniumFastDLValidator.validateFastDLURL(u, serverIP: "172.93.103.105") == nil,
                  "Public-server SSRF/unsafe URL rejected: \(u)")
        }
        check(PlutoniumFastDLValidator.validateFastDLURL("https://cdn.example.com/t6", serverIP: "172.93.103.105") != nil,
              "Public HTTPS FastDL URL accepted")
        check(PlutoniumFastDLValidator.validateFastDLURL("http://127.0.0.1:\(httpPort)/", serverIP: "127.0.0.1") != nil,
              "Local loopback FastDL allowed when game server is loopback")

        // Symlink escape detection
        let storageRoot = tmpDir.appendingPathComponent("storage_iw5", isDirectory: true)
        let outsideDir = tmpDir.appendingPathComponent("outside", isDirectory: true)
        try! FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("mods", isDirectory: true), withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let symMod = storageRoot.appendingPathComponent("mods/symlink_mod")
        try! FileManager.default.createSymbolicLink(at: symMod, withDestinationURL: outsideDir)
        var caughtSymlink = false
        do {
            _ = try PlutoniumFastDLValidator.safeDestinationURL(storageGameRoot: storageRoot, relativePath: "mods/symlink_mod/mod.ff")
        } catch PlutoniumFastDLError.symlinkDetected {
            caughtSymlink = true
        } catch {}
        check(caughtSymlink, "Symlink escape inside mods/ rejected")

        // 4. End-to-end Mock UDP safe_probe_bounce + Parallel HTTP FastDL + CRC-32 skip
        let probeBounce = await PlutoniumOOBClient.probeServer(address: "127.0.0.1:\(bouncePort)", timeoutPerAttempt: 0.6)
        check(probeBounce.status == .modded, "Bounce server probed as modded (got \(probeBounce.status))")
        check(probeBounce.attempts >= 2, "Bounce server retried moddl_list (attempts=\(probeBounce.attempts))")
        check(probeBounce.hostname == "Mock Bounce Server", "Bounce hostname color-stripped")
        guard let bounceManifest = probeBounce.manifest else {
            check(false, "Bounce manifest nil"); return
        }
        check(bounceManifest.fsGame == "mods/test mod" && bounceManifest.launchableFsGame == "mods/test mod",
              "Bounce fs_game normalized with spaces")
        check(bounceManifest.files.count == 6, "Bounce manifest has 6 files")

        // Pre-seed 1 valid file (mod.json) and 1 outdated file (mod.ff)
        let preSeedDir = storageRoot.appendingPathComponent("mods/test mod", isDirectory: true)
        try! FileManager.default.createDirectory(at: preSeedDir, withIntermediateDirectories: true)
        try! Data("{\"name\":\"Test Mod\",\"version\":\"1.0\"}\n".utf8).write(to: preSeedDir.appendingPathComponent("mod.json"))
        try! Data("STALE_OLD_MOD_FF".utf8).write(to: preSeedDir.appendingPathComponent("mod.ff"))
        check(PlutoniumCRC32.fileCRC32(at: preSeedDir.appendingPathComponent("mod.json")) == expectedModJSONCRC,
              "Pre-seeded mod.json CRC matches")

        let dl1 = PlutoniumFastDLDownloader(serverIP: "127.0.0.1", storageGameRoot: storageRoot)
        let res1 = try! await dl1.sync(manifest: bounceManifest, serverName: "Mock Bounce Server", address: "127.0.0.1:\(bouncePort)") { _ in }
        check(res1.skippedCount == 1 && res1.downloadedCount == 5,
              "Run 1 skipped 1 up-to-date file and downloaded 5 missing/outdated files (got skip=\(res1.skippedCount), dl=\(res1.downloadedCount))")
        check(PlutoniumCRC32.fileCRC32(at: preSeedDir.appendingPathComponent("mod.ff")) == expectedModFFCRC,
              "Downloaded mod.ff CRC matches server")
        check(FileManager.default.fileExists(atPath: storageRoot.appendingPathComponent("mods/test mod/sub (1)/pack v1..0.0.iwd").path),
              "Depth-4 spaced/parens/double-dot file installed")
        check(FileManager.default.fileExists(atPath: storageRoot.appendingPathComponent("usermaps/mp_custom/mp_custom.ff").path),
              "usermaps/ file installed")
        check(!FileManager.default.fileExists(atPath: PlutoniumFastDLDownloader.tempDirectoryURL(in: storageRoot).path),
              "Temp staging directory cleaned up after sync")

        // Second sync must skip all 6 files via CRC-32 with 0 downloads
        let dl2 = PlutoniumFastDLDownloader(serverIP: "127.0.0.1", storageGameRoot: storageRoot)
        let res2 = try! await dl2.sync(manifest: bounceManifest, serverName: "Mock Bounce Server", address: "127.0.0.1:\(bouncePort)") { _ in }
        check(res2.skippedCount == 6 && res2.downloadedCount == 0 && res2.downloadedBytes == 0,
              "Run 2 skipped all 6 verified files with 0 downloads")

        // 5. CRC mismatch must NEVER overwrite/corrupt an existing file on disk
        let keepDir = storageRoot.appendingPathComponent("mods/keepmod", isDirectory: true)
        try! FileManager.default.createDirectory(at: keepDir, withIntermediateDirectories: true)
        let keepFile = keepDir.appendingPathComponent("mod.ff")
        let originalBytes = Data("GOOD_EXISTING_MOD_DO_NOT_CORRUPT".utf8)
        try! originalBytes.write(to: keepFile)

        let probeBad = await PlutoniumOOBClient.probeServer(address: "127.0.0.1:\(badCRCPort)", timeoutPerAttempt: 0.5)
        check(probeBad.status == .modded && probeBad.manifest != nil, "Bad-CRC server probed")
        let dlBad = PlutoniumFastDLDownloader(serverIP: "127.0.0.1", storageGameRoot: storageRoot)
        var gotCRCMismatch = false
        do {
            _ = try await dlBad.sync(manifest: probeBad.manifest!, serverName: "Bad CRC", address: "127.0.0.1:\(badCRCPort)") { _ in }
        } catch PlutoniumFastDLError.crcMismatch {
            gotCRCMismatch = true
        } catch {
            check(false, "Unexpected error on CRC mismatch: \(error)")
        }
        check(gotCRCMismatch, "CRC mismatch threw PlutoniumFastDLError.crcMismatch")
        check((try? Data(contentsOf: keepFile)) == originalBytes, "Existing mod file stayed 100% intact after CRC mismatch")
        check(!FileManager.default.fileExists(atPath: PlutoniumFastDLDownloader.tempDirectoryURL(in: storageRoot).path),
              "Temp staging cleaned up after CRC mismatch")

        // 6. Vanilla server + silent (T5MP DTLS / firewalled) graceful fallback
        let probeVanilla = await PlutoniumOOBClient.probeServer(address: "127.0.0.1:\(vanillaPort)", timeoutPerAttempt: 0.5)
        check(probeVanilla.status == .vanilla && probeVanilla.hostname == "Vanilla Server",
              "Vanilla server with non-empty URL classified as vanilla")

        let t0 = CFAbsoluteTimeGetCurrent()
        let probeSilent = await PlutoniumOOBClient.probeServer(address: "127.0.0.1:\(silentPort)", timeoutPerAttempt: 0.35)
        let dt = CFAbsoluteTimeGetCurrent() - t0
        if case .probeUnavailable = probeSilent.status {
            check(dt < 3.0, "Silent server timed out cleanly in \(String(format: "%.2f", dt))s")
        } else {
            check(false, "Silent server should return .probeUnavailable")
        }

        // 7. Community Clients: IW4X (SHA-256 + fs_game), BOIII/Ezz (SHA-1 + .dll exclusion), Horizon MW (LE CRC-32 + XPak SHA-256), CoD4X (pre-mount)
        let iw4Port = env["IW4_PORT"]!
        let boiiiPort = env["BOIII_PORT"]!
        let hmwPort = env["HMW_PORT"]!
        let cod4xPort = env["COD4X_PORT"]!

        let testTmpPath = env["TEST_TMP"]!

        // 7a. IW4X
        let iw4Root = URL(fileURLWithPath: testTmpPath).appendingPathComponent("iw4_root", isDirectory: true)
        try? FileManager.default.createDirectory(at: iw4Root, withIntermediateDirectories: true)
        let iw4Plan = await CommunityFastDLProber.probe(engine: .iw4x, address: "127.0.0.1:\(iw4Port)", gameRoot: iw4Root)
        check(iw4Plan.hostname == "Mock IW4X Rivals", "IW4X hostname parsed")
        check(iw4Plan.fsGame == "mods/rivals", "IW4X fs_game extracted: \(String(describing: iw4Plan.fsGame))")
        check(iw4Plan.files.count == 3, "IW4X manifest kept 3 safe files and dropped traversal entry (got \(iw4Plan.files.count))")
        let iw4DL = CommunityFastDLDownloader(
            serverIP: "127.0.0.1", gameRoot: iw4Root,
            maxSingleFileBytes: iw4Plan.maxSingleFileBytes, maxTotalDownloadBytes: iw4Plan.maxTotalDownloadBytes,
            followRedirects: iw4Plan.followRedirects, userAgent: iw4Plan.userAgent
        )
        let iw4Cold = try! await iw4DL.sync(plan: iw4Plan, serverName: "Mock IW4X Rivals") { _ in }
        check(iw4Cold.downloadedCount == 3 && iw4Cold.skippedCount == 0, "IW4X cold download fetched 3 SHA-256 verified files")
        let iw4DL2 = CommunityFastDLDownloader(
            serverIP: "127.0.0.1", gameRoot: iw4Root,
            maxSingleFileBytes: iw4Plan.maxSingleFileBytes, maxTotalDownloadBytes: iw4Plan.maxTotalDownloadBytes,
            followRedirects: iw4Plan.followRedirects, userAgent: iw4Plan.userAgent
        )
        let iw4Warm = try! await iw4DL2.sync(plan: iw4Plan, serverName: "Mock IW4X Rivals") { _ in }
        check(iw4Warm.downloadedCount == 0 && iw4Warm.skippedCount == 3, "IW4X warm sync skipped all 3 via SHA-256")

        // 7b. BOIII / Ezz
        let boiiiRoot = URL(fileURLWithPath: testTmpPath).appendingPathComponent("boiii_root", isDirectory: true)
        try? FileManager.default.createDirectory(at: boiiiRoot, withIntermediateDirectories: true)
        let boiiiPlan = await CommunityFastDLProber.probe(engine: .boiii, address: "127.0.0.1:\(boiiiPort)", gameRoot: boiiiRoot)
        check(boiiiPlan.hostname == "Mock BOIII FastDL", "BOIII hostname parsed")
        check(boiiiPlan.files.count == 2, "BOIII manifest kept 2 safe files and excluded .dll (got \(boiiiPlan.files.count))")
        check(boiiiPlan.files.last?.writeLast == true, "BOIII workshop.json scheduled last")
        let boiiiDL = CommunityFastDLDownloader(
            serverIP: "127.0.0.1", gameRoot: boiiiRoot,
            maxSingleFileBytes: boiiiPlan.maxSingleFileBytes, maxTotalDownloadBytes: boiiiPlan.maxTotalDownloadBytes,
            followRedirects: boiiiPlan.followRedirects, userAgent: boiiiPlan.userAgent
        )
        let boiiiCold = try! await boiiiDL.sync(plan: boiiiPlan, serverName: "Mock BOIII FastDL") { _ in }
        check(boiiiCold.downloadedCount == 2 && boiiiCold.skippedCount == 0, "BOIII cold download fetched 2 SHA-1 verified files")
        check(!FileManager.default.fileExists(atPath: boiiiRoot.appendingPathComponent("usermaps/zm_buried/evil.dll").path),
              "BOIII .dll file was never downloaded")
        let boiiiDL2 = CommunityFastDLDownloader(
            serverIP: "127.0.0.1", gameRoot: boiiiRoot,
            maxSingleFileBytes: boiiiPlan.maxSingleFileBytes, maxTotalDownloadBytes: boiiiPlan.maxTotalDownloadBytes,
            followRedirects: boiiiPlan.followRedirects, userAgent: boiiiPlan.userAgent
        )
        let boiiiWarm = try! await boiiiDL2.sync(plan: boiiiPlan, serverName: "Mock BOIII FastDL") { _ in }
        check(boiiiWarm.downloadedCount == 0 && boiiiWarm.skippedCount == 2, "BOIII warm sync skipped all 2 via SHA-1")

        // 7c. Horizon MW (LE CRC-32 + XPakHeader offset-28 SHA-256)
        let hmwRoot = URL(fileURLWithPath: testTmpPath).appendingPathComponent("hmw_root", isDirectory: true)
        try? FileManager.default.createDirectory(at: hmwRoot, withIntermediateDirectories: true)
        let hmwPlan = await CommunityFastDLProber.probe(engine: .horizonmw, address: "127.0.0.1:\(hmwPort)", gameRoot: hmwRoot)
        check(hmwPlan.hostname == "Mock HMW Custom", "HMW hostname parsed")
        check(hmwPlan.files.count == 3, "HMW built 3 usermap files (.ff, _load.ff, .pak), got \(hmwPlan.files.count)")
        let hmwDL = CommunityFastDLDownloader(
            serverIP: "127.0.0.1", gameRoot: hmwRoot,
            maxSingleFileBytes: hmwPlan.maxSingleFileBytes, maxTotalDownloadBytes: hmwPlan.maxTotalDownloadBytes,
            followRedirects: hmwPlan.followRedirects, userAgent: hmwPlan.userAgent
        )
        let hmwCold = try! await hmwDL.sync(plan: hmwPlan, serverName: "Mock HMW Custom") { _ in }
        check(hmwCold.downloadedCount == 3 && hmwCold.skippedCount == 0, "HMW cold download verified LE CRC-32 + XPak SHA-256")
        let hmwDL2 = CommunityFastDLDownloader(
            serverIP: "127.0.0.1", gameRoot: hmwRoot,
            maxSingleFileBytes: hmwPlan.maxSingleFileBytes, maxTotalDownloadBytes: hmwPlan.maxTotalDownloadBytes,
            followRedirects: hmwPlan.followRedirects, userAgent: hmwPlan.userAgent
        )
        let hmwWarm = try! await hmwDL2.sync(plan: hmwPlan, serverName: "Mock HMW Custom") { _ in }
        check(hmwWarm.downloadedCount == 0 && hmwWarm.skippedCount == 3, "HMW warm sync skipped all 3 files")

        // 7d. CoD4X (only pre-mounts +set fs_game when mod already exists on disk)
        let cod4xRoot = URL(fileURLWithPath: testTmpPath).appendingPathComponent("cod4x_root", isDirectory: true)
        try? FileManager.default.createDirectory(at: cod4xRoot, withIntermediateDirectories: true)
        let cod4xFirst = await CommunityFastDLProber.probe(engine: .cod4x, address: "127.0.0.1:\(cod4xPort)", gameRoot: cod4xRoot)
        check(cod4xFirst.hostname == "Mock CoD4X Promod" && cod4xFirst.fsGame == nil,
              "CoD4X omits +set fs_game when mod is not installed yet")
        let modDir = cod4xRoot.appendingPathComponent("mods/promodlive", isDirectory: true)
        try? FileManager.default.createDirectory(at: modDir, withIntermediateDirectories: true)
        try? Data("mod".utf8).write(to: modDir.appendingPathComponent("mod.ff"))
        let cod4xCached = await CommunityFastDLProber.probe(engine: .cod4x, address: "127.0.0.1:\(cod4xPort)", gameRoot: cod4xRoot)
        check(cod4xCached.fsGame == "mods/promodlive",
              "CoD4X pre-mounts +set fs_game once mod exists on disk (got \(String(describing: cod4xCached.fsGame)))")

        print("PASS Swift PlutoniumFastDL + CommunityFastDL (IW4X, BOIII, Horizon MW, CoD4X) parser, security, and end-to-end tests")
    }
}
SWIFT

swiftc_args=(-target arm64-apple-macosx15.0 -lz)
if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins" ]; then
  swiftc_args+=(-plugin-path "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins")
fi
swiftc "${swiftc_args[@]}" \
  "$root/app/Sources/Siliconium/GameCatalog.swift" \
  "$root/app/Sources/Siliconium/LivePlayerCounts.swift" \
  "$root/app/Sources/Siliconium/PlutoniumFastDL.swift" \
  "$root/app/Sources/Siliconium/CommunityFastDL.swift" \
  "$tmp/fastdl_test.swift" \
  -o "$tmp/fastdl_test"

TEST_TMP="$tmp" \
HTTP_PORT="$HTTP_PORT" \
BOUNCE_PORT="$BOUNCE_PORT" \
VANILLA_PORT="$VANILLA_PORT" \
SILENT_PORT="$SILENT_PORT" \
BADCRC_PORT="$BADCRC_PORT" \
IW4_PORT="$IW4_PORT" \
BOIII_PORT="$BOIII_PORT" \
HMW_PORT="$HMW_PORT" \
COD4X_PORT="$COD4X_PORT" \
CRC_MOD_FF="$CRC_MOD_FF" \
CRC_MOD_JSON="$CRC_MOD_JSON" \
  "$tmp/fastdl_test"

# 3. Verify kit/launch.sh sil_valid_fs_game validator
bash -n "$root/kit/launch.sh"
(
  sed -n '/^sil_valid_fs_game() {/,/^}/p' "$root/kit/launch.sh" > "$tmp/fs_valid.sh"
  . "$tmp/fs_valid.sh"
  sil_valid_fs_game "mods/survival"
  sil_valid_fs_game "mods/snrservers-v4"
  sil_valid_fs_game "mods/Super Mario 64 Zombies"
  ! sil_valid_fs_game ""
  ! sil_valid_fs_game "mods/"
  ! sil_valid_fs_game "mods/."
  ! sil_valid_fs_game "mods/.."
  ! sil_valid_fs_game "mods/.hidden"
  ! sil_valid_fs_game "mods/trailingspace "
  ! sil_valid_fs_game "mods/a/b"
  ! sil_valid_fs_game "mods/foo+bar"
  ! sil_valid_fs_game "mods/a;quit"
  ! sil_valid_fs_game 'mods/a"b'
  ! sil_valid_fs_game 'mods\back'
  ! sil_valid_fs_game "usermaps/mp_foo"
  ! sil_valid_fs_game "../escape"
)
echo "PASS launch.sh sil_valid_fs_game validator"

# 4. Verify plutonium-config.py set-connect --fs-game quoting, preservation, rejection, and restore
/usr/bin/python3 -I - "$root/kit/tools/plutonium-config.py" "$tmp" <<'PY'
import json, os, subprocess, sys

script, tmp = sys.argv[1], sys.argv[2]
cfg = os.path.join(tmp, "pluto_config.json")
sidecar = os.path.join(tmp, ".sil-connect-restore.json")

def run(*args):
    return subprocess.run(["/usr/bin/python3", "-I", script, *args], check=False)

# Simple mod
open(cfg, "w").write(json.dumps({"token": "tok", "iw5Path": "Z:\\mw3"}))
assert run("set-connect", cfg, "iw5mp", "1.2.3.4:27016", "--fs-game", "mods/survival").returncode == 0
d = json.load(open(cfg))
assert d["launchArgs"]["iw5mp"] == "+set fs_game mods/survival +connect 1.2.3.4:27016", d["launchArgs"]
assert run("restore-connect", cfg).returncode == 0
assert "launchArgs" not in json.load(open(cfg))

# Mod with spaces + existing user launchArgs
open(cfg, "w").write(json.dumps({"token": "tok", "launchArgs": {"t4sp": "+set cg_fov 90"}}))
assert run("set-connect", cfg, "t4sp", "5.161.179.25:8005", "--fs-game", "mods/Super Mario 64 Zombies").returncode == 0
d = json.load(open(cfg))
assert d["launchArgs"]["t4sp"] == '+set cg_fov 90 +set fs_game "mods/Super Mario 64 Zombies" +connect 5.161.179.25:8005', d["launchArgs"]
# Crash recovery via link restores original launchArgs
assert run("link", cfg, "t4", "/games/waw").returncode == 0
d = json.load(open(cfg))
assert d["launchArgs"]["t4sp"] == "+set cg_fov 90"
assert not os.path.exists(sidecar)

# Reject unsafe or launcher-invalid fs_game without touching config.json
before = open(cfg).read()
for bad in ["mods/100+maps", "mods/..", "../evil", "mods/a;quit", 'mods/a"b', "mods/a/b", "usermaps/foo"]:
    assert run("set-connect", cfg, "iw5mp", "1.2.3.4:27016", "--fs-game", bad).returncode != 0, bad
assert open(cfg).read() == before
print("PASS plutonium-config.py set-connect --fs-game quoting, restore, and validation")
PY

# Verify App Transport Security allows community HTTP FastDL servers (Plutonium, IW4X, BOIII, HMW)
grep -q '<key>NSAllowsArbitraryLoads</key><true/>' "$root/build-app.sh"
app_plist="${KIT:+${KIT%/Resources/kit}/Info.plist}"
if [ -n "$app_plist" ] && [ -f "$app_plist" ]; then
  /usr/bin/python3 -I - "$app_plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    pl = plistlib.load(f)
ats = pl.get("NSAppTransportSecurity") or {}
assert ats.get("NSAllowsArbitraryLoads") is True, ats
print("PASS built Info.plist allows HTTP FastDL via NSAppTransportSecurity")
PY
fi
