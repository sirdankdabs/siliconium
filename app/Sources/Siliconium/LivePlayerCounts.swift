import AppKit
import Darwin
import SwiftUI

// MARK: - Live Player & Server Data Models

struct LiveServerInfo: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let address: String
    let map: String
    let mode: String
    let players: Int
    let maxPlayers: Int
    let bots: Int
    let isZombies: Bool
    let countryCode: String?
    let playerNames: [String]
    let modName: String?

    init(
        id: String,
        name: String,
        address: String,
        map: String,
        mode: String,
        players: Int,
        maxPlayers: Int,
        bots: Int,
        isZombies: Bool,
        countryCode: String?,
        playerNames: [String],
        modName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.map = map
        self.mode = mode
        self.players = players
        self.maxPlayers = maxPlayers
        self.bots = bots
        self.isZombies = isZombies
        self.countryCode = countryCode
        self.playerNames = playerNames
        self.modName = modName
    }

    var ipString: String {
        address.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
    }
}

struct FavoriteServerEntry: Codable, Identifiable, Sendable, Equatable {
    let gameRawValue: String
    let address: String
    var name: String
    var isZombies: Bool
    var addedAt: Date
    var modName: String? = nil

    var id: String { "\(gameRawValue)|\(address)" }
    var game: Game? { Game(rawValue: gameRawValue) }
}

struct LiveGameActivity: Sendable, Equatable {
    let totalPlayers: Int
    let mpPlayers: Int?
    let zmPlayers: Int?
    let serverCount: Int
    let activeServerCount: Int
    let topServers: [LiveServerInfo]
    let sourceLabel: String
    let updatedAt: Date
}

// MARK: - Parsing & Formatting Helpers (Pure, Unit-Tested)

enum LivePlayersParser {
    /// Games that display live community player counts and server browsers.
    static let supportedGames: Set<Game> = [.plutonium, .waw, .bo1, .bo2, .iw5, .cod4x, .iw4, .iw6x, .s1x, .boiii, .horizonmw]

    /// Strip CoD / Quake color codes (^0-^9, ^:, ^;) and control characters from server or player names.
    nonisolated static func stripColorCodes(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        let scalars = Array(raw.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s == "^", i + 1 < scalars.count {
                let next = scalars[i + 1].value
                if (next >= 0x30 && next <= 0x39) || next == 0x3A || next == 0x3B {
                    i += 2
                    continue
                }
            }
            if s.value >= 0x20 && s.value != 0x7F {
                result.unicodeScalars.append(s)
            } else if s == "\t" || s == "\n" || s == "\r" {
                result.append(" ")
            }
            i += 1
        }
        return result
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Validate an IPv4:port string before building a `/connect` command for the clipboard.
    nonisolated static func validatedConnectAddress(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
        let octets = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        for octet in octets {
            guard !octet.isEmpty, octet.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(octet), (0...255).contains(value) else { return nil }
        }
        return "\(parts[0]):\(port)"
    }

    nonisolated static func prettyMapName(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.isEmpty { return "Unknown map" }
        if let mapped = knownMaps[key] { return mapped }
        var cleaned = key
        for prefix in ["mp_", "zm_", "zombie_", "nazi_zombie_"] {
            if cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }
        let words = cleaned.split(separator: "_").map { word -> String in
            let s = String(word)
            guard let first = s.first else { return "" }
            return first.uppercased() + s.dropFirst()
        }
        let joined = words.joined(separator: " ")
        return joined.isEmpty ? raw : joined
    }

    nonisolated static func prettyModeName(_ raw: String, isZombies: Bool = false, game: Game? = nil) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key == "horde" {
            if game == .iw6x { return "Safeguard" }
            if game == .s1x { return "Exo Survival" }
            return "Survival"
        }
        if let mapped = knownModes[key] { return mapped }
        if isZombies {
            if game == .iw6x { return "Extinction" }
            if game == .s1x { return "Exo Zombies" }
            return "Zombies"
        }
        if key.isEmpty { return "Multiplayer" }
        return key.uppercased()
    }

    private static let knownMaps: [String: String] = [
        // WaW
        "nazi_zombie_prototype": "Nacht der Untoten",
        "nazi_zombie_asylum": "Verruckt",
        "nazi_zombie_sumpf": "Shi No Numa",
        "nazi_zombie_factory": "Der Riese",
        "mp_castle": "Castle", "mp_dome": "Dome", "mp_courtyard": "Courtyard",
        "mp_hangar": "Hangar", "mp_makin": "Makin", "mp_makin_day": "Makin Day",
        "mp_outskirts": "Outskirts", "mp_roundhouse": "Roundhouse", "mp_seelow": "Seelow",
        "mp_shrine": "Cliffside", "mp_suburban": "Upheaval", "mp_airfield": "Airfield",
        "mp_asylum": "Asylum", "mp_downfall": "Downfall", "mp_bgate": "Station",
        // BO1
        "zombie_theater": "Kino der Toten", "zombie_pentagon": "Five",
        "zombie_cosmodrome": "Ascension", "zombie_coast": "Call of the Dead",
        "zombie_temple": "Shangri-La", "zombie_moon": "Moon",
        "zombie_cod5_prototype": "Nacht der Untoten", "zombie_cod5_asylum": "Verruckt",
        "zombie_cod5_sumpf": "Shi No Numa", "zombie_cod5_factory": "Der Riese",
        "mp_nuked": "Nuketown", "mp_firingrange": "Firing Range", "mp_mountain": "Summit",
        "mp_array": "Array", "mp_cracked": "Cracked", "mp_crisis": "Crisis",
        "mp_duga": "Grid", "mp_hanoi": "Hanoi", "mp_havoc": "Jungle",
        "mp_cosmodrome": "Launch", "mp_radiation": "Radiation", "mp_russianbase": "WMD",
        "mp_villa": "Villa", "mp_stadium": "Stadium",
        // BO2
        "zm_transit": "TranZit", "zm_nuked": "Nuketown Zombies",
        "zm_highrise": "Die Rise", "zm_prison": "Mob of the Dead",
        "zm_buried": "Buried", "zm_tomb": "Origins",
        "mp_nuketown_2020": "Nuketown 2025", "mp_hijacked": "Hijacked",
        "mp_raid": "Raid", "mp_la": "Standoff", "mp_dockside": "Cargo",
        "mp_carrier": "Carrier", "mp_drone": "Drone", "mp_express": "Express",
        "mp_meltdown": "Meltdown", "mp_nightclub": "Plaza", "mp_overflow": "Overflow",
        "mp_slums": "Slums", "mp_socotra": "Yemen", "mp_turbine": "Turbine",
        "mp_village": "Standoff", "mp_paintball": "Rush", "mp_studio": "Studio",
        "mp_takeoff": "Takeoff", "mp_skate": "Grind",
        // MW3
        "mp_terminal_cls": "Terminal", "mp_seatown": "Seatown", "mp_dome_iw5": "Dome",
        "mp_alpha": "Lockdown", "mp_bootleg": "Bootleg", "mp_bravo": "Mission",
        "mp_carbon": "Carbon", "mp_exchange": "Downturn", "mp_hardhat": "Hardhat",
        "mp_interchange": "Interchange", "mp_lambeth": "Fallen", "mp_mogadishu": "Bakaara",
        "mp_paris": "Resistance", "mp_plaza2": "Arkaden", "mp_radar": "Outpost",
        "mp_underground": "Underground", "mp_village_iw5": "Village",
        // BO3
        "zm_zod": "Shadows of Evil", "zm_factory": "The Giant",
        "zm_castle": "Der Eisendrache", "zm_island": "Zetsubou No Shima",
        "zm_stalingrad": "Gorod Krovi", "zm_genesis": "Revelations",
        "zm_prototype": "Nacht der Untoten", "zm_asylum": "Verruckt",
        "zm_sumpf": "Shi No Numa", "zm_theater": "Kino der Toten",
        "zm_cosmodrome": "Ascension", "zm_temple": "Shangri-La", "zm_moon": "Moon",
        "zm_tomb_bo3": "Origins", "mp_nuketown_x": "Nuk3town",
        "mp_apartments": "Evac", "mp_biodome": "Aquarium", "mp_chinatown": "Exodus",
        "mp_ethiopia": "Hunted", "mp_havoc_bo3": "Havoc", "mp_infection": "Infection",
        "mp_metro": "Metro", "mp_redwood": "Redwood", "mp_redwood_ice": "Redwood Snow",
        "mp_sector": "Combine", "mp_spire": "Breach", "mp_stronghold": "Stronghold",
        "mp_veiled": "Fringe", "mp_banzai": "Verge", "mp_skyjacked": "Skyjacked",
        "mp_waterpark": "Splash",
        // Ghosts (IW6X) - 36 maps
        "mp_prisonbreak": "Prison Break", "mp_dart": "Octane", "mp_lonestar": "Tremor",
        "mp_frag": "Freight", "mp_snow": "Whiteout", "mp_fahrenheit": "Stormfront",
        "mp_hashima": "Siege", "mp_warhawk": "Warhawk", "mp_sovereign": "Sovereign",
        "mp_zebra": "Overlord", "mp_skeleton": "Stonehaven", "mp_chasm": "Chasm",
        "mp_flooded": "Flooded", "mp_strikezone": "Strikezone", "mp_descent_new": "Free Fall",
        "mp_swamp": "Fog", "mp_ca_red_river": "Containment", "mp_ca_rumble": "Bayview",
        "mp_boneyard_ns": "Ignition", "mp_battery3": "Ruins", "mp_ca_behemoth": "Behemoth",
        "mp_ca_impact": "Collision", "mp_dome_ns": "Unearthed", "mp_dig": "Pharaoh",
        "mp_favela_iw6": "Favela", "mp_pirate": "Mutiny", "mp_zulu": "Departed",
        "mp_conflict": "Dynasty", "mp_mine": "Goldrush", "mp_shipment_ns": "Showtime",
        "mp_zerosub": "Subzero",
        "mp_alien_town": "Point of Contact", "mp_alien_armory": "Nightfall",
        "mp_alien_beacon": "Mayday", "mp_alien_dlc3": "Awakening", "mp_alien_last": "Exodus",
        // Advanced Warfare (S1X) - 35 maps
        "mp_refraction": "Ascend", "mp_lab2": "Bio Lab", "mp_comeback": "Comeback",
        "mp_laser2": "Defender", "mp_detroit": "Detroit", "mp_greenband": "Greenband",
        "mp_levity": "Horizon", "mp_instinct": "Instinct", "mp_recovery": "Recovery",
        "mp_venus": "Retreat", "mp_prison": "Riot", "mp_prison_z": "Riot (Exo Survival)",
        "mp_solar": "Solar", "mp_terrace": "Terrace", "mp_dam": "Atlas Gorge",
        "mp_lost": "Core", "mp_torqued": "Drift", "mp_clowntown3": "Sideshow",
        "mp_urban": "Urban", "mp_climate_3": "Climate", "mp_spark": "Chop Shop",
        "mp_perplex_1": "Perplex", "mp_blackbox": "Site 244", "mp_sector17": "Compound",
        "mp_kremlin": "Kremlin", "mp_bigben2": "Parliament", "mp_highrise2": "Skyrise",
        "mp_fracture": "Fracture", "mp_lair": "Overload", "mp_liberty": "Quarantine",
        "mp_seoul2": "Swarm",
        "mp_zombie_lab": "Outbreak", "mp_zombie_brg": "Infection",
        "mp_zombie_ark": "Carrier", "mp_zombie_h2o": "Descent",
    ]

    private static let knownModes: [String: String] = [
        "war": "Team Deathmatch", "tdm": "Team Deathmatch",
        "dm": "Free-for-All", "ffa": "Free-for-All",
        "dom": "Domination", "sd": "Search & Destroy",
        "conf": "Kill Confirmed", "koth": "Hardpoint", "hq": "Headquarters",
        "dem": "Demolition", "ctf": "Capture the Flag", "sab": "Sabotage",
        "gun": "Gun Game", "oic": "One in the Chamber", "shrp": "Sharpshooter",
        "sas": "Sticks & Stones", "inf": "Infected", "dz": "Drop Zone",
        "tdef": "Team Defender", "ball": "Uplink", "escort": "Safeguard",
        "zclassic": "Zombies", "zstandard": "Zombies", "zcleansed": "Turned",
        "zgrief": "Grief", "zom": "Zombies", "cmp": "Zombies",
        // Ghosts (IW6X) & Advanced Warfare (S1X)
        "aliens": "Extinction", "blitz": "Blitz", "cranked": "Cranked",
        "grind": "Grind", "grnd": "Drop Zone", "infect": "Infected",
        "siege": "Reinforce", "sotf": "Hunted", "sotf_ffa": "Hunted FFA",
        "sr": "Search & Rescue", "hp": "Hardpoint", "twar": "Momentum",
        "uplink": "Uplink", "zombies": "Exo Zombies", "oneshot": "One Shot",
    ]

    // MARK: - Plutonium Official JSON Parser

    private struct PlutoPlayerDTO: Decodable {
        let username: String?
    }

    private struct PlutoServerDTO: Decodable {
        let game: String?
        let hostname: String?
        let ip: String?
        let port: Int?
        let map: String?
        let gametype: String?
        let maxplayers: Int?
        let bots: Int?
        let codInfo: String?
        let players: [PlutoPlayerDTO]?
    }

    /// Extracts a normalized mod name (e.g. `mods/mp_gunfight`) from Plutonium API `codInfo`.
    nonisolated static func parsePlutoniumCodInfoMod(_ codInfo: String?) -> String? {
        guard let codInfo, !codInfo.isEmpty else { return nil }
        let trimmed = codInfo.hasPrefix("\\") ? String(codInfo.dropFirst()) : codInfo
        let parts = trimmed.split(separator: "\\", omittingEmptySubsequences: false)
        var idx = 0
        while idx + 1 < parts.count {
            let key = parts[idx].lowercased()
            if key == "mod" || key == "fs_game" {
                var rawVal = String(parts[idx + 1])
                if rawVal.lowercased() == "mods", idx + 2 < parts.count {
                    rawVal = "mods/\(parts[idx + 2])"
                }
                let raw = rawVal
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let segs = raw.split(separator: "/", omittingEmptySubsequences: false)
                guard segs.count == 2,
                      segs[0].lowercased() == "mods",
                      !segs[1].isEmpty,
                      segs[1] != ".", segs[1] != ".." else { return nil }
                return "mods/\(segs[1])"
            }
            idx += 2
        }
        return nil
    }

    /// Extracts mod or custom-map metadata from a UDP OOB `infoResponse`, `statusResponse`,
    /// or Plutonium `moddl_list_r` packet across Plutonium, CoD4X, IW4X, BOIII/Ezz, and Horizon MW.
    nonisolated static func parseInfoResponseMod(_ data: Data, game: Game) -> String? {
        func cleanMod(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let s = raw.replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !s.isEmpty, s.lowercased() != "main", s.lowercased() != "0",
                  s != ".", !s.contains(".."), !s.contains(":") else { return nil }
            return s
        }

        let header = Data([0xFF, 0xFF, 0xFF, 0xFF])
        guard data.starts(with: header) else { return nil }

        // Plutonium T4ZM/T5ZM/T6MP/T6ZM disable `getinfo` for anti-amplification,
        // but reply directly to `moddl_list` with: moddl_list_r "<baseURL>" "<fs_game>" <count> ...
        if data.count > 16,
           String(decoding: data[4..<16], as: UTF8.self) == "moddl_list_r" {
            let body = String(decoding: data[16...], as: UTF8.self)
            var tokens: [String] = []
            var i = body.startIndex
            while i < body.endIndex && tokens.count < 2 {
                while i < body.endIndex && (body[i] == " " || body[i] == "\t" || body[i] == "\r" || body[i] == "\n") {
                    i = body.index(after: i)
                }
                guard i < body.endIndex else { break }
                if body[i] == "\"" {
                    i = body.index(after: i)
                    let start = i
                    while i < body.endIndex && body[i] != "\"" {
                        i = body.index(after: i)
                    }
                    tokens.append(String(body[start..<i]))
                    if i < body.endIndex { i = body.index(after: i) }
                } else {
                    let start = i
                    while i < body.endIndex && body[i] != " " && body[i] != "\t" && body[i] != "\r" && body[i] != "\n" && body[i] != "\0" {
                        i = body.index(after: i)
                    }
                    tokens.append(String(body[start..<i]))
                }
            }
            return tokens.count >= 2 ? cleanMod(tokens[1]) : nil
        }

        guard let newline = data.firstIndex(of: 0x0A) else { return nil }
        let prefix = String(decoding: data[4..<newline], as: UTF8.self)
        guard prefix.hasPrefix("infoResponse") || prefix.hasPrefix("statusResponse") else { return nil }
        var payloadData = data[(newline + 1)...]
        if let secondNL = payloadData.firstIndex(of: 0x0A) {
            payloadData = payloadData[..<secondNL]
        }
        let payload = String(decoding: payloadData, as: UTF8.self)
        let trimmed = payload.hasPrefix("\\") ? String(payload.dropFirst()) : payload
        let parts = trimmed.split(separator: "\\", omittingEmptySubsequences: false)
        var kv: [String: String] = [:]
        var idx = 0
        while idx + 1 < parts.count {
            let key = parts[idx].lowercased()
            let val = String(parts[idx + 1])
            if (key == "fs_game" || key == "game" || key == "mod") && val.lowercased() == "mods",
               idx + 2 < parts.count {
                kv[key] = "mods/\(parts[idx + 2])"
                idx += 3
                continue
            }
            kv[key] = val
            idx += 2
        }

        if game == .boiii {
            let modName = cleanMod(kv["modname"])
            let modId = cleanMod(kv["modid"])
            if let m = modName, m.lowercased() != "usermaps" { return "mods/\(m)" }
            if let m = modId, m.lowercased() != "usermaps" { return "mods/\(m)" }
            let ws = cleanMod(kv["usermapid"]) ?? cleanMod(kv["workshop_id"])
            if let ws, !ws.isEmpty {
                let map = cleanMod(kv["mapname"]) ?? ws
                return "usermaps/\(map)"
            }
            if modName?.lowercased() == "usermaps", let map = cleanMod(kv["mapname"]) {
                return "usermaps/\(map)"
            }
            return nil
        }

        if game == .horizonmw {
            if let fs = cleanMod(kv["fs_game"]) { return fs }
            if let h = kv["usermap_hash"]?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty,
               let base = kv["sv_wwwbaseurl"]?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
                let map = cleanMod(kv["mapname"]) ?? "custom"
                return "hmw-usermaps/\(map)"
            }
            return nil
        }

