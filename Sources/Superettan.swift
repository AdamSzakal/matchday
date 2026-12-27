import Foundation

/// Client for the feed behind superettan.se, which covers what ESPN lacks:
/// Superettan and Svenska Cupen. Like ESPN's, it is public but undocumented.
enum Superettan {
    static let leagueSlug = "superettan"
    static let cupSlug = "svenskacupen"
    static let womensCupSlug = "svenskacupendam"

    /// Allsvenskan is left out because ESPN has it, and those matches would show twice.
    private static let coveredSlugs: Set<String> = [leagueSlug, cupSlug, womensCupSlug]

    /// The feed's team codes by ESPN team ID. ESPN has these clubs' friendlies and
    /// Allsvenskan seasons, so sharing its ID keeps each club a single team.
    private static let codesByESPNID: [String: String] = [
        "535": "HIF", "3627": "IKB", "22474": "LAN", "132814": "NFC", "8544": "NOR",
        "3630": "FFF", "5043": "OFK", "2936": "OIF", "7944": "OSK", "133376": "SANDIF",
        "3010": "SUN", "6545": "VAR", "21382": "VARN", "8138": "TFF", "20856": "DEIF",
        "3017": "HBK", "994": "AIK", "7834": "BKH", "2339": "DIF", "8222": "GAIS",
        "2495": "HAM", "8221": "IFBP", "529": "IFE", "2556": "GBG", "8547": "IKS",
        "2720": "MFF", "20301": "MAIF", "3052": "KFF", "22163": "VSK", "131552": "OIS"
    ]
    private static let espnIDsByCode = Dictionary(
        uniqueKeysWithValues: codesByESPNID.map { ($0.value, $0.key) }
    )
    /// Marks the ID of a club that ESPN doesn't know.
    private static let idPrefix = "sef:"
    /// Starts the code of a women's team. The rest is often the code of the club's men's team, as in DAMAIK.
    private static let womensPrefix = "DAM"

    static func covers(leagueSlug: String) -> Bool { coveredSlugs.contains(leagueSlug) }

    /// The feed's code for a team, or nil if the team isn't in the feed.
    static func code(forTeamID id: String) -> String? {
        id.hasPrefix(idPrefix) ? String(id.dropFirst(idPrefix.count)) : codesByESPNID[id]
    }

    static func isKnownToESPN(teamID: String) -> Bool { !teamID.hasPrefix(idPrefix) }

    // MARK: Requests

