#!/bin/bash
# Offline unit tests for LivePlayersParser (Plutonium, CoD4X, IW4X, and Ezz BOIII).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/live_players_test.swift" <<'SWIFT'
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
struct LivePlayersTestRunner {
    static func main() {
        // 1. Color code stripping & control character sanitization
        check(LivePlayersParser.stripColorCodes("^2[ ^5EU ^7] ^1TDM\n\tServer^:!") == "[ EU ] TDM Server!",
              "stripColorCodes strips CoD colors and control chars")
        check(LivePlayersParser.stripColorCodes("   ^3Stank's ^7Custom Gun Game   ") == "Stank's Custom Gun Game",
              "stripColorCodes trims whitespace")

        // 2. Safe /connect IPv4:port validation (rejects command injection & invalid ports/octets)
        check(LivePlayersParser.validatedConnectAddress("170.205.28.91:27016") == "170.205.28.91:27016",
              "valid IPv4:port accepted")
        check(LivePlayersParser.validatedConnectAddress("170.205.28.91:27016; quit") == nil,
              "command injection rejected")
        check(LivePlayersParser.validatedConnectAddress("256.0.0.1:27016") == nil,
              "out-of-range octet rejected")
        check(LivePlayersParser.validatedConnectAddress("1.2.3.4:0") == nil,
              "port 0 rejected")
        check(LivePlayersParser.validatedConnectAddress("1.2.3.4:70000") == nil,
              "port > 65535 rejected")
        check(LivePlayersParser.validatedConnectAddress("evil.example.com:27016") == nil,
              "non-IPv4 host rejected")

        // 3. Map & mode formatting
        check(LivePlayersParser.prettyMapName("zm_zod") == "Shadows of Evil", "BO3 zm_zod map name")
        check(LivePlayersParser.prettyMapName("mp_nuketown_2020") == "Nuketown 2025", "BO2 nuketown map name")
        check(LivePlayersParser.prettyMapName("mp_custom_arena") == "Custom Arena", "fallback map name")
        check(LivePlayersParser.prettyModeName("war") == "Team Deathmatch", "war mode name")
        check(LivePlayersParser.prettyModeName("zclassic", isZombies: true) == "Zombies", "zclassic mode name")

        // 4. Plutonium official /api/servers parser (humans only, bots separate, MP vs ZM split, usernames)
        let plutoJSON = """
        [
          {
            "game": "t6mp",
            "hostname": "^2[K2]^7 TDM Best Maps",
            "ip": "170.205.28.91",
            "port": 27016,
            "map": "mp_hijacked",
            "gametype": "war",
            "maxplayers": 18,
            "bots": 4,
            "players": [{"username": "^1Alpha"}, {"username": "Bravo"}]
          },
          {
            "game": "t6zm",
            "hostname": "^5TranZit Bank",
            "ip": "5.39.69.78",
            "port": 5202,
            "map": "zm_transit",
            "gametype": "zclassic",
            "maxplayers": 8,
            "bots": 0,
            "players": [{"username": "Charlie"}, {"username": "Delta"}, {"username": "Echo"}]
          },
          {
            "game": "t6zm",
            "hostname": "Empty ZM",
            "ip": "5.39.69.78",
            "port": 5203,
            "map": "zm_buried",
            "gametype": "zclassic",
            "maxplayers": 4,
            "bots": 0,
            "players": []
          },
          {
            "game": "iw5mp",
            "hostname": "^2[niacin]^7 Terminal",
            "ip": "172.93.103.105",
            "port": 5659,
            "map": "mp_terminal_cls",
            "gametype": "dom",
            "maxplayers": 18,
            "bots": 2,
            "players": [{"username": "Foxtrot"}]
          },
          {
            "game": "t4sp",
            "hostname": "WaW ZM",
            "ip": "5.161.179.25",
            "port": 8005,
            "map": "nazi_zombie_factory",
            "gametype": "cmp",
            "maxplayers": 4,
            "bots": 0,
            "players": [{"username": "Golf"}]
          },
          {
            "game": "t5mp",
            "hostname": "BO1 MP",
            "ip": "37.187.251.48",
            "port": 28963,
            "map": "mp_nuked",
            "gametype": "dem",
            "maxplayers": 14,
            "bots": 10,
            "players": [{"username": "Hotel"}]
          }
        ]
        """.data(using: .utf8)!

        guard let pluto = LivePlayersParser.parsePlutoniumServers(plutoJSON) else {
            check(false, "parsePlutoniumServers returned nil")
            return
        }
        check(pluto[.bo2]?.totalPlayers == 5, "BO2 total humans = 5 (excludes 4 bots)")
        check(pluto[.bo2]?.mpPlayers == 2 && pluto[.bo2]?.zmPlayers == 3, "BO2 MP=2, ZM=3")
        check(pluto[.bo2]?.serverCount == 3 && pluto[.bo2]?.activeServerCount == 2, "BO2 3 servers, 2 active")
        check(pluto[.bo2]?.topServers.count == 3, "BO2 keeps all servers including empty")
        check(pluto[.bo2]?.topServers[0].name == "TranZit Bank", "BO2 sorted by humans desc (1st)")
        check(pluto[.bo2]?.topServers[1].playerNames == ["Alpha", "Bravo"], "BO2 player usernames sanitized (2nd)")
        check(pluto[.bo2]?.topServers[2].players == 0 && pluto[.bo2]?.topServers[2].name == "Empty ZM", "BO2 empty server sorted last")
        let bo2All = pluto[.bo2]!.topServers
        check(LivePlayersParser.filterServers(bo2All, query: "", includeEmpty: false).count == 2, "filter hides empty by default")
        check(LivePlayersParser.filterServers(bo2All, query: "", includeEmpty: true).count == 3, "filter includes empty when enabled")
        check(LivePlayersParser.filterServers(bo2All, query: "buried", includeEmpty: false).map(\.name) == ["Empty ZM"], "search finds empty servers by map")
        check(LivePlayersParser.filterServers(bo2All, query: "alpha", includeEmpty: false).map(\.name) == ["[K2] TDM Best Maps"], "search finds server by player username")
        check(countryFlagEmoji("US") == "🇺🇸" && countryFlagEmoji("BR") == "🇧🇷" && countryFlagEmoji("bad") == nil, "countryFlagEmoji conversion")
        check(countryDisplayName("FR") == "France" && countryDisplayName("US") == "United States", "countryDisplayName lookup")
        let enrichedBO2 = LivePlayersParser.applyCountryCodes(bo2All, countryMap: ["170.205.28.91": "US", "5.39.69.78": "FR"])
        check(enrichedBO2[0].countryCode == "FR" && enrichedBO2[1].countryCode == "US", "applyCountryCodes enriches Plutonium servers by IP")
        check(LivePlayersParser.filterServers(enrichedBO2, query: "france", includeEmpty: false).map(\.name) == ["TranZit Bank", "Empty ZM"], "search matches country full name across active and empty")
        check(pluto[.iw5]?.totalPlayers == 1 && pluto[.iw5]?.mpPlayers == nil && pluto[.iw5]?.zmPlayers == nil, "IW5 MP-only")
        check(pluto[.waw]?.zmPlayers == 1 && pluto[.waw]?.topServers.first?.map == "Der Riese", "WaW ZM map")
        check(pluto[.bo1]?.mpPlayers == 1 && pluto[.bo1]?.topServers.first?.mode == "Demolition", "BO1 mode")

        // 5. GameServe.rs stats + servers parser (CoD4X + IW4X + Plutonium fallback)
        let statsJSON = """
        {
          "success": true,
          "data": {
            "current": {
              "byGame": {
                "IW3": {"players": 160, "servers": 528},
                "IW4": {"players": 54, "servers": 202},
                "HMW": {"players": 2, "servers": 32},
                "T6": {"players": 101, "servers": 261},
                "T6ZM": {"players": 114, "servers": 530}
              }
            }
          }
        }
        """.data(using: .utf8)!
        guard let gsStats = LivePlayersParser.parseGameServersStats(statsJSON) else {
            check(false, "parseGameServersStats returned nil")
            return
        }
        check(gsStats[.cod4x]?.totalPlayers == 160 && gsStats[.cod4x]?.serverCount == 528, "CoD4X stats")
        check(gsStats[.iw4]?.totalPlayers == 54 && gsStats[.iw4]?.serverCount == 202, "IW4X stats")
        check(gsStats[.horizonmw]?.totalPlayers == 2 && gsStats[.horizonmw]?.serverCount == 32, "Horizon MW stats")
        check(gsStats[.bo2]?.totalPlayers == 215 && gsStats[.bo2]?.mpPlayers == 101 && gsStats[.bo2]?.zmPlayers == 114, "BO2 fallback stats")

        let listJSON = """
        {
          "success": true,
          "data": {
            "servers": [
              {
                "id": "iw4x:1",
                "name": "^3ARN - BEST MAPS - TDM",
                "address": "164.132.187.162:27018",
                "players": {"current": 14, "max": 18, "bots": 1},
                "map": {"raw": "mp_terminal", "display": "Terminal"},
                "mode": {"raw": "war", "display": "Team Deathmatch"},
                "location": {"countryCode": "fr"},
                "isZombies": false
              }
            ],
            "pagination": {"total": 12}
          }
        }
        """.data(using: .utf8)!
        guard let gsList = LivePlayersParser.parseGameServersList(listJSON) else {
            check(false, "parseGameServersList returned nil")
            return
        }
        check(gsList.total == 12 && !gsList.hasMore && gsList.servers.count == 1, "GS list count")
        check(gsList.servers[0].name == "ARN - BEST MAPS - TDM" && gsList.servers[0].countryCode == "FR", "GS server fields")

        let gsPlutoJSON = """
        {
          "success": true,
          "data": {
            "servers": [
              {
                "id": "pluto:t6:1",
                "name": "^2[K2]^7 Best Maps 4",
                "address": "23.137.104.9:27019",
                "ip": "23.137.104.9",
                "port": 27019,
                "players": {"current": 11, "max": 18, "bots": 1, "list": [{"username": "PlayerOne"}]},
                "map": {"raw": "mp_socotra", "display": "Yemen"},
                "mode": {"raw": "war", "display": "Team Deathmatch"},
                "game": {"id": "T6"},
                "location": {"countryCode": "us"},
                "isZombies": false
              },
              {
                "id": "pluto:t6zm:2",
                "name": "Kotex | All Map 1",
                "address": "203.29.18.215:4977",
                "ip": "203.29.18.215",
                "port": 4977,
                "players": {"current": 5, "max": 8, "bots": 0, "list": [{"username": "PlayerTwo"}]},
                "map": {"raw": "zm_transit", "display": "TranZit"},
                "mode": {"raw": "zclassic", "display": "Zombies"},
                "game": {"id": "T6ZM"},
                "location": {"countryCode": "vn"},
                "isZombies": true
              }
            ],
            "pagination": {"total": 2, "hasMore": false}
          }
        }
        """.data(using: .utf8)!
        guard let gsPluto = LivePlayersParser.parseGameServersPlutoniumPages([gsPlutoJSON]) else {
            check(false, "parseGameServersPlutoniumPages returned nil")
            return
        }
        check(gsPluto.activities[.bo2]?.totalPlayers == 16 && gsPluto.activities[.bo2]?.mpPlayers == 11 && gsPluto.activities[.bo2]?.zmPlayers == 5, "GS Plutonium fallback totals")
        check(gsPluto.activities[.bo2]?.topServers.first?.countryCode == "US" && gsPluto.activities[.bo2]?.topServers.first?.playerNames == ["PlayerOne"], "GS Plutonium fallback country + player list")
        check(gsPluto.countries["203.29.18.215"] == "VN", "GS Plutonium fallback country map")

        // 6. Ezz BOIII binary master packet & infoResponse parser
        var masterPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getServersResponse".utf8)
        masterPkt.append(contentsOf: [0x5C, 142, 248, 82, 8, 0x75, 0xA8]) // 142.248.82.8:30120
        masterPkt.append(contentsOf: [0x5C, 24, 190, 35, 170, 0x04, 0x25]) // 24.190.35.170:1061
        masterPkt.append(contentsOf: [0x5C, 0x45, 0x4F, 0x54, 0x00, 0x00, 0x00]) // \EOT
        let parsedMaster = LivePlayersParser.parseEzzMasterPacket(masterPkt)
        check(parsedMaster.reachedEnd && parsedMaster.endpoints.count == 2, "Ezz master binary parse")
        check(parsedMaster.endpoints[0].addressString == "142.248.82.8:30120", "Ezz endpoint 0")
        check(parsedMaster.endpoints[1].addressString == "24.190.35.170:1061", "Ezz endpoint 1")

        let infoPkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("infoResponse\n\\hostname\\^3Stank's ^7Gun Game\\clients\\14\\bots\\9\\sv_maxclients\\18\\mapname\\mp_banzai\\gametype\\gun".utf8)
        guard let ezzServer = LivePlayersParser.parseEzzInfoResponse(infoPkt, endpoint: parsedMaster.endpoints[0]) else {
            check(false, "parseEzzInfoResponse returned nil")
            return
        }
        check(ezzServer.players == 5 && ezzServer.bots == 9 && ezzServer.maxPlayers == 18, "Ezz humans = clients - bots")
        check(ezzServer.name == "Stank's Gun Game" && ezzServer.map == "Verge" && ezzServer.mode == "Gun Game" && !ezzServer.isZombies, "Ezz server metadata")

        let zmInfoPkt = Data([0xFF, 0xFF, 0xFF, 0xFF])
            + Data("infoResponse\n\\hostname\\^2EZBR\\clients\\2\\bots\\0\\sv_maxclients\\4\\mapname\\zm_zod\\gametype\\zclassic".utf8)
        guard let ezzZM = LivePlayersParser.parseEzzInfoResponse(zmInfoPkt, endpoint: parsedMaster.endpoints[1]) else {
            check(false, "parseEzzInfoResponse ZM returned nil")
            return
        }
        check(ezzZM.isZombies && ezzZM.players == 2 && ezzZM.map == "Shadows of Evil", "Ezz ZM detection")

        print("PASS live-players parser, sanitizer, Plutonium, GameServe.rs, and Ezz BOIII UDP tests")
    }
}
SWIFT

