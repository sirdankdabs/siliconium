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

        // 3. Map & mode formatting (including Ghosts IW6X & Advanced Warfare S1X + horde disambiguation)
        check(LivePlayersParser.supportedGames.contains(.iw6x) && LivePlayersParser.supportedGames.contains(.s1x),
              "supportedGames includes .iw6x and .s1x")
        check(LivePlayersParser.prettyMapName("zm_zod") == "Shadows of Evil", "BO3 zm_zod map name")
        check(LivePlayersParser.prettyMapName("mp_nuketown_2020") == "Nuketown 2025", "BO2 nuketown map name")
        check(LivePlayersParser.prettyMapName("mp_ca_rumble") == "Bayview", "Ghosts Bayview map name")
        check(LivePlayersParser.prettyMapName("mp_dome_ns") == "Unearthed", "Ghosts Unearthed map name")
        check(LivePlayersParser.prettyMapName("mp_favela_iw6") == "Favela", "Ghosts Favela map name")
        check(LivePlayersParser.prettyMapName("mp_alien_dlc3") == "Awakening", "Ghosts Extinction Awakening map name")
        check(LivePlayersParser.prettyMapName("mp_lab2") == "Bio Lab", "AW Bio Lab map name")
        check(LivePlayersParser.prettyMapName("mp_highrise2") == "Skyrise", "AW Skyrise map name")
        check(LivePlayersParser.prettyMapName("mp_prison_z") == "Riot (Exo Survival)", "AW Riot Exo Survival map name")
        check(LivePlayersParser.prettyMapName("mp_zombie_lab") == "Outbreak", "AW Exo Zombies Outbreak map name")
        check(LivePlayersParser.prettyMapName("mp_custom_arena") == "Custom Arena", "fallback map name")
        check(LivePlayersParser.prettyModeName("war") == "Team Deathmatch", "war mode name")
        check(LivePlayersParser.prettyModeName("zclassic", isZombies: true) == "Zombies", "zclassic mode name")
        check(LivePlayersParser.prettyModeName("horde", game: .iw6x) == "Safeguard", "Ghosts horde -> Safeguard")
        check(LivePlayersParser.prettyModeName("horde", game: .s1x) == "Exo Survival", "AW horde -> Exo Survival")
        check(LivePlayersParser.prettyModeName("aliens", isZombies: true, game: .iw6x) == "Extinction", "Ghosts aliens -> Extinction")
        check(LivePlayersParser.prettyModeName("zombies", isZombies: true, game: .s1x) == "Exo Zombies", "AW zombies -> Exo Zombies")
        check(LivePlayersParser.prettyModeName("sr") == "Search & Rescue", "Ghosts sr mode name")
        check(LivePlayersParser.prettyModeName("twar") == "Momentum", "AW twar mode name")
        check(LivePlayersParser.prettyModeName("hp") == "Hardpoint", "AW hp mode name")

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
                "IW6": {"players": 18, "servers": 26},
                "S1": {"players": 12, "servers": 17},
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
        check(gsStats[.iw6x]?.totalPlayers == 18 && gsStats[.iw6x]?.serverCount == 26, "IW6X stats")
        check(gsStats[.s1x]?.totalPlayers == 12 && gsStats[.s1x]?.serverCount == 17, "S1X stats")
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

        // 5b. GameServe.rs IW6 & S1 known-map/mode priority over ugly display strings + custom map display fallback
        let iw6GSListJSON = """
        {
          "success": true,
          "data": {
            "servers": [
              {
                "id": "iw6:1",
                "name": "^2CB ^7Ghosts Safeguard",
                "address": "198.51.100.10:27016",
                "players": {"current": 6, "max": 12, "bots": 0},
                "map": {"raw": "mp_ca_rumble", "display": "Ca Rumble"},
                "mode": {"raw": "horde", "display": "HORDE"},
                "game": {"id": "IW6"},
                "location": {"countryCode": "us"},
                "isZombies": false
              },
              {
                "id": "iw6:2",
                "name": "Extinction Squad",
                "address": "198.51.100.11:27017",
                "players": {"current": 4, "max": 4, "bots": 0},
                "map": {"raw": "mp_alien_dlc3", "display": "Alien Dlc3"},
                "mode": {"raw": "aliens", "display": "ALIENS"},
                "game": {"id": "IW6"},
                "location": {"countryCode": "de"},
                "isZombies": false
              },
              {
                "id": "iw6:3",
                "name": "Custom Arena",
                "address": "198.51.100.12:27018",
                "players": {"current": 2, "max": 18, "bots": 0},
                "map": {"raw": "mp_custom_unknown", "display": "Custom Map Display"},
                "mode": {"raw": "war", "display": "TDM"},
                "game": {"id": "IW6"},
                "location": {"countryCode": "gb"},
                "isZombies": false
              }
            ],
            "pagination": {"total": 3, "hasMore": false}
          }
        }
        """.data(using: .utf8)!
        guard let iw6GSList = LivePlayersParser.parseGameServersList(iw6GSListJSON, game: .iw6x) else {
            check(false, "parseGameServersList IW6 returned nil")
            return
        }
        check(iw6GSList.servers[0].map == "Bayview" && iw6GSList.servers[0].mode == "Safeguard" && !iw6GSList.servers[0].isZombies,
              "IW6 known map overrides ugly display + horde -> Safeguard")
        check(iw6GSList.servers[1].map == "Awakening" && iw6GSList.servers[1].mode == "Extinction" && iw6GSList.servers[1].isZombies,
              "IW6 Extinction map + mode + isZombies")
        check(iw6GSList.servers[2].map == "Custom Map Display" && iw6GSList.servers[2].mode == "Team Deathmatch",
              "IW6 preserves custom map display while normalizing known mode")

        let s1GSListJSON = """
        {
          "success": true,
          "data": {
            "servers": [
              {
                "id": "s1:1",
                "name": "^3CB ^7Exo Survival",
                "address": "203.0.113.20:27016",
                "players": {"current": 4, "max": 4, "bots": 0},
                "map": {"raw": "mp_highrise2", "display": "Highrise2"},
                "mode": {"raw": "horde", "display": "HORDE"},
                "game": {"id": "S1"},
                "location": {"countryCode": "us"},
                "isZombies": false
              },
              {
                "id": "s1:2",
                "name": "Exo Zombies",
                "address": "203.0.113.21:27017",
                "players": {"current": 3, "max": 4, "bots": 0},
                "map": {"raw": "mp_zombie_lab", "display": "Zombie Lab"},
                "mode": {"raw": "zombies", "display": "ZOMBIES"},
                "game": {"id": "S1"},
                "location": {"countryCode": "fr"},
                "isZombies": false
              }
            ],
            "pagination": {"total": 2, "hasMore": false}
          }
        }
        """.data(using: .utf8)!
        guard let s1GSList = LivePlayersParser.parseGameServersList(s1GSListJSON, game: .s1x) else {
            check(false, "parseGameServersList S1 returned nil")
            return
        }
        check(s1GSList.servers[0].map == "Skyrise" && s1GSList.servers[0].mode == "Exo Survival",
              "S1 known map overrides ugly display + horde -> Exo Survival")
        check(s1GSList.servers[1].map == "Outbreak" && s1GSList.servers[1].mode == "Exo Zombies" && s1GSList.servers[1].isZombies,
              "S1 Exo Zombies map + mode + isZombies")

        // 5c. CBServers API fallback parsers (player-counts + servers for iw6x and s1x)
        let cbCountsJSON = """
        {
          "games": {
            "iw6x": {"players": 14, "servers": 25},
            "s1x": {"players": 9, "servers": 16},
            "iw7-mod": {"players": 5, "servers": 8}
          },
          "fetchedAt": "2026-12-27T00:00:00Z"
        }
        """.data(using: .utf8)!
        guard let cbCounts = LivePlayersParser.parseCBServersCounts(cbCountsJSON) else {
            check(false, "parseCBServersCounts returned nil")
            return
        }
        check(cbCounts[.iw6x]?.totalPlayers == 14 && cbCounts[.iw6x]?.serverCount == 25 && cbCounts[.iw6x]?.sourceLabel == "CBServers",
              "CBServers iw6x counts")
        check(cbCounts[.s1x]?.totalPlayers == 9 && cbCounts[.s1x]?.serverCount == 16 && cbCounts[.s1x]?.sourceLabel == "CBServers",
              "CBServers s1x counts")

        let cbIW6ServersJSON = """
        {
          "servers": [
            {
              "id": "198.51.100.30:27016",
              "name": "^5CB ^7Empty Server",
              "map": "Dome Ns",
              "mode": "mp",
              "gametype": "horde",
              "players": 0,
              "maxPlayers": 12,
              "bots": 0,
              "country": "us"
            },
            {
              "id": "198.51.100.31:27017",
              "name": "^1CB ^7Extinction",
              "map": "Alien Dlc3",
              "mode": "mp",
              "gametype": "aliens",
              "players": 4,
              "maxPlayers": 4,
              "bots": 0,
              "country": "nl"
            },
            {
              "id": "198.51.100.32:27018",
              "name": "^2CB ^7Bayview TDM",
              "map": "Ca Rumble",
              "mode": "mp",
              "gametype": "war",
              "players": 2,
              "maxPlayers": 12,
              "bots": 0,
              "country": "de"
            }
          ],
          "fetchedAt": "2026-12-27T00:00:00Z"
        }
        """.data(using: .utf8)!
        guard let cbIW6List = LivePlayersParser.parseCBServersList(cbIW6ServersJSON, game: .iw6x) else {
            check(false, "parseCBServersList IW6X returned nil")
            return
        }
        check(cbIW6List.count == 3 && cbIW6List[0].players == 4 && cbIW6List[0].map == "Awakening"
              && cbIW6List[0].mode == "Extinction" && cbIW6List[0].isZombies && cbIW6List[0].countryCode == "NL",
              "CBServers IW6X live Alien Dlc3 -> Awakening + Extinction + isZombies")
        check(cbIW6List[1].map == "Bayview" && cbIW6List[1].mode == "Team Deathmatch" && cbIW6List[1].countryCode == "DE",
              "CBServers IW6X live Ca Rumble -> Bayview")
        check(cbIW6List[2].address == "198.51.100.30:27016" && cbIW6List[2].map == "Unearthed"
              && cbIW6List[2].mode == "Safeguard" && cbIW6List[2].countryCode == "US",
              "CBServers IW6X live Dome Ns -> Unearthed + Safeguard")

        let cbS1ServersJSON = """
        {
          "servers": [
            {
              "id": "203.0.113.40:27016",
              "name": "^3CB ^7AW Survival",
              "map": "Lab2",
              "mode": "mp",
              "gametype": "horde",
              "players": 3,
              "maxPlayers": 4,
              "bots": 0,
              "country": "ca"
            },
            {
              "id": "203.0.113.41:27017",
              "name": "^3CB ^7AW Defender",
              "map": "Laser2",
              "mode": "mp",
              "gametype": "war",
              "players": 2,
              "maxPlayers": 12,
              "bots": 0,
              "country": "us"
            },
            {
              "id": "203.0.113.42:27018",
              "name": "^3CB ^7Exo Zombies",
              "map": "Zombie Brg",
              "mode": "mp",
              "gametype": "zombies",
              "players": 1,
              "maxPlayers": 4,
              "bots": 0,
              "country": "gb"
            }
          ],
          "fetchedAt": "2026-12-27T00:00:00Z"
        }
        """.data(using: .utf8)!
        guard let cbS1List = LivePlayersParser.parseCBServersList(cbS1ServersJSON, game: .s1x) else {
            check(false, "parseCBServersList S1X returned nil")
            return
        }
        check(cbS1List.count == 3 && cbS1List[0].map == "Bio Lab" && cbS1List[0].mode == "Exo Survival"
              && cbS1List[0].countryCode == "CA",
              "CBServers S1X live Lab2 -> Bio Lab + Exo Survival")
        check(cbS1List[1].map == "Defender" && cbS1List[1].mode == "Team Deathmatch",
              "CBServers S1X live Laser2 -> Defender")
        check(cbS1List[2].map == "Infection" && cbS1List[2].mode == "Exo Zombies" && cbS1List[2].isZombies,
              "CBServers S1X live Zombie Brg -> Infection + isZombies")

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

        // 7. Plutonium codInfo mod extraction & Favorite servers merge/persistence helpers
        check(LivePlayersParser.parsePlutoniumCodInfoMod("\\mod\\mods/mp_gunfight\\rounds\\0\\aimassist\\1") == "mods/mp_gunfight",
              "parsePlutoniumCodInfoMod extracts valid mod")
        check(LivePlayersParser.parsePlutoniumCodInfoMod("mod\\\\rounds\\1\\aimassist\\1") == nil,
              "parsePlutoniumCodInfoMod ignores empty mod")
        check(LivePlayersParser.parsePlutoniumCodInfoMod("\\mod\\../evil\\rounds\\0") == nil,
              "parsePlutoniumCodInfoMod rejects traversal")
        check(LivePlayersParser.favoriteKey(game: .iw5, address: "172.93.103.105:5659") == "iw5|172.93.103.105:5659",
              "favoriteKey builds canonical key")
        check(LivePlayersParser.favoriteKey(game: .iw5, address: "bad:addr") == nil,
              "favoriteKey rejects invalid address")

        let favEntries = [
            FavoriteServerEntry(gameRawValue: "bo2", address: "170.205.28.91:27016", name: "Old Name", isZombies: false, addedAt: Date()),
            FavoriteServerEntry(gameRawValue: "bo2", address: "198.51.100.77:4976", name: "Offline Private Server", isZombies: true, addedAt: Date()),
            FavoriteServerEntry(gameRawValue: "iw5", address: "172.93.103.105:5659", name: "MW3 Fav", isZombies: false, addedAt: Date()),
        ]
        let mergedFavs = LivePlayersParser.mergeFavoriteServers(favorites: favEntries, liveServers: bo2All, for: .bo2)
        check(mergedFavs.count == 2, "mergeFavoriteServers scopes to target game")
        check(mergedFavs[0].address == "170.205.28.91:27016" && mergedFavs[0].name == "[K2] TDM Best Maps" && mergedFavs[0].players == 2,
              "Live favorite gets fresh players and hostname")
        check(mergedFavs[1].address == "198.51.100.77:4976" && mergedFavs[1].name == "Offline Private Server" && mergedFavs[1].isZombies,
              "Offline/manual favorite stays visible and joinable")

        // 13. Persisted server browser tab per game (survives popover close and app relaunch)
        let suiteName = "siliconium.test.liveTabs.\(UUID().uuidString)"
        if let testDefaults = UserDefaults(suiteName: suiteName) {
            defer { testDefaults.removePersistentDomain(forName: suiteName) }
            MainActor.assumeIsolated {
                let m1 = LivePlayerMonitor(defaults: testDefaults)
                check(m1.selectedTab(for: .iw5, supportsModeSplit: false) == .all,
                      "selectedTab defaults to .all")
                m1.setSelectedTab(.favorites, for: .iw5)
                m1.setSelectedTab(.zm, for: .bo2)
                check(m1.selectedTab(for: .iw5, supportsModeSplit: false) == .favorites,
                      "selectedTab updates in memory")

                let m2 = LivePlayerMonitor(defaults: testDefaults)
                check(m2.selectedTab(for: .iw5, supportsModeSplit: false) == .favorites,
                      "Favorites tab persists across monitor reload")
                check(m2.selectedTab(for: .bo2, supportsModeSplit: true) == .zm,
                      "Zombies tab persists for split-mode game")
                check(m2.selectedTab(for: .bo2, supportsModeSplit: false) == .all,
                      "Split-mode tab safely falls back to .all when mode split unavailable")
                check(m2.selectedTab(for: .waw, supportsModeSplit: true) == .all,
                      "Unset game keeps default .all tab")
            }
        } else {
            check(false, "failed to create isolated UserDefaults suite")
        }

        // 14. Universal OOB infoResponse mod & custom-map badge parsing across engines
        let cod4xModPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\game\\Mods/pakproness_v14\\mod\\1\\mapname\\mp_crash".utf8)
        check(LivePlayersParser.parseInfoResponseMod(cod4xModPkt, game: .cod4x) == "Mods/pakproness_v14",
              "CoD4X infoResponse mod parsed")
        let cod4xVanillaPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\game\\main\\mod\\0\\mapname\\mp_crossfire".utf8)
        check(LivePlayersParser.parseInfoResponseMod(cod4xVanillaPkt, game: .cod4x) == nil,
              "CoD4X vanilla main ignored")
        let iw4ModPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\fs_game\\mods/rivals\\mapname\\mp_paris".utf8)
        check(LivePlayersParser.parseInfoResponseMod(iw4ModPkt, game: .iw4) == "mods/rivals",
              "IW4X infoResponse mod parsed")
        let boiiiMapPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\usermapId\\3834911098\\modName\\usermaps\\mapname\\zm_buried".utf8)
        check(LivePlayersParser.parseInfoResponseMod(boiiiMapPkt, game: .boiii) == "usermaps/zm_buried",
              "BOIII custom usermap badge parsed")
        let boiiiModPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\modName\\all_around\\mapname\\zm_castle".utf8)
        check(LivePlayersParser.parseInfoResponseMod(boiiiModPkt, game: .boiii) == "mods/all_around",
              "BOIII mod badge parsed")
        let hmwMapPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\mapname\\mp_rust\\usermap_hash\\1D5F8F4E\\sv_wwwBaseUrl\\http://example.com\\fs_game\\".utf8)
        check(LivePlayersParser.parseInfoResponseMod(hmwMapPkt, game: .horizonmw) == "hmw-usermaps/mp_rust",
              "Horizon MW custom usermap badge parsed")
        let t4BackslashModPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("infoResponse\n\\fs_game\\mods\\mp_infected\\mapname\\mp_dome".utf8)
        check(LivePlayersParser.parseInfoResponseMod(t4BackslashModPkt, game: .waw) == "mods/mp_infected",
              "Plutonium T4 backslash mod normalized")
        check(LivePlayersParser.parsePlutoniumCodInfoMod("\\mod\\mods\\mp_infected\\rounds\\0") == "mods/mp_infected",
              "Plutonium codInfo backslash mod normalized")

        // 15. Plutonium moddl_list_r mod badge parsing & strict game-scoped Favorites filtering
        let t6ModdlPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("moddl_list_r \"http://198.251.81.213:5015/canary/\" \"mods/zm_weapons\" 12 \"mods/zm_weapons/mod.ff\" 3833775916".utf8)
        check(LivePlayersParser.parseInfoResponseMod(t6ModdlPkt, game: .bo2) == "mods/zm_weapons",
              "Plutonium T6ZM moddl_list_r extracts mod badge when getinfo disabled")
        let t6VanillaModdlPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("moddl_list_r \"\" \"\" 0 0".utf8)
        check(LivePlayersParser.parseInfoResponseMod(t6VanillaModdlPkt, game: .bo2) == nil,
              "Plutonium vanilla moddl_list_r returns nil")
        let traversalModdlPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("moddl_list_r \"http://x\" \"../evil\" 1".utf8)
        check(LivePlayersParser.parseInfoResponseMod(traversalModdlPkt, game: .bo2) == nil,
              "Plutonium moddl_list_r rejects path traversal")

        let favWithCachedMod = [
            FavoriteServerEntry(gameRawValue: "bo2", address: "170.205.28.91:27016", name: "Old Name", isZombies: false, addedAt: Date(), modName: "mods/zm_weapons")
        ]
        let mergedCachedMod = LivePlayersParser.mergeFavoriteServers(favorites: favWithCachedMod, liveServers: bo2All, for: .bo2)
        check(mergedCachedMod.first?.modName == "mods/zm_weapons",
              "mergeFavoriteServers preserves cached modName when live API omits mod")

        let filterSuite = "siliconium.test.plutoFavFilter.\(UUID().uuidString)"
        if let filterDefaults = UserDefaults(suiteName: filterSuite) {
            defer { filterDefaults.removePersistentDomain(forName: filterSuite) }
            MainActor.assumeIsolated {
                let fm1 = LivePlayerMonitor(defaults: filterDefaults)
                _ = fm1.toggleFavorite(address: "198.251.81.213:4979", name: "[OX] Origins 2", isZombies: true, modName: "mods/zm_weapons", for: .bo2)
                _ = fm1.toggleFavorite(address: "34.73.126.25:27016", name: "Ox Survival", isZombies: false, modName: "mods/survival", for: .iw5)
                check(fm1.plutoniumFavoritesFilter == .all, "Plutonium favorites filter defaults to .all")
                check(fm1.plutoniumFavorites(for: .all).count == 2, "All filter shows both BO2 and IW5 favorites")
                check(fm1.groupedPlutoniumFavorites(for: .all).map(\.game) == [.bo2, .iw5],
                      "All filter groups favorites cleanly by game in canonical order")
                let iw5Only = fm1.plutoniumFavorites(for: .iw5)
                check(iw5Only.count == 1 && iw5Only[0].game == .iw5 && iw5Only[0].server.address == "34.73.126.25:27016",
                      "IW5 filter never leaks BO2/T6 servers")
                let bo2Only = fm1.plutoniumFavorites(for: .bo2)
                check(bo2Only.count == 1 && bo2Only[0].game == .bo2 && bo2Only[0].server.address == "198.251.81.213:4979",
                      "T6 filter only shows BO2 servers")
                check(fm1.plutoniumFavorites(for: .waw).isEmpty && fm1.groupedPlutoniumFavorites(for: .waw).isEmpty,
                      "Empty game filter returns empty list")
                fm1.setPlutoniumFavoritesFilter(.iw5)
                let fm2 = LivePlayerMonitor(defaults: filterDefaults)
                check(fm2.plutoniumFavoritesFilter == .iw5,
                      "Plutonium favorites filter persists across monitor reload")
            }
        } else {
            check(false, "failed to create isolated UserDefaults suite for Plutonium favorites filter")
        }

        print("PASS live-players parser, sanitizer, favorites, tab persistence, mod badges, Plutonium, GameServe.rs, and Ezz BOIII UDP tests")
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
