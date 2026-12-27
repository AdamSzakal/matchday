import Foundation

/// Client for the feed behind world.rugby, for the national team competitions that ESPN lacks.
/// Like the others, it is public but undocumented.
enum WorldRugby {
    static let championshipSlug = "nations-championship"
    static let cupSlug = "nations-cup"

    /// How the feed's names for the competitions begin. A year follows.
    private static let labels = [championshipSlug: "Nations Championship", cupSlug: "World Rugby Nations Cup"]
    private static let base = "https://api.wr-rims-prod.pulselive.com/rugby/v3/"
    private static let matchPrefix = "wr:"

    /// ESPN's team ID and crest by this feed's team ID, so that a nation is one team in both feeds.
    private static let espnTeams: [String: (id: String, logo: String)] = [
        "33": ("4", "rugby/teams/500/4"), "34": ("1", "rugby/teams/500/1"), "35": ("2", "rugby/teams/500/2"),
        "36": ("3", "rugby/teams/500/3"), "37": ("8", "rugby/teams/500/8"), "38": ("6", "rugby/teams/500/6"),
        "39": ("5", "rugby/teams/500/5"), "40": ("10", "rugby/teams/500/10"), "41": ("20", "rugby/teams/500/20"),
        "42": ("9", "rugby/teams/500/9"), "44": ("27", "countries/500/por"), "45": ("15", "rugby/teams/500/15"),
        "46": ("14", "rugby/teams/500/14"), "47": ("16", "rugby/teams/500/16"), "49": ("23", "rugby/teams/500/23"),
        "50": ("25", "rugby/teams/500/25"), "52": ("12", "rugby/teams/500/12"), "68": ("29", "rugby/teams/500/29"),
        "708": ("289243", "countries/500/chi"), "720": ("81", "rugby/teams/500/81"),
        "43": ("289211", "countries/500/esp"), "51": ("11", "rugby/teams/500/11"),
        "57": ("289356", "countries/500/zim"), "725": ("289268", "countries/500/hkg")
    ]

    static func covers(leagueSlug: String) -> Bool { labels[leagueSlug] != nil }

    static func covers(teamID: String) -> Bool { teamIDs.contains(teamID) }
    private static let teamIDs = Set(espnTeams.values.map { ESPN.RugbyCode.union.idPrefix + $0.id })

    // MARK: Requests

    static func teams(in slug: String) async throws -> [Team] {
        var teams: [String: Team] = [:]
        for match in try await schedule(slugs: [slug]) {
            for team in [match.home.team, match.away.team] { teams[team.id] = team }
        }
        return teams.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func schedule(slugs: Set<String>) async throws -> [Match] {
        let events = try await self.events()
        var found: [Match] = []
        for slug in slugs {
            guard let label = labels[slug] else { continue }
            for event in events where event.label.hasPrefix(label) {
                let schedule = try await get("event/\(event.id)/schedule", as: ScheduleDTO.self)
                found += schedule.matches.compactMap { $0.value?.match(slug: slug) }
            }
        }
        return found
    }

    /// The latest season's table.
    static func table(slug: String) async throws -> LeagueTable? {
        guard let label = labels[slug] else { return nil }
        // Newest first.
        for event in try await events() where event.label.hasPrefix(label) {
            let tables = try await get("event/\(event.id)/standings", as: TablesDTO.self).tables
            guard tables.contains(where: { $0.entries.contains { $0.played > 0 } }) else { continue }
            return LeagueTable(
                season: event.label.components(separatedBy: " ").last ?? "",
                columns: LeagueTable.standardColumns,
                groups: tables.map { table in
                    let name = table.shortLabel ?? ""
                    return LeagueTable.Group(name: name.count == 1 ? "Pool \(name)" : name, rows: table.entries.map { $0.row })
                }
            )
        }
        return nil
    }

    /// Both competitions are played every other year, so this reaches from the latest season to the next.
    private static func events() async throws -> [EventDTO] {
        let day: TimeInterval = 24 * 3600
        let range = "startDate=\(dayText(-800 * day))&endDate=\(dayText(800 * day))"
        var events: [EventDTO] = []
        var page = 0
        var pages = 1
        while page < min(pages, 5) {
            let list = try await get("event?\(range)&sport=mru&sort=desc&pageSize=100&page=\(page)", as: EventListDTO.self)
            events += list.content
            pages = list.pageInfo.numPages
            page += 1
        }
        return events
    }

    /// Current score and half.
    static func refresh(_ match: Match) async throws -> Match? {
        let id = match.id.dropFirst(matchPrefix.count)
        return try await get("match/\(id)", as: MatchDTO.self).match(slug: match.leagueSlug)
    }

    private static func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        guard let url = URL(string: base + path) else { throw URLError(.badURL) }
        return try JSONDecoder().decode(T.self, from: try await Web.data(for: URLRequest(url: url)))
    }

