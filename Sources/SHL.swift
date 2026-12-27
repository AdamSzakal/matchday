import Foundation

/// Client for the feed behind shl.se. Like ESPN's, it is public but undocumented.
enum SHL {
    static let leagueSlug = "shl"
    private static let idPrefix = "shl:"

    static func covers(teamID: String) -> Bool { teamID.hasPrefix(idPrefix) }

    // MARK: Requests

    static func teams() async throws -> [Team] {
        var teams: [String: Team] = [:]
        for game in try await games() {
            if let team = game.homeTeamInfo.team { teams[team.id] = team }
        }
        return teams.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func schedule() async throws -> [Match] {
        try await games().compactMap { $0.match }
    }

    /// Current score, clock and, if asked for, goals. Nil before the game has started, when the feed is empty.
    static func refresh(_ match: Match, withGoals: Bool) async throws -> Match? {
        let id = String(match.id.dropFirst(idPrefix.count))
        let data = try await fetch("gameday/game-overview/\(id)")
        guard !data.isEmpty else { return nil }
        let overview = try JSONDecoder().decode(OverviewDTO.self, from: data)
        guard overview.state != "NotStarted" else { return nil }

        var fresh = match
        fresh.phase = overview.state == "GameEnded" ? .finished : .live
        fresh.statusText = overview.statusText
        fresh.home.score = overview.homeGoals
        fresh.away.score = overview.awayGoals
        if fresh.totalGoals == 0 {
            fresh.goals = []
        } else if withGoals, fresh.totalGoals != match.goals.count || fresh.phase == .finished,
                  let events = try? await get("gameday/play-by-play/\(id)", as: [Lossy<EventDTO>].self) {
            // The event list is large, so it is only loaded when the score has moved.
            fresh.goals = events
                .compactMap { $0.value?.goal(homeID: match.home.team.id, awayID: match.away.team.id) }
                .reversed()
        }
        return fresh
    }

    /// The regular season's table.
    static func table() async throws -> LeagueTable? {
        let filter = try await get("sports-v2/season-series-game-types-filter", as: FilterDTO.self)
        guard let series = filter.series.first(where: { $0.code == "SHL" }),
              let regular = filter.gameType.first(where: { $0.code == "regular" }) else {
            throw URLError(.cannotParseResponse)
        }
        for season in filter.season.sorted(by: { $0.code > $1.code }).prefix(2) {
            let games = try await self.games(season: season, series: series, type: regular)
            // No table before the first game has been played.
            guard games.contains(where: { $0.state == "post-game" }),
                  let id = games.lazy.compactMap({ $0.ssgtUuid }).first else { continue }
            let path = "statistics-v2/stats-info/standings_standings?count=25&ssgtUuid=\(id)"
            let rows = try await get(path, as: [TableDTO].self).first?.stats.compactMap { $0.value?.row } ?? []
            guard !rows.isEmpty, let year = Int(season.code) else { continue }
            return LeagueTable(
                season: "\(year)-\((year + 1) % 100)",
                columns: [
                    LeagueTable.played, LeagueTable.won, LeagueTable.overtimeWon, LeagueTable.overtimeLost,
                    LeagueTable.lost, LeagueTable.points
                ],
                groups: [LeagueTable.Group(name: "", rows: rows.sorted { $0.position < $1.position })]
            )
        }
        return nil
    }

    /// Every game of the season, or of the previous one until the new schedule is out.
    private static func games() async throws -> [GameDTO] {
        let filter = try await get("sports-v2/season-series-game-types-filter", as: FilterDTO.self)
        guard let series = filter.series.first(where: { $0.code == "SHL" }) else {
            throw URLError(.cannotParseResponse)
        }
        for season in filter.season.sorted(by: { $0.code > $1.code }).prefix(2) {
            var found: [GameDTO] = []
            for type in filter.gameType { found += try await games(season: season, series: series, type: type) }
            if !found.isEmpty { return found }
        }
        return []
    }

    private static func games(
        season: FilterDTO.Item, series: FilterDTO.Item, type: FilterDTO.Item
    ) async throws -> [GameDTO] {
        let path = "sports-v2/game-schedule?seasonUuid=\(season.uuid)&seriesUuid=\(series.uuid)"
            + "&gameTypeUuid=\(type.uuid)&gamePlace=all&played=all"
        return try await get(path, as: ScheduleDTO.self).gameInfo.compactMap { $0.value }
    }

    private static func fetch(_ path: String) async throws -> Data {
        guard let url = URL(string: "https://www.shl.se/api/" + path) else { throw URLError(.badURL) }
        return try await Web.data(for: URLRequest(url: url))
    }

    private static func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await fetch(path))
    }

    private static func date(from text: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: text)
    }

    // MARK: Feed format

    private struct FilterDTO: Decodable {
        struct Item: Decodable {
            let uuid: String
            let code: String
        }
        let series: [Item]
        let season: [Item]
        let gameType: [Item]
    }

    private struct TableDTO: Decodable {
        struct Entry: Decodable {
            struct Info: Decodable {
                struct Names: Decodable {
                    let short: String?
                    let long: String?
                }
                let teamCode: String
                let teamNames: Names?
                let teamMedia: String?
            }

            let rank, played, won, overtimeWon, overtimeLost, lost, points: Int
            let info: Info

            private enum CodingKeys: String, CodingKey {
                case rank = "Rank", played = "GP", won = "W", overtimeWon = "OTW"
                case overtimeLost = "OTL", lost = "L", points = "Points", info
            }

            var row: LeagueTable.Row {
                let name = info.teamNames?.long ?? info.teamCode
                return LeagueTable.Row(
                    position: rank,
                    team: Team(
                        id: SHL.idPrefix + info.teamCode, name: name, shortName: info.teamNames?.short ?? name,
                        abbreviation: info.teamCode, logo: info.teamMedia.flatMap { URL(string: $0) }
                    ),
                    values: [played, won, overtimeWon, overtimeLost, lost, points].map(String.init)
                )
            }
        }
        let stats: [Lossy<Entry>]
    }

    private struct ScheduleDTO: Decodable { let gameInfo: [Lossy<GameDTO>] }

    private struct SideDTO: Decodable {
        struct Names: Decodable {
            let short: String?
            let long: String?
        }
        /// Missing in playoff games whose teams aren't decided.
        let code: String?
        let names: Names?
        let icon: String?
        /// A number, or "N/A" before the game.
        let score: Lossy<Int>?

        var team: Team? {
            guard let code = code, !code.isEmpty else { return nil }
            let name = names?.long ?? code
            return Team(
                id: SHL.idPrefix + code,
                name: name,
                shortName: names?.short ?? name,
                abbreviation: code,
                logo: icon.flatMap { URL(string: $0) }
            )
        }
    }

    private struct GameDTO: Decodable {
        let uuid: String
        let rawStartDateTime: String
        /// Swedish time.
        let startDateTime: String?
        let state: String
        let overtime: Bool?
        let shootout: Bool?
        let ssgtUuid: String?
        let homeTeamInfo: SideDTO
        let awayTeamInfo: SideDTO

        var match: Match? {
            // Playoff games are listed long before either team is known.
            guard let kickoff = SHL.date(from: rawStartDateTime),
                  homeTeamInfo.team != nil || awayTeamInfo.team != nil else { return nil }
            let phase: MatchPhase
            switch state {
            case "post-game": phase = .finished
            case "live-game": phase = .live
            default: phase = .upcoming
            }
            let undecided = Team(id: "", name: "TBD", shortName: "TBD", abbreviation: "TBD", logo: nil)
            func side(_ info: SideDTO) -> Side {
                Side(team: info.team ?? undecided, score: phase == .upcoming ? nil : info.score?.value ?? 0, shootout: nil)
            }
            let ending = shootout == true ? "Final/SO" : overtime == true ? "Final/OT" : "Final"
            return Match(
                id: SHL.idPrefix + uuid,
                kickoff: kickoff,
                // No game starts at midnight; it means only the date is set.
                timeConfirmed: startDateTime?.hasSuffix(" 00:00:00") != true,
                leagueSlug: SHL.leagueSlug,
                leagueName: "SHL",
                season: nil,
                home: side(homeTeamInfo),
                away: side(awayTeamInfo),
                phase: phase,
                statusText: phase == .finished ? ending : phase == .live ? "Live" : "",
                goals: [],
                link: ssgtUuid.flatMap { URL(string: "https://www.shl.se/game-center/\(uuid)/\($0)/") }
            )
        }
    }

    private struct OverviewDTO: Decodable {
        struct Time: Decodable {
            let period: Int?
            let periodTime: String?
        }
        let homeGoals: Int
        let awayGoals: Int
        let state: String
        let time: Time?

        var statusText: String {
            let period = time?.period ?? 1
            let clock = time?.periodTime ?? ""
            switch state {
            // The schedule tells overtime and shootout apart later; here both are period 4.
            case "GameEnded": return period > 3 ? "Final/OT" : "Final"
            case "PeriodBreak": return "Break"
            case "Shootout": return "SO"
            default: return (period > 3 ? "OT " : "P\(period) ") + clock
            }
        }
    }

    private struct EventDTO: Decodable {
        struct Player: Decodable { let familyName: String? }
        struct TeamRef: Decodable { let place: String? }
        let type: String
        /// A number, or "shootout".
        let period: Lossy<Int>?
        let time: String?
        let goalStatus: String?
        let player: Player?
        let eventTeam: TeamRef?

        func goal(homeID: String, awayID: String) -> Goal? {
            guard type == "goal", let period = period?.value else { return nil }
            return Goal(
                teamID: eventTeam?.place == "home" ? homeID : awayID,
                minute: "P\(period) \(time ?? "")",
                scorer: player?.familyName ?? "Goal",
                note: goalStatus?.hasPrefix("PP") == true ? "pp" : nil
            )
        }
    }
}