        if let fs = cleanMod(kv["fs_game"]) { return fs }
        if let g = cleanMod(kv["game"]) { return g }
        if let m = cleanMod(kv["mod"]) {
            return m == "1" ? "Mod" : m
        }
        return nil
    }

    nonisolated static func parsePlutoniumServers(_ data: Data, now: Date = Date()) -> [Game: LiveGameActivity]? {
        guard let list = try? JSONDecoder().decode([PlutoServerDTO].self, from: data),
              !list.isEmpty else { return nil }

        struct Bucket {
            var mpPlayers = 0
            var zmPlayers = 0
            var serverCount = 0
            var activeServerCount = 0
            var servers: [LiveServerInfo] = []
        }

        var buckets: [Game: Bucket] = [
            .waw: Bucket(), .bo1: Bucket(), .bo2: Bucket(), .iw5: Bucket()
        ]

        for dto in list {
            guard let rawGame = dto.game?.lowercased() else { continue }
            let target: Game
            let isZM: Bool
            switch rawGame {
            case "t4mp": target = .waw; isZM = false
            case "t4sp": target = .waw; isZM = true
            case "t5mp": target = .bo1; isZM = false
            case "t5sp": target = .bo1; isZM = true
            case "t6mp": target = .bo2; isZM = false
            case "t6zm": target = .bo2; isZM = true
            case "iw5mp": target = .iw5; isZM = false
            default: continue
            }

            let humanList = dto.players ?? []
            let humans = humanList.count
            let bots = max(0, dto.bots ?? 0)
            let maxP = max(humans, dto.maxplayers ?? 0)

            var bucket = buckets[target] ?? Bucket()
            bucket.serverCount += 1
            if isZM { bucket.zmPlayers += humans } else { bucket.mpPlayers += humans }
            if humans > 0 { bucket.activeServerCount += 1 }

            let ip = dto.ip ?? ""
            let port = dto.port ?? 0
            let addr = "\(ip):\(port)"
            let cleanName = stripColorCodes(dto.hostname ?? "")
            let names = humanList.compactMap { p -> String? in
                let n = stripColorCodes(p.username ?? "")
                return n.isEmpty ? nil : n
            }
            let server = LiveServerInfo(
                id: "pluto:\(rawGame):\(addr)",
                name: cleanName.isEmpty ? "Plutonium Server" : cleanName,
                address: addr,
                map: prettyMapName(dto.map ?? ""),
                mode: prettyModeName(dto.gametype ?? "", isZombies: isZM),
                players: humans,
                maxPlayers: maxP,
                bots: bots,
                isZombies: isZM,
                countryCode: nil,
                playerNames: names,
                modName: parsePlutoniumCodInfoMod(dto.codInfo)
            )
            bucket.servers.append(server)
            buckets[target] = bucket
        }

        var result: [Game: LiveGameActivity] = [:]
        for game in Game.plutoniumGames {
            let b = buckets[game] ?? Bucket()
            let sorted = sortServers(b.servers)
            let splitsZM = game != .iw5
            result[game] = LiveGameActivity(
                totalPlayers: b.mpPlayers + b.zmPlayers,
                mpPlayers: splitsZM ? b.mpPlayers : nil,
                zmPlayers: splitsZM ? b.zmPlayers : nil,
                serverCount: b.serverCount,
                activeServerCount: b.activeServerCount,
                topServers: sorted,
                sourceLabel: "Plutonium",
                updatedAt: now
            )
        }
        return result
    }

    /// Sort servers with populated human lobbies strictly first, then bots, max players, and name.
    nonisolated static func sortServers(_ servers: [LiveServerInfo]) -> [LiveServerInfo] {
        servers.sorted {
            if $0.players != $1.players { return $0.players > $1.players }
            if $0.bots != $1.bots { return $0.bots > $1.bots }
            if $0.maxPlayers != $1.maxPlayers { return $0.maxPlayers > $1.maxPlayers }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Canonical lookup key for a favorite server entry (`<game>|<validIPv4:port>`).
    nonisolated static func favoriteKey(game: Game, address: String) -> String? {
        guard let valid = validatedConnectAddress(address) else { return nil }
        return "\(game.rawValue)|\(valid)"
    }

    /// Combines persisted favorites for a game with live server metadata (players, map, mode,
    /// country flag, mod badge), preserving offline or direct-IP favorites so they remain joinable.
    nonisolated static func mergeFavoriteServers(
        favorites: [FavoriteServerEntry],
        liveServers: [LiveServerInfo],
        for game: Game
    ) -> [LiveServerInfo] {
        var liveByAddr: [String: LiveServerInfo] = [:]
        for s in liveServers {
            if let valid = validatedConnectAddress(s.address), liveByAddr[valid] == nil {
                liveByAddr[valid] = s
            }
        }
        var merged: [LiveServerInfo] = []
        var seen = Set<String>()
        for fav in favorites where fav.gameRawValue == game.rawValue {
            guard let valid = validatedConnectAddress(fav.address), seen.insert(valid).inserted else { continue }
            if let live = liveByAddr[valid] {
                if (live.modName == nil || live.modName?.isEmpty == true),
                   let cachedMod = fav.modName, !cachedMod.isEmpty {
                    merged.append(LiveServerInfo(
                        id: live.id, name: live.name, address: live.address, map: live.map,
                        mode: live.mode, players: live.players, maxPlayers: live.maxPlayers,
                        bots: live.bots, isZombies: live.isZombies, countryCode: live.countryCode,
                        playerNames: live.playerNames, modName: cachedMod
                    ))
                } else {
                    merged.append(live)
                }
            } else {
                let fallbackName = fav.name.trimmingCharacters(in: .whitespacesAndNewlines)
                merged.append(LiveServerInfo(
                    id: "fav:\(game.rawValue):\(valid)",
                    name: fallbackName.isEmpty ? valid : fallbackName,
                    address: valid,
                    map: "Direct IP",
                    mode: fav.isZombies ? "Zombies" : "Multiplayer",
                    players: 0,
                    maxPlayers: 0,
                    bots: 0,
                    isZombies: fav.isZombies,
                    countryCode: nil,
                    playerNames: [],
                    modName: fav.modName
                ))
            }
        }
        return sortServers(merged)
    }

    /// Filter servers by search query (matching name, map, mode, country code/name, address, or player names).
    nonisolated static func filterServers(_ servers: [LiveServerInfo], query: String, includeEmpty: Bool) -> [LiveServerInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let searching = !q.isEmpty
        return servers.filter { server in
            if !searching && !includeEmpty && server.players == 0 { return false }
            if !searching { return true }
            if server.name.lowercased().contains(q) { return true }
            if server.map.lowercased().contains(q) { return true }
            if server.mode.lowercased().contains(q) { return true }
            if server.address.lowercased().contains(q) { return true }
            if let mod = server.modName, mod.lowercased().contains(q) { return true }
            if let cc = server.countryCode {
                if cc.lowercased() == q { return true }
                if let regionName = countryDisplayName(cc)?.lowercased(), regionName.contains(q) { return true }
            }
            if server.playerNames.contains(where: { $0.lowercased().contains(q) }) { return true }
            return false
        }
    }

    /// Extract an `[ip: COUNTRY_CODE]` lookup dictionary from a GameServe.rs `/api/v1/servers` payload.
    nonisolated static func parseGameServersCountryMap(_ data: Data) -> (countries: [String: String], hasMore: Bool, count: Int)? {
        guard let decoded = try? JSONDecoder().decode(GSServersResponse.self, from: data),
              decoded.success == true,
              let list = decoded.data?.servers else { return nil }
        var map: [String: String] = [:]
        for dto in list {
            guard let rawCC = dto.location?.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  rawCC.count == 2 else { continue }
            let ip: String
            if let direct = dto.ip, !direct.isEmpty {
                ip = direct
            } else if let addr = dto.address, let host = addr.split(separator: ":", maxSplits: 1).first {
                ip = String(host)
            } else {
                continue
            }
            map[ip] = rawCC
        }
        return (map, decoded.data?.pagination?.hasMore ?? false, list.count)
    }

    /// Fill missing `countryCode` values on servers using a known `[ip: COUNTRY_CODE]` map without altering existing values.
    nonisolated static func applyCountryCodes(_ servers: [LiveServerInfo], countryMap: [String: String]) -> [LiveServerInfo] {
        guard !countryMap.isEmpty else { return servers }
        return servers.map { s in
            if let existing = s.countryCode, !existing.isEmpty { return s }
            guard let cc = countryMap[s.ipString] else { return s }
            return LiveServerInfo(
                id: s.id, name: s.name, address: s.address, map: s.map, mode: s.mode,
                players: s.players, maxPlayers: s.maxPlayers, bots: s.bots,
                isZombies: s.isZombies, countryCode: cc, playerNames: s.playerNames,
                modName: s.modName
            )
        }
    }

    // MARK: - GameServe.rs Stats & Server List Parsers (CoD4X, IW4X, Plutonium Fallback)

    private struct GSStatsResponse: Decodable {
        let success: Bool?
        let data: GSStatsData?
    }
    private struct GSStatsData: Decodable {
        let current: GSStatsCurrent?
    }
    private struct GSStatsCurrent: Decodable {
        let byGame: [String: GSGameCount]?
    }
    private struct GSGameCount: Decodable {
        let players: Int
        let servers: Int
    }

    nonisolated static func parseGameServersStats(_ data: Data, now: Date = Date()) -> [Game: LiveGameActivity]? {
        guard let decoded = try? JSONDecoder().decode(GSStatsResponse.self, from: data),
              decoded.success == true,
              let byGame = decoded.data?.current?.byGame else { return nil }

        var result: [Game: LiveGameActivity] = [:]

        if let iw3 = byGame["IW3"] {
            result[.cod4x] = LiveGameActivity(
                totalPlayers: max(0, iw3.players), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, iw3.servers), activeServerCount: 0,
                topServers: [], sourceLabel: "GameServe.rs", updatedAt: now
            )
        }
        if let iw4 = byGame["IW4"] {
            result[.iw4] = LiveGameActivity(
                totalPlayers: max(0, iw4.players), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, iw4.servers), activeServerCount: 0,
                topServers: [], sourceLabel: "GameServe.rs", updatedAt: now
            )
        }
        if let iw6 = byGame["IW6"] {
            result[.iw6x] = LiveGameActivity(
                totalPlayers: max(0, iw6.players), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, iw6.servers), activeServerCount: 0,
                topServers: [], sourceLabel: "GameServe.rs", updatedAt: now
            )
        }
        if let s1 = byGame["S1"] {
            result[.s1x] = LiveGameActivity(
                totalPlayers: max(0, s1.players), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, s1.servers), activeServerCount: 0,
                topServers: [], sourceLabel: "GameServe.rs", updatedAt: now
            )
        }
        if let hmw = byGame["HMW"] {
            result[.horizonmw] = LiveGameActivity(
                totalPlayers: max(0, hmw.players), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, hmw.servers), activeServerCount: 0,
                topServers: [], sourceLabel: "GameServe.rs", updatedAt: now
            )
        }
        // Fallback counts for Plutonium if plutonium.pw/api/servers is temporarily unreachable
        let plutoMap: [(Game, String, String?)] = [
            (.waw, "T4", "T4ZM"), (.bo1, "T5", "T5ZM"),
            (.bo2, "T6", "T6ZM"), (.iw5, "IW5", nil)
        ]
        for (game, mpTag, zmTag) in plutoMap {
            let mp = byGame[mpTag]
            let zm = zmTag.flatMap { byGame[$0] }
            guard mp != nil || zm != nil else { continue }
            let mpP = max(0, mp?.players ?? 0)
            let zmP = max(0, zm?.players ?? 0)
            let srvs = max(0, (mp?.servers ?? 0) + (zm?.servers ?? 0))
            result[game] = LiveGameActivity(
                totalPlayers: mpP + zmP,
                mpPlayers: zmTag != nil ? mpP : nil,
                zmPlayers: zmTag != nil ? zmP : nil,
                serverCount: srvs, activeServerCount: 0,
                topServers: [], sourceLabel: "GameServe.rs", updatedAt: now
            )
        }
        return result
    }

    private struct GSServersResponse: Decodable {
        let success: Bool?
        let data: GSServersData?
    }
    private struct GSServersData: Decodable {
        let servers: [GSServerDTO]?
        let pagination: GSPagination?
    }
    private struct GSPagination: Decodable {
        let total: Int?
        let hasMore: Bool?
    }
    private struct GSServerDTO: Decodable {
        let id: String?
        let name: String?
        let address: String?
        let ip: String?
        let port: Int?
        let players: GSPlayersDTO?
        let map: GSNamedField?
        let mode: GSNamedField?
        let game: GSGameRefDTO?
        let location: GSLocationDTO?
        let isZombies: Bool?
    }
    private struct GSGameRefDTO: Decodable {
        let id: String?
    }
    private struct GSPlayerEntryDTO: Decodable {
        let username: String?
        let name: String?
    }
    private struct GSPlayersDTO: Decodable {
        let current: Int?
        let max: Int?
        let bots: Int?
        let list: [GSPlayerEntryDTO]?
    }
    private struct GSNamedField: Decodable {
        let raw: String?
        let display: String?
    }
    private struct GSLocationDTO: Decodable {
        let countryCode: String?
    }

    private nonisolated static func convertGSServer(_ dto: GSServerDTO, forceZombies: Bool? = nil, game: Game? = nil) -> LiveServerInfo {
        let current = max(0, dto.players?.current ?? 0)
        let maxP = max(current, dto.players?.max ?? 0)
        let bots = max(0, dto.players?.bots ?? 0)
        let inferredGame: Game? = game ?? {
            switch dto.game?.id?.uppercased() {
            case "IW6": return .iw6x
            case "S1": return .s1x
            case "IW3": return .cod4x
            case "IW4": return .iw4
            case "HMW": return .horizonmw
            default: return nil
            }
        }()
        let rawMapKey = dto.map?.raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let rawModeKey = dto.mode?.raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isSpecialCoop = rawMapKey.hasPrefix("mp_alien_") || rawMapKey.hasPrefix("mp_zombie_")
            || rawModeKey == "aliens" || rawModeKey == "zombies"
        let isZM = forceZombies ?? ((dto.isZombies ?? false) || isSpecialCoop)
        let addr: String
        if let a = dto.address, !a.isEmpty {
            addr = a
        } else if let ip = dto.ip, let port = dto.port {
            addr = "\(ip):\(port)"
        } else {
            addr = ""
        }
        let name = stripColorCodes(dto.name ?? "")
        let mapName: String = {
            if !rawMapKey.isEmpty, let known = knownMaps[rawMapKey] { return known }
            if let display = dto.map?.display?.trimmingCharacters(in: .whitespacesAndNewlines), !display.isEmpty {
                return display
            }
            return prettyMapName(rawMapKey)
        }()
        let modeName: String = {
            if rawModeKey == "horde" {
                return prettyModeName(rawModeKey, isZombies: isZM, game: inferredGame)
            }
            if !rawModeKey.isEmpty, let known = knownModes[rawModeKey] { return known }
            if let display = dto.mode?.display?.trimmingCharacters(in: .whitespacesAndNewlines), !display.isEmpty {
                return display
            }
            return prettyModeName(rawModeKey, isZombies: isZM, game: inferredGame)
        }()
        let names = (dto.players?.list ?? []).compactMap { p -> String? in
            let n = stripColorCodes(p.username ?? p.name ?? "")
            return n.isEmpty ? nil : n
        }
        return LiveServerInfo(
            id: dto.id ?? "gs:\(addr)",
            name: name.isEmpty ? "Community Server" : name,
            address: addr,
            map: mapName,
            mode: modeName,
            players: current,
            maxPlayers: maxP,
            bots: bots,
            isZombies: isZM,
            countryCode: dto.location?.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            playerNames: names
        )
    }

    nonisolated static func parseGameServersList(_ data: Data, game: Game? = nil) -> (servers: [LiveServerInfo], total: Int, hasMore: Bool)? {
        guard let decoded = try? JSONDecoder().decode(GSServersResponse.self, from: data),
              decoded.success == true,
              let list = decoded.data?.servers else { return nil }

        let servers: [LiveServerInfo] = list.map { convertGSServer($0, game: game) }
        let total = max(servers.count, decoded.data?.pagination?.total ?? servers.count)
        let hasMore = decoded.data?.pagination?.hasMore ?? false
        return (servers, total, hasMore)
    }

    // MARK: - CBServers API Fallback Parsers (IW6X & S1X Client)

    private struct CBCountsResponse: Decodable {
        let games: [String: CBGameCount]?
    }
    private struct CBGameCount: Decodable {
        let players: Int?
        let servers: Int?
    }
    private struct CBServersResponse: Decodable {
        let servers: [CBServerDTO]?
    }
    private struct CBServerDTO: Decodable {
        let id: String?
        let name: String?
        let map: String?
        let mode: String?
        let gametype: String?
        let players: Int?
        let maxPlayers: Int?
        let bots: Int?
        let country: String?
    }

    nonisolated static func parseCBServersCounts(_ data: Data, now: Date = Date()) -> [Game: LiveGameActivity]? {
        guard let decoded = try? JSONDecoder().decode(CBCountsResponse.self, from: data),
              let games = decoded.games else { return nil }
        var result: [Game: LiveGameActivity] = [:]
        if let iw6x = games["iw6x"] {
            result[.iw6x] = LiveGameActivity(
                totalPlayers: max(0, iw6x.players ?? 0), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, iw6x.servers ?? 0), activeServerCount: 0,
                topServers: [], sourceLabel: "CBServers", updatedAt: now
            )
        }
        if let s1x = games["s1x"] {
            result[.s1x] = LiveGameActivity(
                totalPlayers: max(0, s1x.players ?? 0), mpPlayers: nil, zmPlayers: nil,
                serverCount: max(0, s1x.servers ?? 0), activeServerCount: 0,
                topServers: [], sourceLabel: "CBServers", updatedAt: now
            )
        }
        return result.isEmpty ? nil : result
    }

    nonisolated static func parseCBServersList(_ data: Data, game: Game) -> [LiveServerInfo]? {
        guard let decoded = try? JSONDecoder().decode(CBServersResponse.self, from: data),
              let list = decoded.servers else { return nil }
        let servers: [LiveServerInfo] = list.map { dto in
            let addr = dto.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = stripColorCodes(dto.name ?? "")
            let rawMap = dto.map?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawMapKey = rawMap.lowercased()
            let underscored = rawMapKey
                .split(whereSeparator: { $0 == " " || $0 == "_" })
                .joined(separator: "_")
            let mpNormalized = underscored.hasPrefix("mp_") ? underscored : "mp_\(underscored)"
            let mapName: String = {
                if let known = knownMaps[rawMapKey] { return known }
                if !underscored.isEmpty, let known = knownMaps[mpNormalized] { return known }
                if rawMapKey.hasPrefix("mp_") || rawMapKey.hasPrefix("zm_") { return prettyMapName(rawMap) }
                return rawMap.isEmpty ? "Unknown map" : rawMap
            }()
            let rawGametype = dto.gametype?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let isZM = (dto.mode?.lowercased() == "zm")
                || mpNormalized.hasPrefix("mp_alien_")
                || mpNormalized.hasPrefix("mp_zombie_")
                || rawGametype == "aliens"
                || rawGametype == "zombies"
            let modeName = prettyModeName(rawGametype, isZombies: isZM, game: game)
            let current = max(0, dto.players ?? 0)
            let maxP = max(current, dto.maxPlayers ?? 0)
            let bots = max(0, dto.bots ?? 0)
            let cc = dto.country?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let validCC = (cc?.count == 2) ? cc : nil
            return LiveServerInfo(
                id: "cb:\(game.rawValue):\(addr)",
                name: name.isEmpty ? "Community Server" : name,
                address: addr,
                map: mapName,
                mode: modeName,
                players: current,
                maxPlayers: maxP,
                bots: bots,
                isZombies: isZM,
                countryCode: validCC,
                playerNames: []
            )
        }
        return sortServers(servers)
    }

    /// Parses one or more GameServe.rs `platform=plutonium` pages into full per-game Plutonium
    /// activities (including server lists, player usernames, and country codes) as a seamless
    /// fallback whenever `plutonium.pw/api/servers` is unavailable or rate-limited.
    nonisolated static func parseGameServersPlutoniumPages(_ pages: [Data], now: Date = Date()) -> (activities: [Game: LiveGameActivity], countries: [String: String])? {
        struct Bucket {
            var mpPlayers = 0
            var zmPlayers = 0
            var serverCount = 0
            var activeServerCount = 0
            var servers: [LiveServerInfo] = []
        }
        var buckets: [Game: Bucket] = [
            .waw: Bucket(), .bo1: Bucket(), .bo2: Bucket(), .iw5: Bucket()
        ]
        var countries: [String: String] = [:]
        var seen = Set<String>()
        var parsedAny = false

        for data in pages {
            guard let decoded = try? JSONDecoder().decode(GSServersResponse.self, from: data),
                  decoded.success == true,
                  let list = decoded.data?.servers else { continue }
            parsedAny = true
            for dto in list {
                guard let gid = dto.game?.id?.uppercased() else { continue }
                let target: Game
                let isZM: Bool
                switch gid {
                case "T4": target = .waw; isZM = dto.isZombies ?? false
                case "T4ZM": target = .waw; isZM = true
                case "T5": target = .bo1; isZM = dto.isZombies ?? false
                case "T5ZM": target = .bo1; isZM = true
                case "T6": target = .bo2; isZM = dto.isZombies ?? false
                case "T6ZM": target = .bo2; isZM = true
                case "IW5": target = .iw5; isZM = false
                default: continue
                }
                let server = convertGSServer(dto, forceZombies: isZM)
                guard seen.insert(server.id).inserted else { continue }
                if let cc = server.countryCode, cc.count == 2, !server.ipString.isEmpty {
                    countries[server.ipString] = cc
                }
                var b = buckets[target] ?? Bucket()
                b.serverCount += 1
                if isZM { b.zmPlayers += server.players } else { b.mpPlayers += server.players }
                if server.players > 0 { b.activeServerCount += 1 }
                b.servers.append(server)
                buckets[target] = b
            }
        }
        guard parsedAny else { return nil }
        var result: [Game: LiveGameActivity] = [:]
        for game in Game.plutoniumGames {
            let b = buckets[game] ?? Bucket()
            let splitsZM = game != .iw5
            result[game] = LiveGameActivity(
                totalPlayers: b.mpPlayers + b.zmPlayers,
                mpPlayers: splitsZM ? b.mpPlayers : nil,
                zmPlayers: splitsZM ? b.zmPlayers : nil,
                serverCount: b.serverCount,
                activeServerCount: b.activeServerCount,
                topServers: sortServers(b.servers),
                sourceLabel: "GameServe.rs",
                updatedAt: now
            )
        }
        return (result, countries)
    }

    // MARK: - Ezz BOIII Binary UDP Protocol Parsers

    struct IPv4Endpoint: Hashable, Sendable {
        let ip: UInt32      // host byte order
        let port: UInt16    // host byte order

        var ipString: String {
            "\((ip >> 24) & 0xFF).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"
        }
        var addressString: String { "\(ipString):\(port)" }
    }

    /// Parses a Quake3 / T7 `getServersResponse` binary packet containing `\IIIIPP` 7-byte records.
    nonisolated static func parseEzzMasterPacket(_ data: Data) -> (endpoints: [IPv4Endpoint], reachedEnd: Bool) {
        let bytes = Array(data)
        guard bytes.count >= 10 else { return ([], false) }
        guard let firstSlash = bytes.firstIndex(of: 0x5C) else { return ([], false) }

        var endpoints: [IPv4Endpoint] = []
        var reachedEnd = false
        var i = firstSlash
        while i + 3 < bytes.count {
            guard bytes[i] == 0x5C else {
                i += 1
                continue
            }
            // Check for \EOT or \EOF trailer
            if bytes[i + 1] == 0x45, bytes[i + 2] == 0x4F,
               (bytes[i + 3] == 0x54 || bytes[i + 3] == 0x46) {
                reachedEnd = true
                break
            }
            guard i + 6 < bytes.count else { break }
            let ip = (UInt32(bytes[i + 1]) << 24)
                | (UInt32(bytes[i + 2]) << 16)
                | (UInt32(bytes[i + 3]) << 8)
                | UInt32(bytes[i + 4])
            let port = (UInt16(bytes[i + 5]) << 8) | UInt16(bytes[i + 6])
            if ip != 0 && port != 0 {
                endpoints.append(IPv4Endpoint(ip: ip, port: port))
            }
            i += 7
        }
        return (endpoints, reachedEnd)
    }

    /// Parses a T7 `\xFF\xFF\xFF\xFFinfoResponse\n\key\value...` packet from an Ezz BOIII server.
    nonisolated static func parseEzzInfoResponse(_ data: Data, endpoint: IPv4Endpoint) -> LiveServerInfo? {
        let header = Data([0xFF, 0xFF, 0xFF, 0xFF])
        guard data.starts(with: header),
              let newline = data.firstIndex(of: 0x0A) else { return nil }
        let prefix = String(decoding: data[4..<newline], as: UTF8.self)
        guard prefix.hasPrefix("infoResponse") else { return nil }

        let payload = String(decoding: data[(newline + 1)...], as: UTF8.self)
        let trimmed = payload.hasPrefix("\\") ? String(payload.dropFirst()) : payload
        let parts = trimmed.split(separator: "\\", omittingEmptySubsequences: false)
        var kv: [String: String] = [:]
        var idx = 0
        while idx + 1 < parts.count {
            kv[parts[idx].lowercased()] = String(parts[idx + 1])
            idx += 2
        }

        let clients = max(0, Int(kv["clients"] ?? "") ?? 0)
        let bots = max(0, Int(kv["bots"] ?? "") ?? 0)
        let humans = max(0, clients - bots)
        let maxPlayers = max(humans, Int(kv["sv_maxclients"] ?? "") ?? 0)
        let rawMap = kv["mapname"] ?? ""
        let rawMode = kv["gametype"] ?? ""
        let isZombies = rawMap.lowercased().hasPrefix("zm_") || rawMode.lowercased().hasPrefix("z")
        let cleanName = stripColorCodes(kv["hostname"] ?? "")

        let modHint = parseInfoResponseMod(data, game: .boiii)

        return LiveServerInfo(
            id: "ezz:\(endpoint.addressString)",
            name: cleanName.isEmpty ? "BOIII Server" : cleanName,
            address: endpoint.addressString,
            map: prettyMapName(rawMap),
            mode: prettyModeName(rawMode, isZombies: isZombies),
            players: humans,
            maxPlayers: maxPlayers,
            bots: bots,
            isZombies: isZombies,
            countryCode: nil,
            playerNames: [],
            modName: modHint
        )
    }
}

