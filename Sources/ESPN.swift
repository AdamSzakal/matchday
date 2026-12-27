import Foundation

/// Client for ESPN's public score feed. No key or account is needed, but the
/// feed is undocumented, so every field that isn't essential is optional.
enum ESPN {
    private static let base = "https://site.api.espn.com/apis/site/v2/sports/"
    private static let tableBase = "https://site.api.espn.com/apis/v2/sports/"

    static let nhlSlug = "nhl"
    /// ESPN numbers teams per sport, so other sports' IDs would clash with football ones.
    private static let nhlPrefix = "nhl:"

    /// Rugby slugs hold ESPN's whole path: "rugby/267979" for union, "rugby-league/3" for league.
    enum RugbyCode: String, CaseIterable {
        case union = "rugby"
        case league = "rugby-league"

        var idPrefix: String { rawValue + ":" }

        /// The scoreboard with every competition. League has only one, the NRL.
        fileprivate var allMatches: String { self == .union ? "rugby/all" : "rugby-league/3" }

        init?(leagueSlug: String) {
            guard let slash = leagueSlug.firstIndex(of: "/") else { return nil }
            self.init(rawValue: String(leagueSlug[..<slash]))
        }
    }

    private static func path(_ slug: String) -> String {
        if slug == nhlSlug { return "hockey/nhl" }
        return RugbyCode(leagueSlug: slug) == nil ? "soccer/\(slug)" : slug
    }

    private static func idPrefix(_ slug: String) -> String {
        slug == nhlSlug ? nhlPrefix : RugbyCode(leagueSlug: slug)?.idPrefix ?? ""
    }

    /// Fixtures and results for one team, across every competition it plays in.
    static func schedule(teamID: String) async throws -> [Match] {
        if teamID.hasPrefix(nhlPrefix) {
            // Has both the results and the fixtures of the season.
            let path = "hockey/nhl/teams/\(teamID.dropFirst(nhlPrefix.count))/schedule"
            return try await get(path, [:], as: EventsDTO.self)
                .matches(defaultSlug: nhlSlug, idPrefix: nhlPrefix)
        }

        let path = "soccer/all/teams/\(teamID)/schedule"
        async let fixtures = get(path, ["fixture": "true"], as: EventsDTO.self)
        async let results = get(path, [:], as: EventsDTO.self)
        let upcoming = try await fixtures
        var played = try await results

        // Between seasons the results list is empty, so use last season's.
        if (played.events ?? []).isEmpty, let year = played.season?.year {
            if let previous = try? await get(path, ["season": String(year - 1)], as: EventsDTO.self) {
                played = previous
            }
        }
        return upcoming.matches(defaultSlug: nil) + played.matches(defaultSlug: nil)
    }

    /// A whole league, from last month to the month after next.
    static func leagueSchedule(_ slug: String) async throws -> [Match] {
        try await monthly(-1...2) { try await matches(league: slug, dates: $0) }
    }

    /// Current scores for one league on one day, as given by `day(of:)`. NHL games come without scorers.
    static func scoreboard(league slug: String, day: String) async throws -> [Match] {
        try await matches(league: slug, dates: day)
    }

    private static func matches(league slug: String, dates: String) async throws -> [Match] {
        try await get("\(path(slug))/scoreboard", ["dates": dates, "limit": "1000"], as: EventsDTO.self)
            .matches(defaultSlug: slug, idPrefix: idPrefix(slug))
    }

    /// Loads month by month, because the feed silently drops matches from longer lists.
    private static func monthly(
        _ months: ClosedRange<Int>, load: @escaping @Sendable (String) async throws -> [Match]
    ) async throws -> [Match] {
        let now = Date()
        let dates = months
            .compactMap { easternCalendar.date(byAdding: .month, value: $0, to: now) }
            .map { String(easternDayFormatter.string(from: $0).prefix(6)) }
        return try await withThrowingTaskGroup(of: [Match].self) { group in
            for month in dates { group.addTask { try await load(month) } }
            var found: [Match] = []
            for try await matches in group { found += matches }
            return found
        }
    }