    private static func dayText(_ offset: TimeInterval) -> String {
        String(ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset)).prefix(10))
    }

    // MARK: Feed format

    private struct EventListDTO: Decodable {
        struct Page: Decodable { let numPages: Int }
        let pageInfo: Page
        let content: [EventDTO]
    }

    private struct EventDTO: Decodable {
        let id: String
        let label: String
    }

    private struct TablesDTO: Decodable {
        struct Table: Decodable {
            let shortLabel: String?
            let entries: [Entry]
        }
        struct Entry: Decodable {
            let positionLabel: String
            let team: TeamDTO
            let played, won, drawn, lost, pointsFor, pointsAgainst, points: Int

            var row: LeagueTable.Row {
                LeagueTable.Row(
                    position: Int(positionLabel) ?? 0, team: team.team,
                    values: [played, won, drawn, lost].map(String.init)
                        + [LeagueTable.signed(pointsFor - pointsAgainst), String(points)]
                )
            }
        }
        let tables: [Table]
    }

    private struct ScheduleDTO: Decodable { let matches: [Lossy<MatchDTO>] }

    private struct TeamDTO: Decodable {
        let id: String
        let name: String
        let abbreviation: String?

        var team: Team {
            let known = WorldRugby.espnTeams[id]
            return Team(
                id: known.map { ESPN.RugbyCode.union.idPrefix + $0.id } ?? WorldRugby.matchPrefix + id,
                name: name,
                shortName: name,
                abbreviation: abbreviation ?? String(name.prefix(3)).uppercased(),
                logo: known.flatMap { URL(string: "https://a.espncdn.com/i/teamlogos/\($0.logo).png") }
            )
        }
    }

    private struct MatchDTO: Decodable {
        struct Time: Decodable { let millis: Double }
        struct Clock: Decodable { let secs: Int? }

        let matchId: String
        let time: Time
        let teams: [TeamDTO]
        let scores: [Int]
        /// "U" before the match, "C" after it, "CC" when cancelled. During it the half: "L1", "LHT", "L2".
        let status: String
        let clock: Clock?

        private var seconds: Int { clock?.secs ?? 0 }

        private var phase: MatchPhase {
            switch status {
            case "C": return .finished
            case "U": return .upcoming
            case _ where status.hasPrefix("L") || seconds > 0: return .live
            case _ where status.hasPrefix("C") || status.hasPrefix("P"): return .off
            default: return .upcoming
            }
        }

        private var statusText: String {
            switch phase {
            case .upcoming: return ""
            // The clock only moves when something happens in the match, so name the half instead.
            case .live: return ["L1": "1st half", "LHT": "HT", "L2": "2nd half"][status] ?? "Live"
            case .finished: return "FT"
            case .off: return status == "CC" ? "Canceled" : "Off"
            }
        }

        func match(slug: String) -> Match? {
            guard teams.count == 2, scores.count == 2 else { return nil }
            let phase = self.phase
            let showScore = phase == .live || phase == .finished
            return Match(
                id: WorldRugby.matchPrefix + matchId,
                kickoff: Date(timeIntervalSince1970: time.millis / 1000),
                timeConfirmed: true,
                leagueSlug: slug,
                leagueName: LeagueGroup.leagueName(slug: slug) ?? "",
                season: nil,
                home: Side(team: teams[0].team, score: showScore ? scores[0] : nil, shootout: nil),
                away: Side(team: teams[1].team, score: showScore ? scores[1] : nil, shootout: nil),
                phase: phase,
                statusText: statusText,
                goals: [],
                link: URL(string: "https://www.world.rugby/match/\(matchId)")
            )
        }
    }
}