// MARK: - Live Network Client

private enum LivePlayersClient {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.httpAdditionalHeaders = ["User-Agent": "Siliconium"]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    nonisolated static func fetchURL(_ urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  data.count <= 8 * 1024 * 1024 else { return nil }
            return data
        } catch {
            return nil
        }
    }

    nonisolated static func fetchPlutonium() async -> [Game: LiveGameActivity]? {
        guard let data = await fetchURL("https://plutonium.pw/api/servers") else { return nil }
        return LivePlayersParser.parsePlutoniumServers(data)
    }

    nonisolated static func fetchGameServersStats() async -> [Game: LiveGameActivity]? {
        guard let data = await fetchURL("https://gameserve.rs/api/v1/stats") else { return nil }
        return LivePlayersParser.parseGameServersStats(data)
    }

    nonisolated static func fetchGameServersList(tag: String, game: Game? = nil) async -> (servers: [LiveServerInfo], activeTotal: Int)? {
        var all: [LiveServerInfo] = []
        var seen = Set<String>()
        var offset = 0
        for _ in 0..<3 {
            guard let data = await fetchURL("https://gameserve.rs/api/v1/servers?game=\(tag)&limit=500&offset=\(offset)"),
                  let page = LivePlayersParser.parseGameServersList(data, game: game) else {
                break
            }
            for s in page.servers where seen.insert(s.id).inserted {
                all.append(s)
            }
            if !page.hasMore || page.servers.isEmpty { break }
            offset += page.servers.count
        }
        guard !all.isEmpty else { return nil }
        let sorted = LivePlayersParser.sortServers(all)
        let activeCount = sorted.reduce(0) { $0 + ($1.players > 0 ? 1 : 0) }
        return (sorted, activeCount)
    }

    private static let cbServersHosts = ["https://servers.cbservers.dev", "https://servers.cbservers.xyz"]

    nonisolated static func fetchCBServersCounts() async -> [Game: LiveGameActivity]? {
        for host in cbServersHosts {
            if let data = await fetchURL("\(host)/v1/player-counts"),
               let parsed = LivePlayersParser.parseCBServersCounts(data) {
                return parsed
            }
        }
        return nil
    }

    nonisolated static func fetchCBServersList(game: Game) async -> (servers: [LiveServerInfo], activeTotal: Int)? {
        let slug: String
        switch game {
        case .iw6x: slug = "iw6x"
        case .s1x: slug = "s1x"
        default: return nil
        }
        for host in cbServersHosts {
            if let data = await fetchURL("\(host)/v1/servers?game=\(slug)"),
               let servers = LivePlayersParser.parseCBServersList(data, game: game) {
                let activeCount = servers.reduce(0) { $0 + ($1.players > 0 ? 1 : 0) }
                return (servers, activeCount)
            }
        }
        return nil
    }

    /// Full GameServe.rs Plutonium server list fallback (all pages of `platform=plutonium`),
    /// returning both complete per-game server lists (with player names and country codes) and
    /// the `[ip: countryCode]` enrichment dictionary.
    nonisolated static func fetchGameServersPlutonium() async -> (activities: [Game: LiveGameActivity], countries: [String: String])? {
        var pages: [Data] = []
        var offset = 0
        for _ in 0..<4 {
            guard let data = await fetchURL("https://gameserve.rs/api/v1/servers?platform=plutonium&limit=500&offset=\(offset)"),
                  let pageMeta = LivePlayersParser.parseGameServersCountryMap(data) else { break }
            pages.append(data)
            if !pageMeta.hasMore || pageMeta.count == 0 { break }
            offset += pageMeta.count
        }
        guard !pages.isEmpty else { return nil }
        return LivePlayersParser.parseGameServersPlutoniumPages(pages)
    }

    /// Fetches GeoIP country codes for Plutonium and BOIII (T7) server IPs from GameServe.rs.
    /// Plutonium's own `/api/servers` API omits country metadata; this enriches 100% of Plutonium IPs
    /// in ~64 KB gzipped and is cached by LivePlayerMonitor for 10 minutes.
    nonisolated static func fetchSupplementalCountryMap() async -> [String: String] {
        async let plutoMap = fetchCountryPages(query: "platform=plutonium", maxPages: 4)
        async let t7Map = fetchCountryPages(query: "game=T7", maxPages: 1)
        let (p, t) = await (plutoMap, t7Map)
        var merged = t
        for (ip, cc) in p { merged[ip] = cc }
        return merged
    }

    private nonisolated static func fetchCountryPages(query: String, maxPages: Int) async -> [String: String] {
        var map: [String: String] = [:]
        var offset = 0
        for _ in 0..<maxPages {
            guard let data = await fetchURL("https://gameserve.rs/api/v1/servers?\(query)&limit=500&offset=\(offset)"),
                  let page = LivePlayersParser.parseGameServersCountryMap(data) else { break }
            for (ip, cc) in page.countries { map[ip] = cc }
            if !page.hasMore || page.count == 0 { break }
            offset += page.count
        }
        return map
    }

    /// Queries Ezz BOIII's official master servers (`master.ezz.lol:20810`, fallback `m.ezz.lol:20810`)
    /// directly via UDP and runs a bounded single-socket `getinfo` fan-out to get genuine human counts.
    nonisolated static func fetchEzzBOIII() async -> (activity: LiveGameActivity, pings: [String: Int])? {
        await Task.detached(priority: .utility) {
            queryEzzBOIIISync()
        }.value
    }

    private struct PingTarget: Sendable {
        let ipStr: String
        let ip: UInt32
        let ports: [UInt16]
    }

    /// Measures real RTT latency (ms) for a batch of server endpoints using macOS unprivileged
    /// ICMP datagram sockets (SOCK_DGRAM + IPPROTO_ICMP), with UDP `getinfo` + `getchallenge`
    /// fallback for hosts that filter ICMP (e.g. OVH Game / Path.net / Hetzner DDoS filters).
    /// Deduplicates by IPv4 address (up to 60 unique IPs per batch).
    nonisolated static func measurePings(
        for servers: [LiveServerInfo],
        fallbackPortsByIP: [String: [UInt16]] = [:]
    ) async -> [String: Int] {
        var targets: [PingTarget] = []
        var seenIPs = Set<UInt32>()
        for s in servers {
            guard let ep = parseIPv4Endpoint(s.address), seenIPs.insert(ep.ip).inserted else { continue }
            var ports: [UInt16] = [ep.port]
            if let extras = fallbackPortsByIP[ep.ipString] {
                for p in extras where !ports.contains(p) {
                    ports.append(p)
                    if ports.count >= 3 { break }
                }
            }
            targets.append(PingTarget(ipStr: ep.ipString, ip: ep.ip, ports: ports))
            if targets.count >= 60 { break }
        }
        guard !targets.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            measurePingsSync(targets)
        }.value
    }

    /// Sends a single batched UDP `getinfo sil` burst to up to 60 server endpoints to detect
    /// active mods and custom maps when HTTP server-list APIs omit `fs_game` / `mod` metadata.
    nonisolated static func probeServerMods(for servers: [LiveServerInfo], game: Game) async -> [String: String] {
        var targets: [LivePlayersParser.IPv4Endpoint] = []
        var seen = Set<LivePlayersParser.IPv4Endpoint>()
        for s in servers {
            guard let ep = parseIPv4Endpoint(s.address), seen.insert(ep).inserted else { continue }
            targets.append(ep)
            if targets.count >= 60 { break }
        }
        guard !targets.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            probeServerModsSync(targets, game: game)
        }.value
    }

    private nonisolated static func probeServerModsSync(
        _ targets: [LivePlayersParser.IPv4Endpoint],
        game: Game
    ) -> [String: String] {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [:] }
        defer { Darwin.close(fd) }
        let fl = fcntl(fd, F_GETFL, 0)
        if fl >= 0 { _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK) }
        var rcvBuf: Int32 = 262_144
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))

        let infoPkt = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getinfo sil".utf8)
        let moddlPkt: Data? = game.usesPlutonium ? (Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("moddl_list".utf8)) : nil
        let moddlPrefix = Data("moddl_list_r".utf8)
        var addrMap: [UInt64: String] = [:]
        for ep in targets {
            var dst = sockaddr_in()
            dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dst.sin_family = sa_family_t(AF_INET)
            dst.sin_port = ep.port.bigEndian
            dst.sin_addr = in_addr(s_addr: ep.ip.bigEndian)
            var sentAny = false
            for pkt in moddlPkt != nil ? [infoPkt, moddlPkt!] : [infoPkt] {
                let sent = pkt.withUnsafeBytes { buf -> ssize_t in
                    withUnsafePointer(to: &dst) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if sent > 0 { sentAny = true }
            }
            if sentAny {
                let key = (UInt64(ep.ip) << 16) | UInt64(ep.port)
                addrMap[key] = ep.addressString
            }
        }
        guard !addrMap.isEmpty else { return [:] }

        var results: [String: String] = [:]
        var gotInfo = Set<UInt64>()
        var gotModdl = Set<UInt64>()
        var doneKeys = Set<UInt64>()
        var recvBuf = [UInt8](repeating: 0, count: 65_535)
        let deadline = CFAbsoluteTimeGetCurrent() + 0.75
        while doneKeys.count < addrMap.count {
            let remMs = Int32((deadline - CFAbsoluteTimeGetCurrent()) * 1000.0)
            if remMs <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, min(remMs, 120)) <= 0 { continue }
            while true {
                var from = sockaddr_in()
                var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &recvBuf, recvBuf.count, 0, sa, &fromLen)
                    }
                }
                if n <= 0 { break }
                let ip = UInt32(bigEndian: from.sin_addr.s_addr)
                let port = UInt16(bigEndian: from.sin_port)
                let key = (UInt64(ip) << 16) | UInt64(port)
                guard let addrStr = addrMap[key], !doneKeys.contains(key) else { continue }
                let pktData = Data(recvBuf[0..<n])
                let isModdlReply = pktData.count >= 16 && pktData[4..<16] == moddlPrefix
                if isModdlReply {
                    gotModdl.insert(key)
                } else {
                    gotInfo.insert(key)
                }
                if let mod = LivePlayersParser.parseInfoResponseMod(pktData, game: game) {
                    results[addrStr] = mod
                    doneKeys.insert(key)
                } else if moddlPkt == nil || (gotInfo.contains(key) && gotModdl.contains(key)) {
                    doneKeys.insert(key)
                }
            }
        }
        return results
    }

    private nonisolated static func parseIPv4Endpoint(_ address: String) -> LivePlayersParser.IPv4Endpoint? {
        guard let valid = LivePlayersParser.validatedConnectAddress(address) else { return nil }
        let parts = valid.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]) else { return nil }
        let octets = parts[0].split(separator: ".").compactMap { UInt32($0) }
        guard octets.count == 4 else { return nil }
        let ip = (octets[0] << 24) | (octets[1] << 16) | (octets[2] << 8) | octets[3]
        return LivePlayersParser.IPv4Endpoint(ip: ip, port: port)
    }

    private nonisolated static func icmpChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count {
            sum += UInt32(bytes[i]) << 8
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }

    private nonisolated static func measurePingsSync(_ targets: [PingTarget]) -> [String: Int] {
        var results: [String: Int] = [:]
        var ipToStr: [UInt32: String] = [:]
        for t in targets { ipToStr[t.ip] = t.ipStr }

        // Pass 1: unprivileged ICMP Echo Request (SOCK_DGRAM, IPPROTO_ICMP works without root on macOS)
        let icmpFd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        if icmpFd >= 0 {
            defer { Darwin.close(icmpFd) }
            let fl = fcntl(icmpFd, F_GETFL, 0)
            if fl >= 0 { _ = fcntl(icmpFd, F_SETFL, fl | O_NONBLOCK) }
            var sentAt: [UInt32: CFAbsoluteTime] = [:]
            for (idx, t) in targets.enumerated() {
                let seq = UInt16((idx + 1) & 0xFFFF)
                var pkt: [UInt8] = [
                    8, 0, 0, 0, // type=8 (Echo Request), code=0, checksum=0
                    0, 0, UInt8(seq >> 8), UInt8(seq & 0xFF),
                    0x53, 0x49, 0x4C, 0x50, 0x49, 0x4E, 0x47, 0x31 // "SILPING1"
                ]
                let cksum = icmpChecksum(pkt)
                pkt[2] = UInt8(cksum >> 8)
                pkt[3] = UInt8(cksum & 0xFF)
                var dst = sockaddr_in()
                dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dst.sin_family = sa_family_t(AF_INET)
                dst.sin_port = 0
                dst.sin_addr = in_addr(s_addr: t.ip.bigEndian)
                let t0 = CFAbsoluteTimeGetCurrent()
                let sent = pkt.withUnsafeBytes { buf -> ssize_t in
                    withUnsafePointer(to: &dst) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            sendto(icmpFd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if sent > 0 { sentAt[t.ip] = t0 }
            }

            let deadline = CFAbsoluteTimeGetCurrent() + 0.65
            var recvBuf = [UInt8](repeating: 0, count: 1024)
            while results.count < sentAt.count {
                let remMs = Int32((deadline - CFAbsoluteTimeGetCurrent()) * 1000)
                if remMs <= 0 { break }
                var pfd = pollfd(fd: icmpFd, events: Int16(POLLIN), revents: 0)
                if Darwin.poll(&pfd, 1, min(remMs, 150)) <= 0 { continue }
                while true {
                    var from = sockaddr_in()
                    var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &from) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            recvfrom(icmpFd, &recvBuf, recvBuf.count, 0, sa, &fromLen)
                        }
                    }
                    if n <= 0 { break }
                    let now = CFAbsoluteTimeGetCurrent()
                    let ip = UInt32(bigEndian: from.sin_addr.s_addr)
                    guard let t0 = sentAt[ip], let ipStr = ipToStr[ip], results[ipStr] == nil else { continue }
                    // macOS SOCK_DGRAM IPPROTO_ICMP includes the IPv4 header
                    if n >= 28 {
                        let ihl = Int(recvBuf[0] & 0x0F) * 4
                        if ihl >= 20 && n >= ihl + 8 && recvBuf[ihl] != 0 { continue }
                    }
                    let ms = max(1, min(999, Int(((now - t0) * 1000.0).rounded())))
                    results[ipStr] = ms
                }
            }
        }

        // Pass 2: UDP `getinfo` + `getchallenge 0` fallback for hosts that filter ICMP Echo.
        // Plutonium T4ZM/T5ZM/T6MP/T6ZM disable `getinfo` for anti-amplification but reply immediately to `getchallenge 0`.
        let remaining = targets.filter { results[$0.ipStr] == nil }
        if !remaining.isEmpty {
            let udpFd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            if udpFd >= 0 {
                defer { Darwin.close(udpFd) }
                let fl = fcntl(udpFd, F_GETFL, 0)
                if fl >= 0 { _ = fcntl(udpFd, F_SETFL, fl | O_NONBLOCK) }
                let probes = [
                    Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getinfo sil".utf8),
                    Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getchallenge 0".utf8)
                ]
                var sentAt: [UInt64: CFAbsoluteTime] = [:]
                var expectedIPs = Set<UInt32>()
                for t in remaining {
                    for port in t.ports {
                        var dst = sockaddr_in()
                        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                        dst.sin_family = sa_family_t(AF_INET)
                        dst.sin_port = port.bigEndian
                        dst.sin_addr = in_addr(s_addr: t.ip.bigEndian)
                        let key = (UInt64(t.ip) << 16) | UInt64(port)
                        let t0 = CFAbsoluteTimeGetCurrent()
                        var sentAny = false
                        for pkt in probes {
                            let sent = pkt.withUnsafeBytes { buf -> ssize_t in
                                withUnsafePointer(to: &dst) { ptr in
                                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                        sendto(udpFd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                                    }
                                }
                            }
                            if sent > 0 { sentAny = true }
                        }
                        if sentAny {
                            sentAt[key] = t0
                            expectedIPs.insert(t.ip)
                        }
                    }
                }
                let deadline = CFAbsoluteTimeGetCurrent() + 0.75
                var recvBuf = [UInt8](repeating: 0, count: 4096)
                var udpGot = 0
                while udpGot < expectedIPs.count {
                    let remMs = Int32((deadline - CFAbsoluteTimeGetCurrent()) * 1000)
                    if remMs <= 0 { break }
                    var pfd = pollfd(fd: udpFd, events: Int16(POLLIN), revents: 0)
                    if Darwin.poll(&pfd, 1, min(remMs, 150)) <= 0 { continue }
                    while true {
                        var from = sockaddr_in()
                        var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                        let n = withUnsafeMutablePointer(to: &from) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                recvfrom(udpFd, &recvBuf, recvBuf.count, 0, sa, &fromLen)
                            }
                        }
                        if n <= 0 { break }
                        let now = CFAbsoluteTimeGetCurrent()
                        let ip = UInt32(bigEndian: from.sin_addr.s_addr)
                        let port = UInt16(bigEndian: from.sin_port)
                        guard let ipStr = ipToStr[ip], results[ipStr] == nil else { continue }
                        let key = (UInt64(ip) << 16) | UInt64(port)
                        guard let t0 = sentAt[key] else { continue }
                        let ms = max(1, min(999, Int(((now - t0) * 1000.0).rounded())))
                        results[ipStr] = ms
                        udpGot += 1
                    }
                }
            }
        }
        return results
    }

    private nonisolated static func resolveIPv4(_ host: String, port: UInt16) -> sockaddr_in? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        guard first.pointee.ai_addrlen >= MemoryLayout<sockaddr_in>.size,
              let addrPtr = first.pointee.ai_addr else { return nil }
        return addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }

    private nonisolated static func queryEzzBOIIISync() -> (activity: LiveGameActivity, pings: [String: Int])? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var rcvBuf: Int32 = 262_144
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))

        var endpoints: [LivePlayersParser.IPv4Endpoint] = []
        var seenEndpoints = Set<LivePlayersParser.IPv4Endpoint>()
        let masterPacket = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getservers T7 8 full empty".utf8)

        for host in ["master.ezz.lol", "m.ezz.lol"] {
            guard var masterAddr = resolveIPv4(host, port: 20810) else { continue }
            _ = masterPacket.withUnsafeBytes { buf -> ssize_t in
                withUnsafePointer(to: &masterAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }

            let deadline = CFAbsoluteTimeGetCurrent() + 1.2
            var recvBuf = [UInt8](repeating: 0, count: 65535)
            var reachedEnd = false
            while !reachedEnd {
                let remMs = Int32((deadline - CFAbsoluteTimeGetCurrent()) * 1000)
                if remMs <= 0 { break }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, min(remMs, 250))
                if ready <= 0 { continue }
                while true {
                    let n = recvfrom(fd, &recvBuf, recvBuf.count, 0, nil, nil)
                    if n <= 0 { break }
                    let parsed = LivePlayersParser.parseEzzMasterPacket(Data(recvBuf[0..<n]))
                    for ep in parsed.endpoints where seenEndpoints.insert(ep).inserted {
                        if endpoints.count < 300 {
                            endpoints.append(ep)
                        }
                    }
                    if parsed.reachedEnd { reachedEnd = true }
                }
            }
            if !endpoints.isEmpty { break }
        }

        guard !endpoints.isEmpty else { return nil }

        // Single-socket getinfo fan-out to all discovered Ezz BOIII servers (recording exact send times for RTT ping)
        let infoPacket = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getinfo sil".utf8)
        var sentTimes: [LivePlayersParser.IPv4Endpoint: CFAbsoluteTime] = [:]
        for ep in endpoints {
            var dst = sockaddr_in()
            dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dst.sin_family = sa_family_t(AF_INET)
            dst.sin_port = ep.port.bigEndian
            dst.sin_addr = in_addr(s_addr: ep.ip.bigEndian)
            sentTimes[ep] = CFAbsoluteTimeGetCurrent()
            _ = infoPacket.withUnsafeBytes { buf -> ssize_t in
                withUnsafePointer(to: &dst) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var responded: [LivePlayersParser.IPv4Endpoint: LiveServerInfo] = [:]
        var ezzPings: [String: Int] = [:]
        let infoDeadline = CFAbsoluteTimeGetCurrent() + 1.25
        var recvBuf = [UInt8](repeating: 0, count: 8192)
        while responded.count < endpoints.count {
            let remMs = Int32((infoDeadline - CFAbsoluteTimeGetCurrent()) * 1000)
            if remMs <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, min(remMs, 200))
            if ready <= 0 { continue }
            while true {
                var from = sockaddr_in()
                var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &recvBuf, recvBuf.count, 0, sa, &fromLen)
                    }
                }
                if n <= 0 { break }
                let now = CFAbsoluteTimeGetCurrent()
                let ep = LivePlayersParser.IPv4Endpoint(
                    ip: UInt32(bigEndian: from.sin_addr.s_addr),
                    port: UInt16(bigEndian: from.sin_port)
                )
                guard seenEndpoints.contains(ep), responded[ep] == nil else { continue }
                if let server = LivePlayersParser.parseEzzInfoResponse(Data(recvBuf[0..<n]), endpoint: ep) {
                    responded[ep] = server
                    if let t0 = sentTimes[ep] {
                        let ms = max(1, min(999, Int(((now - t0) * 1000.0).rounded())))
                        ezzPings[ep.ipString] = min(ezzPings[ep.ipString] ?? ms, ms)
                    }
                }
            }
        }

        guard !responded.isEmpty else { return nil }
        var mpPlayers = 0
        var zmPlayers = 0
        var activeCount = 0
        for server in responded.values {
            if server.isZombies { zmPlayers += server.players } else { mpPlayers += server.players }
            if server.players > 0 { activeCount += 1 }
        }
        let allSorted = LivePlayersParser.sortServers(Array(responded.values))

        let act = LiveGameActivity(
            totalPlayers: mpPlayers + zmPlayers,
            mpPlayers: mpPlayers,
            zmPlayers: zmPlayers,
            serverCount: responded.count,
            activeServerCount: activeCount,
            topServers: allSorted,
            sourceLabel: "Ezz Master",
            updatedAt: Date()
        )
        return (act, ezzPings)
    }
}

