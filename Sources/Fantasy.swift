import Foundation

/// The fantasy games that run on the Premier League's software, so that one client serves them all. Like the other
/// feeds, theirs are public but undocumented. Only changes to a team before the next deadline need a login.
enum FantasyGame: String, Codable, CaseIterable {
    case premierLeague = "fantasy.premierleague.com"
    case allsvenskan = "fantasy.allsvenskan.se"
    case eliteserien = "fantasy.eliteserien.no"

    /// The league in ESPN's feed, which has the crests.
    var leagueSlug: String {
        switch self {
        case .premierLeague: return "eng.1"
        case .allsvenskan: return "swe.1"
        case .eliteserien: return "nor.1"
        }
    }

    func page(_ path: String) -> URL? { URL(string: "https://\(rawValue)/\(path)") }
}

/// The user's team.
struct FantasyTeam: Codable, Hashable {
    let game: FantasyGame
    let id: Int
    let name: String
    let firstGameweek: Int

    /// Reads the address of a Points page: "https://fantasy.premierleague.com/entry/1234567/event/17".
    static func find(in link: String) -> (game: FantasyGame, id: Int)? {
        guard let game = FantasyGame.allCases.first(where: { link.lowercased().contains($0.rawValue) }),
              let part = link.range(of: "/entry/[0-9]+", options: .regularExpression),
              let id = Int(link[part].dropFirst("/entry/".count)) else { return nil }
        return (game, id)
    }
}

struct FantasyGameweek: Hashable {
    let id: Int
    let name: String
    let deadline: Date
    let isCurrent: Bool
    let isNext: Bool
    /// True once bonus points and substitutions are in.
    let isFinal: Bool
}

struct FantasyPlayer: Hashable {
    let id: Int
    let name: String
    let club: Int
    /// "a" if available, "d" if doubtful, "i" if injured, "s" if suspended.
    let status: String
    let news: String

    var isAvailable: Bool { status == "a" }

    var shortStatus: String {
        switch status {
        case "a": return ""
        case "d": return "Doubtful"
        case "i": return "Injured"
        case "s": return "Suspended"
        default: return "Unavailable"
        }
    }

    /// "Knee injury - 75% chance of playing" is too long for a row.
    var shortNews: String {
        let text = news
            .replacingOccurrences(of: " - Expected back", with: ", back")
            .replacingOccurrences(of: " chance of playing", with: " chance")
            .replacingOccurrences(of: " - ", with: ", ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return text.isEmpty ? shortStatus : text
    }
}

/// Everything about the game that is the same for all teams.
struct FantasySeason {
    let gameweeks: [FantasyGameweek]
    let players: [Int: FantasyPlayer]
    let clubNames: [Int: String]
    let loadedAt = Date()

    /// The latest one whose deadline has passed.
    var current: FantasyGameweek? { gameweeks.first { $0.isCurrent } }
    var next: FantasyGameweek? { gameweeks.first { $0.isNext } }
    func gameweek(_ id: Int) -> FantasyGameweek? { gameweeks.first { $0.id == id } }
}

struct FantasyFixture: Hashable {
    let id: Int
    /// Nil if the match has no date yet.
    let kickoff: Date?
    let home, away: Int
    let homeScore, awayScore: Int
    let minutes: Int
    let phase: MatchPhase

    func involves(_ club: Int) -> Bool { home == club || away == club }
}

/// What a player has done in a gameweek.
struct FantasyScore: Hashable {
    let points: Int
    let minutes, goals, assists, redCards: Int
    /// The points for one goal and one assist, or 0 until there is one.
    let goalValue, assistValue: Int
    let cleanSheetPoints: Int
    /// By match, as some gameweeks have two for a club.
    let pointsByFixture: [Int: Int]
}

/// A team in a gameweek.
struct FantasyPicks: Hashable {
    struct Pick: Hashable {
        let player: Int
        /// 1 to 15. The bench starts at 12.
        let position: Int
        /// 0 on the bench, 2 for the captain.
        let multiplier: Int
        let isCaptain: Bool

        var counts: Bool { multiplier > 0 }
    }