    /// The day ESPN files a match under, in US Eastern time. Its scoreboards reject date ranges.
    static func day(of date: Date) -> String { easternDayFormatter.string(from: date) }

    /// The scorers of an NHL game. They are in a larger feed than the score, so only load them when it has moved.
    static func nhlGoals(_ match: Match) async throws -> [Goal] {
        let event = String(match.id.dropFirst(nhlPrefix.count))
        let summary = try await get("hockey/nhl/summary", ["event": event], as: SummaryDTO.self)
        return (summary.plays ?? []).compactMap { $0.value?.goal(idPrefix: nhlPrefix) }
    }

    /// Fixtures and results for rugby teams, which have no schedules of their own in the feed.
    static func rugbySchedule(_ code: RugbyCode, teamIDs: Set<String>) async throws -> [Match] {
        try await monthly(-6...11) { try await matches(league: code.allMatches, dates: $0) }
            .filter { $0.involves(teamIDs) }
    }

    /// The latest season that has started.
    static func table(league slug: String) async throws -> LeagueTable? {
        let path = "\(path(slug))/standings"
        let latest = try await get(path, [:], as: TableDTO.self, base: tableBase)
        guard let year = latest.year else { return nil }
        // Some tables stopped being updated years ago.
        guard year >= Calendar.current.component(.year, from: Date()) - 2 else { return nil }
        if !latest.hasStarted,
           let previous = try? await get(path, ["season": String(year - 1)], as: TableDTO.self, base: tableBase),
           previous.hasStarted {
            return previous.table(slug: slug, idPrefix: idPrefix(slug))
        }
        return latest.table(slug: slug, idPrefix: idPrefix(slug))
    }