// MARK: - Live Player Monitor

enum LiveServerFilterTab: String, CaseIterable, Sendable {
    case all
    case favorites
    case mp
    case zm
}

enum PlutoniumFavoritesFilter: String, CaseIterable, Sendable {
    case all
    case waw
    case bo1
    case bo2
    case iw5

    var game: Game? {
        switch self {
        case .all: return nil
        case .waw: return .waw
        case .bo1: return .bo1
        case .bo2: return .bo2
        case .iw5: return .iw5
        }
    }

    var badge: String {
        game?.badge ?? "All"
    }

    var displayTitle: String {
        game?.title ?? "All Plutonium games"
    }
}

@MainActor
final class LivePlayerMonitor: ObservableObject {
    @Published private(set) var activities: [Game: LiveGameActivity] = [:]
    @Published private(set) var pings: [String: Int] = [:]
    @Published private(set) var probedMods: [String: String] = [:]
    @Published private(set) var favorites: [FavoriteServerEntry] = []
    @Published private var selectedTabs: [String: String] = [:]
    @Published private(set) var plutoniumFavoritesFilter: PlutoniumFavoritesFilter = .all
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastAttemptFailed = false

    /// Closure checked before each automatic poll so background polling uses 0 CPU/network during gameplay.
    var isPausedForGame: () -> Bool = { false }