    let picks: [Pick]
    let chip: String?
    /// The points of all gameweeks before this one.
    let earlierTotal: Int
    /// The points paid for extra transfers.
    let cost: Int
    /// All points so far, as the site last counted them.
    let total: Int
}

struct FantasyLeague: Hashable, Identifiable {
    let id: Int
    let name: String
    /// Made by a player and not by the game.
    let isPrivate: Bool
    let size: Int
    let rank: Int?
    /// Points from before this gameweek don't count.
    let firstGameweek: Int
}

struct FantasyEntrant: Hashable, Identifiable {
    let id: Int
    let name: String
}

enum FantasyFeed {
    static func season(_ game: FantasyGame) async throws -> FantasySeason {
        let all = try await get(game, "bootstrap-static/", as: SeasonDTO.self)
        let players = all.elements.compactMap { $0.value?.player }
        return FantasySeason(
            gameweeks: all.events.compactMap { $0.gameweek },
            players: Dictionary(players.map { ($0.id, $0) }) { first, _ in first },
            clubNames: Dictionary(all.teams.map { ($0.id, $0.name) }) { first, _ in first }
        )
    }

    static func team(_ game: FantasyGame, id: Int) async throws -> (team: FantasyTeam, leagues: [FantasyLeague]) {
        let entry = try await get(game, "entry/\(id)/", as: EntryDTO.self)
        let team = FantasyTeam(game: game, id: id, name: entry.name, firstGameweek: entry.started_event ?? 1)
        return (team, (entry.leagues?.classic ?? []).compactMap { $0.value?.league })
    }

    static func fixtures(_ game: FantasyGame, gameweek: Int) async throws -> [FantasyFixture] {
        try await get(game, "fixtures/?event=\(gameweek)", as: [Lossy<FixtureDTO>].self).compactMap { $0.value?.fixture }
    }

    static func scores(_ game: FantasyGame, gameweek: Int) async throws -> [Int: FantasyScore] {
        let list = try await get(game, "event/\(gameweek)/live/", as: LiveDTO.self).elements.compactMap { $0.value }
        return Dictionary(list.map { ($0.id, $0.score) }) { first, _ in first }
    }

    /// Nil if the team wasn't in the game yet.
    static func picks(_ game: FantasyGame, team: Int, gameweek: Int) async throws -> FantasyPicks? {
        do {
            return try await get(game, "entry/\(team)/event/\(gameweek)/picks/", as: PicksDTO.self).team
        } catch let error as URLError where error.code == .fileDoesNotExist {
            return nil
        }
    }

    /// The first 50, which is more than are counted live.
    static func entrants(_ game: FantasyGame, league: Int) async throws -> [FantasyEntrant] {
        try await get(game, "leagues-classic/\(league)/standings/", as: StandingsDTO.self).standings.results
            .map { FantasyEntrant(id: $0.entry, name: $0.entry_name) }
    }

    private static func get<T: Decodable>(_ game: FantasyGame, _ path: String, as type: T.Type) async throws -> T {
        guard let url = URL(string: "https://\(game.rawValue)/api/\(path)") else { throw URLError(.badURL) }
        return try JSONDecoder().decode(T.self, from: try await Web.data(for: URLRequest(url: url)))
    }

    // MARK: Crests

    /// The club in ESPN's feed, or one without a crest if there is none by that name.
    static func club(_ name: String, among teams: [Team]) -> Team {
        let key = plain(aliases[name] ?? name)
        return teams.first { plain($0.shortName) == key || plain($0.name) == key }
            ?? Team(id: "", name: name, shortName: name, abbreviation: "", logo: nil)
    }

    private static let aliases = ["BP": "Brommapojkar", "HamKam": "Hamarkameratene"]

