import Foundation

/// A player's row on the Fantasy page.
struct FantasyRow: Identifiable {
    let id: Int
    let name: String
    let club: Team
    /// Points, or when the match starts. Empty before the deadline.
    var value = ""
    /// What the points are for, who the club meets, or why the player may be missing.
    var note = ""
    var isCaptain = false
    var isWaiting = false
    var isDoubtful = false
}

struct FantasySection: Identifiable {
    let title: String
    var detail = ""
    var isLive = false
    let rows: [FantasyRow]
    var id: String { title }
}

/// A league's standings, counted from its teams' players.
struct FantasyTable {
    struct Row: Identifiable {
        let id: Int
        let name: String
        let rank: Int
        /// Places gained since the last gameweek.
        let move: Int
        /// Players whose match hasn't started.
        let toPlay: Int
        let points: Int
        let total: Int
    }

    let league: FantasyLeague
    let rows: [Row]
}

/// The user's fantasy team, and what its page and notifications need.
@MainActor
final class FantasyStore: ObservableObject {
    static let shared = FantasyStore()

    // MARK: Published state

    @Published private(set) var team: FantasyTeam?
    /// What the user has put in the text field in Settings.
    @Published var link = "" {
        didSet { if link != oldValue { search() } }
    }
    @Published private(set) var found: FantasyTeam?
    @Published private(set) var searchState: LoadState = .idle
    @Published var notifyGoals: Bool {
        didSet {
            defaults.set(notifyGoals, forKey: Key.goals)
            // Goals from before it was turned on are old news.
            if notifyGoals, !oldValue { known = nil }
        }
    }
    @Published var notifyDeadline: Bool {
        didSet { defaults.set(notifyDeadline, forKey: Key.deadline) }
    }
    /// The Fantasy page shows leagues instead of the team.
    @Published var showsLeagues = false {
        didSet { refresh() }
    }
    /// Nil for the one that matters now.
    @Published private var selected: Int? {
        didSet { refresh() }
    }
    @Published private(set) var season: FantasySeason?
    @Published private(set) var leagues: [FantasyLeague] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var hasFailed = false
    @Published private var clubs: [Int: Team] = [:]
    /// By gameweek.
    @Published private var rounds: [Int: Round] = [:]
    /// By gameweek and team.
    @Published private var teams: [Int: [Int: Entry]] = [:]
    /// By league.
    @Published private var entrants: [Int: [FantasyEntrant]] = [:]

    // MARK: Private state

    private struct Round {
        let fixtures: [FantasyFixture]
        let scores: [Int: FantasyScore]
        let isFinal: Bool
        var loadedAt = Date()
    }

    private struct Entry {
        /// Nil if the team wasn't in the game yet.
        let picks: FantasyPicks?
        let isFinal: Bool
        let loadedAt = Date()
    }

    /// The goals and assists that the user knows of. Kept across restarts, so that one scored meanwhile isn't missed.
    private struct Known: Codable {
        let gameweek: Int
        var counts: [Int: [Int]]
    }

    private enum Key {
        static let team = "fantasyTeam"
        static let goals = "notifyFantasyGoals"
        static let deadline = "notifyFantasyDeadline"
        static let known = "fantasyKnownGoals"
        static let notice = "fantasyDeadlineNotice"
    }

    /// Larger leagues only show the user's rank, as each team in a table takes a request.
    private static let largestTable = 20
    private static let mostEntrants = 60

    /// Set by the main store. True if the goals in the match between the two clubs are announced already.
    var alreadyAnnounces: (_ home: Team, _ away: Team) -> Bool = { _, _ in false }
    var isPopoverOpen = false {
        didSet {
            guard isPopoverOpen != oldValue else { return }
            if isPopoverOpen { refresh() } else if selected != nil { selected = nil }
        }
    }
    /// The Fantasy page is the chosen one.
    var isPageChosen = false {
        didSet { if isPageChosen != oldValue { refresh() } }
    }

    private let defaults = UserDefaults.standard
    private var task: Task<Void, Never>?
    private var needsLoad = false
    private var searchTask: Task<Void, Never>?
    private var espnTeams: [Team] = []
    private var leaguesLoadedAt = Date.distantPast
    private var isForced = false
    private var known: Known? {
        didSet { defaults.set(known.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.known) }
    }
    /// When a player got fewer goals or assists than before.
    private var takenBackAt: [Int: Date] = [:]

    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 3600