    private static let favoritesDefaultsKey = "siliconium.favoriteServers.v1"
    private static let selectedTabsDefaultsKey = "siliconium.liveServerTabs.v1"
    private static let plutoniumFavoritesFilterKey = "siliconium.plutoniumFavoritesFilter.v1"
    private let defaults: UserDefaults
    private var favoriteKeySet = Set<String>()
    private var pollTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var scrollPingTask: Task<Void, Never>?
    private var pendingScrollServers: [LiveServerInfo] = []
    private var scrollModTask: Task<Void, Never>?
    private var pendingScrollModServers: [(server: LiveServerInfo, game: Game)] = []
    private var ipCountries: [String: String] = [:]
    private var countryMapFetchedAt: Date?
    private var pingTimestamps: [String: Date] = [:]
    private var inFlightPingIPs = Set<String>()
    private var probedModTimestamps: [String: Date] = [:]
    private var inFlightModKeys = Set<String>()
    private var isAppActive = true
    private var started = false
    private let pollIntervalSeconds: UInt64 = 30

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadFavorites()
        loadSelectedTabs()
        loadPlutoniumFavoritesFilter()
    }

    private func loadFavorites() {
        guard let data = defaults.data(forKey: Self.favoritesDefaultsKey),
              let decoded = try? JSONDecoder().decode([FavoriteServerEntry].self, from: data) else {
            favorites = []
            favoriteKeySet = []
            return
        }
        var clean: [FavoriteServerEntry] = []
        var seen = Set<String>()
        for entry in decoded {
            guard let game = entry.game,
                  let valid = LivePlayersParser.validatedConnectAddress(entry.address),
                  let key = LivePlayersParser.favoriteKey(game: game, address: valid),
                  seen.insert(key).inserted else { continue }
            clean.append(FavoriteServerEntry(
                gameRawValue: game.rawValue,
                address: valid,
                name: entry.name.trimmingCharacters(in: .whitespacesAndNewlines),
                isZombies: entry.isZombies,
                addedAt: entry.addedAt,
                modName: entry.modName
            ))
        }
        favorites = clean
        favoriteKeySet = seen
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            defaults.set(data, forKey: Self.favoritesDefaultsKey)
        }
    }

    private func loadSelectedTabs() {
        guard let saved = defaults.dictionary(forKey: Self.selectedTabsDefaultsKey) as? [String: String] else {
            selectedTabs = [:]
            return
        }
        var clean: [String: String] = [:]
        for (gameKey, tabRaw) in saved {
            if Game(rawValue: gameKey) != nil, LiveServerFilterTab(rawValue: tabRaw) != nil {
                clean[gameKey] = tabRaw
            }
        }
        selectedTabs = clean
    }

    func selectedTab(for game: Game, supportsModeSplit: Bool = true) -> LiveServerFilterTab {
        guard let raw = selectedTabs[game.rawValue],
              let tab = LiveServerFilterTab(rawValue: raw) else {
            return .all
        }
        if !supportsModeSplit && (tab == .mp || tab == .zm) {
            return .all
        }
        return tab
    }

    private func loadPlutoniumFavoritesFilter() {
        if let raw = defaults.string(forKey: Self.plutoniumFavoritesFilterKey),
           let filter = PlutoniumFavoritesFilter(rawValue: raw) {
            plutoniumFavoritesFilter = filter
        } else {
            plutoniumFavoritesFilter = .all
        }
    }

    func setPlutoniumFavoritesFilter(_ filter: PlutoniumFavoritesFilter) {
        guard plutoniumFavoritesFilter != filter else { return }
        plutoniumFavoritesFilter = filter
        defaults.set(filter.rawValue, forKey: Self.plutoniumFavoritesFilterKey)
    }

    func setSelectedTab(_ tab: LiveServerFilterTab, for game: Game) {
        guard selectedTabs[game.rawValue] != tab.rawValue else { return }
        selectedTabs[game.rawValue] = tab.rawValue
        defaults.set(selectedTabs, forKey: Self.selectedTabsDefaultsKey)
    }

    func isFavorite(_ address: String, for game: Game) -> Bool {
        guard let key = LivePlayersParser.favoriteKey(game: game, address: address) else { return false }
        return favoriteKeySet.contains(key)
    }

    func toggleFavorite(server: LiveServerInfo, for game: Game) {
        let mod = modName(for: server, game: game)
        toggleFavorite(address: server.address, name: server.name, isZombies: server.isZombies, modName: mod, for: game)
    }

    @discardableResult
    func toggleFavorite(address: String, name: String? = nil, isZombies: Bool = false, modName: String? = nil, for game: Game) -> Bool {
        guard let valid = LivePlayersParser.validatedConnectAddress(address),
              let key = LivePlayersParser.favoriteKey(game: game, address: valid) else {
            return false
        }
        if favoriteKeySet.contains(key) {
            favorites.removeAll { $0.id == key }
            favoriteKeySet.remove(key)
            saveFavorites()
            return false
        } else {
            let cleanName = LivePlayersParser.stripColorCodes(name ?? "")
            let entry = FavoriteServerEntry(
                gameRawValue: game.rawValue,
                address: valid,
                name: cleanName.isEmpty ? valid : cleanName,
                isZombies: isZombies,
                addedAt: Date(),
                modName: modName
            )
            favorites.append(entry)
            favoriteKeySet.insert(key)
            saveFavorites()
            return true
        }
    }

    func favoriteCount(for game: Game) -> Int {
        if game == .plutonium {
            return favorites.reduce(0) { $0 + ($1.game?.usesPlutonium == true ? 1 : 0) }
        }
        return favorites.reduce(0) { $0 + ($1.gameRawValue == game.rawValue ? 1 : 0) }
    }

    func favoriteServers(for game: Game) -> [LiveServerInfo] {
        LivePlayersParser.mergeFavoriteServers(
            favorites: favorites,
            liveServers: activities[game]?.topServers ?? [],
            for: game
        )
    }

    func allPlutoniumFavorites() -> [(game: Game, server: LiveServerInfo)] {
        plutoniumFavorites(for: .all)
    }

    func plutoniumFavorites(for filter: PlutoniumFavoritesFilter) -> [(game: Game, server: LiveServerInfo)] {
        let games: [Game] = filter.game.map { [$0] } ?? Game.plutoniumGames
        var rows: [(game: Game, server: LiveServerInfo)] = []
        for g in games {
            for s in favoriteServers(for: g) {
                rows.append((g, s))
            }
        }
        return rows.sorted { lhs, rhs in
            if lhs.server.players != rhs.server.players { return lhs.server.players > rhs.server.players }
            if lhs.server.bots != rhs.server.bots { return lhs.server.bots > rhs.server.bots }
            return lhs.server.name.localizedCaseInsensitiveCompare(rhs.server.name) == .orderedAscending
        }
    }

    func groupedPlutoniumFavorites(for filter: PlutoniumFavoritesFilter) -> [(game: Game, servers: [LiveServerInfo])] {
        let games: [Game] = filter.game.map { [$0] } ?? Game.plutoniumGames
        return games.compactMap { g in
            let list = favoriteServers(for: g)
            return list.isEmpty ? nil : (g, list)
        }
    }

    func start() {
        guard !started else { return }
        if ProcessInfo.processInfo.environment["SIL_DISABLE_LIVE_PLAYERS"] == "1" { return }
        started = true
        refresh(force: true)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.pollIntervalSeconds ?? 30))
                guard !Task.isCancelled, let self else { break }
                if self.isAppActive && !self.isPausedForGame() {
                    self.refresh(force: false)
                }
            }
        }
    }

    func handleAppActiveChanged(_ active: Bool) {
        isAppActive = active
        guard started, active, !isPausedForGame() else { return }
        if let last = lastUpdated, Date().timeIntervalSince(last) < 20 { return }
        refresh(force: false)
    }

    func refresh(force: Bool = true) {
        guard refreshTask == nil else { return }
        if !force, let last = lastUpdated, Date().timeIntervalSince(last) < 5 { return }
        if force {
            // Allow manual refresh to immediately re-try any IPs whose prior ping timed out.
            for ip in Array(pingTimestamps.keys) where pings[ip] == nil {
                pingTimestamps.removeValue(forKey: ip)
            }
        }
        let needsCountryMap = ipCountries.isEmpty
            || countryMapFetchedAt.map({ Date().timeIntervalSince($0) >= 600 }) ?? true
        isRefreshing = true
        refreshTask = Task { [weak self] in
            defer {
                self?.isRefreshing = false
                self?.refreshTask = nil
            }
            async let plutoReq = LivePlayersClient.fetchPlutonium()
            async let statsReq = LivePlayersClient.fetchGameServersStats()
            async let iw3ListReq = LivePlayersClient.fetchGameServersList(tag: "IW3", game: .cod4x)
            async let iw4ListReq = LivePlayersClient.fetchGameServersList(tag: "IW4", game: .iw4)
            async let iw6ListReq = LivePlayersClient.fetchGameServersList(tag: "IW6", game: .iw6x)
            async let s1ListReq = LivePlayersClient.fetchGameServersList(tag: "S1", game: .s1x)
            async let hmwListReq = LivePlayersClient.fetchGameServersList(tag: "HMW", game: .horizonmw)
            async let ezzReq = LivePlayersClient.fetchEzzBOIII()
            async let countryReq: [String: String]? = needsCountryMap
                ? LivePlayersClient.fetchSupplementalCountryMap()
                : nil

            let (pluto, stats, iw3List, iw4List, iw6List, s1List, hmwList, ezz, fetchedCountries) = await (
                plutoReq, statsReq, iw3ListReq, iw4ListReq, iw6ListReq, s1ListReq, hmwListReq, ezzReq, countryReq
            )
            guard !Task.isCancelled, let self else { return }

            if let fetchedCountries, !fetchedCountries.isEmpty {
                for (ip, cc) in fetchedCountries { self.ipCountries[ip] = cc }
                self.countryMapFetchedAt = Date()
            }
            for list in [iw3List?.servers, iw4List?.servers, iw6List?.servers, s1List?.servers, hmwList?.servers] {
                for s in list ?? [] {
                    if let cc = s.countryCode, !cc.isEmpty, !s.ipString.isEmpty {
                        self.ipCountries[s.ipString] = cc
                    }
                }
            }

            var merged = self.activities
            var updatedAny = false

            // 1. Plutonium (official API primary, full GameServe.rs `platform=plutonium` list fallback, then stats fallback)
            if let pluto {
                for (g, act) in pluto { merged[g] = act }
                updatedAny = true
            } else if let gsPluto = await LivePlayersClient.fetchGameServersPlutonium() {
                for (g, act) in gsPluto.activities { merged[g] = act }
                for (ip, cc) in gsPluto.countries { self.ipCountries[ip] = cc }
                if !gsPluto.countries.isEmpty { self.countryMapFetchedAt = Date() }
                updatedAny = true
            } else if let stats {
                for g in Game.plutoniumGames {
                    if let fallback = stats[g] {
                        let existingServers = merged[g]?.topServers ?? []
                        merged[g] = LiveGameActivity(
                            totalPlayers: fallback.totalPlayers,
                            mpPlayers: fallback.mpPlayers,
                            zmPlayers: fallback.zmPlayers,
                            serverCount: fallback.serverCount,
                            activeServerCount: existingServers.count,
                            topServers: existingServers,
                            sourceLabel: fallback.sourceLabel,
                            updatedAt: fallback.updatedAt
                        )
                        updatedAny = true
                    }
                }
            }

            // 2. CoD4X (GameServe.rs stats + top servers)
            if let cod4Stats = stats?[.cod4x] {
                let list = iw3List?.servers ?? merged[.cod4x]?.topServers ?? []
                let activeCount = iw3List?.activeTotal ?? merged[.cod4x]?.activeServerCount ?? list.count
                merged[.cod4x] = LiveGameActivity(
                    totalPlayers: cod4Stats.totalPlayers,
                    mpPlayers: nil,
                    zmPlayers: nil,
                    serverCount: cod4Stats.serverCount,
                    activeServerCount: activeCount,
                    topServers: list,
                    sourceLabel: cod4Stats.sourceLabel,
                    updatedAt: cod4Stats.updatedAt
                )
                updatedAny = true
            } else if let iw3List {
                let sum = iw3List.servers.reduce(0) { $0 + $1.players }
                merged[.cod4x] = LiveGameActivity(
                    totalPlayers: sum, mpPlayers: nil, zmPlayers: nil,
                    serverCount: iw3List.activeTotal, activeServerCount: iw3List.activeTotal,
                    topServers: iw3List.servers, sourceLabel: "GameServe.rs", updatedAt: Date()
                )
                updatedAny = true
            }

            // 3. IW4X (GameServe.rs stats + top servers)
            if let iw4Stats = stats?[.iw4] {
                let list = iw4List?.servers ?? merged[.iw4]?.topServers ?? []
                let activeCount = iw4List?.activeTotal ?? merged[.iw4]?.activeServerCount ?? list.count
                merged[.iw4] = LiveGameActivity(
                    totalPlayers: iw4Stats.totalPlayers,
                    mpPlayers: nil,
                    zmPlayers: nil,
                    serverCount: iw4Stats.serverCount,
                    activeServerCount: activeCount,
                    topServers: list,
                    sourceLabel: iw4Stats.sourceLabel,
                    updatedAt: iw4Stats.updatedAt
                )
                updatedAny = true
            } else if let iw4List {
                let sum = iw4List.servers.reduce(0) { $0 + $1.players }
                merged[.iw4] = LiveGameActivity(
                    totalPlayers: sum, mpPlayers: nil, zmPlayers: nil,
                    serverCount: iw4List.activeTotal, activeServerCount: iw4List.activeTotal,
                    topServers: iw4List.servers, sourceLabel: "GameServe.rs", updatedAt: Date()
                )
                updatedAny = true
            }

            // 4. Ghosts (IW6X) and Advanced Warfare (S1X Client): GameServe.rs primary, CBServers API fallback
            let needsCBCounts = stats?[.iw6x] == nil || stats?[.s1x] == nil
            async let cbCountsReq: [Game: LiveGameActivity]? = needsCBCounts
                ? LivePlayersClient.fetchCBServersCounts()
                : nil
            async let cbIW6ListReq: (servers: [LiveServerInfo], activeTotal: Int)? = (iw6List == nil)
                ? LivePlayersClient.fetchCBServersList(game: .iw6x)
                : nil
            async let cbS1ListReq: (servers: [LiveServerInfo], activeTotal: Int)? = (s1List == nil)
                ? LivePlayersClient.fetchCBServersList(game: .s1x)
                : nil
            let (cbCounts, cbIW6List, cbS1List) = await (cbCountsReq, cbIW6ListReq, cbS1ListReq)
            guard !Task.isCancelled else { return }

            for list in [cbIW6List?.servers, cbS1List?.servers] {
                for s in list ?? [] {
                    if let cc = s.countryCode, !cc.isEmpty, !s.ipString.isEmpty {
                        self.ipCountries[s.ipString] = cc
                    }
                }
            }

            let cbClientTargets: [(Game, (servers: [LiveServerInfo], activeTotal: Int)?, (servers: [LiveServerInfo], activeTotal: Int)?)] = [
                (.iw6x, iw6List, cbIW6List),
                (.s1x, s1List, cbS1List),
            ]
            for (cbGame, gsList, cbList) in cbClientTargets {
                let effectiveList = gsList ?? cbList
                let listSource = gsList != nil ? "GameServe.rs" : "CBServers"
                if let gsStats = stats?[cbGame] {
                    let list = effectiveList?.servers ?? merged[cbGame]?.topServers ?? []
                    let activeCount = effectiveList?.activeTotal ?? merged[cbGame]?.activeServerCount ?? list.count
                    merged[cbGame] = LiveGameActivity(
                        totalPlayers: gsStats.totalPlayers,
                        mpPlayers: nil,
                        zmPlayers: nil,
                        serverCount: gsStats.serverCount,
                        activeServerCount: activeCount,
                        topServers: list,
                        sourceLabel: gsStats.sourceLabel,
                        updatedAt: gsStats.updatedAt
                    )
                    updatedAny = true
                } else if let fallbackStats = cbCounts?[cbGame] {
                    let list = effectiveList?.servers ?? merged[cbGame]?.topServers ?? []
                    let activeCount = effectiveList?.activeTotal ?? merged[cbGame]?.activeServerCount ?? list.count
                    merged[cbGame] = LiveGameActivity(
                        totalPlayers: fallbackStats.totalPlayers,
                        mpPlayers: nil,
                        zmPlayers: nil,
                        serverCount: max(fallbackStats.serverCount, list.count),
                        activeServerCount: activeCount,
                        topServers: list,
                        sourceLabel: fallbackStats.sourceLabel,
                        updatedAt: fallbackStats.updatedAt
                    )
                    updatedAny = true
                } else if let effectiveList {
                    let sum = effectiveList.servers.reduce(0) { $0 + $1.players }
                    merged[cbGame] = LiveGameActivity(
                        totalPlayers: sum, mpPlayers: nil, zmPlayers: nil,
                        serverCount: effectiveList.servers.count, activeServerCount: effectiveList.activeTotal,
                        topServers: effectiveList.servers, sourceLabel: listSource, updatedAt: Date()
                    )
                    updatedAny = true
                }
            }

            // 5. Horizon MW (GameServe.rs HMW stats + top servers)
            if let hmwStats = stats?[.horizonmw] {
                let list = hmwList?.servers ?? merged[.horizonmw]?.topServers ?? []
                let activeCount = hmwList?.activeTotal ?? merged[.horizonmw]?.activeServerCount ?? list.count
                merged[.horizonmw] = LiveGameActivity(
                    totalPlayers: hmwStats.totalPlayers,
                    mpPlayers: nil,
                    zmPlayers: nil,
                    serverCount: hmwStats.serverCount,
                    activeServerCount: activeCount,
                    topServers: list,
                    sourceLabel: hmwStats.sourceLabel,
                    updatedAt: hmwStats.updatedAt
                )
                updatedAny = true
            } else if let hmwList {
                let sum = hmwList.servers.reduce(0) { $0 + $1.players }
                merged[.horizonmw] = LiveGameActivity(
                    totalPlayers: sum, mpPlayers: nil, zmPlayers: nil,
                    serverCount: hmwList.activeTotal, activeServerCount: hmwList.activeTotal,
                    topServers: hmwList.servers, sourceLabel: "GameServe.rs", updatedAt: Date()
                )
                updatedAny = true
            }

            // 5. BOIII / Ezz (direct official Ezz master UDP, includes live RTT ping)
            if let ezz {
                merged[.boiii] = ezz.activity
                let now = Date()
                for (ip, ms) in ezz.pings {
                    self.pings[ip] = ms
                    self.pingTimestamps[ip] = now
                }
                updatedAny = true
            }

            if updatedAny {
                let latestCountryMap = self.ipCountries
                if !latestCountryMap.isEmpty {
                    for (g, act) in merged {
                        let enriched = LivePlayersParser.applyCountryCodes(act.topServers, countryMap: latestCountryMap)
                        merged[g] = LiveGameActivity(
                            totalPlayers: act.totalPlayers,
                            mpPlayers: act.mpPlayers,
                            zmPlayers: act.zmPlayers,
                            serverCount: act.serverCount,
                            activeServerCount: act.activeServerCount,
                            topServers: enriched,
                            sourceLabel: act.sourceLabel,
                            updatedAt: act.updatedAt
                        )
                    }
                }
                self.activities = merged
                self.refreshFavoriteNames(from: merged)
                self.lastUpdated = Date()
                self.lastAttemptFailed = false
            } else if self.activities.isEmpty {
                self.lastAttemptFailed = true
            }
        }
    }

    func activity(for game: Game) -> LiveGameActivity? {
        if game == .plutonium {
            let childActs = Game.plutoniumGames.compactMap { activities[$0] }
            guard !childActs.isEmpty else { return nil }
            let players = childActs.reduce(0) { $0 + $1.totalPlayers }
            let servers = childActs.reduce(0) { $0 + $1.serverCount }
            let active = childActs.reduce(0) { $0 + $1.activeServerCount }
            let latest = childActs.map(\.updatedAt).max() ?? Date()
            return LiveGameActivity(
                totalPlayers: players, mpPlayers: nil, zmPlayers: nil,
                serverCount: servers, activeServerCount: active,
                topServers: [], sourceLabel: childActs[0].sourceLabel, updatedAt: latest
            )
        }
        return activities[game]
    }

    private func refreshFavoriteNames(from merged: [Game: LiveGameActivity]) {
        guard !favorites.isEmpty else { return }
        var changed = false
        for i in favorites.indices {
            guard let g = favorites[i].game,
                  let list = merged[g]?.topServers,
                  let live = list.first(where: { LivePlayersParser.validatedConnectAddress($0.address) == favorites[i].address }) else {
                continue
            }
            if !live.name.isEmpty && (favorites[i].name != live.name || favorites[i].isZombies != live.isZombies || (live.modName != nil && favorites[i].modName != live.modName)) {
                favorites[i].name = live.name
                favorites[i].isZombies = live.isZombies
                if let m = live.modName, !m.isEmpty {
                    favorites[i].modName = m
                }
                changed = true
            }
        }
        if changed { saveFavorites() }
    }

    func modName(for server: LiveServerInfo, game: Game) -> String? {
        if let direct = server.modName, !direct.isEmpty { return direct }
        return probedMods["\(game.rawValue)|\(server.address)"]
    }

    /// Probes visible servers via a single batched UDP `getinfo` burst to show live `Mod` / `Map Mod`
    /// badges even when the HTTP server list API omits `fs_game` or `workshop_id`.
    func probeServerMods(_ servers: [LiveServerInfo], for game: Game) {
        guard !isPausedForGame(), !game.usesCBLauncher, game != .plutonium else { return }
        let now = Date()
        var pending: [LiveServerInfo] = []
        var queuedKeys = Set<String>()
        for s in servers {
            if let existing = s.modName, !existing.isEmpty { continue }
            guard let addr = LivePlayersParser.validatedConnectAddress(s.address) else { continue }
            let key = "\(game.rawValue)|\(addr)"
            guard !inFlightModKeys.contains(key), queuedKeys.insert(key).inserted else { continue }
            if let ts = probedModTimestamps[key], now.timeIntervalSince(ts) < 300 { continue }
            pending.append(s)
            if pending.count >= 60 { break }
        }
        guard !pending.isEmpty else { return }
        let batchKeys = queuedKeys
        inFlightModKeys.formUnion(batchKeys)
        Task { [weak self] in
            let detected = await LivePlayersClient.probeServerMods(for: pending, game: game)
            guard let self else { return }
            let finishedAt = Date()
            self.inFlightModKeys.subtract(batchKeys)
            for k in batchKeys { self.probedModTimestamps[k] = finishedAt }
            if !detected.isEmpty {
                var favChanged = false
                for (addr, mod) in detected {
                    self.probedMods["\(game.rawValue)|\(addr)"] = mod
                    for idx in self.favorites.indices where self.favorites[idx].gameRawValue == game.rawValue && self.favorites[idx].address == addr {
                        if self.favorites[idx].modName != mod {
                            self.favorites[idx].modName = mod
                            favChanged = true
                        }
                    }
                }
                if favChanged { self.saveFavorites() }
            }
        }
    }

    func probeServerModIfNeeded(_ server: LiveServerInfo, for game: Game) {
        guard !isPausedForGame(), !game.usesCBLauncher, game != .plutonium else { return }
        if let existing = server.modName, !existing.isEmpty { return }
        guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
        let key = "\(game.rawValue)|\(addr)"
        guard !inFlightModKeys.contains(key) else { return }
        if let ts = probedModTimestamps[key], Date().timeIntervalSince(ts) < 300 { return }
        pendingScrollModServers.append((server, game))
        guard scrollModTask == nil else { return }
        scrollModTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            let batch = self.pendingScrollModServers
            self.pendingScrollModServers.removeAll(keepingCapacity: true)
            self.scrollModTask = nil
            var byGame: [Game: [LiveServerInfo]] = [:]
            for item in batch { byGame[item.game, default: []].append(item.server) }
            for (g, list) in byGame { self.probeServerMods(list, for: g) }
        }
    }

    func ping(for server: LiveServerInfo) -> Int? {
        pings[server.ipString]
    }

    /// Measures real RTT ping on demand for visible servers whose IP is uncached or older than 60 s.
    func pingServers(_ servers: [LiveServerInfo]) {
        guard !isPausedForGame() else { return }
        let now = Date()
        var pending: [LiveServerInfo] = []
        var queuedIPs = Set<String>()
        for s in servers {
            let ip = s.ipString
            guard !ip.isEmpty, !inFlightPingIPs.contains(ip), queuedIPs.insert(ip).inserted else { continue }
            if let ts = pingTimestamps[ip], now.timeIntervalSince(ts) < 60 { continue }
            pending.append(s)
            if pending.count >= 60 { break }
        }
        guard !pending.isEmpty else { return }
        let batchIPs = Set(pending.map(\.ipString))
        let fallbackPorts = knownPortsByIP(for: batchIPs)
        inFlightPingIPs.formUnion(batchIPs)
        Task { [weak self] in
            let measured = await LivePlayersClient.measurePings(for: pending, fallbackPortsByIP: fallbackPorts)
            guard let self else { return }
            let finishedAt = Date()
            self.inFlightPingIPs.subtract(batchIPs)
            for ip in batchIPs { self.pingTimestamps[ip] = finishedAt }
            if !measured.isEmpty {
                for (ip, ms) in measured { self.pings[ip] = ms }
            }
        }
    }

    /// Coalesces `.onAppear` ping requests as the user scrolls past the initial batch of servers.
    func pingServerIfNeeded(_ server: LiveServerInfo) {
        guard !isPausedForGame() else { return }
        let ip = server.ipString
        guard !ip.isEmpty, !inFlightPingIPs.contains(ip) else { return }
        if let ts = pingTimestamps[ip], Date().timeIntervalSince(ts) < 60 { return }
        pendingScrollServers.append(server)
        guard scrollPingTask == nil else { return }
        scrollPingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let batch = self.pendingScrollServers
            self.pendingScrollServers.removeAll(keepingCapacity: true)
            self.scrollPingTask = nil
            if !batch.isEmpty { self.pingServers(batch) }
        }
    }

    /// Collects up to 3 known UDP game ports per IP across fetched server lists so multi-game hosts
    /// (e.g. a box running BO1 MP alongside BO2/WaW) can answer UDP ping when ICMP is filtered.
    private func knownPortsByIP(for ips: Set<String>) -> [String: [UInt16]] {
        var map: [String: [UInt16]] = [:]
        for act in activities.values {
            for s in act.topServers {
                let ip = s.ipString
                guard ips.contains(ip) else { continue }
                let parts = s.address.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let port = UInt16(parts[1]), port > 0 else { continue }
                var arr = map[ip] ?? []
                if arr.count < 3 && !arr.contains(port) {
                    arr.append(port)
                    map[ip] = arr
                }
            }
        }
        return map
    }
}

