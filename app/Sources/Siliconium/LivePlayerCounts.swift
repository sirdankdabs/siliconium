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
    static let supportedGames: Set<Game> = [.plutonium, .waw, .bo1, .bo2, .iw5, .cod4x, .iw4, .boiii, .horizonmw]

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

    nonisolated static func prettyModeName(_ raw: String, isZombies: Bool = false) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let mapped = knownModes[key] { return mapped }
        if isZombies { return "Zombies" }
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
        let players: [PlutoPlayerDTO]?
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

            if humans > 0 {
                bucket.activeServerCount += 1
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
                    playerNames: names
                )
                bucket.servers.append(server)
            }
            buckets[target] = bucket
        }

        var result: [Game: LiveGameActivity] = [:]
        for game in Game.plutoniumGames {
            let b = buckets[game] ?? Bucket()
            let sorted = b.servers.sorted {
                if $0.players != $1.players { return $0.players > $1.players }
                return $0.maxPlayers > $1.maxPlayers
            }
            let splitsZM = game != .iw5
            result[game] = LiveGameActivity(
                totalPlayers: b.mpPlayers + b.zmPlayers,
                mpPlayers: splitsZM ? b.mpPlayers : nil,
                zmPlayers: splitsZM ? b.zmPlayers : nil,
                serverCount: b.serverCount,
                activeServerCount: b.activeServerCount,
                topServers: Array(sorted.prefix(30)),
                sourceLabel: "Plutonium",
                updatedAt: now
            )
        }
        return result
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
        let location: GSLocationDTO?
        let isZombies: Bool?
    }
    private struct GSPlayersDTO: Decodable {
        let current: Int?
        let max: Int?
        let bots: Int?
    }
    private struct GSNamedField: Decodable {
        let raw: String?
        let display: String?
    }
    private struct GSLocationDTO: Decodable {
        let countryCode: String?
    }

    nonisolated static func parseGameServersList(_ data: Data) -> (servers: [LiveServerInfo], activeTotal: Int)? {
        guard let decoded = try? JSONDecoder().decode(GSServersResponse.self, from: data),
              decoded.success == true,
              let list = decoded.data?.servers else { return nil }

        let servers: [LiveServerInfo] = list.compactMap { dto in
            let current = max(0, dto.players?.current ?? 0)
            guard current > 0 else { return nil }
            let maxP = max(current, dto.players?.max ?? 0)
            let bots = max(0, dto.players?.bots ?? 0)
            let addr: String
            if let a = dto.address, !a.isEmpty {
                addr = a
            } else if let ip = dto.ip, let port = dto.port {
                addr = "\(ip):\(port)"
            } else {
                addr = ""
            }
            let name = stripColorCodes(dto.name ?? "")
            let mapName = (dto.map?.display?.isEmpty == false ? dto.map?.display : nil)
                ?? prettyMapName(dto.map?.raw ?? "")
            let modeName = (dto.mode?.display?.isEmpty == false ? dto.mode?.display : nil)
                ?? prettyModeName(dto.mode?.raw ?? "", isZombies: dto.isZombies ?? false)
            return LiveServerInfo(
                id: dto.id ?? "gs:\(addr)",
                name: name.isEmpty ? "Community Server" : name,
                address: addr,
                map: mapName,
                mode: modeName,
                players: current,
                maxPlayers: maxP,
                bots: bots,
                isZombies: dto.isZombies ?? false,
                countryCode: dto.location?.countryCode?.uppercased(),
                playerNames: []
            )
        }
        let activeTotal = max(servers.count, decoded.data?.pagination?.total ?? servers.count)
        return (servers, activeTotal)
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
            playerNames: []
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

    nonisolated static func fetchGameServersList(tag: String) async -> (servers: [LiveServerInfo], activeTotal: Int)? {
        guard let data = await fetchURL("https://gameserve.rs/api/v1/servers?game=\(tag)&min_players=1&limit=25") else { return nil }
        return LivePlayersParser.parseGameServersList(data)
    }

    /// Queries Ezz BOIII's official master servers (`master.ezz.lol:20810`, fallback `m.ezz.lol:20810`)
    /// directly via UDP and runs a bounded single-socket `getinfo` fan-out to get genuine human counts.
    nonisolated static func fetchEzzBOIII() async -> LiveGameActivity? {
        await Task.detached(priority: .utility) {
            queryEzzBOIIISync()
        }.value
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

    private nonisolated static func queryEzzBOIIISync() -> LiveGameActivity? {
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

        // Single-socket getinfo fan-out to all discovered Ezz BOIII servers
        let infoPacket = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("getinfo sil".utf8)
        for ep in endpoints {
            var dst = sockaddr_in()
            dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dst.sin_family = sa_family_t(AF_INET)
            dst.sin_port = ep.port.bigEndian
            dst.sin_addr = in_addr(s_addr: ep.ip.bigEndian)
            _ = infoPacket.withUnsafeBytes { buf -> ssize_t in
                withUnsafePointer(to: &dst) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var responded: [LivePlayersParser.IPv4Endpoint: LiveServerInfo] = [:]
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
                let ep = LivePlayersParser.IPv4Endpoint(
                    ip: UInt32(bigEndian: from.sin_addr.s_addr),
                    port: UInt16(bigEndian: from.sin_port)
                )
                guard seenEndpoints.contains(ep), responded[ep] == nil else { continue }
                if let server = LivePlayersParser.parseEzzInfoResponse(Data(recvBuf[0..<n]), endpoint: ep) {
                    responded[ep] = server
                }
            }
        }

        guard !responded.isEmpty else { return nil }
        var mpPlayers = 0
        var zmPlayers = 0
        var active: [LiveServerInfo] = []
        for server in responded.values {
            if server.isZombies { zmPlayers += server.players } else { mpPlayers += server.players }
            if server.players > 0 { active.append(server) }
        }
        active.sort {
            if $0.players != $1.players { return $0.players > $1.players }
            return $0.maxPlayers > $1.maxPlayers
        }

        return LiveGameActivity(
            totalPlayers: mpPlayers + zmPlayers,
            mpPlayers: mpPlayers,
            zmPlayers: zmPlayers,
            serverCount: responded.count,
            activeServerCount: active.count,
            topServers: Array(active.prefix(30)),
            sourceLabel: "Ezz Master",
            updatedAt: Date()
        )
    }
}

// MARK: - Live Player Monitor

@MainActor
final class LivePlayerMonitor: ObservableObject {
    @Published private(set) var activities: [Game: LiveGameActivity] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastAttemptFailed = false

    /// Closure checked before each automatic poll so background polling uses 0 CPU/network during gameplay.
    var isPausedForGame: () -> Bool = { false }

    private var pollTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var isAppActive = true
    private var started = false
    private let pollIntervalSeconds: UInt64 = 30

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
        isRefreshing = true
        refreshTask = Task { [weak self] in
            defer {
                self?.isRefreshing = false
                self?.refreshTask = nil
            }
            async let plutoReq = LivePlayersClient.fetchPlutonium()
            async let statsReq = LivePlayersClient.fetchGameServersStats()
            async let iw3ListReq = LivePlayersClient.fetchGameServersList(tag: "IW3")
            async let iw4ListReq = LivePlayersClient.fetchGameServersList(tag: "IW4")
            async let hmwListReq = LivePlayersClient.fetchGameServersList(tag: "HMW")
            async let ezzReq = LivePlayersClient.fetchEzzBOIII()

            let (pluto, stats, iw3List, iw4List, hmwList, ezz) = await (plutoReq, statsReq, iw3ListReq, iw4ListReq, hmwListReq, ezzReq)
            guard !Task.isCancelled, let self else { return }

            var merged = self.activities
            var updatedAny = false

            // 1. Plutonium (official API primary, GameServe.rs fallback)
            if let pluto {
                for (g, act) in pluto { merged[g] = act }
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

            // 4. Horizon MW (GameServe.rs HMW stats + top servers)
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

            // 5. BOIII / Ezz (direct official Ezz master UDP)
            if let ezz {
                merged[.boiii] = ezz
                updatedAny = true
            }

            if updatedAny {
                self.activities = merged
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

// MARK: - Sidebar Live Player Count Pill

struct LiveSidebarCountPill: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor

    var body: some View {
        if LivePlayersParser.supportedGames.contains(game),
           let activity = monitor.activity(for: game) {
            HStack(spacing: 4) {
                Circle()
                    .fill(liveDotColor(for: activity.totalPlayers))
                    .frame(width: 5, height: 5)
                Text(formattedCount(activity.totalPlayers))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(activity.totalPlayers > 0 ? 0.9 : 0.55))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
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
    @State private var modeFilter: ModeFilter = .all
    @State private var showAll = false

    private enum ModeFilter: String, CaseIterable {
        case all = "All"
        case mp = "Multiplayer"
        case zm = "Zombies"
    }

    private var activity: LiveGameActivity? { monitor.activity(for: game) }

    private var filteredServers: [LiveServerInfo] {
        guard let servers = activity?.topServers else { return [] }
        switch modeFilter {
        case .all: return servers
        case .mp: return servers.filter { !$0.isZombies }
        case .zm: return servers.filter { $0.isZombies }
        }
    }

    var body: some View {
        if [.cod4x, .iw4, .boiii, .horizonmw].contains(game) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                if let activity {
                    if activity.mpPlayers != nil && activity.zmPlayers != nil {
                        modeFilterBar(activity)
                    }
                    let servers = filteredServers
                    if servers.isEmpty {
                        Text(activity.totalPlayers == 0
                             ? "No players online right now across \(formattedCount(activity.serverCount)) servers."
                             : "No active servers match this filter right now.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.vertical, 4)
                    } else {
                        let visible = showAll ? Array(servers.prefix(20)) : Array(servers.prefix(5))
                        VStack(spacing: 4) {
                            ForEach(visible) { server in
                                LiveServerRowView(server: server) { copyConnect(server) }
                            }
                        }
                        if servers.count > 5 {
                            Button {
                                withAnimation(.easeOut(duration: 0.15)) { showAll.toggle() }
                            } label: {
                                Text(showAll ? "Show fewer servers" : "Show all \(min(servers.count, 20)) active servers")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.78))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                        }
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
        }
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
        HStack(spacing: 6) {
            filterChip(.all, label: "All (\(activity.totalPlayers))")
            filterChip(.mp, label: "Multiplayer (\(activity.mpPlayers ?? 0))")
            filterChip(.zm, label: "Zombies (\(activity.zmPlayers ?? 0))")
        }
    }

    private func filterChip(_ filter: ModeFilter, label: String) -> some View {
        let selected = modeFilter == filter
        return Button {
            modeFilter = filter
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(selected ? 0.95 : 0.68))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(selected ? 0.16 : 0.06), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func copyConnect(_ server: LiveServerInfo) {
        guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
        let cmd = "/connect \(addr)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        state.showToast("Copied \(cmd)")
    }
}

// MARK: - Live Servers Popover (Plutonium Games & Header Click)

struct LiveServersPopover: View {
    let game: Game
    @ObservedObject var monitor: LivePlayerMonitor
    @EnvironmentObject var state: AppState
    @State private var modeFilter: Int = 0 // 0=All, 1=MP, 2=ZM
    @State private var expandedServerID: String?

    private var activity: LiveGameActivity? { monitor.activity(for: game) }

    private var filteredServers: [LiveServerInfo] {
        guard let servers = activity?.topServers else { return [] }
        switch modeFilter {
        case 1: return servers.filter { !$0.isZombies }
        case 2: return servers.filter { $0.isZombies }
        default: return servers
        }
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

            if let activity, activity.mpPlayers != nil, activity.zmPlayers != nil {
                HStack(spacing: 6) {
                    popoverFilter(0, "All (\(activity.totalPlayers))")
                    popoverFilter(1, "MP (\(activity.mpPlayers ?? 0))")
                    popoverFilter(2, "Zombies (\(activity.zmPlayers ?? 0))")
                }
            }

            Divider().opacity(0.25)

            let servers = filteredServers
            if servers.isEmpty {
                Text("No populated servers right now.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(servers) { server in
                            VStack(alignment: .leading, spacing: 4) {
                                LiveServerRowView(
                                    server: server,
                                    isExpandable: !server.playerNames.isEmpty,
                                    isExpanded: expandedServerID == server.id,
                                    onToggleExpand: {
                                        withAnimation(.easeOut(duration: 0.14)) {
                                            expandedServerID = expandedServerID == server.id ? nil : server.id
                                        }
                                    },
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
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(14)
        .frame(width: 440)
        .preferredColorScheme(.dark)
    }

    private func popoverFilter(_ tag: Int, _ label: String) -> some View {
        let selected = modeFilter == tag
        return Button { modeFilter = tag } label: {
            Text(label)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(selected ? 0.95 : 0.68))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(selected ? 0.18 : 0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func copyConnect(_ server: LiveServerInfo) {
        guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
        let cmd = "/connect \(addr)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        state.showToast("Copied \(cmd)")
    }
}

// MARK: - Compact Server Row

private struct LiveServerRowView: View {
    let server: LiveServerInfo
    var isExpandable: Bool = false
    var isExpanded: Bool = false
    var onToggleExpand: (() -> Void)? = nil
    let onCopyConnect: () -> Void
    @State private var hovering = false

    private var canConnect: Bool {
        LivePlayersParser.validatedConnectAddress(server.address) != nil
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(server.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(server.name)
                    if let cc = server.countryCode, !cc.isEmpty {
                        Text(cc)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                HStack(spacing: 5) {
                    Text("\(server.map) · \(server.mode)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if server.bots > 0 {
                        Text("· +\(server.bots) bots")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    if isExpandable {
                        Text(isExpanded ? "· Hide players" : "· View players")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0).opacity(0.85))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isExpandable { onToggleExpand?() }
            }

            Spacer(minLength: 4)

            Text(server.maxPlayers > 0 ? "\(server.players)/\(server.maxPlayers)" : "\(server.players)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(red: 0.42, green: 0.90, blue: 0.58))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color(red: 0.30, green: 0.82, blue: 0.48).opacity(0.14), in: Capsule())
                .fixedSize()
                .help(server.bots > 0
                      ? "\(server.players) human players (\(server.bots) bots)"
                      : "\(server.players) human players")

            if canConnect {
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
        .onHover { hovering = $0 }
    }
}