    private init() {
        defaults.register(defaults: [Key.goals: true, Key.deadline: true])
        team = defaults.data(forKey: Key.team).flatMap { try? JSONDecoder().decode(FantasyTeam.self, from: $0) }
        notifyGoals = defaults.bool(forKey: Key.goals)
        notifyDeadline = defaults.bool(forKey: Key.deadline)
        known = defaults.data(forKey: Key.known).flatMap { try? JSONDecoder().decode(Known.self, from: $0) }
    }

    // MARK: The user's team

    private func search() {
        searchTask?.cancel()
        found = nil
        guard let target = FantasyTeam.find(in: link) else {
            searchState = link.trimmingCharacters(in: .whitespaces).isEmpty ? .idle : .failed
            return
        }
        searchState = .loading
        searchTask = Task {
            // For those who type it.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let result = try? await FantasyFeed.team(target.game, id: target.id)
            guard !Task.isCancelled else { return }
            found = result?.team
            searchState = result == nil ? .failed : .loaded
        }
    }

    func add(_ new: FantasyTeam) {
        remove()
        team = new
        link = ""
        defaults.set(try? JSONEncoder().encode(new), forKey: Key.team)
        Notifier.requestPermission()
        refresh()
    }

    func remove() {
        task?.cancel()
        task = nil
        team = nil
        for key in [Key.team, Key.notice] { defaults.removeObject(forKey: key) }
        known = nil
        takenBackAt = [:]
        season = nil
        leagues = []
        clubs = [:]
        rounds = [:]
        teams = [:]
        entrants = [:]
        espnTeams = []
        leaguesLoadedAt = .distantPast
        lastUpdated = nil
        hasFailed = false
        isLoading = false
        if selected != nil { selected = nil }
    }

    // MARK: What the page shows

    /// The chosen gameweek, or else the current one until the day after its last match.
    var gameweek: FantasyGameweek? {
        guard let season = season else { return nil }
        if let id = selected, let chosen = season.gameweek(id) { return chosen }
        guard let current = season.current else { return season.next }
        guard let next = season.next, let fixtures = rounds[current.id]?.fixtures else { return current }
        let left = fixtures.contains { $0.phase != .finished && $0.kickoff != nil }
        guard !left, let last = fixtures.compactMap({ $0.kickoff }).max() else { return current }
        let isNextDay = !Calendar.current.isDateInToday(last)
        return isNextDay || next.deadline.timeIntervalSinceNow < 24 * hour ? next : current
    }

    /// Leagues have no points to show before the deadline.
    var leagueGameweek: FantasyGameweek? {
        guard let shown = gameweek else { return nil }
        return shown.isNext ? season?.current : shown
    }

    var shownGameweek: FantasyGameweek? { showsLeagues ? leagueGameweek : gameweek }

    /// The latest first.
    var gameweeks: [FantasyGameweek] {
        guard let season = season, let last = (showsLeagues ? season.current : season.next ?? season.current)?.id else { return [] }
        let first = min(team?.firstGameweek ?? 1, last)
        return season.gameweeks.filter { $0.id >= first && $0.id <= last }.reversed()
    }

    func choose(_ id: Int) { selected = id }

    /// False until there is enough to choose a gameweek and show it.
    var hasLoaded: Bool {
        guard let season = season, let team = team, let shown = gameweek else { return false }
        if let current = season.current, rounds[current.id] == nil { return false }
        guard rounds[shown.id] != nil else { return false }
        guard let latest = shown.isNext ? season.current : shown else { return true }
        return teams[latest.id]?[team.id] != nil
    }

    private func picks(in gameweek: Int) -> FantasyPicks? {
        team.flatMap { teams[gameweek]?[$0.id]?.picks }
    }

    private func club(_ id: Int) -> Team {
        clubs[id] ?? Team(id: "", name: "", shortName: season?.clubNames[id] ?? "", abbreviation: "", logo: nil)
    }

    /// The points in the shown gameweek, or nil if the team wasn't in the game yet.
    var points: Int? {
        guard let id = gameweek?.id, let picks = picks(in: id), let round = rounds[id] else { return nil }
        return points(of: picks, in: round)
    }