// MARK: - Shared Formatting Helpers

private func formattedCount(_ n: Int) -> String {
    n.formatted(.number)
}

private func relativeAgeText(from date: Date, now: Date) -> String {
    let sec = max(0, Int(now.timeIntervalSince(date)))
    if sec < 5 { return "Updated just now" }
    if sec < 60 { return "Updated \(sec)s ago" }
    return "Updated \(sec / 60)m ago"
}

private func liveDotColor(for count: Int) -> Color {
    count > 0 ? Color(red: 0.30, green: 0.82, blue: 0.48) : .white.opacity(0.35)
}

private func pingColor(for ms: Int) -> Color {
    if ms < 60 { return Color(red: 0.42, green: 0.90, blue: 0.58) }
    if ms < 120 { return Color(red: 0.98, green: 0.80, blue: 0.34) }
    return Color(red: 1.0, green: 0.54, blue: 0.42)
}

nonisolated func countryFlagEmoji(_ code: String?) -> String? {
    guard let code, code.count == 2 else { return nil }
    let upper = code.uppercased()
    var scalars = String.UnicodeScalarView()
    for s in upper.unicodeScalars {
        guard s.value >= 0x41 && s.value <= 0x5A,
              let flagScalar = UnicodeScalar(0x1F1E6 + (s.value - 0x41)) else { return nil }
        scalars.append(flagScalar)
    }
    return String(scalars)
}

nonisolated func countryDisplayName(_ code: String?) -> String? {
    guard let code, code.count == 2 else { return nil }
    return Locale(identifier: "en_US_POSIX").localizedString(forRegionCode: code.uppercased())
}

/// Pins an `NSPopover`'s hosting `NSWindow` to darkAqua so AppKit text carets,
/// scrollbars, and disabled controls stay legible even when macOS is in Light Mode.
private struct DarkPopoverAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { apply(to: view) }

    private func apply(to view: NSView) {
        DispatchQueue.main.async {
            view.window?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Plain text field with an explicit light-on-dark placeholder so AppKit's
/// `placeholderTextColor` never renders unreadable dark gray inside popovers.
private struct DarkPlaceholderTextField: View {
    let placeholder: String
    @Binding var text: String
    var font: Font = .system(size: 11.5)

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(font)
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
            }
            TextField("", text: $text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(font)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(placeholder)
        }
    }
}

private struct LiveServerSearchField: View {
    @Binding var query: String
    let placeholder: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            DarkPlaceholderTextField(placeholder: placeholder, text: $query, font: .system(size: 11.5))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
    }
}

// MARK: - Sidebar Live Player Count Pill

struct LiveSidebarCountPill: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor

    var body: some View {
        if LivePlayersParser.supportedGames.contains(game),
           let activity = monitor.activity(for: game) {
            HStack(spacing: 3.5) {
                Circle()
                    .fill(liveDotColor(for: activity.totalPlayers))
                    .frame(width: 4.5, height: 4.5)
                Text(formattedCount(activity.totalPlayers))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(activity.totalPlayers > 0 ? 0.9 : 0.55))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.5))
            .fixedSize()
            .help(tooltip(activity))
            .accessibilityLabel("\(activity.totalPlayers) players online")
        }
    }

    private func tooltip(_ activity: LiveGameActivity) -> String {
        let srv = "\(formattedCount(activity.serverCount)) servers"
        if let mp = activity.mpPlayers, let zm = activity.zmPlayers {
            return "\(formattedCount(activity.totalPlayers)) online (\(mp) MP, \(zm) Zombies) across \(srv)"
        }
        return "\(formattedCount(activity.totalPlayers)) online across \(srv)"
    }
}

// MARK: - Detail Header Live Pill (Plutonium, CoD4X, IW4X, BOIII/Ezz)

struct LiveHeaderPill: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor
    @EnvironmentObject var state: AppState
    @State private var showPopover = false
    @State private var hovering = false

    private var canOpenPopover: Bool { game != .plutonium }

    var body: some View {
        if LivePlayersParser.supportedGames.contains(game) {
            HStack(spacing: 6) {
                if let activity = monitor.activity(for: game) {
                    Button {
                        if canOpenPopover { showPopover.toggle() } else { monitor.refresh(force: true) }
                    } label: {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(liveDotColor(for: activity.totalPlayers))
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text("\(formattedCount(activity.totalPlayers)) online")
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.white)
                                    if let mp = activity.mpPlayers, let zm = activity.zmPlayers {
                                        Text("· \(mp) MP · \(zm) ZM")
                                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.72))
                                    }
                                }
                                Text("\(formattedCount(activity.serverCount)) servers · live")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                            if canOpenPopover {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(.white.opacity(hovering ? 0.12 : 0.08), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering = $0 }
                    .help(canOpenPopover ? "View live \(game.title) servers and player counts" : "Refresh live Plutonium player counts")
                    .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                        LiveServersPopover(game: game, monitor: monitor)
                            .environmentObject(state)
                    }
                } else if monitor.isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                        Text("Loading players…")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }

                Button { monitor.refresh(force: true) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(monitor.isRefreshing ? 0.4 : 0.75))
                        .frame(width: 26, height: 26)
                        .background(.white.opacity(0.07), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(monitor.isRefreshing)
                .help("Refresh live player counts")
                .accessibilityLabel("Refresh live player counts")
            }
            .fixedSize()
        }
    }
}

// MARK: - Plutonium Game Row Inline Live Pill + Popover

