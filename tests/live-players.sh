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
        check(pluto[.bo2]?.topServers.first?.name == "TranZit Bank", "BO2 sorted by humans desc")
        check(pluto[.bo2]?.topServers.last?.playerNames == ["Alpha", "Bravo"], "BO2 player usernames sanitized")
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
        check(gsList.activeTotal == 12 && gsList.servers.count == 1, "GS list count")
        check(gsList.servers[0].name == "ARN - BEST MAPS - TDM" && gsList.servers[0].countryCode == "FR", "GS server fields")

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
