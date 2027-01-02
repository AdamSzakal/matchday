import AppKit
import Combine
import Foundation

enum Page: String, CaseIterable, Identifiable {
    case matches = "Upcoming"
    case results = "Results"
    /// Only there for those who have added a fantasy team.
    case fantasy = "Fantasy"
    /// Behind the gear at the bottom, not a tab like the others.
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

/// What the Matches and Results pages show.
enum MatchFilter: Hashable {
    case all
    case team(String)
    case league(String)
}

struct DayGroup: Identifiable {
    let day: Date
    let matches: [Match]
    var races: [RaceSession] = []
    var id: Date { day }
}

@MainActor
final class Store: ObservableObject {
    // MARK: Published state

    @Published var page: Page = .matches {
        didSet {
            loadTablesIfNeeded()
            fantasy.isPageChosen = page == .fantasy
            if page == .settings, oldValue != .settings { pageBeforeSettings = oldValue }
        }
    }
    private var pageBeforeSettings: Page = .matches
    /// The Settings page is open for adding teams and leagues.
    @Published var isAdding = false
    @Published private(set) var teams: [Team]
    @Published private(set) var matches: [String: Match] = [:]
    @Published private(set) var leagues: [FollowedLeague]
    @Published var filter: MatchFilter = .all {
        didSet { loadTablesIfNeeded() }
    }
    /// The Results page shows league tables instead of matches.
    @Published var showsTables = false {
        didSet { loadTablesIfNeeded() }
    }
    @Published private var tables: [String: LeagueTable] = [:]
    @Published private var loadingTables = Set<String>()
    @Published private var failedTables = Set<String>()
    /// Groups of league matches that the user has opened or closed.
    @Published private var flippedGroups = Set<String>()
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdated: Date?
    @Published private var scheduleError: String?
    @Published private var scoreError: String?
    @Published private var loginError: String?
    @Published private var isBlocked = false

    /// False until the first attempt to load fixtures is over.
    var hasLoaded: Bool { lastUpdated != nil || scheduleError != nil || racing.hasFailed }
    var errorMessage: String? {
        // First, as it means that goals go unnoticed.
        isBlocked ? "Notifications are off in System Settings" : scoreError ?? scheduleError ?? racingError ?? loginError
    }
    private var racingError: String? { racing.hasFailed ? "Some races couldn't be loaded" : nil }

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
    @Published var scoreLayout: ScoreLayout {
        didSet { defaults.set(scoreLayout.rawValue, forKey: Key.scoreLayout) }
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
        static let leagues = "leagues"
        static let menuBar = "menuBarMode"
        static let scoreLayout = "scoreLayout"
        static let kickoff = "notifyKickoff"
        static let goals = "notifyGoals"
        static let fullTime = "notifyFullTime"
        static let leagueAlerts = "leagueAlertsOn"
        static let knownScores = "knownScores"
    }

    let isFirstLaunch: Bool

    private let defaults: UserDefaults
    private var loop: Task<Void, Never>?
    private var leagueTask: Task<Void, Never>?
    private var isTicking = false
    private var nextScheduleAt = Date.distantPast
    private var lastScheduleAt = Date.distantPast
    private var nextQuietPollAt = Date.distantPast
    private var tableLoadedAt: [String: Date] = [:]
    private var finishedAt: [String: Date] = [:]
    private var scoredAt: [String: Date] = [:]
    private var announced = Set<String>()
    /// The home and away score that the user knows of, for matches that are live or soon will be. Kept across restarts,
    /// so that a goal scored meanwhile isn't missed.
    private var knownScores: [String: [Int]] {
        didSet { defaults.set(knownScores, forKey: Key.knownScores) }
    }
    /// When a match got a lower score than before.
    private var takenBackAt: [String: Date] = [:]
    private var activity: NSObjectProtocol?
    private var turnTask: Task<Void, Never>?
    /// The match whose turn it is in the menu bar, when several are live. Not published, as the views don't show it.
    private var turnID: String? {
        didSet { turnChanged.send() }
    }
    let turnChanged = PassthroughSubject<Void, Never>()
    private var isPopoverOpen = false

