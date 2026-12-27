import AppKit
import Combine
import Foundation

enum Page: String, CaseIterable, Identifiable {
    case matches = "Matches"
    case results = "Results"
    case teams = "Teams"
    case settings = "Settings"
    var id: String { rawValue }
}

enum MenuBarMode: String, CaseIterable, Identifiable {
    case liveAndNext = "Live score and next match"
    case liveOnly = "Live score only"
    case iconOnly = "Icon only"
    var id: String { rawValue }
}

enum LoadState {
    case idle, loading, loaded, failed
}

struct DayGroup: Identifiable {
    let day: Date
    let matches: [Match]
    var id: Date { day }
}

@MainActor
final class Store: ObservableObject {
    // MARK: Published state

    @Published var page: Page = .matches
    @Published private(set) var teams: [Team]
    @Published private(set) var matches: [String: Match] = [:]
    /// The only team to show on the Matches and Results pages, or nil for all.
    @Published var teamFilter: String?
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdated: Date?
    @Published private var scheduleError: String?
    @Published private var scoreError: String?
    @Published private var loginError: String?

    var errorMessage: String? { scoreError ?? scheduleError ?? loginError }

    @Published var leagueSlug: String {
        didSet {
            defaults.set(leagueSlug, forKey: Key.league)
            loadLeague()
        }
    }
    /// The sport of the chosen league. Choosing another one goes to its first league.
    var sport: Sport {
        get { Feeds.sport(leagueSlug: leagueSlug) }
        set {
            guard newValue != sport,
                  let first = LeagueGroup.all.first(where: { $0.sport == newValue })?.leagues.first else { return }
            search = ""
            leagueSlug = first.slug
        }
    }
    @Published private(set) var leagueTeams: [Team] = []
    @Published private(set) var leagueState: LoadState = .idle
    @Published var search = ""

    @Published var menuBarMode: MenuBarMode {
        didSet { defaults.set(menuBarMode.rawValue, forKey: Key.menuBar) }
    }
    @Published var notifyKickoff: Bool {
        didSet { defaults.set(notifyKickoff, forKey: Key.kickoff) }
    }
    @Published var notifyGoals: Bool {
        didSet { defaults.set(notifyGoals, forKey: Key.goals) }
    }
    @Published var notifyFullTime: Bool {
        didSet { defaults.set(notifyFullTime, forKey: Key.fullTime) }
    }
    @Published var launchAtLogin: Bool {
        didSet { updateLoginItem() }
    }

    // MARK: Private state

    private enum Key {
        static let teams = "teams"
        static let league = "league"
        static let menuBar = "menuBarMode"
        static let kickoff = "notifyKickoff"
        static let goals = "notifyGoals"
        static let fullTime = "notifyFullTime"
    }

    let isFirstLaunch: Bool

    private let defaults: UserDefaults
    private var loop: Task<Void, Never>?
    private var leagueTask: Task<Void, Never>?
    private var isTicking = false
    private var nextScheduleAt = Date.distantPast
    private var lastScheduleAt = Date.distantPast
    private var finishedAt: [String: Date] = [:]
    private var announced = Set<String>()
    private var activity: NSObjectProtocol?

    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 3600

    init() {
        let stored = UserDefaults.standard
        stored.register(defaults: [Key.kickoff: true, Key.goals: true, Key.fullTime: true])
        defaults = stored
        if let data = stored.data(forKey: Key.teams),
           let saved = try? JSONDecoder().decode([Team].self, from: data) {
            teams = saved
            isFirstLaunch = false
        } else {
            teams = Team.defaults
            isFirstLaunch = true
        }
        leagueSlug = stored.string(forKey: Key.league) ?? "swe.1"
        menuBarMode = MenuBarMode(rawValue: stored.string(forKey: Key.menuBar) ?? "") ?? .liveAndNext
        notifyKickoff = stored.bool(forKey: Key.kickoff)
        notifyGoals = stored.bool(forKey: Key.goals)
        notifyFullTime = stored.bool(forKey: Key.fullTime)
        launchAtLogin = LoginItem.isEnabled
        if isFirstLaunch { saveTeams() }
    }

    // MARK: What the views show

    var liveMatches: [Match] {
        matches.values
            .filter { $0.phase == .live }
            .sorted { (priority($0), $0.kickoff, $0.id) < (priority($1), $1.kickoff, $1.id) }
    }

