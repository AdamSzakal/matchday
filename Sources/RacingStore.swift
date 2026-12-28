import Foundation

/// The races of the motorsport series that the user follows. The main store says when to load the calendars.
@MainActor
final class RacingStore: ObservableObject {
    static let shared = RacingStore()

    enum Alert {
        case start, result
    }

    @Published private var sessions: [String: RaceSession] = [:]
    /// Set by the main store. True if the user wants to hear about the series, or about this in particular.
    var notifies: (_ leagueSlug: String, _ alert: Alert?) -> Bool = { _, _ in false }

    /// Series that didn't load, or that lack a result.
    private var failed = Set<String>()
    private var followed = Set<String>()
    private var loadedAt: [String: Date] = [:]
    private var triedAt = Date.distantPast
    private var soughtResultsAt = Date.distantPast
    private var announcedStarts = Set<String>()
    private let openedAt = Date()

    private let hour: TimeInterval = 3600

    // MARK: What the views show

    /// Includes what has started, until it is over.
    var upcoming: [RaceSession] {
        let now = Date()
        let today = Calendar.current.startOfDay(for: now)
        return sessions.values
            .filter { session in
                switch session.phase {
                case .upcoming, .live: return (session.end ?? session.start) > now.addingTimeInterval(-24 * hour)
                case .off: return session.start >= today
                case .finished: return false
                }
            }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// The latest first. One that never got a result was probably called off.
    var finished: [RaceSession] {
        sessions.values
            .filter { $0.phase == .finished && (!$0.order.isEmpty || -$0.day.timeIntervalSinceNow < 3 * 24 * hour) }
            .sorted { ($0.day, $0.id) > ($1.day, $1.id) }
    }

    var hasFailed: Bool { !failed.isEmpty }

    /// The next session that has a time, if its series sends notifications.
    var next: RaceSession? {
        let now = Date()
        return upcoming.first {
            $0.phase == .upcoming && $0.timeConfirmed && $0.start > now && notifies($0.leagueSlug, nil)
        }
    }

    /// True while the app shouldn't be slowed down, so that it can tell about a start in time.
    var isNearStart: Bool {
        sessions.values.contains { announcesStart($0) && abs($0.start.timeIntervalSinceNow) < hour / 6 }
    }

    // MARK: Loading

    /// Loads the calendars and results, and returns the number of series that failed, also if only a result did. What
    /// failed stays as it was.
    func loadSchedules(_ slugs: [String]) async -> Int {
        followed.formUnion(slugs)
        triedAt = Date()
        // The main store can ask again after a minute, which the series that are fine can do without.
        let due = slugs.filter { -(loadedAt[$0] ?? .distantPast).timeIntervalSinceNow > hour / 12 }
        let loaded = await Racing.each(due) { (slug: $0, sessions: try await Racing.schedule($0)) }
        let complete = loaded.filter { !$0.sessions.contains { $0.lacksResult } }
        for item in complete { loadedAt[item.slug] = Date() }
        failed = failed.subtracting(complete.map { $0.slug })
            .union(Set(due).subtracting(complete.map { $0.slug })).intersection(followed)
        let new = Set(loaded.map { $0.slug })
        var merged = sessions.filter { !new.contains($0.value.leagueSlug) }
        // Some can have been removed meanwhile.
        for session in loaded.flatMap({ $0.sessions }) where followed.contains(session.leagueSlug) {
            merged[session.id] = update(session)
        }
        if merged != sessions { sessions = merged }
        return due.count - complete.count
    }

    /// Runs with the main store's tick, and returns true if it has loaded something. Tells about starts, tries what
    /// failed again every minute, and looks for results every quarter of an hour. Those of rallies take so long that they
    /// can wait for the calendar to be loaded again.
    func refresh() async -> Bool {
        announceStarts()
        var slugs = -triedAt.timeIntervalSinceNow > hour / 60 ? failed : []
        if -soughtResultsAt.timeIntervalSinceNow > hour / 4 {
            let awaited = sessions.values.filter { $0.kind != .rally && awaitsResult($0) }.map { $0.leagueSlug }
            if !awaited.isEmpty { soughtResultsAt = Date() }
            slugs.formUnion(awaited)
        }
        guard !slugs.isEmpty else { return false }
        return await loadSchedules(Array(slugs)) < slugs.count
    }

    func drop(_ leagueSlug: String) {
        followed.remove(leagueSlug)
        failed.remove(leagueSlug)
        loadedAt[leagueSlug] = nil
        sessions = sessions.filter { $0.value.leagueSlug != leagueSlug }
    }

    private func awaitsResult(_ session: RaceSession) -> Bool {
        let elapsed = -(session.end ?? session.start).timeIntervalSinceNow
        // Long enough for Le Mans, and for somebody to write down who won a rally.
        let limit = (session.kind == .rally ? 5 * 24 : 36) * hour
        return session.phase != .off && session.order.isEmpty && elapsed > 0 && elapsed < limit
    }

    /// What to keep of what is known and what has come in. It also announces new results.
    private func update(_ new: RaceSession) -> RaceSession {
        guard let old = sessions[new.id] else { return new }
        // A result can fail to load when the calendar doesn't.
        if new.order.isEmpty, !old.order.isEmpty { return old }
        if awaitsResult(old), let winner = new.order.first, notifies(new.leagueSlug, .result) {
            let others = new.order.dropFirst().map { "\($0.position) \($0.shortName)" }
            Notifier.send(
                id: "\(new.id)-result",
                title: "\(winner.name) \(new.kind == .qualifying ? "is fastest" : "wins")",
                body: (["\(new.event), \(new.leagueName) \(new.title.lowercased())"] + others).joined(separator: " · "),
                image: nil
            )
        }
        return new
    }

    // MARK: Starts

    private func announcesStart(_ session: RaceSession) -> Bool {
        (session.kind == .race || session.kind == .sprint) && session.phase == .upcoming && session.timeConfirmed
            && session.start > openedAt && notifies(session.leagueSlug, .start)
    }

    /// Goes by the calendar. Not if it is long ago, as when the Mac has been asleep.
    private func announceStarts() {
        for session in sessions.values where announcesStart(session) {
            let elapsed = -session.start.timeIntervalSinceNow
            guard elapsed >= 0, elapsed < hour / 4, announcedStarts.insert(session.id).inserted else { continue }
            Notifier.send(
                id: "\(session.id)-start", title: "\(session.title) start", body: "\(session.event), \(session.leagueName)",
                image: nil
            )
        }
    }
}