    private func points(of picks: FantasyPicks, in round: Round) -> Int {
        picks.picks.reduce(0) { $0 + (round.scores[$1.player]?.points ?? 0) * $1.multiplier }
    }

    /// "2nd in Friends", for the first league that has a table.
    var place: String {
        guard let team = team, let league = tableLeagues.first, let table = table(of: league),
              let row = table.rows.first(where: { $0.id == team.id }) else { return "" }
        return "\(Self.ordinal(row.rank)) in \(league.name)"
    }

    private static func ordinal(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: number)) ?? String(number)
    }

    /// The team in the shown gameweek, by who is playing.
    var sections: [FantasySection] {
        guard let shown = gameweek, let season = season, let picks = picks(in: shown.id), let round = rounds[shown.id] else {
            return []
        }
        var playing: [FantasyRow] = [], toPlay: [(Date, FantasyRow)] = [], played: [FantasyRow] = []
        var idle: [FantasyRow] = [], bench: [FantasyRow] = []
        var live = Set<FantasyFixture>()
        for pick in picks.picks {
            guard let player = season.players[pick.player] else { continue }
            let fixtures = round.fixtures.filter { $0.involves(player.club) }
            let current = fixtures.first { $0.phase == .live }
            let next = current == nil ? fixtures.filter { $0.phase == .upcoming }.min { $0.start < $1.start } : nil
            let score = round.scores[pick.player]
            let points = (score?.points ?? 0) * max(1, pick.multiplier)
            var row = FantasyRow(id: pick.player, name: player.name, club: club(player.club), isCaptain: pick.isCaptain)
            // The status is today's, so it says nothing about earlier gameweeks.
            if shown.isCurrent, !player.isAvailable, (score?.minutes ?? 0) == 0 {
                row.note = player.shortStatus
                row.isDoubtful = true
            } else {
                row.note = score.map(Self.note) ?? ""
            }
            if let next = next {
                // In a gameweek with two matches, the points of the first are in the note.
                if fixtures.contains(where: { $0.phase == .finished }), points != 0 { row.note = "\(points) points" }
                row.value = next.kickoff.map(Self.time) ?? "TBC"
                row.isWaiting = true
            } else {
                row.value = String(points)
            }

            if !pick.counts {
                bench.append(row)
            } else if fixtures.isEmpty {
                idle.append(row)
            } else if let next = next {
                toPlay.append((next.start, row))
            } else if let current = current {
                live.insert(current)
                playing.append(row)
            } else {
                played.append(row)
            }
        }

        func byPoints(_ rows: [FantasyRow]) -> [FantasyRow] {
            rows.enumerated()
                .sorted { (-(Int($0.element.value) ?? 0), $0.offset) < (-(Int($1.element.value) ?? 0), $1.offset) }
                .map { $0.element }
        }
        let waiting = toPlay.enumerated()
            .sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
            .map { $0.element.1 }
        let score = live.count == 1 ? live.first.map(liveScore) : nil
        return [
            FantasySection(title: "Playing now", detail: score ?? "", isLive: true, rows: byPoints(playing)),
            FantasySection(title: "To play", rows: waiting),
            FantasySection(title: "Played", rows: byPoints(played)),
            FantasySection(title: "No match", rows: idle),
            FantasySection(title: "Bench", rows: bench)
        ].filter { !$0.rows.isEmpty }
    }

    /// The latest known squad, before the deadline. Changes made since are private until it has passed.
    private var squad: (picks: FantasyPicks, gameweek: FantasyGameweek)? {
        guard let current = season?.current, let latest = picks(in: current.id) else { return nil }
        // The chip gives a team for one gameweek, and then the old one is back.
        if latest.chip == "freehit", let before = season?.gameweek(current.id - 1), let old = picks(in: before.id) {
            return (old, before)
        }
        return (latest, current)
    }

    /// The squad and its next matches, with the doubtful players first.
    var squadSection: FantasySection? {
        guard let season = season, let next = season.next, let squad = squad, let round = rounds[next.id] else { return nil }
        var rows: [(isDoubtful: Bool, start: Date, row: FantasyRow)] = []
        for pick in squad.picks.picks {
            guard let player = season.players[pick.player] else { continue }
            let fixtures = round.fixtures.filter { $0.involves(player.club) }.sorted { $0.start < $1.start }
            let matches = fixtures.map { fixture -> String in
                let isHome = fixture.home == player.club
                return "\(club(isHome ? fixture.away : fixture.home).shortName), \(isHome ? "home" : "away")"
            }
            let isDoubtful = !player.isAvailable || matches.isEmpty
            rows.append((isDoubtful, fixtures.first?.start ?? .distantFuture, FantasyRow(
                id: pick.player, name: player.name, club: club(player.club),
                note: !player.isAvailable ? player.shortNews : matches.isEmpty ? "No match" : matches.joined(separator: " · "),
                isCaptain: pick.isCaptain, isDoubtful: isDoubtful
            )))
        }
        let sorted = rows.enumerated().sorted {
            ($0.element.isDoubtful ? 0 : 1, $0.element.start, $0.offset) < ($1.element.isDoubtful ? 0 : 1, $1.element.start, $1.offset)
        }
        return FantasySection(title: "Your squad", detail: "From \(squad.gameweek.name.lowercased())", rows: sorted.map { $0.element.row })
    }

    /// The points of the user's players in a match: "Fantasy: Egan 8, Mac Allister 7".
    func line(for match: Match) -> String? {
        guard let team = team, match.leagueSlug == team.game.leagueSlug, match.phase == .live || match.phase == .finished,
              let season = season, let current = season.current, let round = rounds[current.id],
              let picks = picks(in: current.id),
              let fixture = round.fixtures.first(where: {
                  club($0.home).id == match.home.team.id && club($0.away).id == match.away.team.id
              }), fixture.phase != .upcoming, abs(fixture.start.timeIntervalSince(match.kickoff)) < 24 * hour else { return nil }
        let players = picks.picks.filter { $0.counts }.compactMap { pick -> (name: String, points: Int)? in
            guard let player = season.players[pick.player], fixture.involves(player.club) else { return nil }
            return (player.name, (round.scores[pick.player]?.pointsByFixture[fixture.id] ?? 0) * pick.multiplier)
        }
        guard !players.isEmpty else { return nil }
        let sorted = players.sorted { ($1.points, $0.name) < ($0.points, $1.name) }
        // A name and its points stay on the same line.
        return "Fantasy: " + sorted.map { "\($0.name)\u{a0}\($0.points)" }.joined(separator: ", ")
    }

    /// "2 goals, assist, clean sheet"
    private static func note(_ score: FantasyScore) -> String {
        var parts: [String] = []
        if score.goals > 0 { parts.append(score.goals == 1 ? "goal" : "\(score.goals) goals") }
        if score.assists > 0 { parts.append(score.assists == 1 ? "assist" : "\(score.assists) assists") }
        // Midfielders get a single point for theirs.
        if score.cleanSheetPoints > 1 { parts.append("clean sheet") }
        if score.redCards > 0 { parts.append("red card") }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func liveScore(_ fixture: FantasyFixture) -> String {
        let score = "\(club(fixture.home).shortName) \(fixture.homeScore)–\(fixture.awayScore) \(club(fixture.away).shortName)"
        return fixture.minutes > 0 ? "\(score), \(fixture.minutes)'" : score
    }

    /// "21:00", or "Sun 15:00" on another day.
    private static func time(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return time }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    // MARK: League tables

    /// Small private leagues.
    var tableLeagues: [FantasyLeague] {
        guard let id = leagueGameweek?.id else { return [] }
        var room = Self.mostEntrants
        return leagues.filter { league in
            guard league.isPrivate, league.size <= min(Self.largestTable, room), league.firstGameweek <= id else { return false }
            room -= league.size
            return true
        }
    }

    /// All others, with the user's rank as the site last counted it. That is today's, also when an earlier gameweek shows.
    var rankedLeagues: [FantasyLeague] {
        guard leagueGameweek?.isCurrent == true else { return [] }
        let tables = Set(tableLeagues.map { $0.id })
        return leagues.filter { $0.rank != nil && !tables.contains($0.id) }
    }

    var hasLoadedLeagues: Bool { leaguesLoadedAt != .distantPast }

    /// Nil until all of its teams have loaded.
    func table(of league: FantasyLeague) -> FantasyTable? {
        guard let id = leagueGameweek?.id, let round = rounds[id], let season = season, let entrants = entrants[league.id] else {
            return nil
        }
        let waiting = Set(round.fixtures.filter { $0.phase == .upcoming }.flatMap { [$0.home, $0.away] })
        var counted: [(entrant: FantasyEntrant, toPlay: Int, points: Int, earlier: Int, total: Int)] = []
        for entrant in entrants {
            guard let entry = teams[id]?[entrant.id] else { return nil }
            guard let picks = entry.picks else { continue }
            var earlier = picks.earlierTotal
            if league.firstGameweek > 1 {
                guard let start = teams[league.firstGameweek - 1]?[entrant.id] else { return nil }
                earlier -= start.picks?.total ?? 0
            }
            let points = points(of: picks, in: round)
            let toPlay = picks.picks.filter { pick in
                pick.counts && season.players[pick.player].map { waiting.contains($0.club) } == true
            }.count
            counted.append((entrant, toPlay, points, earlier, earlier + points - picks.cost))
        }
        let rows = counted.map { team -> FantasyTable.Row in
            let rank = 1 + counted.filter { $0.total > team.total }.count
            let before = 1 + counted.filter { $0.earlier > team.earlier }.count
            return FantasyTable.Row(
                id: team.entrant.id, name: team.entrant.name, rank: rank,
                move: league.firstGameweek == id ? 0 : before - rank,
                toPlay: team.toPlay, points: team.points, total: team.total
            )
        }
        return FantasyTable(league: league, rows: rows.sorted { ($0.rank, $0.name) < ($1.rank, $1.name) })
    }

    // MARK: Refreshing

    /// True while matches are on that can bring notifications.
    var isFollowingLive: Bool { team != nil && notifyGoals && isPlaying }

    private var isPlaying: Bool {
        guard let current = season?.current, let round = rounds[current.id] else { return false }
        return round.fixtures.contains { fixture in
            guard let kickoff = fixture.kickoff else { return false }
            let elapsed = Date().timeIntervalSince(kickoff)
            return fixture.phase != .finished && elapsed > 0 && elapsed < 4 * hour
        }
    }

    /// Loads all of it again.
    func refreshNow() {
        isForced = true
        refresh()
    }

    /// Called every 20 seconds, and when the user goes somewhere else. Loads only what is missing or old.
    func refresh() {
        guard team != nil else { return }
        needsLoad = true
        guard task == nil else { return }
        task = Task {
            while needsLoad, !Task.isCancelled {
                needsLoad = false
                await load()
            }
            if !Task.isCancelled { task = nil }
        }
    }

    private func load() async {
        guard let team = team else { return }
        let isForced = self.isForced
        self.isForced = false
        var failed = false
        defer {
            if self.team == team, !Task.isCancelled {
                if isLoading { isLoading = false }
                if hasFailed != failed { hasFailed = failed }
            }
        }

        /// The result, or nil if it failed or the user has changed teams meanwhile.
        func attempt<Result>(_ work: () async throws -> Result) async -> Result? {
            if !isLoading { isLoading = true }
            let result = try? await work()
            guard self.team == team, !Task.isCancelled else { return nil }
            if result == nil { failed = true } else { lastUpdated = Date() }
            return result
        }

        if isForced || isSeasonOld, let new = await attempt({ try await FantasyFeed.season(team.game) }) { season = new }
        guard !Task.isCancelled, let season = season else { return }
        if espnTeams.isEmpty { espnTeams = (try? await ESPN.teams(in: team.game.leagueSlug)) ?? [] }
        guard !Task.isCancelled else { return }
        let names = season.clubNames.mapValues { FantasyFeed.club($0, among: espnTeams) }
        if clubs != names { clubs = names }

        /// The user's team, and the scores of a gameweek.
        func loadGameweek(_ gameweek: FantasyGameweek) async {
            if isForced || isRoundOld(gameweek) {
                let new = await attempt { () -> Round in
                    async let fixtures = FantasyFeed.fixtures(team.game, gameweek: gameweek.id)
                    async let scores = gameweek.isNext ? [:] : FantasyFeed.scores(team.game, gameweek: gameweek.id)
                    return Round(fixtures: try await fixtures, scores: try await scores, isFinal: gameweek.isFinal)
                }
                if let new = new { rounds[gameweek.id] = new }
            }
            if !gameweek.isNext { await loadTeams([team.id], in: gameweek) }
        }

        /// A few at a time, to go easy on the feed.
        func loadTeams(_ ids: [Int], in gameweek: FantasyGameweek) async {
            var missing = ids.filter { isMissing($0, in: gameweek) }
            while !missing.isEmpty, !Task.isCancelled {
                let part = missing.prefix(4)
                missing.removeFirst(part.count)
                let new = await attempt { () -> [Int: FantasyPicks?] in
                    try await withThrowingTaskGroup(of: (Int, FantasyPicks?).self) { group in
                        for id in part {
                            group.addTask { (id, try await FantasyFeed.picks(team.game, team: id, gameweek: gameweek.id)) }
                        }
                        var found: [Int: FantasyPicks?] = [:]
                        for try await (id, picks) in group { found.updateValue(picks, forKey: id) }
                        return found
                    }
                }
                guard let new = new else { return }
                for (id, picks) in new {
                    teams[gameweek.id, default: [:]][id] = Entry(picks: picks, isFinal: gameweek.isFinal)
                }
            }
        }

        if let current = season.current {
            await loadGameweek(current)
            if picks(in: current.id)?.chip == "freehit", let before = season.gameweek(current.id - 1) {
                await loadTeams([team.id], in: before)
            }
            guard !Task.isCancelled else { return }
            announceGoals(of: team)
        }
        if notifyDeadline, !Task.isCancelled { announceDeadline() }

        guard isPopoverOpen, isPageChosen, !Task.isCancelled else { return }
        if let shown = gameweek, !shown.isCurrent { await loadGameweek(shown) }

        if isForced || Date().timeIntervalSince(leaguesLoadedAt) > hour,
           let new = await attempt({ try await FantasyFeed.team(team.game, id: team.id) }) {
            leagues = new.leagues
            leaguesLoadedAt = Date()
        }
        guard !Task.isCancelled, let shown = leagueGameweek, !shown.isNext else { return }
        if showsLeagues, !shown.isCurrent { await loadGameweek(shown) }
        // The team's page only names the first one.
        for league in showsLeagues ? tableLeagues : Array(tableLeagues.prefix(1)) where !Task.isCancelled {
            if isForced || entrants[league.id] == nil,
               let new = await attempt({ try await FantasyFeed.entrants(team.game, league: league.id) }) {
                entrants[league.id] = new
            }
            let ids = (entrants[league.id] ?? []).map { $0.id }
            await loadTeams(ids, in: shown)
            if league.firstGameweek > 1, let before = season.gameweek(league.firstGameweek - 1) {
                await loadTeams(ids, in: before)
            }
        }
    }

    private var isSeasonOld: Bool {
        guard let season = season else { return true }
        let age = Date().timeIntervalSince(season.loadedAt)
        // It takes the site up to an hour after a deadline to move on.
        if let next = season.next, next.deadline < Date() { return age > 5 * minute }
        return age > (isPopoverOpen || deadlineNotice != nil ? 10 * minute : 3 * hour)
    }

    private func isRoundOld(_ gameweek: FantasyGameweek) -> Bool {
        guard let round = rounds[gameweek.id] else { return true }
        if round.isFinal { return false }
        if gameweek.isFinal { return true }
        let age = Date().timeIntervalSince(round.loadedAt)
        // The feed changes about once a minute.
        if gameweek.isCurrent && isPlaying { return age > 50 && (isPopoverOpen || notifyGoals) }
        return age > (isPopoverOpen ? 5 * minute : 3 * hour)
    }

    /// A team stays the same from the deadline until the substitutions, when the gameweek is final.
    private func isMissing(_ team: Int, in gameweek: FantasyGameweek) -> Bool {
        guard let entry = teams[gameweek.id]?[team] else { return true }
        if entry.isFinal { return false }
        return gameweek.isFinal || (entry.picks == nil && Date().timeIntervalSince(entry.loadedAt) > 5 * minute)
    }

    // MARK: Notifications

    /// Compares goals and assists with those the user knows of.
    private func announceGoals(of team: FantasyTeam) {
        guard let season = season, let current = season.current, let round = rounds[current.id],
              let picks = picks(in: current.id) else { return }
        // In a new gameweek nobody has scored yet. But there is no telling when goals were scored that were there when
        // the team was added.
        let isFirst = known == nil
        var counts = known?.gameweek == current.id ? known?.counts ?? [:] : [:]
        for pick in picks.picks where pick.counts {
            guard let score = round.scores[pick.player], let player = season.players[pick.player] else { continue }
            let latest = [score.goals, score.assists]
            let old = counts[pick.player] ?? (isFirst ? latest : [0, 0])
            if latest[0] < old[0] || latest[1] < old[1] {
                // Either one was taken back or the feed sent old numbers. Only the first one lasts.
                let since = takenBackAt[pick.player] ?? Date()
                takenBackAt[pick.player] = since
                if Date().timeIntervalSince(since) < minute { continue }
            }
            takenBackAt[pick.player] = nil
            counts[pick.player] = latest

            let goals = max(0, latest[0] - old[0]), assists = max(0, latest[1] - old[1])
            guard notifyGoals, goals + assists > 0,
                  let fixture = round.fixtures.first(where: { $0.involves(player.club) && isOn($0) }) else { continue }
            let home = club(fixture.home), away = club(fixture.away)
            guard !alreadyAnnounces(home, away) else { continue }
            let points = (goals * score.goalValue + assists * score.assistValue) * pick.multiplier
            Notifier.send(
                id: "fantasy-\(current.id)-\(pick.player)-\(latest[0])-\(latest[1])",
                title: "\(player.name) \(goals > 0 ? "scores" : "assists")" + (points > 0 ? ", +\(points) points" : ""),
                body: "\(home.shortName) \(fixture.homeScore)–\(fixture.awayScore) \(away.shortName)"
                    + (fixture.minutes > 0 ? " · \(fixture.minutes)'" : ""),
                image: CrestStore.shared.notificationImage(for: [club(player.club)])
            )
        }
        if known?.gameweek != current.id || known?.counts != counts { known = Known(gameweek: current.id, counts: counts) }
        // So that the crests are there for the first notification.
        if isFollowingLive {
            for pick in picks.picks { season.players[pick.player].map { CrestStore.shared.load(club($0.club).logo) } }
        }
    }

    /// Also for a while after the whistle, as a late goal can arrive together with the end.
    private func isOn(_ fixture: FantasyFixture) -> Bool {
        fixture.phase == .live || (fixture.phase == .finished && Date().timeIntervalSince(fixture.start) < 2.5 * hour)
    }

    /// The notification to send about the deadline: one a day before, and one an hour before. Nil if there is none.
    private var deadlineNotice: (id: String, isLast: Bool, deadline: Date)? {
        guard team != nil, notifyDeadline, let next = season?.next else { return nil }
        let left = next.deadline.timeIntervalSinceNow
        guard left > 0, left < 24 * hour else { return nil }
        let isLast = left < hour, id = "fantasy-deadline-\(next.id)-\(isLast ? "hour" : "day")"
        let sent = defaults.string(forKey: Key.notice)
        // The one for the day isn't worth it when the other is about to come.
        guard sent != id, isLast || left > 2 * hour else { return nil }
        return (id, isLast, next.deadline)
    }

    private func announceDeadline() {
        guard let team = team, let notice = deadlineNotice, let season = season, !isSeasonOld else { return }
        // The message needs the players, unless this is the first gameweek.
        if let current = season.current, teams[current.id]?[team.id] == nil { return }
        defaults.set(notice.id, forKey: Key.notice)
        let time = notice.deadline.formatted(date: .omitted, time: .shortened)
        let day = Calendar.current.isDateInToday(notice.deadline) ? "today" : "tomorrow"
        let missing = (squad?.picks.picks ?? [])
            .filter { $0.position < 12 }
            .compactMap { season.players[$0.player] }
            .filter { !$0.isAvailable }
        let body: String
        switch missing.count {
        case 0: body = season.next?.name ?? ""
        case 1: body = "\(missing[0].name) is \(missing[0].shortStatus.lowercased())"
        case 2: body = "\(missing[0].name) and \(missing[1].name) may not play"
        default: body = "\(missing[0].name) and \(missing.count - 1) more may not play"
        }
        let club = missing.first.map { self.club($0.club) }
        Notifier.send(
            id: notice.id, title: "Fantasy deadline \(notice.isLast ? "" : day + " ")at \(time)", body: body,
            image: club.flatMap { CrestStore.shared.notificationImage(for: [$0]) }
        )
    }
}

private extension FantasyFixture {
    /// Sorts matches without a date last.
    var start: Date { kickoff ?? .distantFuture }
}