swiftc_args=(-target arm64-apple-macosx15.0)
if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins" ]; then
  swiftc_args+=(-plugin-path "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins")
fi
swiftc "${swiftc_args[@]}" \
  "$root/app/Sources/Siliconium/GameCatalog.swift" \
  "$root/app/Sources/Siliconium/LivePlayerCounts.swift" \
  "$tmp/live_players_test.swift" \
  -o "$tmp/live_players_test"
"$tmp/live_players_test"

# Syntax check kit/launch.sh and test sil_valid_connect_server validator
bash -n "$root/kit/launch.sh"
(
  sed -n '/^sil_valid_connect_server() {/,/^}/p' "$root/kit/launch.sh" > "$tmp/valid.sh"
  . "$tmp/valid.sh"
  sil_valid_connect_server "170.205.28.91:27016"
  sil_valid_connect_server "5.39.69.78:5202"
  ! sil_valid_connect_server ""
  ! sil_valid_connect_server "1.2.3.4:0"
  ! sil_valid_connect_server "1.2.3.4:65536"
  ! sil_valid_connect_server "256.1.1.1:27016"
  ! sil_valid_connect_server "1.2.3.4:27016; touch /tmp/pwn"
  ! sil_valid_connect_server "example.com:27016"
)

# Test plutonium-config.py temporary +connect set, restore, user-arg preservation, and crash recovery
/usr/bin/python3 -I - "$root/kit/tools/plutonium-config.py" "$tmp" <<'PY'
import json, os, subprocess, sys