    private let fantasy = FantasyStore.shared
    private let racing = RacingStore.shared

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
            teams = []
            isFirstLaunch = true
        }
        leagues = stored.data(forKey: Key.leagues)
            .flatMap { try? JSONDecoder().decode([FollowedLeague].self, from: $0) } ?? []
        leagueSlug = stored.string(forKey: Key.league) ?? "swe.1"
        menuBarMode = MenuBarMode(rawValue: stored.string(forKey: Key.menuBar) ?? "") ?? .liveAndNext
        scoreLayout = ScoreLayout(rawValue: stored.string(forKey: Key.scoreLayout) ?? "") ?? .names
        notifyKickoff = stored.bool(forKey: Key.kickoff)
        notifyGoals = stored.bool(forKey: Key.goals)
        notifyFullTime = stored.bool(forKey: Key.fullTime)
        launchAtLogin = LoginItem.isEnabled
        knownScores = stored.dictionary(forKey: Key.knownScores) as? [String: [Int]] ?? [:]
        if isFirstLaunch { saveTeams() }
        // Before version 1.0.7, leagues were followed without notifications, and goals went unnoticed.
        if !stored.bool(forKey: Key.leagueAlerts) {
            stored.set(true, forKey: Key.leagueAlerts)
            for index in leagues.indices { leagues[index].notifies = true }
            saveLeagues()
        }
        fantasy.alreadyAnnounces = { [weak self] home, away in self?.announcesGoals(between: home, and: away) ?? false }
        racing.notifies = { [weak self] slug, alert in
            guard let self = self, self.leagues.contains(where: { $0.slug == slug && $0.notifies }) else { return false }
            switch alert {
            case .start: return self.notifyKickoff
            case .result: return self.notifyFullTime
            case nil: return true
            }
        }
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
        switch filter {
        case .all: return list
        case .team(let id): return list.filter { $0.involves([id]) }
        case .league(let slug): return list.filter { $0.leagueSlug == slug }
        }
    }

    func filtered(_ list: [RaceSession]) -> [RaceSession] {
        switch filter {
        case .all: return list
        case .team: return []
        case .league(let slug): return list.filter { $0.leagueSlug == slug }
        }
    }

    /// True when every match shown is from one league, so there is no need to group them by league.
    var showsOneLeague: Bool {
        if case .league = filter { return true }
        return teams.isEmpty && leagues.count == 1
    }

    /// The matches of followed teams, which get full rows. None on a league's own page, where all are equal.
    func ownMatches(_ list: [Match]) -> [Match] {
        if showsOneLeague { return [] }
        let followed = followedIDs
        return list.filter { $0.involves(followed) }
    }

    /// The other matches, by league.
    func leagueMatches(_ list: [Match]) -> [(league: FollowedLeague, matches: [Match])] {
        let own = Set(ownMatches(list).map { $0.id })
        let others = Dictionary(grouping: list.filter { !own.contains($0.id) }) { $0.leagueSlug }
        return leagues.compactMap { league in others[league.slug].map { (league, $0) } }
    }

    // MARK: League tables

    /// The leagues whose tables fit the filter: followed ones first, then those that followed teams play in.
    private var tableLeagues: [String] {
        let ids: Set<String>
        var slugs: [String] = []
        switch filter {
        case .league(let slug): return [slug]
        case .team(let id): ids = [id]
        case .all:
            ids = followedIDs
            slugs = leagues.map { $0.slug }
        }
        let counts = Dictionary(grouping: matches.values.filter { $0.involves(ids) }) { $0.leagueSlug }.mapValues { $0.count }
        let others = counts.keys.filter { !slugs.contains($0) }
        return slugs + others.sorted { (-(counts[$0] ?? 0), $0) < (-(counts[$1] ?? 0), $1) }
    }

    /// Tables to show. Of a league that isn't followed, only the groups with a followed team.
    var shownTables: [(slug: String, table: LeagueTable)] {
        var ids = followedIDs
        if case .team(let id) = filter { ids = [id] }
        return tableLeagues.compactMap { slug in
            guard let table = tables[slug] else { return nil }
            if filter == .league(slug) || (filter == .all && isFollowing(league: slug)) { return (slug, table) }
            let groups = table.groups.filter { $0.rows.contains { ids.contains($0.team.id) } }
            guard !groups.isEmpty else { return nil }
            return (slug, LeagueTable(season: table.season, columns: table.columns, groups: groups))
        }
    }

    var isLoadingTables: Bool { !loadingTables.isDisjoint(with: tableLeagues) || !hasLoaded }
    var hasFailedTables: Bool { !failedTables.isDisjoint(with: tableLeagues) }

    func leagueName(slug: String) -> String {
        LeagueGroup.leagueName(slug: slug) ?? matches.values.first { $0.leagueSlug == slug }?.leagueName ?? ""
    }

    /// Tables are kept for ten minutes.
    private func loadTablesIfNeeded() {
        guard showsTables, page == .results else { return }
        let now = Date()
        for slug in tableLeagues where !loadingTables.contains(slug) {
            guard now.timeIntervalSince(tableLoadedAt[slug] ?? .distantPast) > 10 * minute else { continue }
            loadingTables.insert(slug)
            Task {
                do {
                    tables[slug] = try await Feeds.table(leagueSlug: slug)
                    failedTables.remove(slug)
                } catch {
                    failedTables.insert(slug)
                }
                tableLoadedAt[slug] = Date()
                loadingTables.remove(slug)
            }
        }
    }

    func isOpen(group: String, byDefault: Bool) -> Bool { flippedGroups.contains(group) != byDefault }

    func flip(group: String) {
        if flippedGroups.remove(group) == nil { flippedGroups.insert(group) }
    }

    /// Groups what is on the same day, keeping the order within it.
    func byDay(_ matches: [Match], _ races: [RaceSession], latestFirst: Bool = false) -> [DayGroup] {
        let calendar = Calendar.current
        let matches = Dictionary(grouping: matches) { calendar.startOfDay(for: $0.kickoff) }
        let races = Dictionary(grouping: races) { calendar.startOfDay(for: $0.day) }
        return Set(matches.keys).union(races.keys)
            .sorted { latestFirst ? $0 > $1 : $0 < $1 }
            .map { DayGroup(day: $0, matches: matches[$0] ?? [], races: races[$0] ?? []) }
    }

    var filteredLeagueTeams: [Team] {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return leagueTeams }
        return leagueTeams.filter { $0.name.localizedStandardContains(text) }
    }

    /// The matches that take turns in the menu bar.
    var menuBarMatches: [Match] {
        guard menuBarMode != .iconOnly else { return [] }
        let live = liveMatches.filter(isForMenuBar)
        let announced = live.filter(isAnnounced)
        if !announced.isEmpty { return announced }
        // Whole leagues without notifications would make for a long queue, so only the latest to score shows.
        let latest = live.max { (scoredAt[$0.id] ?? $0.kickoff) < (scoredAt[$1.id] ?? $1.kickoff) }
        return [latest ?? justFinished].compactMap { $0 }
    }

    /// The match whose crests and score take the icon's place in the menu bar.
    var menuBarMatch: Match? {
        let matches = menuBarMatches
        return matches.first { $0.id == turnID } ?? matches.first
    }

    /// Leagues without notifications only count for those who follow no team.
    private func isForMenuBar(_ match: Match) -> Bool {
        teams.isEmpty || isAnnounced(match)
    }

    private func nextTurn() {
        let ids = menuBarMatches.map { $0.id }
        guard ids.count > 1 else {
            turnTask = nil
            if turnID != nil { turnID = nil }
            return
        }
        let current = ids.firstIndex { $0 == turnID }
        // Stays put while the popover hangs from it.
        let next = isPopoverOpen ? current ?? 0 : current.map { ($0 + 1) % ids.count } ?? 0
        giveTurn(to: ids[next], seconds: 8)
    }

    /// Stays up longer than usual, as the user asked for it.
    func showNextInMenuBar() {
        let ids = menuBarMatches.map { $0.id }
        guard ids.count > 1, let current = ids.firstIndex(where: { $0 == menuBarMatch?.id }) else { return }
        giveTurn(to: ids[(current + 1) % ids.count], seconds: 20)
    }

    private func giveTurn(to id: String, seconds: UInt64) {
        if turnID != id { turnID = id }
        turnTask?.cancel()
        turnTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.nextTurn()
        }
    }

    /// Keeps the final score up for a while after the whistle.
    private var justFinished: Match? {
        let now = Date()
        // Not from `finishedMatches`, as sorting a whole season takes long and the menu bar asks for this often.
        return finishedAt
            .filter { now.timeIntervalSince($0.value) < 15 * minute }
            .compactMap { matches[$0.key] }
            .filter { $0.phase == .finished && isForMenuBar($0) }
            .max { ($0.kickoff, $0.id) < ($1.kickoff, $1.id) }
    }

    /// The next match or race, shown in place of the icon on matchdays.
    var menuBarTitle: String {
        guard menuBarMode == .liveAndNext else { return "" }
        let followed = followedIDs
        let match = upcomingMatches.first { $0.phase == .upcoming && $0.timeConfirmed && $0.involves(followed) }
        if let race = racing.next, isSoon(race.start), race.start < match?.kickoff ?? .distantFuture {
            return "\(race.leagueName) \(race.title.lowercased())  \(race.startTime)"
        }
        guard let match = match, isSoon(match.kickoff) else { return "" }
        return "\(match.home.team.abbreviation)–\(match.away.team.abbreviation)  \(match.kickoffTime)"
    }

    private func isSoon(_ date: Date) -> Bool {
        Calendar.current.isDateInToday(date) || date.timeIntervalSinceNow < 12 * hour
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
            if filter == .team(team.id) { filter = .all }
            dropUnfollowed()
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

    func isFollowing(league slug: String) -> Bool {
        leagues.contains { $0.slug == slug }
    }

    func toggleLeague(_ slug: String) {
        if isFollowing(league: slug) {
            leagues.removeAll { $0.slug == slug }
            if filter == .league(slug) { filter = .all }
            dropUnfollowed()
            racing.drop(slug)
            saveLeagues()
            updateActivity()
        } else {
            Notifier.requestPermission()
            leagues.append(FollowedLeague(slug: slug, name: LeagueGroup.leagueName(slug: slug) ?? slug))
            saveLeagues()
            refreshNow()
        }
    }

    func toggleAlerts(for league: FollowedLeague) {
        guard let index = leagues.firstIndex(where: { $0.slug == league.slug }) else { return }
        leagues[index].notifies.toggle()
        if leagues[index].notifies { Notifier.requestPermission() }
        saveLeagues()
        updateActivity()
    }

    var followsNothing: Bool { teams.isEmpty && leagues.isEmpty }

    private func isFollowed(_ match: Match) -> Bool {
        match.involves(followedIDs) || isFollowing(league: match.leagueSlug)
    }

    /// True for matches that can send notifications.
    private func isAnnounced(_ match: Match) -> Bool {
        match.involves(followedIDs) || leagues.contains { $0.slug == match.leagueSlug && $0.notifies }
    }

    /// True if goals in the match that the two teams are playing now send notifications.
    private func announcesGoals(between home: Team, and away: Team) -> Bool {
        notifyGoals && matches.values.contains {
            $0.home.team.id == home.id && $0.away.team.id == away.id && isAnnounced($0)
                && abs($0.kickoff.timeIntervalSinceNow) < 6 * hour
        }
    }

    private func dropUnfollowed() {
        matches = matches.filter { isFollowed($0.value) }
    }

    private func saveLeagues() {
        if let data = try? JSONEncoder().encode(leagues) {
            defaults.set(data, forKey: Key.leagues)
        }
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
        // A series has no teams to follow one by one.
        guard sport != .motorsport else {
            leagueState = .loaded
            return
        }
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
        tableLoadedAt = [:]
        fantasy.refreshNow()
        Task { await self.tick() }
    }

    /// Opens Settings, or goes back to the page before it.
    func toggleSettings() {
        guard page == .settings else {
            page = .settings
            return
        }
        // The fantasy team may be gone.
        page = pageBeforeSettings == .fantasy && fantasy.team == nil ? .matches : pageBeforeSettings
    }

    func popoverClosed() {
        isPopoverOpen = false
        fantasy.isPopoverOpen = false
    }

    func popoverOpened() {
        isPopoverOpen = true
        fantasy.isPopoverOpen = true
        nextQuietPollAt = .distantPast
        if Date().timeIntervalSince(lastScheduleAt) > 30 * minute { nextScheduleAt = .distantPast }
        Task { await self.tick() }
    }

    /// Runs every 20 seconds. Fixtures are reloaded every three hours; live
    /// scores only while a followed team or league is playing.
    private func tick() async {
        guard !isTicking else { return }
        isTicking = true
        defer {
            isTicking = false
            // Last, as it leaves out goals in matches that are announced here.
            fantasy.refresh()
        }

        guard !followsNothing else {
            if scheduleError != nil { scheduleError = nil }
            if scoreError != nil { scoreError = nil }
            updateActivity()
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
        if await racing.refresh() { lastUpdated = Date() }

        if isPopoverOpen { loadTablesIfNeeded() }
        rememberUpcoming()
        let blocked = await Notifier.isBlocked()
        if isBlocked != blocked { isBlocked = blocked }
        updateActivity()
        if turnTask == nil { nextTurn() }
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
        let slugs = leagues.map { $0.slug }
        let series = slugs.filter { Racing.covers(leagueSlug: $0) }
        async let failedSeries = racing.loadSchedules(series)
        await withTaskGroup(of: [Match]?.self) { group in
            for request in Feeds.schedules(forTeamIDs: ids, leagues: slugs) {
                requests += 1
                group.addTask { try? await request() }
            }
            for await result in group {
                if let list = result {
                    for match in list {
                        // A match can be in both a team's and a league's list, and only one may have the scorers.
                        if match.goals.isEmpty, let other = fetched[match.id], !other.goals.isEmpty { continue }
                        fetched[match.id] = match
                    }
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
        matches = merged.filter { isFollowed($0.value) }

        // The series that failed are tried again on their own.
        if await failures + failedSeries < requests + series.count {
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
        guard let old = existing, old.phase == .live || old.phase == .finished else {
            // Without a known score, this one can't be trusted to be the latest.
            if let old = existing, knownScores[incoming.id] != nil { announce(old: old, new: incoming) }
            return incoming
        }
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

    /// Competitions with followed matches around now.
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
        var days: [String: Set<String>] = [:]
        var needed = Set<String>()
        for slug in extra { days[slug] = [ESPN.day(of: now), ESPN.day(of: now.addingTimeInterval(-24 * hour))] }
        var single: [Match] = []
        // Leagues without notifications are checked every other minute while nobody is looking.
        let includesQuiet = isPopoverOpen || teams.isEmpty || now >= nextQuietPollAt
        if includesQuiet { nextQuietPollAt = now.addingTimeInterval(110) }
        for match in matches.values where needsPolling(match, now: now) && (includesQuiet || isAnnounced(match)) {
            let slug = match.leagueSlug
            if Feeds.refreshesByMatch(leagueSlug: slug) {
                single.append(match)
                continue
            }
            needed.insert(slug)
            days[slug, default: []].insert(ESPN.day(of: match.kickoff))
        }

        var failed = false
        for (slug, leagueDays) in days {
            for day in leagueDays {
                do {
                    apply(await withScorers(try await ESPN.scoreboard(league: slug, day: day)))
                    lastUpdated = Date()
                } catch {
                    if needed.contains(slug) { failed = true }
                }
            }
        }
        for match in single {
            do {
                if let found = try await Feeds.refresh(match, withGoals: isAnnounced(match)) { apply([found]) }
                lastUpdated = Date()
            } catch {
                failed = true
            }
        }
        scoreError = failed ? "Live scores couldn't be loaded" : nil
    }

    /// NHL scoreboards lack the scorers, so they are added to the games that show them.
    private func withScorers(_ found: [Match]) async -> [Match] {
        var result = found
        for (index, match) in found.enumerated() where match.leagueSlug == ESPN.nhlSlug && match.totalGoals > 0 {
            let known = matches[match.id]?.goals ?? []
            result[index].goals = known
            if match.totalGoals != known.count, match.involves(followedIDs) || (isAnnounced(match) && match.phase == .live),
               let goals = try? await ESPN.nhlGoals(match) {
                result[index].goals = goals
            }
        }
        return result
    }

    private func apply(_ found: [Match]) {
        for var match in found where isFollowed(match) {
            let old = matches[match.id]
            if let old = old {
                if old.phase == .finished && match.phase != .finished { continue }
                match.leagueName = old.leagueName
                if match.link == nil { match.link = old.link }
            }
            announce(old: old, new: match)
            guard old != match else { continue }
            let hasScored = old.map { $0.totalGoals != match.totalGoals } ?? false
            if old?.phase == .live && match.phase == .finished { finishedAt[match.id] = Date() }
            if hasScored { scoredAt[match.id] = Date() }
            matches[match.id] = match
            // A goal jumps the queue, and stays up a little longer. Not while the popover hangs from the score.
            let queue = menuBarMatches
            if hasScored, !isPopoverOpen, queue.count > 1, queue.contains(where: { $0.id == match.id }) {
                giveTurn(to: match.id, seconds: 20)
            }
        }
    }

    // MARK: Notifications

    /// Called for every score that comes in, also when nothing has changed.
    private func announce(old: Match?, new: Match) {
        let justKickedOff = old?.phase == .upcoming && new.phase == .live
            && Date().timeIntervalSince(new.kickoff) < 15 * minute
        let gains = countGains(old: old, new: new, startsAtZero: justKickedOff)
        guard isAnnounced(new) else { return }

        if justKickedOff && notifyKickoff {
            send(key: "kickoff", match: new, crests: [new.home.team, new.away.team], title: new.sport == .hockey ? "Face-off" : "Kick-off", body: "\(new.home.team.shortName) – \(new.away.team.shortName)")
        }

        let isRugby = new.sport == .rugby
        // In rugby only tries count, worth 4 or 5 points. Kicks are worth 3 at most.
        let leastGain = isRugby ? 4 : 1
        // The winner of a shootout gets a goal in the final score.
        let endedInShootout = new.phase == .finished && (new.statusText.contains("SO") || old?.statusText == "SO")
        for (side, gain) in zip([new.home, new.away], gains) where notifyGoals && gain >= leastGain && !endedInShootout {
            var body = new.fullScore
            // Goal details can arrive after the score, so only name a scorer when they match.
            let hasScorer = isRugby ? new.goals.count > (old?.goals.count ?? 0) : new.goals.count == new.totalGoals
            if hasScorer, let goal = new.goals.last(where: { $0.teamID == side.team.id }) {
                body += " · \(goal.scorer) \(goal.minute)"
            }
            send(
                key: "goal-\(side.team.id)-\(new.home.score ?? 0)-\(new.away.score ?? 0)",
                match: new,
                crests: [side.team],
                title: "\(isRugby ? "Try" : "Goal") for \(side.team.shortName)",
                body: body
            )
        }

        if notifyFullTime, old?.phase == .live, new.phase == .finished {
            send(key: "end", match: new, crests: [new.home.team, new.away.team], title: "Full time", body: new.fullScore)
        }
    }

    /// What the home and away team have scored since the last known score, which this updates.
    private func countGains(old: Match?, new: Match, startsAtZero: Bool) -> [Int] {
        // The goal that ends a match in overtime arrives together with the end.
        guard new.phase == .live || (new.phase == .finished && old?.phase == .live) else { return [0, 0] }
        let score = [new.home.score ?? 0, new.away.score ?? 0]
        // There is no telling when the goals were scored in a match that was already on when it was first seen.
        let known = knownScores[new.id] ?? (startsAtZero ? [0, 0] : score)
        var next = zip(score, known).map { max($0, $1) }
        if next == score {
            takenBackAt[new.id] = nil
        } else {
            // Either a goal was taken back or the feed sent an old score. Only the first one lasts.
            let since = takenBackAt[new.id] ?? Date()
            takenBackAt[new.id] = since
            if Date().timeIntervalSince(since) >= minute {
                takenBackAt[new.id] = nil
                next = score
                announced = announced.filter { !$0.hasPrefix("\(new.id)-goal") }
            }
        }
        let latest = new.phase == .live ? next : nil
        if knownScores[new.id] != latest { knownScores[new.id] = latest }
        return zip(score, known).map { max(0, $0 - $1) }
    }

    /// Notes that matches of the next day are at 0–0, so that a goal counts even if the first look at a match comes
    /// after it, for example when the Mac has been asleep. Also forgets matches that are over.
    private func rememberUpcoming() {
        var scores = knownScores.filter { id, _ in
            matches[id].map { $0.phase != .finished } ?? (scheduleError != nil)
        }
        for match in matches.values where match.phase == .upcoming && scores[match.id] == nil {
            let wait = match.kickoff.timeIntervalSinceNow
            // One that should have started may be on already, unless its score was just checked.
            if wait < 24 * hour, wait > 0 || (needsPolling(match, now: Date()) && scoreError == nil) {
                scores[match.id] = [0, 0]
            }
        }
        if scores != knownScores { knownScores = scores }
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
        let current = matches.values.filter { needsPolling($0, now: now) && (isAnnounced($0) || teams.isEmpty) }
        let busy = !current.isEmpty || fantasy.isFollowingLive || racing.isNearStart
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
