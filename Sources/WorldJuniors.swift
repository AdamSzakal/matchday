import Foundation

/// Client for the feed behind thescore.com, for the World Juniors in ice hockey, which ESPN lacks.
/// Like the others, it is public but undocumented. It has no goal scorers.
enum WorldJuniors {
    static let leagueSlug = "wjhc"
    private static let idPrefix = "wjhc:"

    static func covers(teamID: String) -> Bool { teamID.hasPrefix(idPrefix) }

    // MARK: Requests

    static func teams() async throws -> [Team] {
        try await get("teams", as: [TeamDTO].self)
            .map { $0.team }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The tournament is played around New Year, so this has the latest one and, once it is out, the next.
    static func schedule() async throws -> [Match] {
        let day: TimeInterval = 24 * 3600
        let format = ISO8601DateFormatter()
        let range = [-300 * day, 300 * day].map { format.string(from: Date().addingTimeInterval($0)) }
        // More than the 60 or so games that two tournaments have.
        return try await get("events?game_date.in=\(range[0]),\(range[1])&rpp=100", as: [Lossy<EventDTO>].self)
            .compactMap { $0.value?.match }
    }

    /// Current score and clock.
    static func refresh(_ match: Match) async throws -> Match? {
        try await get("events/\(match.id.dropFirst(idPrefix.count))", as: EventDTO.self).match
    }

    static func table() async throws -> LeagueTable? {
        let entries = try await get("standings", as: [Lossy<StandingDTO>].self).compactMap { $0.value }
        guard let season = entries.first?.season.short_name, entries.contains(where: { $0.games_played > 0 }) else {
            return nil
        }
        let groups = Dictionary(grouping: entries) { $0.conference ?? "" }
        return LeagueTable(
            season: season,
            columns: [
                LeagueTable.played, LeagueTable.won, LeagueTable.overtimeWon, LeagueTable.overtimeLost,
                LeagueTable.lost, LeagueTable.points
            ],
            groups: groups.keys.sorted().map { name in
                LeagueTable.Group(name: name, rows: (groups[name] ?? []).map { $0.row }.sorted { $0.position < $1.position })
            }
        )
    }

    private static func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        guard let url = URL(string: "https://api.thescore.com/\(leagueSlug)/\(path)") else { throw URLError(.badURL) }
        return try JSONDecoder().decode(T.self, from: try await Web.data(for: URLRequest(url: url)))
    }

    /// For dates like "Sat, 26 Dec 2026 18:00:00 -0000".
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter
    }()

    // MARK: Feed format

    private struct TeamDTO: Decodable {
        struct Logos: Decodable { let large: String? }
        let id: Int
        let name: String
        let abbreviation: String?
        let colour_1, colour_2: String?
        let logos: Logos?

        var team: Team {
            Team(
                id: WorldJuniors.idPrefix + String(id),
                // Tells it from the country's other teams.
                name: name + " U20",
                shortName: name,
                abbreviation: abbreviation ?? String(name.prefix(3)).uppercased(),
                logo: logos?.large.flatMap { URL(string: $0) },
                colors: [colour_1, colour_2].compactMap { $0 }
            )
        }
    }

    private struct EventDTO: Decodable {
        struct BoxScore: Decodable {
            struct Progress: Decodable {
                let segment: Int?
                let clock: String?
                let overtime: Bool?
                let shootout: Bool?
            }
            struct Score: Decodable {
                struct Points: Decodable { let score: Int? }
                let home, away: Points?
            }
            let progress: Progress?
            let score: Score?
        }

        let id: Int
        let game_date: String
        let status: String
        let tba: Bool?
        let home_team, away_team: TeamDTO
        let box_score: BoxScore?

        var match: Match? {
            guard let kickoff = WorldJuniors.dateFormatter.date(from: game_date) else { return nil }
            let phase = self.phase
            let showScore = phase == .live || phase == .finished
            return Match(
                id: WorldJuniors.idPrefix + String(id),
                kickoff: kickoff,
                timeConfirmed: tba != true,
                leagueSlug: WorldJuniors.leagueSlug,
                leagueName: LeagueGroup.leagueName(slug: WorldJuniors.leagueSlug) ?? "",
                season: nil,
                home: Side(team: home_team.team, score: showScore ? box_score?.score?.home?.score ?? 0 : nil),
                away: Side(team: away_team.team, score: showScore ? box_score?.score?.away?.score ?? 0 : nil),
                phase: phase,
                statusText: statusText,
                goals: [],
                link: URL(string: "https://www.thescore.com/\(WorldJuniors.leagueSlug)/events/\(id)")
            )
        }

        private var phase: MatchPhase {
            switch status {
            case "final": return .finished
            case "in_progress", "delayed": return .live
            case "postponed", "cancelled", "canceled": return .off
            default: return .upcoming
            }
        }

        private var statusText: String {
            let progress = box_score?.progress
            switch phase {
            case .finished: return progress?.shootout == true ? "Final/SO" : progress?.overtime == true ? "Final/OT" : "Final"
            case .live:
                if progress?.shootout == true { return "SO" }
                guard let period = progress?.segment, let clock = progress?.clock else { return "Live" }
                return (progress?.overtime == true ? "OT " : "P\(period) ") + clock
            case .off: return status == "postponed" ? "Postponed" : "Canceled"
            case .upcoming: return ""
            }
        }
    }

    private struct StandingDTO: Decodable {
        struct Season: Decodable { let short_name: String }
        let conference: String?
        let conference_ranking: Int?
        let games_played: Int
        let regulation_wins, overtime_wins, overtime_losses, losses, points: Int?
        let season: Season
        let team: TeamDTO

        var row: LeagueTable.Row {
            LeagueTable.Row(
                position: conference_ranking ?? 0, team: team.team,
                values: [games_played, regulation_wins, overtime_wins, overtime_losses, losses, points]
                    .map { $0.map(String.init) ?? "–" }
            )
        }
    }
}