struct LiveGameRowPill: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor
    @EnvironmentObject var state: AppState
    @State private var showPopover = false
    @State private var hovering = false

    var body: some View {
        if let activity = monitor.activity(for: game) {
            Button { showPopover.toggle() } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(liveDotColor(for: activity.totalPlayers))
                        .frame(width: 6, height: 6)
                    Text("\(formattedCount(activity.totalPlayers)) online")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                    if let mp = activity.mpPlayers, let zm = activity.zmPlayers {
                        Text("(\(mp) MP · \(zm) ZM)")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(.white.opacity(hovering ? 0.14 : 0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(hovering ? 0.24 : 0.13), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { hovering = $0 }
            .help("Click to see live \(game.title) servers and players")
            .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                LiveServersPopover(game: game, monitor: monitor)
                    .environmentObject(state)
            }
        }
    }
}

// MARK: - Inline Live Servers Card (CoD4X, IW4X, BOIII/Ezz)

struct LiveServersCard: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor
    @EnvironmentObject var state: AppState
    @State private var searchQuery = ""
    @State private var includeEmpty = false
    @State private var showAll = false
    @State private var manualAddress = ""

    private var validatedManualAddress: String? {
        LivePlayersParser.validatedConnectAddress(manualAddress)
    }

    private var activity: LiveGameActivity? { monitor.activity(for: game) }

    private var supportsModeSplit: Bool {
        activity?.mpPlayers != nil && activity?.zmPlayers != nil
    }

    private var modeFilter: LiveServerFilterTab {
        monitor.selectedTab(for: game, supportsModeSplit: supportsModeSplit)
    }

    private var modeScopedServers: [LiveServerInfo] {
        if modeFilter == .favorites {
            return monitor.favoriteServers(for: game)
        }
        guard let servers = activity?.topServers else { return [] }
        switch modeFilter {
        case .all: return servers
        case .favorites: return monitor.favoriteServers(for: game)
        case .mp: return servers.filter { !$0.isZombies }
        case .zm: return servers.filter { $0.isZombies }
        }
    }

    private var filteredServers: [LiveServerInfo] {
        LivePlayersParser.filterServers(
            modeScopedServers,
            query: searchQuery,
            includeEmpty: modeFilter == .favorites ? true : includeEmpty
        )
    }

    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var emptyServerCount: Int {
        modeScopedServers.reduce(0) { $0 + ($1.players == 0 ? 1 : 0) }
    }

    var body: some View {
        if [.cod4x, .iw4, .iw6x, .s1x, .boiii, .horizonmw].contains(game) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                if let activity {
                    HStack(spacing: 8) {
                        LiveServerSearchField(query: $searchQuery, placeholder: "Search servers, maps, modes…")
                        if modeFilter != .favorites && emptyServerCount > 0 {
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    includeEmpty.toggle()
                                    if includeEmpty { showAll = true }
                                }
                            } label: {
                                Text(includeEmpty ? "Hide empty" : "Show empty (\(emptyServerCount))")
                                    .font(.system(size: 10.5, weight: includeEmpty ? .semibold : .medium).monospacedDigit())
                                    .foregroundStyle(.white.opacity(includeEmpty ? 0.95 : 0.7))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(.white.opacity(includeEmpty ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.12), lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("Include servers with 0 players (active servers always stay on top)")
                        }
                    }
                    modeFilterBar(activity)
                    let servers = filteredServers
                    let displayed = (showAll || isSearching || modeFilter == .favorites) ? servers : Array(servers.prefix(5))
                    if servers.isEmpty {
                        Text(isSearching
                             ? "No servers match \"\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))\"."
                             : (modeFilter == .favorites
                                ? "No favorite servers yet. Click the star next to any server to save it here."
                                : (activity.totalPlayers == 0
                                   ? "No players online right now across \(formattedCount(activity.serverCount)) servers. Click Show empty to browse all servers."
                                   : "No active servers match this filter right now.")))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.vertical, 4)
                    } else {
                        let supportsDirectJoin = !game.usesCBLauncher
                        let canJoin = supportsDirectJoin && state.canJoinServer(for: game)
                        if showAll || isSearching || modeFilter == .favorites {
                            ScrollView {
                                LazyVStack(spacing: 4) {
                                    ForEach(displayed) { server in
                                        LiveServerRowView(
                                            server: server,
                                            pingMs: monitor.ping(for: server),
                                            modBadgeName: monitor.modName(for: server, game: game),
                                            isFavorite: monitor.isFavorite(server.address, for: game),
                                            canJoin: canJoin,
                                            onToggleFavorite: { toggleFavorite(server) },
                                            onJoin: supportsDirectJoin ? { state.joinServer(server, for: game) } : nil,
                                            onCopyConnect: { copyConnect(server) }
                                        )
                                        .onAppear {
                                            monitor.pingServerIfNeeded(server)
                                            monitor.probeServerModIfNeeded(server, for: game)
                                        }
                                    }
                                }
                            }
                            .frame(maxHeight: 360)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(displayed) { server in
                                    LiveServerRowView(
                                        server: server,
                                        pingMs: monitor.ping(for: server),
                                        modBadgeName: monitor.modName(for: server, game: game),
                                        isFavorite: monitor.isFavorite(server.address, for: game),
                                        canJoin: canJoin,
                                        onToggleFavorite: { toggleFavorite(server) },
                                        onJoin: supportsDirectJoin ? { state.joinServer(server, for: game) } : nil,
                                        onCopyConnect: { copyConnect(server) }
                                    )
                                }
                            }
                        }
                        HStack {
                            if !isSearching && servers.count > 5 {
                                Button {
                                    withAnimation(.easeOut(duration: 0.15)) { showAll.toggle() }
                                } label: {
                                    Text(showAll
                                         ? "Show fewer servers"
                                         : (includeEmpty
                                            ? "Show all \(servers.count) servers"
                                            : "Show all \(servers.count) active servers"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.78))
                                }
                                .buttonStyle(.plain)
                            } else if isSearching {
                                Text("\(servers.count) matching servers")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                            Spacer()
                            Text(supportsDirectJoin ? "Double-click for FastDL Instant Join · star to favorite" : "Click a server to copy /connect")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .padding(.top, 2)
                    }
                    if !game.usesCBLauncher {
                        Divider().opacity(0.22)
                        cardManualConnectBar
                    }
                } else if monitor.isRefreshing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking live servers…")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.vertical, 6)
                } else if monitor.lastAttemptFailed {
                    HStack(spacing: 10) {
                        Text("Unable to reach the live server list right now.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                        Button("Retry") { monitor.refresh(force: true) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: 620, alignment: .leading)
            .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.08), lineWidth: 0.75))
            .task(id: "\(game.rawValue)|\(activity?.updatedAt.timeIntervalSince1970 ?? 0)|\(showAll)|\(includeEmpty)|\(searchQuery)|\(modeFilter.rawValue)") {
                let target = filteredServers
                if !target.isEmpty {
                    monitor.pingServers(target)
                    monitor.probeServerMods(target, for: game)
                }
            }
        }
    }

    private var cardManualConnectBar: some View {
        let canJoin = state.canJoinServer(for: game)
        let validAddr = validatedManualAddress
        let isStarred = validAddr.map { monitor.isFavorite($0, for: game) } ?? false
        return HStack(spacing: 6) {
            Image(systemName: "network")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.62))
            DarkPlaceholderTextField(
                placeholder: "Connect by IP:Port (e.g. 1.2.3.4:28960)",
                text: $manualAddress,
                font: .system(size: 11.5).monospacedDigit()
            )
            .onSubmit { joinManualCardAddress() }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))

            Button {
                guard let validAddr else { return }
                let added = monitor.toggleFavorite(address: validAddr, name: validAddr, isZombies: false, for: game)
                state.showToast(added ? "Added \(validAddr) to Favorites" : "Removed \(validAddr) from Favorites")
            } label: {
                Image(systemName: isStarred ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(isStarred ? Color(red: 0.96, green: 0.77, blue: 0.26) : .white.opacity(validAddr != nil ? 0.85 : 0.45))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(validAddr == nil)
            .help(isStarred ? "Remove from Favorites" : "Save IP:Port to Favorites")

            Button {
                joinManualCardAddress()
            } label: {
                Label("Join", systemImage: "bolt.fill")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(validAddr == nil || !canJoin)
            .help(canJoin ? "Query server, pre-download FastDL files when available, and join directly" : "Set up \(game.title) first or stop the current game")
        }
    }

    private func joinManualCardAddress() {
        guard let validAddr = validatedManualAddress, state.canJoinServer(for: game) else { return }
        let server = LiveServerInfo(
            id: "manual:\(game.rawValue):\(validAddr)",
            name: validAddr,
            address: validAddr,
            map: "Direct IP",
            mode: "Multiplayer",
            players: 0,
            maxPlayers: 0,
            bots: 0,
            isZombies: false,
            countryCode: nil,
            playerNames: [],
            modName: nil
        )
        state.joinServer(server, for: game)
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 17))
                .foregroundStyle(liveDotColor(for: activity?.totalPlayers ?? 0))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text("Live Players")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                    if let activity {
                        Text("\(formattedCount(activity.totalPlayers)) online")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(liveDotColor(for: activity.totalPlayers).opacity(0.22), in: Capsule())
                            .overlay(Capsule().strokeBorder(liveDotColor(for: activity.totalPlayers).opacity(0.45), lineWidth: 0.6))
                    }
                }
                if let activity {
                    TimelineView(.periodic(from: .now, by: 10)) { ctx in
                        Text("\(formattedCount(activity.serverCount)) servers · \(activity.sourceLabel) · \(relativeAgeText(from: activity.updatedAt, now: ctx.date))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                    }
                } else {
                    Text("Real-time server activity")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            Button { monitor.refresh(force: true) } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(monitor.isRefreshing ? 0.35 : 0.8))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(monitor.isRefreshing)
            .help("Refresh live server list now")
        }
    }

    private func modeFilterBar(_ activity: LiveGameActivity) -> some View {
        let favCount = monitor.favoriteCount(for: game)
        return HStack(spacing: 6) {
            filterChip(.all, label: "All (\(activity.totalPlayers))")
            filterChip(.favorites, label: favCount > 0 ? "Favorites (\(favCount))" : "Favorites", icon: "star.fill", iconTint: Color(red: 0.96, green: 0.77, blue: 0.26))
            if activity.mpPlayers != nil && activity.zmPlayers != nil {
                filterChip(.mp, label: "Multiplayer (\(activity.mpPlayers ?? 0))")
                filterChip(.zm, label: "Zombies (\(activity.zmPlayers ?? 0))")
            }
        }
    }

    private func filterChip(_ filter: LiveServerFilterTab, label: String, icon: String? = nil, iconTint: Color? = nil) -> some View {
        let selected = modeFilter == filter
        return Button {
            monitor.setSelectedTab(filter, for: game)
        } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 9))
                        .foregroundStyle(selected ? (iconTint ?? .white) : (iconTint ?? .white).opacity(0.75))
                }
                Text(label)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(selected ? 0.95 : 0.68))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white.opacity(selected ? 0.16 : 0.06), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func toggleFavorite(_ server: LiveServerInfo) {
        let added = monitor.toggleFavorite(
            address: server.address,
            name: server.name,
            isZombies: server.isZombies,
            modName: monitor.modName(for: server, game: game),
            for: game
        )
        state.showToast(added ? "Added \(server.name) to Favorites" : "Removed \(server.name) from Favorites")
    }

    private func copyConnect(_ server: LiveServerInfo) {
        guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
        let cmd = "/connect \(addr)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        state.showToast(game.usesCBLauncher ? "Copied \(cmd) (paste in console ~)" : "Copied \(cmd)")
    }
}

// MARK: - Live Servers Popover (Plutonium Games & Header Click)

struct LiveServersPopover: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var searchQuery = ""
    @State private var includeEmpty = false
    @State private var expandedServerID: String?
    @State private var manualAddress = ""
    @State private var manualIsZombies = false

    private var activity: LiveGameActivity? { monitor.activity(for: game) }

    private var supportsModeSplit: Bool {
        activity?.mpPlayers != nil && activity?.zmPlayers != nil
    }

    private var modeFilter: LiveServerFilterTab {
        monitor.selectedTab(for: game, supportsModeSplit: supportsModeSplit)
    }

    private var modeScopedServers: [LiveServerInfo] {
        if modeFilter == .favorites {
            return monitor.favoriteServers(for: game)
        }
        guard let servers = activity?.topServers else { return [] }
        switch modeFilter {
        case .mp: return servers.filter { !$0.isZombies }
        case .zm: return servers.filter { $0.isZombies }
        default: return servers
        }
    }

    private var filteredServers: [LiveServerInfo] {
        LivePlayersParser.filterServers(
            modeScopedServers,
            query: searchQuery,
            includeEmpty: modeFilter == .favorites ? true : includeEmpty
        )
    }

    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var emptyServerCount: Int {
        modeScopedServers.reduce(0) { $0 + ($1.players == 0 ? 1 : 0) }
    }

    private var validatedManualAddress: String? {
        LivePlayersParser.validatedConnectAddress(manualAddress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(liveDotColor(for: activity?.totalPlayers ?? 0))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(game.title) Live Players")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                    if let activity {
                        TimelineView(.periodic(from: .now, by: 10)) { ctx in
                            Text("\(formattedCount(activity.totalPlayers)) online · \(formattedCount(activity.serverCount)) servers · \(relativeAgeText(from: activity.updatedAt, now: ctx.date))")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.68))
                        }
                    }
                }
                Spacer()
                Button { monitor.refresh(force: true) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(monitor.isRefreshing ? 0.35 : 0.85))
                        .frame(width: 24, height: 24)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(monitor.isRefreshing)
                .help("Refresh now")
            }

            HStack(spacing: 6) {
                LiveServerSearchField(
                    query: $searchQuery,
                    placeholder: game.usesPlutonium ? "Search servers, maps, players…" : "Search servers, maps, modes…"
                )
                if modeFilter != .favorites && emptyServerCount > 0 {
                    Button { includeEmpty.toggle() } label: {
                        Text(includeEmpty ? "Hide empty" : "Empty (\(emptyServerCount))")
                            .font(.system(size: 10, weight: includeEmpty ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(includeEmpty ? 0.95 : 0.7))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(.white.opacity(includeEmpty ? 0.18 : 0.07), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.12), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("Show empty servers (active servers always stay on top)")
                }
            }

            let favCount = monitor.favoriteCount(for: game)
            HStack(spacing: 6) {
                if let activity {
                    popoverFilter(.all, "All (\(activity.totalPlayers))")
                } else {
                    popoverFilter(.all, "All")
                }
                popoverFilter(
                    .favorites,
                    favCount > 0 ? "Favorites (\(favCount))" : "Favorites",
                    icon: "star.fill",
                    iconTint: Color(red: 0.96, green: 0.77, blue: 0.26)
                )
                if let activity, activity.mpPlayers != nil, activity.zmPlayers != nil {
                    popoverFilter(.mp, "MP (\(activity.mpPlayers ?? 0))")
                    popoverFilter(.zm, "Zombies (\(activity.zmPlayers ?? 0))")
                }
            }

            Divider().opacity(0.25)

            let servers = filteredServers
            let supportsDirectJoin = !game.usesCBLauncher
            let canJoin = supportsDirectJoin && state.canJoinServer(for: game)
            Group {
                if servers.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: modeFilter == .favorites ? "star" : "magnifyingglass")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.28))
                        Text(isSearching
                             ? "No servers match \"\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))\"."
                             : (modeFilter == .favorites
                                ? "No favorite servers yet.\nClick the star on any server to save it before joining."
                                : "No populated servers right now.\nClick Empty to view all servers."))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.68))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(servers) { server in
                                VStack(alignment: .leading, spacing: 4) {
                                    LiveServerRowView(
                                        server: server,
                                        pingMs: monitor.ping(for: server),
                                        modBadgeName: monitor.modName(for: server, game: game),
                                        isExpandable: !server.playerNames.isEmpty,
                                        isExpanded: expandedServerID == server.id,
                                        isFavorite: monitor.isFavorite(server.address, for: game),
                                        canJoin: canJoin,
                                        onToggleExpand: {
                                            withAnimation(.easeOut(duration: 0.14)) {
                                                expandedServerID = expandedServerID == server.id ? nil : server.id
                                            }
                                        },
                                        onToggleFavorite: { toggleFavorite(server) },
                                        onJoin: supportsDirectJoin ? {
                                            if canJoin { dismiss() }
                                            state.joinServer(server, for: game)
                                        } : nil,
                                        onCopyConnect: { copyConnect(server) }
                                    )
                                    if expandedServerID == server.id && !server.playerNames.isEmpty {
                                        Text(server.playerNames.joined(separator: ", "))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.white.opacity(0.72))
                                            .fixedSize(horizontal: false, vertical: true)
                                            .padding(.horizontal, 10)
                                            .padding(.bottom, 6)
                                    }
                                }
                                .onAppear {
                                    monitor.pingServerIfNeeded(server)
                                    monitor.probeServerModIfNeeded(server, for: game)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(height: 330)

            HStack {
                let hint = supportsDirectJoin
                    ? "Double-click for Native FastDL Instant Join · star to favorite"
                    : "Double-click to copy /connect · star to favorite"
                let noun = modeFilter == .favorites
                    ? (servers.count == 1 ? "favorite" : "favorites")
                    : (includeEmpty || isSearching
                       ? (servers.count == 1 ? "server" : "servers")
                       : (servers.count == 1 ? "active server" : "active servers"))
                Text("\(servers.count) \(noun) · \(hint)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
            }

            if supportsDirectJoin {
                Divider().opacity(0.22)
                manualConnectBar
            }
        }
        .padding(14)
        .frame(width: 530)
        .preferredColorScheme(.dark)
        .background(DarkPopoverAppearance())
        .task(id: "\(game.rawValue)|\(activity?.updatedAt.timeIntervalSince1970 ?? 0)|\(modeFilter.rawValue)|\(includeEmpty)|\(searchQuery)") {
            let target = filteredServers
            if !target.isEmpty {
                monitor.pingServers(target)
                monitor.probeServerMods(target, for: game)
            }
        }
        .onAppear {
            if game.usesPlutonium && game != .iw5 {
                if modeFilter == .zm { manualIsZombies = true }
                else if modeFilter == .mp { manualIsZombies = false }
            }
        }
        .onChange(of: modeFilter) { _, newTab in
            if game.usesPlutonium && game != .iw5 {
                if newTab == .zm { manualIsZombies = true }
                else if newTab == .mp { manualIsZombies = false }
            }
        }
    }

    private var manualConnectBar: some View {
        let canJoin = state.canJoinServer(for: game)
        let validAddr = validatedManualAddress
        let isStarred = validAddr.map { monitor.isFavorite($0, for: game) } ?? false
        let supportsZMToggle = game.usesPlutonium && game != .iw5
        return HStack(spacing: 6) {
            Image(systemName: "network")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.62))
            DarkPlaceholderTextField(
                placeholder: "Connect by IP:Port (e.g. 1.2.3.4:28960)",
                text: $manualAddress,
                font: .system(size: 11.5).monospacedDigit()
            )
            .onSubmit { joinManualAddress() }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))

            if supportsZMToggle {
                Button {
                    manualIsZombies.toggle()
                } label: {
                    Text(manualIsZombies ? "ZM" : "MP")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(manualIsZombies ? "Mode: Zombies (click to switch to Multiplayer)" : "Mode: Multiplayer (click to switch to Zombies)")
            }

            Button {
                guard let validAddr else { return }
                let added = monitor.toggleFavorite(address: validAddr, name: validAddr, isZombies: supportsZMToggle && manualIsZombies, for: game)
                state.showToast(added ? "Added \(validAddr) to Favorites" : "Removed \(validAddr) from Favorites")
            } label: {
                Image(systemName: isStarred ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(isStarred ? Color(red: 0.96, green: 0.77, blue: 0.26) : .white.opacity(validAddr != nil ? 0.85 : 0.45))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(validAddr == nil)
            .help(isStarred ? "Remove from Favorites" : "Save IP:Port to Favorites")

            Button {
                joinManualAddress()
            } label: {
                Label("Join", systemImage: "bolt.fill")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(validAddr == nil || !canJoin)
            .help(canJoin ? "Query server, pre-download FastDL files natively, and launch directly" : "Set up \(game.title) first or stop the current game")
        }
    }

    private func joinManualAddress() {
        guard let validAddr = validatedManualAddress, state.canJoinServer(for: game) else { return }
        let isZM = game.usesPlutonium && game != .iw5 && manualIsZombies
        let server = LiveServerInfo(
            id: "manual:\(game.rawValue):\(validAddr)",
            name: validAddr,
            address: validAddr,
            map: "Direct IP",
            mode: isZM ? "Zombies" : "Multiplayer",
            players: 0,
            maxPlayers: 0,
            bots: 0,
            isZombies: isZM,
            countryCode: nil,
            playerNames: [],
            modName: nil
        )
        dismiss()
        state.joinServer(server, for: game)
    }

    private func popoverFilter(_ tab: LiveServerFilterTab, _ label: String, icon: String? = nil, iconTint: Color? = nil) -> some View {
        let selected = modeFilter == tab
        return Button { monitor.setSelectedTab(tab, for: game) } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 9))
                        .foregroundStyle(selected ? (iconTint ?? .white) : (iconTint ?? .white).opacity(0.75))
                }
                Text(label)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(selected ? 0.95 : 0.68))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white.opacity(selected ? 0.18 : 0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func toggleFavorite(_ server: LiveServerInfo) {
        let added = monitor.toggleFavorite(
            address: server.address,
            name: server.name,
            isZombies: server.isZombies,
            modName: monitor.modName(for: server, game: game),
            for: game
        )
        state.showToast(added ? "Added \(server.name) to Favorites" : "Removed \(server.name) from Favorites")
    }

    private func copyConnect(_ server: LiveServerInfo) {
        guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
        let cmd = "/connect \(addr)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        state.showToast(game.usesCBLauncher ? "Copied \(cmd) (paste in console ~)" : "Copied \(cmd)")
    }
}

