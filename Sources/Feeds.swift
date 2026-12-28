import Foundation

/// Picks the feed that covers a league, team or match.
enum Feeds {
    static func teams(in slug: String) async throws -> [Team] {
        switch slug {
        case Superettan.leagueSlug: return try await Superettan.teams()
        case Superettan.cupSlug, Superettan.womensCupSlug: return try await Superettan.cupTeams(slug)
        case SHL.leagueSlug: return try await SHL.teams()
        case WorldJuniors.leagueSlug: return try await WorldJuniors.teams()
        case _ where WorldRugby.covers(leagueSlug: slug): return try await WorldRugby.teams(in: slug)
        default: return try await ESPN.teams(in: slug)
        }
    }

    /// The requests that together load all matches for the teams and leagues. Some teams are in two feeds.
    /// Motorsport has no matches, see `Racing`.
    static func schedules(forTeamIDs ids: [String], leagues: [String]) -> [@Sendable () async throws -> [Match]] {
        var requests: [@Sendable () async throws -> [Match]] = []
        var others = ids

        // These feeds list whole leagues, so one request serves every team.
        let shlTeams = Set(ids.filter { SHL.covers(teamID: $0) })
        if !shlTeams.isEmpty || leagues.contains(SHL.leagueSlug) { requests.append { try await SHL.schedule() } }
        others.removeAll { shlTeams.contains($0) }
        if ids.contains(where: { WorldJuniors.covers(teamID: $0) }) || leagues.contains(WorldJuniors.leagueSlug) {
            requests.append { try await WorldJuniors.schedule() }
        }
        others.removeAll { WorldJuniors.covers(teamID: $0) }
        // ESPN has the nations' other matches, so they stay in the list.
        let nations = ids.contains { WorldRugby.covers(teamID: $0) }
        let worldRugby = [WorldRugby.championshipSlug, WorldRugby.cupSlug].filter { nations || leagues.contains($0) }
        if !worldRugby.isEmpty { requests.append { try await WorldRugby.schedule(slugs: Set(worldRugby)) } }
        for code in ESPN.RugbyCode.allCases {
            let teams = Set(ids.filter { $0.hasPrefix(code.idPrefix) })
            if !teams.isEmpty { requests.append { try await ESPN.rugbySchedule(code, teamIDs: teams) } }
            others.removeAll { teams.contains($0) }
        }

        for id in others {
            if Superettan.isKnownToESPN(teamID: id) { requests.append { try await ESPN.schedule(teamID: id) } }
            if let code = Superettan.code(forTeamID: id) {
                requests.append { try await Superettan.schedule(code: code) }
            }
        }
        for slug in leagues
        where slug != SHL.leagueSlug && slug != WorldJuniors.leagueSlug && !WorldRugby.covers(leagueSlug: slug)
            && !Racing.covers(leagueSlug: slug) {
            requests.append {
                switch slug {
                case Superettan.leagueSlug: return try await Superettan.leagueSchedule()
                case Superettan.cupSlug, Superettan.womensCupSlug: return try await Superettan.cupSchedule(slug)
                default: return try await ESPN.leagueSchedule(slug)
                }
            }
        }
        return requests
    }

    /// The league's table, or nil if it has none, like a cup.
    static func table(leagueSlug slug: String) async throws -> LeagueTable? {
        switch slug {
        case SHL.leagueSlug: return try await SHL.table()
        case WorldJuniors.leagueSlug: return try await WorldJuniors.table()
        case Superettan.leagueSlug: return try await Superettan.table()
        case _ where Superettan.covers(leagueSlug: slug): return nil
        case _ where WorldRugby.covers(leagueSlug: slug): return try await WorldRugby.table(slug: slug)
        case _ where Racing.covers(leagueSlug: slug): return try await Racing.table(slug)
        default: return try await ESPN.table(league: slug)
        }
    }

    /// True if live scores are fetched per match. ESPN gives a whole league's day at once instead.
    static func refreshesByMatch(leagueSlug: String) -> Bool {
        leagueSlug == SHL.leagueSlug || leagueSlug == WorldJuniors.leagueSlug || Superettan.covers(leagueSlug: leagueSlug)
            || WorldRugby.covers(leagueSlug: leagueSlug)
    }

    /// Current score, clock and goals, or nil if the feed has nothing on the match yet.
    static func refresh(_ match: Match, withGoals: Bool) async throws -> Match? {
        switch match.leagueSlug {
        case SHL.leagueSlug: return try await SHL.refresh(match, withGoals: withGoals)
        case WorldJuniors.leagueSlug: return try await WorldJuniors.refresh(match)
        case _ where WorldRugby.covers(leagueSlug: match.leagueSlug): return try await WorldRugby.refresh(match)
        default: return try await Superettan.refresh(match)
        }
    }

    static func sport(leagueSlug: String) -> Sport {
        if Racing.covers(leagueSlug: leagueSlug) { return .motorsport }
        if [ESPN.nhlSlug, SHL.leagueSlug, WorldJuniors.leagueSlug].contains(leagueSlug) { return .hockey }
        let isRugby = ESPN.RugbyCode(leagueSlug: leagueSlug) != nil || WorldRugby.covers(leagueSlug: leagueSlug)
        return isRugby ? .rugby : .football
    }
}