    /// "IFK Göteborg" and "Göteborg" are the same club, and so are "Bodø/Glimt" and "Bodo/Glimt".
    private static func plain(_ name: String) -> String {
        let clubWords: Set<String> = ["ac", "afc", "aif", "bk", "fc", "ff", "fk", "if", "ifk", "ik", "is", "sk"]
        let words = name.lowercased()
            .replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "æ", with: "ae")
            .folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: " ")
        return words.filter { !clubWords.contains($0) }.joined().filter { $0.isLetter }
    }

    // MARK: Feed format

    private struct SeasonDTO: Decodable {
        struct EventDTO: Decodable {
            let id: Int
            let name: String
            let deadline_time: String
            let is_current, is_next: Bool
            let data_checked: Bool?

            var gameweek: FantasyGameweek? {
                guard let deadline = ISODate.date(from: deadline_time) else { return nil }
                return FantasyGameweek(
                    id: id, name: name, deadline: deadline, isCurrent: is_current, isNext: is_next,
                    isFinal: data_checked == true
                )
            }
        }
        struct ClubDTO: Decodable {
            let id: Int
            let name: String
        }
        struct PlayerDTO: Decodable {
            let id: Int
            let web_name: String
            let team: Int
            let status: String?
            let news: String?

            var player: FantasyPlayer {
                FantasyPlayer(id: id, name: web_name, club: team, status: status ?? "a", news: news ?? "")
            }
        }

        let events: [EventDTO]
        let teams: [ClubDTO]
        let elements: [Lossy<PlayerDTO>]
    }

    private struct EntryDTO: Decodable {
        struct Leagues: Decodable { let classic: [Lossy<LeagueDTO>]? }
        struct LeagueDTO: Decodable {
            let id: Int
            let name: String
            let league_type: String?
            let rank_count: Int?
            let entry_rank: Int?
            let start_event: Int?

            var league: FantasyLeague {
                FantasyLeague(
                    id: id, name: name, isPrivate: league_type == "x", size: rank_count ?? .max, rank: entry_rank,
                    firstGameweek: start_event ?? 1
                )
            }
        }

        let name: String
        let started_event: Int?
        let leagues: Leagues?
    }

    private struct FixtureDTO: Decodable {
        let id: Int
        let kickoff_time: String?
        let team_h, team_a: Int
        let team_h_score, team_a_score: Int?
        let minutes: Int?
        let started, finished, finished_provisional: Bool?

        var fixture: FantasyFixture {
            let isOver = finished == true || finished_provisional == true
            return FantasyFixture(
                id: id, kickoff: kickoff_time.flatMap { ISODate.date(from: $0) }, home: team_h, away: team_a,
                homeScore: team_h_score ?? 0, awayScore: team_a_score ?? 0, minutes: minutes ?? 0,
                phase: isOver ? .finished : started == true ? .live : .upcoming
            )
        }
    }

    private struct LiveDTO: Decodable {
        struct Stats: Decodable {
            let total_points: Int
            let minutes, goals_scored, assists, red_cards: Int?
        }
        struct Explanation: Decodable {
            struct Part: Decodable {
                let identifier: String
                let points: Int
                let value: Int
            }
            let fixture: Int
            let stats: [Part]
        }
        struct PlayerDTO: Decodable {
            let id: Int
            let stats: Stats
            let explain: [Explanation]?

            var score: FantasyScore {
                let parts = (explain ?? []).flatMap { $0.stats }
                func value(of identifier: String) -> Int {
                    parts.first { $0.identifier == identifier && $0.value > 0 }.map { $0.points / $0.value } ?? 0
                }
                return FantasyScore(
                    points: stats.total_points,
                    minutes: stats.minutes ?? 0, goals: stats.goals_scored ?? 0, assists: stats.assists ?? 0,
                    redCards: stats.red_cards ?? 0,
                    goalValue: value(of: "goals_scored"), assistValue: value(of: "assists"),
                    cleanSheetPoints: parts.filter { $0.identifier == "clean_sheets" }.reduce(0) { $0 + $1.points },
                    pointsByFixture: Dictionary(
                        (explain ?? []).map { ($0.fixture, $0.stats.reduce(0) { $0 + $1.points }) }, uniquingKeysWith: +
                    )
                )
            }
        }

        let elements: [Lossy<PlayerDTO>]
    }

    private struct PicksDTO: Decodable {
        struct History: Decodable {
            let points, total_points: Int
            let event_transfers_cost: Int?
        }
        struct PickDTO: Decodable {
            let element, position, multiplier: Int
            let is_captain: Bool
        }

        let active_chip: String?
        let entry_history: History
        let picks: [PickDTO]

        var team: FantasyPicks {
            let cost = entry_history.event_transfers_cost ?? 0
            return FantasyPicks(
                picks: picks.map {
                    FantasyPicks.Pick(
                        player: $0.element, position: $0.position, multiplier: $0.multiplier, isCaptain: $0.is_captain
                    )
                },
                chip: active_chip,
                // The total has the cost taken off, but the gameweek's points don't.
                earlierTotal: entry_history.total_points - entry_history.points + cost,
                cost: cost,
                total: entry_history.total_points
            )
        }
    }

    private struct StandingsDTO: Decodable {
        struct Standings: Decodable { let results: [EntrantDTO] }
        struct EntrantDTO: Decodable {
            let entry: Int
            let entry_name: String
        }
        let standings: Standings
    }
}
