import Foundation

/// A session of a race weekend, or a whole rally. Unlike a match, it has an order instead of two sides and a score.
struct RaceSession: Hashable, Identifiable {
    enum Kind {
        case qualifying, sprint, race, rally
    }

    struct Entrant: Hashable {
        let position: Int
        /// A driver, or in endurance racing a car: "#38 Cadillac Hertz Team JOTA".
        let name: String
        /// "M. Verstappen"
        let shortName: String
        var flag: URL? = nil
        /// The gap to the winner, if the feed has it.
        var gap = ""
    }

    let id: String
    let leagueSlug: String
    /// "Abu Dhabi GP"
    let event: String
    let kind: Kind
    /// "Qualifying", "Race"…
    let title: String
    var start: Date
    /// The last day of a rally.
    var end: Date? = nil
    /// False when only the date is known.
    var timeConfirmed = true
    /// Never live, as a session stays in the calendar until it is over.
    var phase: MatchPhase
    /// "Postponed" or "Canceled", if it is off.
    var statusText = ""
    /// The first three, once there is a result.
    var order: [Entrant] = []
    /// True if the result didn't load, unlike when there is none yet.
    var lacksResult = false
    var link: URL?

    var leagueName: String { LeagueGroup.leagueName(slug: leagueSlug) ?? "" }

    /// What it is listed under. One that has started is there today, and the result of a rally is on its last day.
    var day: Date {
        switch phase {
        case .finished: return end ?? start
        case .off: return start
        case .upcoming, .live: return max(start, Calendar.current.startOfDay(for: Date()))
        }
    }

    var startTime: String { timeConfirmed ? start.formatted(date: .omitted, time: .shortened) : "TBC" }

    mutating func loadOrder(_ load: @Sendable () async throws -> [Entrant]) async {
        do {
            order = try await RacingCache.shared.order(id, load: load)
        } catch let error as URLError where error.code == .fileDoesNotExist {
            // It isn't out.
        } catch {
            // What can't be read won't be any better the next time.
            lacksResult = error is URLError
        }
    }
}

/// Picks the feed that covers a motorsport series.
enum Racing {
    private static let prefix = "racing/"
    static let motoGPSlug = prefix + "motogp"
    static let wecSlug = prefix + "wec"
    static let wrcSlug = prefix + "wrc"

    static func covers(leagueSlug: String) -> Bool { leagueSlug.hasPrefix(prefix) }

    /// The season's calendar, with the results since the start of last month.
    static func schedule(_ slug: String) async throws -> [RaceSession] {
        let sessions: [RaceSession]
        switch slug {
        case motoGPSlug: sessions = try await MotoGP.schedule()
        case wecSlug: sessions = try await WEC.schedule()
        case wrcSlug: sessions = try await WRC.schedule()
        default: sessions = try await ESPNRacing.schedule(slug)
        }
        return sessions.filter { isRecent($0.end ?? $0.start) }
    }

    static func table(_ slug: String) async throws -> LeagueTable? {
        switch slug {
        case motoGPSlug: return try await MotoGP.table()
        case wecSlug: return try await WEC.table()
        case wrcSlug: return try await WRC.table()
        default: return try await ESPNRacing.table(slug)
        }
    }

    // MARK: Shared by the feeds

    /// Wider than in other sports, as NASCAR's leaders have thousands.
    static let points = LeagueTable.Column(title: "Pts", meaning: "Points", width: 40)

    private static var oldest: Date {
        let calendar = Calendar.current
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: Date()) ?? Date()
        return calendar.dateInterval(of: .month, for: lastMonth)?.start ?? lastMonth
    }

    static func isRecent(_ date: Date) -> Bool { date >= oldest }

    /// The seasons to load. Next year's calendars come out in the autumn.
    static var years: [Int] {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.dateComponents([.year, .month], from: Date())
        guard let year = now.year, let month = now.month else { return [] }
        return Array(calendar.component(.year, from: oldest)...(month >= 9 ? year + 1 : year))
    }

    /// Loads all at once, and leaves out those that fail.
    static func each<Item: Sendable, Result: Sendable>(
        _ items: [Item], load: @escaping @Sendable (Item) async throws -> Result
    ) async -> [Result] {
        await withTaskGroup(of: Result?.self) { group in
            for item in items { group.addTask { try? await load(item) } }
            var results: [Result] = []
            for await result in group { if let result = result { results.append(result) } }
            return results
        }
    }

    /// "Max Verstappen" becomes "M. Verstappen".
    static func shortened(_ name: String) -> String {
        guard let first = name.first, let space = name.firstIndex(of: " ") else { return name }
        return "\(first).\(name[space...])"
    }

    /// ESPN has flags for all, named by the codes that the Olympics use.
    static func flag(_ code: String) -> URL? {
        URL(string: "https://a.espncdn.com/i/teamlogos/countries/500/\(code.lowercased()).png")
    }

    /// A table row for a driver or a team, which shows like a football team's.
    static func row(_ position: Int, _ name: String, shortName: String? = nil, flag: URL? = nil, values: [String]) -> LeagueTable.Row {
        let team = Team(id: prefix + name, name: name, shortName: shortName ?? name, abbreviation: "", logo: flag)
        return LeagueTable.Row(position: position, team: team, values: values)
    }
}

/// Keeps what rarely changes, as some of the racing feeds send a megabyte at a time.
actor RacingCache {
    static let shared = RacingCache()

    private var pages: [URL: (request: Task<Data, Error>, startedAt: Date)] = [:]
    private var orders: [String: (order: [RaceSession.Entrant], loadedAt: Date)] = [:]

    /// Those who ask for the same page at the same time share one request.
    func data(_ url: URL, maxAge: TimeInterval) async throws -> Data {
        if let page = pages[url], -page.startedAt.timeIntervalSinceNow < maxAge { return try await page.request.value }
        let request = Task { try await Web.data(for: URLRequest(url: url)) }
        pages[url] = (request, Date())
        do {
            return try await request.value
        } catch {
            pages[url] = nil
            throw error
        }
    }

    /// The first three of a session that is over. Loaded again after a day, as there can be penalties.
    func order(
        _ id: String, load: @Sendable () async throws -> [RaceSession.Entrant]
    ) async throws -> [RaceSession.Entrant] {
        if let saved = orders[id], -saved.loadedAt.timeIntervalSinceNow < 24 * 3600 { return saved.order }
        let order = Array(try await load().prefix(3))
        if !order.isEmpty { orders[id] = (order, Date()) }
        return order
    }
}