    var upcomingMatches: [Match] {
        let cutoff = Date().addingTimeInterval(-4 * hour)
        return matches.values
            .filter { ($0.phase == .upcoming || $0.phase == .off) && $0.kickoff > cutoff }
            .sorted { ($0.kickoff, $0.id) < ($1.kickoff, $1.id) }
    }

    var finishedMatches: [Match] {
        matches.values
            .filter { $0.phase == .finished }
            .sorted { ($0.kickoff, $0.id) > ($1.kickoff, $1.id) }
    }

    func filtered(_ list: [Match]) -> [Match] {
        guard let id = teamFilter else { return list }
        return list.filter { $0.involves([id]) }
    }

    /// Groups consecutive matches played on the same day, keeping their order.
    func byDay(_ list: [Match]) -> [DayGroup] {
        var groups: [DayGroup] = []
        for match in list {
            let day = Calendar.current.startOfDay(for: match.kickoff)
            if let last = groups.last, last.day == day {
                groups[groups.count - 1] = DayGroup(day: day, matches: last.matches + [match])
            } else {
                groups.append(DayGroup(day: day, matches: [match]))
            }
        }
        return groups
    }

    var filteredLeagueTeams: [Team] {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return leagueTeams }
        return leagueTeams.filter { $0.name.localizedStandardContains(text) }
    }

    /// The match whose crests and score take the icon's place in the menu bar.
    var menuBarMatch: Match? {
        menuBarMode == .iconOnly ? nil : liveMatches.first ?? justFinished
    }

    /// Keeps the final score up for a while after the whistle.
    private var justFinished: Match? {
        let now = Date()
        return finishedMatches.first { match in
            guard let ended = finishedAt[match.id] else { return false }
            return now.timeIntervalSince(ended) < 15 * minute
        }
    }

    /// The next match, shown beside the icon on matchdays.
    var menuBarTitle: String {
        guard menuBarMode == .liveAndNext else { return "" }
        let now = Date()
        let next = upcomingMatches.first { $0.phase == .upcoming && $0.timeConfirmed }
        guard let match = next else { return "" }
        let wait = match.kickoff.timeIntervalSince(now)
        guard Calendar.current.isDateInToday(match.kickoff) || wait < 12 * hour else { return "" }
        return "\(match.home.team.abbreviation)–\(match.away.team.abbreviation)  \(match.kickoffTime)"
    }

    /// Position of the match's best-placed team in the user's list.
    private func priority(_ match: Match) -> Int {
        let index = teams.firstIndex { $0.id == match.home.team.id || $0.id == match.away.team.id }
        return index ?? Int.max
    }

    // MARK: Following teams

    func isFollowing(_ team: Team) -> Bool {
        teams.contains { $0.id == team.id }
    }

    func toggle(_ team: Team) {
        if isFollowing(team) {
            teams.removeAll { $0.id == team.id }
            if teamFilter == team.id { teamFilter = nil }
            let followed = followedIDs
            matches = matches.filter { $0.value.involves(followed) }
            saveTeams()
            updateActivity()
        } else {
            if teams.isEmpty { Notifier.requestPermission() }
            teams.append(team)
            saveTeams()
            refreshNow()
        }
    }

    func moveToTop(_ team: Team) {
        guard let index = teams.firstIndex(where: { $0.id == team.id }), index > 0 else { return }
        var reordered = teams
        reordered.remove(at: index)
        reordered.insert(team, at: 0)
        teams = reordered
        saveTeams()
    }

    private var followedIDs: Set<String> { Set(teams.map { $0.id }) }

    private func saveTeams() {
        if let data = try? JSONEncoder().encode(teams) {
            defaults.set(data, forKey: Key.teams)
        }
    }

    func loadLeagueIfNeeded() {
        if leagueState == .idle || leagueState == .failed { loadLeague() }
    }

    func loadLeague() {
        let slug = leagueSlug
        leagueTask?.cancel()
        leagueTeams = []
        leagueState = .loading
        leagueTask = Task {
            let found = try? await Feeds.teams(in: slug)
            guard !Task.isCancelled, slug == self.leagueSlug else { return }
            self.leagueTeams = found ?? []
            self.leagueState = found == nil ? .failed : .loaded
        }
    }

    // MARK: Launch at login

    private func updateLoginItem() {
        let isRegistered = LoginItem.isEnabled
        guard launchAtLogin != isRegistered else { return }
        do {
            if launchAtLogin {
                try LoginItem.enable()
            } else {
                try LoginItem.disable()
            }
            loginError = nil
        } catch {
            loginError = "Couldn't change the login item"
            launchAtLogin = isRegistered
        }
    }

    // MARK: Refreshing

    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
    }

    /// Reloads fixtures and scores right away.
    func refreshNow() {
        nextScheduleAt = .distantPast
        Task { await self.tick() }
    }

    func popoverOpened() {
        if Date().timeIntervalSince(lastScheduleAt) > 30 * minute { nextScheduleAt = .distantPast }
        Task { await self.tick() }
    }

    /// Runs every 20 seconds. Fixtures are reloaded every three hours; live
    /// scores only while one of the followed teams is playing.
    private func tick() async {
        guard !isTicking else { return }
        isTicking = true
        defer { isTicking = false }

        guard !teams.isEmpty else {
            if scheduleError != nil { scheduleError = nil }
            if scoreError != nil { scoreError = nil }
            return
        }
        repeat {
            var alsoCheck = Set<String>()
            if Date() >= nextScheduleAt {
                await refreshSchedule()
                alsoCheck = currentLeagues()
            }
            await refreshScores(alsoChecking: alsoCheck)
        } while Date() >= nextScheduleAt

        updateActivity()
        objectWillChange.send()
    }

    private func refreshSchedule() async {
        isLoading = true
        defer { isLoading = false }
        // Stays in the future unless someone asks for a refresh meanwhile.
        nextScheduleAt = .distantFuture

        var fetched: [String: Match] = [:]
        var failures = 0
        var requests = 0
        let ids = teams.map { $0.id }
        await withTaskGroup(of: [Match]?.self) { group in
            for request in Feeds.schedules(forTeamIDs: ids) {
                requests += 1
                group.addTask { try? await request() }
            }
            for await result in group {
                if let list = result {
                    for match in list { fetched[match.id] = match }
                } else {
                    failures += 1
                }
            }
        }

        let now = Date()
        var merged: [String: Match] = [:]
        for (id, incoming) in fetched {
            merged[id] = reconcile(existing: matches[id], incoming: incoming)
        }
        for (id, old) in matches where merged[id] == nil {
            let isRecent = abs(old.kickoff.timeIntervalSince(now)) < 6 * hour
            if failures > 0 || isRecent { merged[id] = old }
        }
        let followed = followedIDs
        matches = merged.filter { $0.value.involves(followed) }

        if failures < requests {
            lastUpdated = now
            lastScheduleAt = now
        }
        scheduleError = failures > 0 ? "Some fixtures couldn't be loaded" : nil
        if nextScheduleAt == .distantFuture {
            nextScheduleAt = now.addingTimeInterval(failures > 0 ? minute : 3 * hour)
        }
    }

    /// Team schedules lag behind scoreboards, so they never overwrite a match
    /// that is already under way or finished with an earlier state.
    private func reconcile(existing: Match?, incoming: Match) -> Match {
        guard let old = existing, old.phase == .live || old.phase == .finished else { return incoming }
        guard abs(old.kickoff.timeIntervalSince(incoming.kickoff)) < 24 * hour else { return incoming }
        if incoming.phase == .upcoming || incoming.phase == .live { return old }
        var result = incoming
        if result.goals.isEmpty { result.goals = old.goals }
        if old.phase == .live && result.phase == .finished {
            finishedAt[result.id] = Date()
            announce(old: old, new: result)
        }
        return result
    }

    /// Competitions a followed team plays in around now.
    private func currentLeagues() -> Set<String> {
        let now = Date()
        let nearby = matches.values.filter { abs($0.kickoff.timeIntervalSince(now)) < 14 * 24 * hour }
        return Set(nearby.map { $0.leagueSlug }.filter { !Feeds.refreshesByMatch(leagueSlug: $0) })
    }

    private func needsPolling(_ match: Match, now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(match.kickoff)
        switch match.phase {
        case .live: return elapsed < 6 * hour
        case .upcoming: return match.timeConfirmed && elapsed > -10 * minute && elapsed < 4 * hour
        case .finished, .off: return false
        }
    }

    private func refreshScores(alsoChecking extra: Set<String>) async {
        let now = Date()
        var windows: [String: (from: Date, to: Date)] = [:]
        var needed = Set<String>()
        for slug in extra { windows[slug] = (from: now, to: now) }
        var single: [Match] = []
        for match in matches.values where needsPolling(match, now: now) {
            let slug = match.leagueSlug
            if Feeds.refreshesByMatch(leagueSlug: slug) {
                single.append(match)
                continue
            }
            needed.insert(slug)
            if let current = windows[slug] {
                windows[slug] = (from: min(current.from, match.kickoff), to: max(current.to, match.kickoff))
            } else {
                windows[slug] = (from: match.kickoff, to: match.kickoff)
            }
        }

        var failed = false
        for (slug, window) in windows {
            // The feed files matches by US date, so include the day before.
            let from = window.from.addingTimeInterval(-24 * hour)
            do {
                let found = try await ESPN.scoreboard(league: slug, from: from, to: window.to)
                apply(found)
                lastUpdated = Date()
            } catch {
                if needed.contains(slug) { failed = true }
            }
        }
        for match in single {
            do {
                if let found = try await Feeds.refresh(match) { apply([found]) }
                lastUpdated = Date()
            } catch {
                failed = true
            }
        }
        scoreError = failed ? "Live scores couldn't be loaded" : nil
    }

    private func apply(_ found: [Match]) {
        let followed = followedIDs
        for var match in found where match.involves(followed) {
            let old = matches[match.id]
            if let old = old {
                if old.phase == .finished && match.phase != .finished { continue }
                match.leagueName = old.leagueName
                if match.link == nil { match.link = old.link }
            }
            guard old != match else { continue }
            if old?.phase == .live && match.phase == .finished { finishedAt[match.id] = Date() }
            announce(old: old, new: match)
            matches[match.id] = match
        }
    }

    // MARK: Notifications

    private func announce(old: Match?, new: Match) {
        guard let old = old else { return }
        let justKickedOff = old.phase == .upcoming && new.phase == .live
            && Date().timeIntervalSince(new.kickoff) < 15 * minute

        if justKickedOff && notifyKickoff {
            send(key: "kickoff", match: new, crests: [new.home.team, new.away.team], title: new.sport == .hockey ? "Face-off" : "Kick-off", body: "\(new.home.team.shortName) – \(new.away.team.shortName)")
        }

        let homeGain = (new.home.score ?? 0) - (old.home.score ?? 0)
        let awayGain = (new.away.score ?? 0) - (old.away.score ?? 0)
        let isRugby = new.sport == .rugby
        // In rugby only tries count, worth 4 or 5 points. Kicks are worth 3 at most.
        let leastGain = isRugby ? 4 : 1
        if notifyGoals, new.phase == .live, old.phase == .live || justKickedOff, max(homeGain, awayGain) >= leastGain {
            let side = homeGain >= leastGain ? new.home : new.away
            var body = new.fullScore
            // Goal details can arrive after the score, so only name a scorer when they match.
            let hasScorer = isRugby ? new.goals.count > old.goals.count : new.goals.count == new.totalGoals
            if hasScorer, let goal = new.goals.last(where: { $0.teamID == side.team.id }) {
                body += " · \(goal.scorer) \(goal.minute)"
            }
            send(
                key: "goal-\(new.home.score ?? 0)-\(new.away.score ?? 0)",
                match: new,
                crests: [side.team],
                title: "\(isRugby ? "Try" : "Goal") for \(side.team.shortName)",
                body: body
            )
        }

        if notifyFullTime, old.phase == .live, new.phase == .finished {
            send(key: "end", match: new, crests: [new.home.team, new.away.team], title: "Full time", body: new.fullScore)
        }
    }

    private func send(key: String, match: Match, crests: [Team], title: String, body: String) {
        let id = "\(match.id)-\(key)"
        guard announced.insert(id).inserted else { return }
        let image = CrestStore.shared.notificationImage(for: crests)
        Notifier.send(id: id, title: title, body: body, image: image)
    }

    // MARK: Staying awake during matches

    /// macOS slows down background apps. This keeps updates on time during a
    /// match without stopping the Mac from going to sleep.
    private func updateActivity() {
        let now = Date()
        let current = matches.values.filter { needsPolling($0, now: now) }
        let busy = !current.isEmpty
        // Starts ten minutes before kick-off, so the crests are there for the first notification.
        for match in current {
            CrestStore.shared.load(match.home.team.logo)
            CrestStore.shared.load(match.away.team.logo)
        }
        if busy && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Following a live match"
            )
        } else if !busy, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }
}