    static func teams(in slug: String) async throws -> [Team] {
        let list = try await get("\(path(slug))/teams", [:], as: TeamListDTO.self)
        let entries = list.sports.first?.leagues.first?.teams ?? []
        return entries
            .compactMap { $0.value?.team.team(idPrefix: idPrefix(slug)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func get<T: Decodable>(
        _ path: String,
        _ query: [String: String],
        as type: T.Type,
        base: String = base
    ) async throws -> T {
        guard var parts = URLComponents(string: base + path) else { throw URLError(.badURL) }
        if !query.isEmpty {
            parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = parts.url else { throw URLError(.badURL) }
        let data = try await Web.data(for: URLRequest(url: url))
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Dates

    private static let easternCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }()

    private static let easternDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = easternCalendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = easternCalendar.timeZone
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    /// The feed writes "2026-12-27T19:00Z", without seconds.
    private static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mmX"
        return f
    }()

    static func date(from text: String) -> Date? {
        shortDate.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

// MARK: - Feed format

/// Decodes to nil instead of throwing, so one odd entry can't sink a whole list.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// A score is a plain string on scoreboards ("2") and an object on team
/// schedules ({"value": 2.0, "displayValue": "2"}).
struct ScoreDTO: Decodable {
    let value: Int?
    let shootout: Int?

    private enum Keys: String, CodingKey {
        case value, displayValue, shootoutScore
    }

    init(from decoder: Decoder) throws {
        if let object = try? decoder.container(keyedBy: Keys.self) {
            if let number = try? object.decode(Double.self, forKey: .value) {
                value = Int(number)
            } else if let text = try? object.decode(String.self, forKey: .displayValue) {
                value = Int(text)
            } else {
                value = nil
            }
            if let number = try? object.decode(Double.self, forKey: .shootoutScore) {
                shootout = Int(number)
            } else {
                shootout = nil
            }
            return
        }
        shootout = nil
        let single = try decoder.singleValueContainer()
        if let text = try? single.decode(String.self) {
            value = Int(text)
        } else if let number = try? single.decode(Double.self) {
            value = Int(number)
        } else {
            value = nil
        }
    }
}

struct EventsDTO: Decodable {
    let events: [Lossy<EventDTO>]?
    let season: SeasonDTO?
    let leagues: [LeagueDTO]?

    func matches(defaultSlug: String?, idPrefix: String = "") -> [Match] {
        let leagueName = leagues?.first?.displayName
        return (events ?? []).compactMap {
            $0.value?.match(defaultSlug: defaultSlug, defaultLeagueName: leagueName, idPrefix: idPrefix)
        }
    }
}

struct SeasonDTO: Decodable {
    let year: Int?
}

struct LeagueDTO: Decodable {
    let slug: String?
    let name: String?
    let shortName: String?
    let abbreviation: String?

    var displayName: String? { shortName ?? abbreviation ?? name }
}

struct EventDTO: Decodable {
    let id: String
    let date: String
    let timeValid: Bool?
    let status: StatusDTO?
    let competitions: [CompetitionDTO]
    let league: LeagueDTO?
    let links: [Lossy<LinkDTO>]?

    func match(defaultSlug: String?, defaultLeagueName: String?, idPrefix: String) -> Match? {
        guard
            let game = competitions.first,
            let kickoff = ESPN.date(from: date),
            var slug = league?.slug ?? defaultSlug,
            let home = game.competitors.first(where: { $0.homeAway == "home" }),
            let away = game.competitors.first(where: { $0.homeAway == "away" })
        else { return nil }

        let status = game.status ?? self.status
        let phase = status?.phase ?? .upcoming
        let showScore = phase == .live || phase == .finished
        let page = (links ?? []).compactMap { $0.value?.href }.first
        let sport = Feeds.sport(leagueSlug: slug)
        // Rugby matches only name their competition in the link: …/gameId/604652/league/267979
        if ESPN.RugbyCode(leagueSlug: slug) == .union,
           let id = page?.components(separatedBy: "/league/").dropFirst().first {
            slug = "rugby/\(id)"
        }
        let name = LeagueGroup.leagueName(slug: slug) ?? (sport == .football ? nil : sport.rawValue)
        let statusText: String?
        switch sport {
        case .football: statusText = status?.text
        case .hockey: statusText = status?.hockeyText
        case .rugby: statusText = status?.rugbyText
        }

        return Match(
            id: idPrefix + id,
            kickoff: kickoff,
            timeConfirmed: game.timeValid ?? timeValid ?? true,
            leagueSlug: slug,
            leagueName: name ?? league?.displayName ?? defaultLeagueName ?? "",
            season: nil,
            home: home.side(showScore: showScore, idPrefix: idPrefix),
            away: away.side(showScore: showScore, idPrefix: idPrefix),
            phase: phase,
            statusText: statusText ?? "",
            goals: (game.details ?? []).compactMap {
                sport == .rugby ? $0.value?.rugbyTry(idPrefix: idPrefix) : $0.value?.goal
            },
            link: page.flatMap { URL(string: $0) }
        )
    }
}

struct LinkDTO: Decodable {
    let href: String?
}

struct CompetitionDTO: Decodable {
    let timeValid: Bool?
    let status: StatusDTO?
    let competitors: [CompetitorDTO]
    let details: [Lossy<DetailDTO>]?
}

struct CompetitorDTO: Decodable {
    let homeAway: String?
    let team: TeamDTO
    let score: ScoreDTO?
    let shootoutScore: ScoreDTO?

    func side(showScore: Bool, idPrefix: String) -> Side {
        Side(
            team: team.team(idPrefix: idPrefix),
            score: showScore ? (score?.value ?? 0) : nil,
            shootout: showScore ? (shootoutScore?.value ?? score?.shootout) : nil
        )
    }
}

struct TeamDTO: Decodable {
    let id: String?
    let displayName: String?
    let shortDisplayName: String?
    let abbreviation: String?
    let logo: String?
    let logos: [Lossy<LinkDTO>]?
    let color: String?
    let alternateColor: String?

    func team(idPrefix: String) -> Team {
        let name = displayName ?? shortDisplayName ?? "TBD"
        let logoText = logo ?? (logos ?? []).compactMap { $0.value?.href }.first
        return Team(
            id: id.map { idPrefix + $0 } ?? "",
            name: name,
            shortName: shortDisplayName ?? name,
            abbreviation: abbreviation ?? String(name.prefix(3)).uppercased(),
            logo: logoText.flatMap { URL(string: $0) },
            colors: [color, alternateColor].compactMap { $0 }
        )
    }
}

struct StatusDTO: Decodable {
    struct Kind: Decodable {
        let name: String?
        let state: String?
        let description: String?
        let shortDetail: String?
    }

    let displayClock: String?
    let period: Int?
    let type: Kind?

    private var name: String { type?.name ?? "" }

    var phase: MatchPhase {
        for word in ["POSTPONED", "CANCELED", "CANCELLED", "ABANDONED"] where name.contains(word) {
            return .off
        }
        switch type?.state {
        case "in": return .live
        case "post": return .finished
        default: return .upcoming
        }
    }

    var text: String {
        switch phase {
        case .upcoming:
            return ""
        case .off:
            return type?.description ?? "Off"
        case .finished:
            return type?.shortDetail ?? "FT"
        case .live:
            if name.contains("HALFTIME") { return "HT" }
            if name.contains("SHOOTOUT") { return "Pens" }
            if let clock = displayClock, !clock.isEmpty { return clock }
            return type?.shortDetail ?? "Live"
        }
    }
}

extension StatusDTO {
    var rugbyText: String {
        // The clock often stays at 1' for the whole match, so name the half instead.
        guard phase == .live, text == "1'", let period = period else { return text }
        return period > 2 ? "Extra time" : period == 2 ? "2nd half" : "1st half"
    }

    var hockeyText: String {
        switch phase {
        case .upcoming, .off: return text
        case .finished: return type?.shortDetail ?? "Final"
        case .live:
            let name = type?.name ?? ""
            if name.contains("SHOOTOUT") { return "SO" }
            if name.contains("END_PERIOD") || name.contains("END_OF_PERIOD") || name.contains("INTERMISSION") {
                return "Break"
            }
            guard let period = period, let clock = displayClock, !clock.isEmpty else {
                return type?.shortDetail ?? "Live"
            }
            return (period > 3 ? "OT " : "P\(period) ") + clock
        }
    }
}

/// NHL play-by-play.
struct SummaryDTO: Decodable {
    struct Play: Decodable {
        struct Period: Decodable { let number: Int? }
        struct Clock: Decodable { let displayValue: String? }
        struct TeamRef: Decodable { let id: String? }
        struct Strength: Decodable { let abbreviation: String? }
        struct Participant: Decodable {
            struct Athlete: Decodable {
                let shortName: String?
                let displayName: String?
            }
            let athlete: Athlete?
            let type: String?
        }

        let scoringPlay: Bool?
        let period: Period?
        let clock: Clock?
        let team: TeamRef?
        let strength: Strength?
        let participants: [Lossy<Participant>]?

        func goal(idPrefix: String) -> Goal? {
            guard scoringPlay == true, let teamID = team?.id else { return nil }
            let number = period?.number ?? 1
            let time = clock?.displayValue ?? ""
            // The goal that decides a shootout is listed in period 5 at 0:00.
            if number > 4 && time == "0:00" { return nil }
            let scorer = (participants ?? []).compactMap { $0.value }.first { $0.type == "scorer" }?.athlete
            return Goal(
                teamID: idPrefix + teamID,
                minute: "P\(number) \(time)",
                scorer: scorer?.shortName ?? scorer?.displayName ?? "Goal",
                note: strength?.abbreviation == "power-play" ? "pp" : nil
            )
        }
    }

    let plays: [Lossy<Play>]?
}

struct DetailDTO: Decodable {
    struct Kind: Decodable { let text: String? }
    struct Clock: Decodable { let displayValue: String? }
    struct TeamRef: Decodable { let id: String? }
    struct Athlete: Decodable {
        let shortName: String?
        let displayName: String?
    }

    let type: Kind?
    let clock: Clock?
    let team: TeamRef?
    let scoringPlay: Bool?
    let ownGoal: Bool?
    let penaltyKick: Bool?
    let shootout: Bool?
    let athletesInvolved: [Lossy<Athlete>]?

    func rugbyTry(idPrefix: String) -> Goal? {
        guard let kind = type?.text?.lowercased(), ["try", "penalty try"].contains(kind), let teamID = team?.id else {
            return nil
        }
        let scorer = athletesInvolved?.first?.value
        return Goal(
            teamID: idPrefix + teamID,
            minute: clock?.displayValue ?? "",
            scorer: scorer?.shortName ?? scorer?.displayName ?? kind.capitalized,
            note: nil
        )
    }

    var goal: Goal? {
        guard scoringPlay == true, shootout != true, let teamID = team?.id else { return nil }
        let scorer = athletesInvolved?.first?.value
        var note: String?
        if ownGoal == true { note = "og" } else if penaltyKick == true { note = "pen" }
        return Goal(
            teamID: teamID,
            minute: clock?.displayValue ?? "",
            scorer: scorer?.shortName ?? scorer?.displayName ?? "Goal",
            note: note
        )
    }
}

struct TeamListDTO: Decodable {
    struct Sport: Decodable { let leagues: [LeagueEntry] }
    struct LeagueEntry: Decodable { let teams: [Lossy<Entry>]? }
    struct Entry: Decodable { let team: TeamDTO }

    let sports: [Sport]
}

/// Standings are nested: a league can have groups or conferences below it.
struct TableDTO: Decodable {
    struct Standings: Decodable {
        let season: Int?
        let seasonDisplayName: String?
        let entries: [Lossy<Entry>]?
    }

    struct Entry: Decodable {
        struct Stat: Decodable {
            let name: String?
            let displayValue: String?
        }
        let team: TeamDTO
        let stats: [Lossy<Stat>]

        func stat(_ names: String...) -> String? {
            for name in names {
                if let found = stats.first(where: { $0.value?.name == name })?.value?.displayValue { return found }
            }
            return nil
        }
    }

    let name: String?
    let standings: Standings?
    let children: [TableDTO]?

    /// This level and those below that have teams.
    private var groups: [(name: String, standings: Standings)] {
        let own = standings.flatMap { ($0.entries ?? []).isEmpty ? nil : [(name ?? "", $0)] } ?? []
        return own + (children ?? []).flatMap { $0.groups }
    }

    var year: Int? { groups.first?.standings.season }

    var hasStarted: Bool {
        groups.contains { group in
            (group.standings.entries ?? []).contains { ($0.value?.stat("gamesPlayed") ?? "0") != "0" }
        }
    }

    func table(slug: String, idPrefix: String) -> LeagueTable? {
        let groups = self.groups
        guard let first = groups.first else { return nil }
        let isHockey = slug == ESPN.nhlSlug
        return LeagueTable(
            // Football adds the league's name: "2026-27 English Premier League".
            season: first.standings.seasonDisplayName?.components(separatedBy: " ").first ?? "",
            columns: isHockey
                ? [
                    LeagueTable.played, LeagueTable.won, LeagueTable.lost, LeagueTable.overtimeLost,
                    LeagueTable.difference, LeagueTable.points
                ] : LeagueTable.standardColumns,
            groups: groups.map { group in
                let entries = (group.standings.entries ?? []).compactMap { $0.value }
                let ranked = entries.enumerated().map { index, entry in
                    (rank: entry.stat("rank", "playoffSeed").flatMap { Int($0) } ?? index + 1, entry: entry)
                }
                let rows = ranked.sorted { $0.rank < $1.rank }.map { item -> LeagueTable.Row in
                    let entry = item.entry
                    let middle = isHockey
                        ? [entry.stat("losses"), entry.stat("otLosses")]
                        : [entry.stat("ties", "gamesDrawn"), entry.stat("losses", "gamesLost")]
                    let values = [entry.stat("gamesPlayed"), entry.stat("wins", "gamesWon")] + middle
                        + [entry.stat("pointDifferential", "pointsDifference"), entry.stat("points")]
                    return LeagueTable.Row(
                        position: item.rank, team: entry.team.team(idPrefix: idPrefix), values: values.map { $0 ?? "–" }
                    )
                }
                return LeagueTable.Group(name: groups.count > 1 ? group.name : "", rows: rows)
            }
        )
    }
}
