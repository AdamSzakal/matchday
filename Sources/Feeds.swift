import Foundation

/// Picks the feed that covers a league, team or match.
enum Feeds {
    static func teams(in slug: String) async throws -> [Team] {
        switch slug {
        case Superettan.leagueSlug: return try await Superettan.teams()
        case SHL.leagueSlug: return try await SHL.teams()
        default: return try await ESPN.teams(in: slug)
        }
    }

    /// The requests that together load all matches for the teams and leagues. Some teams are in two feeds.
    static func schedules(forTeamIDs ids: [String], leagues: [String]) -> [@Sendable () async throws -> [Match]] {
        var requests: [@Sendable () async throws -> [Match]] = []
        var others = ids

        // These feeds list whole leagues, so one request serves every team.
        let shlTeams = Set(ids.filter { SHL.covers(teamID: $0) })
        if !shlTeams.isEmpty || leagues.contains(SHL.leagueSlug) { requests.append { try await SHL.schedule() } }
        others.removeAll { shlTeams.contains($0) }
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
        for slug in leagues where slug != SHL.leagueSlug {
            requests.append {
                slug == Superettan.leagueSlug
                    ? try await Superettan.leagueSchedule() : try await ESPN.leagueSchedule(slug)
            }
        }
        return requests
    }

    /// True if live scores are fetched per match. ESPN gives a whole league's day at once instead.
    static func refreshesByMatch(leagueSlug: String) -> Bool {
        leagueSlug == SHL.leagueSlug || Superettan.covers(leagueSlug: leagueSlug)
    }

    /// Current score, clock and goals, or nil if the feed has nothing on the match yet.
    static func refresh(_ match: Match, withGoals: Bool) async throws -> Match? {
        match.leagueSlug == SHL.leagueSlug
            ? try await SHL.refresh(match, withGoals: withGoals) : try await Superettan.refresh(match)
    }

    static func sport(leagueSlug: String) -> Sport {
        if leagueSlug == ESPN.nhlSlug || leagueSlug == SHL.leagueSlug { return .hockey }
        return ESPN.RugbyCode(leagueSlug: leagueSlug) == nil ? .football : .rugby
    }
}