// MARK: - Unified Plutonium Favorite Servers & Direct IP Popover

struct PlutoniumFavoritesPopover: View {
    @ObservedObject var monitor: LivePlayerMonitor
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var manualGame: Game = .iw5
    @State private var manualIsZombies = false
    @State private var manualAddress = ""

    private var filter: PlutoniumFavoritesFilter {
        monitor.plutoniumFavoritesFilter
    }

    private var targetManualGame: Game {
        filter.game ?? manualGame
    }

    private var validatedManualAddress: String? {
        LivePlayersParser.validatedConnectAddress(manualAddress)
    }

    var body: some View {
        let groups = monitor.groupedPlutoniumFavorites(for: filter)
        let visibleRows: [(game: Game, server: LiveServerInfo)] = groups.flatMap { group in
            group.servers.map { (group.game, $0) }
        }
        let targetGame = targetManualGame
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "star.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.26))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Favorite Servers")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                    Text(filter.game.map { "\($0.title) (\($0.badge)) · Instant Join with Native FastDL" }
                         ?? "Instant Join with Native FastDL across T4, T5, T6, and IW5")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                Button { monitor.refresh(force: true) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(monitor.isRefreshing ? 0.35 : 0.85))
                        .frame(width: 24, height: 24)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(monitor.isRefreshing)
                .help("Refresh live server status")
            }

            HStack(spacing: 6) {
                ForEach(PlutoniumFavoritesFilter.allCases, id: \.rawValue) { tab in
                    let count = tab.game.map { monitor.favoriteCount(for: $0) }
                        ?? monitor.favoriteCount(for: .plutonium)
                    let selected = filter == tab
                    let label = count > 0 ? "\(tab.badge) (\(count))" : tab.badge
                    Button {
                        monitor.setPlutoniumFavoritesFilter(tab)
                        if let g = tab.game {
                            manualGame = g
                            if g == .iw5 { manualIsZombies = false }
                        }
                    } label: {
                        Text(label)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(selected ? 0.98 : 0.66))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(selected ? 0.20 : 0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(tab.displayTitle)
                }
                Spacer()
            }

            Divider().opacity(0.25)

            Group {
                if groups.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "star")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.28))
                        Text(filter.game.map { "No favorite \($0.title) (\($0.badge)) servers yet." }
                             ?? "No favorite Plutonium servers yet.")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                        Text(filter.game.map { "Click the star on any \($0.badge) server in the live browser, or save an IP:Port below." }
                             ?? "Click the star next to any server in the live browser, or save an IP:Port below.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.58))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(groups, id: \.game.rawValue) { group in
                                if filter == .all {
                                    HStack(spacing: 6) {
                                        Text(group.game.badge)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.88))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 3.5))
                                        Text(group.game.title)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.75))
                                        Text("(\(group.servers.count))")
                                            .font(.system(size: 10).monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.48))
                                        Spacer()
                                    }
                                    .padding(.top, group.game == groups.first?.game ? 0 : 6)
                                    .padding(.bottom, 1)
                                }
                                ForEach(group.servers) { server in
                                    let canJoin = state.canJoinServer(for: group.game)
                                    LiveServerRowView(
                                        server: server,
                                        pingMs: monitor.ping(for: server),
                                        gameBadge: group.game.badge,
                                        modBadgeName: monitor.modName(for: server, game: group.game),
                                        isFavorite: true,
                                        canJoin: canJoin,
                                        onToggleFavorite: {
                                            monitor.toggleFavorite(server: server, for: group.game)
                                            state.showToast("Removed \(server.name) from Favorites")
                                        },
                                        onJoin: {
                                            if canJoin { dismiss() }
                                            state.joinServer(server, for: group.game)
                                        },
                                        onCopyConnect: {
                                            guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString("/connect \(addr)", forType: .string)
                                            state.showToast("Copied /connect \(addr)")
                                        }
                                    )
                                    .id("\(group.game.rawValue)|\(server.id)")
                                    .onAppear {
                                        monitor.pingServerIfNeeded(server)
                                        monitor.probeServerModIfNeeded(server, for: group.game)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(height: 280)

            Divider().opacity(0.22)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Connect by IP:Port")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                    Spacer()
                    if let lockedGame = filter.game {
                        Text("\(lockedGame.badge) · \(lockedGame.title)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(.white.opacity(0.14), in: Capsule())
                    } else {
                        ForEach(Game.plutoniumGames) { g in
                            let sel = manualGame == g
                            Button {
                                manualGame = g
                                if g == .iw5 { manualIsZombies = false }
                            } label: {
                                Text(g.badge)
                                    .font(.system(size: 10, weight: sel ? .bold : .medium))
                                    .foregroundStyle(.white.opacity(sel ? 0.98 : 0.62))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(.white.opacity(sel ? 0.20 : 0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("Target game for IP:Port: \(g.title)")
                        }
                    }
                }

                let validAddr = validatedManualAddress
                let canJoin = state.canJoinServer(for: targetGame)
                let isStarred = validAddr.map { monitor.isFavorite($0, for: targetGame) } ?? false
                HStack(spacing: 6) {
                    DarkPlaceholderTextField(
                        placeholder: "IP:Port (e.g. 1.2.3.4:28960)",
                        text: $manualAddress,
                        font: .system(size: 11.5).monospacedDigit()
                    )
                    .onSubmit { joinManual() }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))

                    if targetGame != .iw5 {
                        Button {
                            manualIsZombies.toggle()
                        } label: {
                            Text(manualIsZombies ? "ZM" : "MP")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .help(manualIsZombies ? "Mode: Zombies (click to switch to Multiplayer)" : "Mode: Multiplayer (click to switch to Zombies)")
                    }

                    Button {
                        guard let validAddr else { return }
                        let added = monitor.toggleFavorite(
                            address: validAddr,
                            name: validAddr,
                            isZombies: targetGame != .iw5 && manualIsZombies,
                            for: targetGame
                        )
                        state.showToast(added ? "Added \(validAddr) to \(targetGame.badge) Favorites" : "Removed \(validAddr) from Favorites")
                    } label: {
                        Image(systemName: isStarred ? "star.fill" : "star")
                            .font(.system(size: 11))
                            .foregroundStyle(isStarred ? Color(red: 0.96, green: 0.77, blue: 0.26) : .white.opacity(validAddr != nil ? 0.85 : 0.45))
                            .frame(width: 26, height: 26)
                            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(validAddr == nil)
                    .help(isStarred ? "Remove from Favorites" : "Save IP:Port to \(targetGame.badge) Favorites")

                    Button {
                        joinManual()
                    } label: {
                        Label("Join", systemImage: "bolt.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(validAddr == nil || !canJoin)
                }
            }
        }
        .padding(14)
        .frame(width: 540)
        .preferredColorScheme(.dark)
        .background(DarkPopoverAppearance())
        .onAppear {
            if let g = filter.game {
                manualGame = g
                if g == .iw5 { manualIsZombies = false }
            }
        }
        .task(id: "\(filter.rawValue)|" + visibleRows.map { "\($0.game.rawValue):\($0.server.id)" }.joined(separator: ",")) {
            let list = visibleRows.map(\.server)
            if !list.isEmpty { monitor.pingServers(list) }
            var byGame: [Game: [LiveServerInfo]] = [:]
            for item in visibleRows { byGame[item.game, default: []].append(item.server) }
            for (g, list) in byGame { monitor.probeServerMods(list, for: g) }
        }
    }

    private func joinManual() {
        let targetGame = targetManualGame
        guard let validAddr = validatedManualAddress, state.canJoinServer(for: targetGame) else { return }
        let isZM = targetGame != .iw5 && manualIsZombies
        let server = LiveServerInfo(
            id: "manual:\(targetGame.rawValue):\(validAddr)",
            name: validAddr,
            address: validAddr,
            map: "Direct IP",
            mode: isZM ? "Zombies" : "Multiplayer",
            players: 0,
            maxPlayers: 0,
            bots: 0,
            isZombies: isZM,
            countryCode: nil,
            playerNames: [],
            modName: nil
        )
        dismiss()
        state.joinServer(server, for: targetGame)
    }
}

// MARK: - Compact Server Row

private struct LiveServerRowView: View {
    let server: LiveServerInfo
    var pingMs: Int? = nil
    var gameBadge: String? = nil
    var modBadgeName: String? = nil
    var isExpandable: Bool = false
    var isExpanded: Bool = false
    var isFavorite: Bool = false
    var canJoin: Bool = false
    var onToggleExpand: (() -> Void)? = nil
    var onToggleFavorite: (() -> Void)? = nil
    var onJoin: (() -> Void)? = nil
    let onCopyConnect: () -> Void
    @State private var hovering = false

    private var effectiveModName: String? {
        if let modBadgeName, !modBadgeName.isEmpty { return modBadgeName }
        if let direct = server.modName, !direct.isEmpty { return direct }
        return nil
    }

    private var canConnect: Bool {
        LivePlayersParser.validatedConnectAddress(server.address) != nil
    }

    var body: some View {
        HStack(spacing: 7) {
            if let onToggleFavorite, canConnect {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundStyle(isFavorite
                                         ? Color(red: 0.96, green: 0.77, blue: 0.26)
                                         : .white.opacity(hovering ? 0.65 : 0.28))
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isFavorite ? "Remove \(server.name) from Favorites" : "Add \(server.name) to Favorites")
                .accessibilityLabel(isFavorite ? "Remove \(server.name) from Favorites" : "Add \(server.name) to Favorites")
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let gameBadge, !gameBadge.isEmpty {
                        Text(gameBadge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 3.5))
                            .fixedSize()
                    }
                    Text(server.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(server.players > 0 ? 0.95 : 0.76))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(server.name)
                }
                HStack(spacing: 5) {
                    if let cc = server.countryCode, !cc.isEmpty {
                        let flag = countryFlagEmoji(cc)
                        let tooltip = countryDisplayName(cc).map { "\($0) (\(cc))" } ?? cc
                        Text(flag != nil ? "\(flag!) \(cc)" : cc)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.76))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 3.5))
                            .fixedSize()
                            .help(tooltip)
                    }
                    if let modName = effectiveModName {
                        let lower = modName.lowercased()
                        let isCustomMap = lower.hasPrefix("usermaps/") || lower.hasPrefix("hmw-usermaps/")
                        HStack(spacing: 3) {
                            Image(systemName: isCustomMap ? "map.fill" : "puzzlepiece.extension.fill")
                                .font(.system(size: 8))
                            Text(isCustomMap ? "Map Mod" : "Mod")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(isCustomMap
                                         ? Color(red: 0.76, green: 0.62, blue: 1.0)
                                         : Color(red: 0.45, green: 0.82, blue: 1.0))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((isCustomMap
                                     ? Color(red: 0.58, green: 0.42, blue: 0.96)
                                     : Color(red: 0.25, green: 0.58, blue: 0.95)).opacity(0.20),
                                    in: RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder((isCustomMap
                                               ? Color(red: 0.76, green: 0.62, blue: 1.0)
                                               : Color(red: 0.45, green: 0.82, blue: 1.0)).opacity(0.32),
                                              lineWidth: 0.5)
                        )
                        .fixedSize()
                        .help(isCustomMap ? "Custom map: \(modName)" : "Mod: \(modName)")
                    }
                    Text("\(server.map) · \(server.mode)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if server.bots > 0 {
                        Text("· +\(server.bots) bots")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.45))
                            .fixedSize()
                    }
                    if isExpandable {
                        Text(isExpanded ? "· Hide players" : "· View players")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0).opacity(0.85))
                            .fixedSize()
                    }
                }
            }

            Spacer(minLength: 4)

            if let pingMs {
                Text("\(pingMs) ms")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(pingColor(for: pingMs))
                    .fixedSize()
                    .help("Measured latency from your Mac: \(pingMs) ms")
            }

            Text(server.maxPlayers > 0 ? "\(server.players)/\(server.maxPlayers)" : "\(server.players)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(server.players > 0
                                 ? Color(red: 0.42, green: 0.90, blue: 0.58)
                                 : .white.opacity(0.5))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(server.players > 0
                            ? Color(red: 0.30, green: 0.82, blue: 0.48).opacity(0.14)
                            : .white.opacity(0.06),
                            in: Capsule())
                .fixedSize()
                .help(server.bots > 0
                      ? "\(server.players) human players (\(server.bots) bots)"
                      : "\(server.players) human players")

            if canConnect {
                if let onJoin {
                    Button(action: onJoin) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(canJoin
                                             ? Color(red: 0.42, green: 0.90, blue: 0.58)
                                             : .white.opacity(0.4))
                            .frame(width: 22, height: 22)
                            .background(canJoin
                                        ? Color(red: 0.30, green: 0.82, blue: 0.48).opacity(hovering ? 0.28 : 0.16)
                                        : .white.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help(canJoin
                          ? "Join \(server.name) directly (or double-click)"
                          : "Copy /connect \(server.address) (set up game or finish current session to join directly)")
                    .accessibilityLabel("Join \(server.name)")
                }
                Button(action: onCopyConnect) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.55))
                        .frame(width: 22, height: 22)
                        .background(.white.opacity(hovering ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Copy /connect \(server.address)")
                .accessibilityLabel("Copy connect command for \(server.name)")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.white.opacity(hovering ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if canConnect {
                if let onJoin { onJoin() } else { onCopyConnect() }
            }
        }
        .onTapGesture(count: 1) {
            if isExpandable {
                onToggleExpand?()
            } else if onJoin == nil && canConnect {
                onCopyConnect()
            }
        }
        .onHover { hovering = $0 }
    }
}