    static func teams() async throws -> [Team] {
        let year = currentYear
        // A new season's teams are published a while into the winter.
        let data = try await get("""
            query($current: Int!, $previous: Int!) {
              current: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $current) { \(teamFields) }
              previous: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $previous) { \(teamFields) }
            }
            """, ["current": year, "previous": year - 1], as: [String: TeamListDTO?].self)
        let lists = ["current", "previous"].map { (data[$0] ?? nil)?.all ?? [] }
        return (lists.first { !$0.isEmpty } ?? [])
            .map { $0.team }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The feed has no list of a cup's teams, so these are the ones in its matches. Those without a code are left
    /// out, as their matches can't be looked up.
    static func cupTeams(_ slug: String) async throws -> [Team] {
        var teams: [String: Team] = [:]
        for match in try await cupSchedule(slug) {
            for team in [match.home.team, match.away.team] where team.id != idPrefix + team.name {
                teams[team.id] = team
            }
        }
        return teams.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Superettan and Svenska Cupen matches for one team.
    static func schedule(code: String) async throws -> [Match] {
        let year = currentYear
        // The cup starts in August and counts as next year's season.
        let data = try await get("""
            query($code: String!, $previous: Int!, $current: Int!, $next: Int!) {
              previous: matchesForTeam(abbrv: $code, configSeasonStartYear: $previous) { matches { \(matchFields) configSeasonStartYear } }
              current: matchesForTeam(abbrv: $code, configSeasonStartYear: $current) { matches { \(matchFields) configSeasonStartYear } }
              next: matchesForTeam(abbrv: $code, configSeasonStartYear: $next) { matches { \(matchFields) configSeasonStartYear } }
              a: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $current) { \(teamFields) }
              b: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $previous) { \(teamFields) }
              c: teamsForLeague(configLeagueName: "allsvenskan", configSeasonStartYear: $current) { \(teamFields) }
              d: teamsForLeague(configLeagueName: "allsvenskan", configSeasonStartYear: $previous) { \(teamFields) }
            }
            """, ["code": code, "previous": year - 1, "current": year, "next": year + 1], as: ScheduleDTO.self)
        return data.matches
    }

    /// Every Superettan match of last season and this one.
    static func leagueSchedule() async throws -> [Match] {
        let year = currentYear
        let data = try await get("""
            query($previous: Int!, $current: Int!) {
              previous: matchesForLeague(configLeagueName: "superettan", configSeasonStartYear: $previous) { matches { \(matchFields) configSeasonStartYear } }
              current: matchesForLeague(configLeagueName: "superettan", configSeasonStartYear: $current) { matches { \(matchFields) configSeasonStartYear } }
              a: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $current) { \(teamFields) }
              b: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $previous) { \(teamFields) }
            }
            """, ["previous": year - 1, "current": year], as: ScheduleDTO.self)
        return data.matches
    }

    /// Every match of the cup that is on or was last played, and of the next one.
    static func cupSchedule(_ slug: String) async throws -> [Match] {
        let year = currentYear
        // A cup starts in the year before the one it is named after.
        let data = try await get("""
            query($slug: String!, $previous: Int!, $current: Int!, $next: Int!) {
              current: matchesForLeague(configLeagueName: $slug, configSeasonStartYear: $current) { matches { \(matchFields) configSeasonStartYear } }
              next: matchesForLeague(configLeagueName: $slug, configSeasonStartYear: $next) { matches { \(matchFields) configSeasonStartYear } }
              a: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $current) { \(teamFields) }
              b: teamsForLeague(configLeagueName: "superettan", configSeasonStartYear: $previous) { \(teamFields) }
              c: teamsForLeague(configLeagueName: "allsvenskan", configSeasonStartYear: $current) { \(teamFields) }
              d: teamsForLeague(configLeagueName: "allsvenskan", configSeasonStartYear: $previous) { \(teamFields) }
            }
            """, ["slug": slug, "previous": year - 1, "current": year, "next": year + 1], as: ScheduleDTO.self)
        return data.matches
    }

    static func table() async throws -> LeagueTable? {
        // Last season's until the new one has started.
        for year in [currentYear, currentYear - 1] {
            let data = try await get("""
                query($year: Int!) {
                  standingsForLeague(configLeagueName: "superettan", configSeasonStartYear: $year) {
                    standings { position teamName teamAbbrv logoImageUrl stats { name value } }
                  }
                }
                """, ["year": year], as: TableDTO.self)
            let entries = data.standingsForLeague?.standings?.compactMap { $0.value } ?? []
            guard entries.contains(where: { $0.stat("gp") != "0" }) else { continue }
            let rows = entries.map { entry in
                LeagueTable.Row(
                    position: entry.position,
                    team: team(
                        name: entry.teamName, code: entry.teamAbbrv, logo: entry.logoImageUrl.flatMap { URL(string: $0) }
                    ),
                    values: [
                        entry.stat("gp"), entry.stat("w"), entry.stat("t"), entry.stat("l"),
                        Int(entry.stat("d")).map(LeagueTable.signed) ?? "–", entry.stat("pts")
                    ]
                )
            }
            return LeagueTable(
                season: String(year), columns: LeagueTable.standardColumns,
                groups: [LeagueTable.Group(name: "", rows: rows.sorted { $0.position < $1.position })]
            )
        }
        return nil
    }

    /// Current score, minute and goals for one match.
    static func refresh(_ match: Match) async throws -> Match? {
        guard let id = Int(match.id.dropFirst(idPrefix.count)), let season = match.season else { return nil }
        let data = try await get("""
            query($id: Int!, $league: String!, $season: Int!) {
              match(id: $id, configLeagueName: $league, configSeasonStartYear: $season) {
                match {
                  \(matchFields)
                  homeTeamLogo visitingTeamLogo matchMinuteWithStoppageTime
                  matchEvents { type goalType gameTime minuteWithStoppageTime playerName byHomeTeam }
                }
              }
            }
            """, ["id": id, "league": match.leagueSlug, "season": season], as: MatchDTO.Response.self)
        guard let found = data.match?.match else { throw URLError(.cannotParseResponse) }
        var fresh = found.match(logos: [:])
        // Only the schedule queries return the season.
        fresh?.season = season
        return fresh
    }

    private static let teamFields = "teams { abbrv displayName logoImageUrl }"
    private static let matchFields = """
        id startDate status period leagueName configLeagueName \
        homeTeamName homeTeamAbbrv homeTeamScore visitingTeamName visitingTeamAbbrv visitingTeamScore
        """

    private struct Reply<Value: Decodable>: Decodable { let data: Value }

    private static func get<T: Decodable>(
        _ query: String,
        _ variables: [String: Any],
        as type: T.Type
    ) async throws -> T {
        guard let url = URL(string: "https://gql.sportomedia.se/graphql") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let data = try await Web.data(for: request)
        return try JSONDecoder().decode(Reply<T>.self, from: data).data
    }

    // MARK: Dates

    private static let swedishCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Stockholm") ?? .current
        return calendar
    }()

    private static var currentYear: Int { swedishCalendar.component(.year, from: Date()) }

    private static func date(from text: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    // MARK: Feed format

    private struct TeamListDTO: Decodable {
        let teams: [Lossy<TeamDTO>]?
        var all: [TeamDTO] { (teams ?? []).compactMap { $0.value } }
    }

    private struct TeamDTO: Decodable {
        let abbrv: String?
        let displayName: String?
        let logoImageUrl: String?

        var logo: URL? { logoImageUrl.flatMap { URL(string: $0) } }
        var team: Team { Superettan.team(name: displayName ?? "TBD", code: abbrv ?? "", logo: logo) }
    }

    private struct MatchListDTO: Decodable { let matches: [Lossy<MatchDTO>]? }

    private struct TableDTO: Decodable {
        struct Standings: Decodable { let standings: [Lossy<Entry>]? }
        struct Entry: Decodable {
            struct Stat: Decodable {
                let name: String
                let value: String
            }
            let position: Int
            let teamName: String
            let teamAbbrv: String
            let logoImageUrl: String?
            let stats: [Stat]

            func stat(_ name: String) -> String { stats.first { $0.name == name }?.value ?? "–" }
        }
        let standingsForLeague: Standings?
    }

    private struct ScheduleDTO: Decodable {
        let previous, current, next: MatchListDTO?
        let a, b, c, d: TeamListDTO?

        var matches: [Match] {
            var logos: [String: URL] = [:]
            for team in [a, b, c, d].flatMap({ $0?.all ?? [] }) {
                guard let code = team.abbrv, logos[code] == nil else { continue }
                logos[code] = team.logo
                logos[womensPrefix + code] = team.logo
            }
            return [previous, current, next]
                .flatMap { $0?.matches ?? [] }
                .compactMap { $0.value?.match(logos: logos) }
                .filter { Superettan.covers(leagueSlug: $0.leagueSlug) }
        }
    }

    private struct EventDTO: Decodable {
        let type: String?
        let goalType: String?
        let gameTime: Int?
        let minuteWithStoppageTime: String?
        let playerName: String?
        /// The side the goal counts for, also for own goals.
        let byHomeTeam: Bool?
    }

    private struct MatchDTO: Decodable {
        struct Response: Decodable {
            struct Details: Decodable { let match: MatchDTO? }
            let match: Details?
        }

        let id: Int
        let startDate: String
        let status: String
        let period: String?
        let leagueName: String?
        let configLeagueName: String
        let configSeasonStartYear: Int?
        let homeTeamName: String
        let homeTeamAbbrv: String
        let homeTeamScore: Int
        let homeTeamLogo: String?
        let visitingTeamName: String
        let visitingTeamAbbrv: String
        let visitingTeamScore: Int
        let visitingTeamLogo: String?
        let matchMinuteWithStoppageTime: String?
        let matchEvents: [Lossy<EventDTO>]?

        func match(logos: [String: URL]) -> Match? {
            guard let kickoff = Superettan.date(from: startDate) else { return nil }
            let phase = self.phase
            let showScore = phase == .live || phase == .finished
            let home = Superettan.team(
                name: homeTeamName, code: homeTeamAbbrv,
                logo: homeTeamLogo.flatMap { URL(string: $0) } ?? logos[homeTeamAbbrv]
            )
            let away = Superettan.team(
                name: visitingTeamName, code: visitingTeamAbbrv,
                logo: visitingTeamLogo.flatMap { URL(string: $0) } ?? logos[visitingTeamAbbrv]
            )
            let clock = Superettan.swedishCalendar.dateComponents([.hour, .minute], from: kickoff)
            return Match(
                id: "\(Superettan.idPrefix)\(id)",
                kickoff: kickoff,
                // No match starts at midnight; it means only the date is set.
                timeConfirmed: !(clock.hour == 0 && clock.minute == 0),
                leagueSlug: configLeagueName,
                // The feed gives both cups the same name.
                leagueName: LeagueGroup.leagueName(slug: configLeagueName) ?? leagueName ?? "",
                season: configSeasonStartYear,
                home: Side(team: home, score: showScore ? homeTeamScore : nil, shootout: nil),
                away: Side(team: away, score: showScore ? visitingTeamScore : nil, shootout: nil),
                phase: phase,
                statusText: statusText,
                goals: goals(homeID: home.id, awayID: away.id),
                link: page
            )
        }

        private var phase: MatchPhase {
            switch status {
            case "ONGOING", "INTERRUPTED": return .live
            case "FINISHED": return .finished
            case "POSTPONED", "CANCELED": return .off
            default: return .upcoming
            }
        }

        private var statusText: String {
            switch status {
            case "POSTPONED": return "Postponed"
            case "CANCELED": return "Canceled"
            case "INTERRUPTED": return "Paused"
            case "FINISHED": return "FT"
            case "ONGOING":
                if period == "PERIOD_PENALTIES" { return "Pens" }
                guard let minute = matchMinuteWithStoppageTime, !minute.isEmpty else { return "Live" }
                return minute.last?.isNumber == true ? minute + "'" : minute
            default: return ""
            }
        }

        private func goals(homeID: String, awayID: String) -> [Goal] {
            (matchEvents ?? [])
                .compactMap { $0.value }
                .filter { $0.type == "GOAL" }
                .sorted { ($0.gameTime ?? 0) < ($1.gameTime ?? 0) }
                .map { event in
                    let notes = ["own goal": "og", "penalty": "pen"]
                    return Goal(
                        teamID: event.byHomeTeam == true ? homeID : awayID,
                        minute: event.minuteWithStoppageTime ?? "",
                        scorer: event.playerName ?? "Goal",
                        note: event.goalType.flatMap { notes[$0] }
                    )
                }
        }

        /// The site has no pages for cup matches. The last part of the address can be anything.
        private var page: URL? {
            guard configLeagueName == Superettan.leagueSlug, let season = configSeasonStartYear else { return nil }
            return URL(string: "https://superettan.se/matcher/\(season)/\(id)/match")
        }
    }

    private static func team(name: String, code: String, logo: URL?) -> Team {
        // Lower-league cup opponents have no code.
        var abbreviation = code.isEmpty ? String(name.prefix(3)).uppercased() : code
        if abbreviation.count > 4, abbreviation.hasPrefix(womensPrefix) { abbreviation.removeFirst(womensPrefix.count) }
        return Team(
            id: espnIDsByCode[code] ?? idPrefix + (code.isEmpty ? name : code),
            name: name,
            shortName: name,
            abbreviation: abbreviation,
            logo: logo
        )
    }
}