script, tmp = sys.argv[1], sys.argv[2]
cfg = os.path.join(tmp, "config.json")
sidecar = os.path.join(tmp, ".sil-connect-restore.json")

def run(*args):
    return subprocess.run(["/usr/bin/python3", "-I", script, *args], check=False)

# Case 1: No prior launchArgs -> set-connect -> restore-connect cleans up completely
open(cfg, "w").write(json.dumps({"token": "secret-tok", "t6Path": "Z:\\games\\bo2"}))
assert run("set-connect", cfg, "t6mp", "170.205.28.91:27016").returncode == 0
d = json.load(open(cfg))
assert d["token"] == "secret-tok"
assert d["launchArgs"]["t6mp"] == "+connect 170.205.28.91:27016"
assert os.path.exists(sidecar)

assert run("restore-connect", cfg).returncode == 0
d = json.load(open(cfg))
assert "launchArgs" not in d and d["token"] == "secret-tok"
assert not os.path.exists(sidecar)

# Case 2: Preserves existing user launchArgs and restores cleanly even via normal link (crash recovery)
open(cfg, "w").write(json.dumps({"token": "secret-tok", "launchArgs": {"t6zm": "+com_maxfps 120"}}))
assert run("set-connect", cfg, "t6zm", "5.39.69.78:5202").returncode == 0
assert json.load(open(cfg))["launchArgs"]["t6zm"] == "+com_maxfps 120 +connect 5.39.69.78:5202"
# Second set-connect without restore must NOT stack +connect twice
assert run("set-connect", cfg, "t6zm", "5.39.69.78:5205").returncode == 0
assert json.load(open(cfg))["launchArgs"]["t6zm"] == "+com_maxfps 120 +connect 5.39.69.78:5205"
# Normal link heals leftover restore sidecar
assert run("link", cfg, "t6", "/games/bo2").returncode == 0
d = json.load(open(cfg))
assert d["launchArgs"]["t6zm"] == "+com_maxfps 120"
assert not os.path.exists(sidecar)

# Case 3: Rejects injection and invalid pmode/address without mutating config.json
before = open(cfg).read()
assert run("set-connect", cfg, "t6mp", "1.2.3.4:27016 +quit").returncode != 0
assert run("set-connect", cfg, "badmode", "1.2.3.4:27016").returncode != 0
assert run("set-connect", cfg, "t6mp", "999.1.1.1:27016").returncode != 0
assert open(cfg).read() == before
print("PASS plutonium-config.py temporary +connect set, restore, and crash recovery")
PY

# Verify CHANGELOG.md has parseable multi-version history for Release Notes viewer
/usr/bin/python3 -I - "$root/CHANGELOG.md" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
versions = [l[3:].strip().split()[0] for l in lines if l.startswith("## ") and not l[3:].strip().lower().startswith("unreleased")]
assert len(versions) >= 5, f"expected >=5 release note sections, got {versions}"
assert "1.7.2" in versions and "1.7.1" in versions and "1.7.0" in versions, versions[:5]
print(f"PASS CHANGELOG.md multi-version history ({len(versions)} versions: {', '.join(versions[:4])}...)")
PY
