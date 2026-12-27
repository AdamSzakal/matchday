import Foundation

struct Team: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var shortName: String
    var abbreviation: String
    var logo: URL?
    /// As hex, the main one first. Only ESPN has them.
    var colors: [String]? = nil

    /// Followed from the first launch, until the user changes the list.
    static let defaults = [
        Team(
            id: "364", name: "Liverpool", shortName: "Liverpool", abbreviation: "LIV",
            logo: URL(string: "https://a.espncdn.com/i/teamlogos/soccer/500/364.png")
        ),
        Team(
            id: "535", name: "Helsingborgs IF", shortName: "Helsingborgs IF", abbreviation: "HIF",
            logo: URL(string: "https://information-20ca4.kxcdn.com/teamImages/HIF/lf89k8un-HIF_emblem.png")
        )
    ]
}

struct Side: Hashable {
    var team: Team
    var score: Int?
    var shootout: Int?
}

struct Goal: Hashable {
    let teamID: String
    let minute: String
    let scorer: String
    let note: String?
}

enum Sport: String, CaseIterable, Identifiable {
    case football = "Football"
    case hockey = "Ice hockey"
    case rugby = "Rugby"
    var id: String { rawValue }
}

enum MatchPhase {
    case upcoming
    case live
    case finished
    /// Postponed, cancelled or abandoned.
    case off
}

struct Match: Hashable, Identifiable {
    let id: String
    var kickoff: Date
    /// False when the league has only published the date, not the time.
    var timeConfirmed: Bool
    var leagueSlug: String
    var leagueName: String
    /// Only set for matches from Superettan's feed, which needs it to look one up.
    var season: Int?
    var home: Side
    var away: Side
    var phase: MatchPhase
    /// "67'", "HT", "FT", "Postponed"…
    var statusText: String
    /// Tries in rugby.
    var goals: [Goal]
    var link: URL?

    func involves(_ teamIDs: Set<String>) -> Bool {
        teamIDs.contains(home.team.id) || teamIDs.contains(away.team.id)
    }

    var sport: Sport { Feeds.sport(leagueSlug: leagueSlug) }

    /// Points in rugby.
    var totalGoals: Int { (home.score ?? 0) + (away.score ?? 0) }

    /// Long form for notifications: "AIK 2–1 Hammarby".
    var fullScore: String {
        var text = "\(home.team.shortName) \(home.score ?? 0)–\(away.score ?? 0) \(away.team.shortName)"
        if let h = home.shootout, let a = away.shootout {
            text += " (\(h)–\(a) pens)"
        }
        return text
    }

    var kickoffTime: String {
        timeConfirmed ? kickoff.formatted(date: .omitted, time: .shortened) : "TBC"
    }
}

struct League: Hashable, Identifiable {
    let slug: String
    let name: String
    var id: String { slug }
}

/// The standings of a league, in several groups for some.
struct LeagueTable: Hashable {
    struct Column: Hashable {
        let title: String
        let meaning: String
        var width: CGFloat = 22
    }

    struct Row: Hashable {
        let position: Int
        let team: Team
        /// One for each column.
        let values: [String]
    }

    struct Group: Hashable {
        /// Empty if it is the only one.
        let name: String
        let rows: [Row]
    }

    /// "2026-27"
    let season: String
    let columns: [Column]
    let groups: [Group]

    static let played = Column(title: "P", meaning: "Played")
    static let won = Column(title: "W", meaning: "Won")
    static let drawn = Column(title: "D", meaning: "Drawn")
    static let lost = Column(title: "L", meaning: "Lost")
    static let overtimeWon = Column(title: "OTW", meaning: "Won in overtime or shootout", width: 28)
    static let overtimeLost = Column(title: "OTL", meaning: "Lost in overtime or shootout", width: 28)
    static let difference = Column(title: "+/–", meaning: "Goal or point difference", width: 38)
    static let points = Column(title: "Pts", meaning: "Points", width: 28)

    /// For football and rugby.
    static let standardColumns = [played, won, drawn, lost, difference, points]

    static func signed(_ number: Int) -> String { number > 0 ? "+\(number)" : String(number) }
}

/// A league the user follows as a whole.
struct FollowedLeague: Codable, Hashable, Identifiable {
    let slug: String
    let name: String
    /// Off from the start, as a full round can mean 30 goals.
    var notifies = false
    var id: String { slug }
}

struct LeagueGroup: Identifiable {
    let sport: Sport
    let name: String
    let leagues: [League]
    var id: String { name }

    /// To add a league, add a line here. The slug is the last part of the
    /// league's address on espn.com, e.g. espn.com/soccer/league/_/name/eng.1
    /// For rugby union it is "rugby/" and the number in espn.com/rugby/…/league/267979
    static let all: [LeagueGroup] = [
        LeagueGroup(sport: .football, name: "Nordics", leagues: [
            League(slug: "swe.1", name: "Allsvenskan"),
            League(slug: Superettan.leagueSlug, name: "Superettan"),
            League(slug: "nor.1", name: "Eliteserien"),
            League(slug: "den.1", name: "Danish Superliga")
        ]),
        LeagueGroup(sport: .football, name: "England", leagues: [
            League(slug: "eng.1", name: "Premier League"),
            League(slug: "eng.2", name: "Championship"),
            League(slug: "eng.3", name: "League One"),
            League(slug: "eng.4", name: "League Two"),
            League(slug: "eng.5", name: "National League")
        ]),
        LeagueGroup(sport: .football, name: "Spain, Italy, Germany, France", leagues: [
            League(slug: "esp.1", name: "LaLiga"),
            League(slug: "esp.2", name: "LaLiga 2"),
            League(slug: "ita.1", name: "Serie A"),
            League(slug: "ita.2", name: "Serie B"),
            League(slug: "ger.1", name: "Bundesliga"),
            League(slug: "ger.2", name: "2. Bundesliga"),
            League(slug: "fra.1", name: "Ligue 1"),
            League(slug: "fra.2", name: "Ligue 2")
        ]),
        LeagueGroup(sport: .football, name: "Rest of Europe", leagues: [
            League(slug: "ned.1", name: "Eredivisie"),
            League(slug: "ned.2", name: "Eerste Divisie"),
            League(slug: "por.1", name: "Primeira Liga"),
            League(slug: "bel.1", name: "Belgian Pro League"),
            League(slug: "sco.1", name: "Scottish Premiership"),
            League(slug: "sco.2", name: "Scottish Championship"),
            League(slug: "tur.1", name: "Süper Lig"),
            League(slug: "aut.1", name: "Austrian Bundesliga"),
            League(slug: "gre.1", name: "Greek Super League"),
            League(slug: "rus.1", name: "Russian Premier League")
        ]),
        LeagueGroup(sport: .football, name: "National cups", leagues: [
            League(slug: Superettan.cupSlug, name: "Svenska Cupen"),
            League(slug: "eng.fa", name: "FA Cup"),
            League(slug: "eng.league_cup", name: "League Cup (England)"),
            League(slug: "sco.tennents", name: "Scottish Cup"),
            League(slug: "sco.cis", name: "Scottish League Cup"),
            League(slug: "esp.copa_del_rey", name: "Copa del Rey"),
            League(slug: "ita.coppa_italia", name: "Coppa Italia"),
            League(slug: "ger.dfb_pokal", name: "DFB-Pokal"),
            League(slug: "fra.coupe_de_france", name: "Coupe de France"),
            League(slug: "ned.cup", name: "KNVB Beker"),
            League(slug: "por.taca.portugal", name: "Taça de Portugal")
        ]),
        LeagueGroup(sport: .football, name: "European cups", leagues: [
            League(slug: "uefa.champions", name: "Champions League"),
            League(slug: "uefa.europa", name: "Europa League"),
            League(slug: "uefa.europa.conf", name: "Conference League")
        ]),
        LeagueGroup(sport: .football, name: "Women", leagues: [
            League(slug: "eng.w.1", name: "Women's Super League"),
            League(slug: "esp.w.1", name: "Liga F"),
            League(slug: "fra.w.1", name: "Première Ligue"),
            League(slug: "ned.w.1", name: "Vrouwen Eredivisie"),
            League(slug: "usa.nwsl", name: "NWSL"),
            League(slug: "uefa.wchampions", name: "Women's Champions League"),
            League(slug: Superettan.womensCupSlug, name: "Svenska Cupen, women"),
            League(slug: "eng.w.fa", name: "Women's FA Cup")
        ]),
        LeagueGroup(sport: .football, name: "Americas and Saudi Arabia", leagues: [
            League(slug: "conmebol.libertadores", name: "Copa Libertadores"),
            League(slug: "usa.1", name: "MLS"),
            League(slug: "mex.1", name: "Liga MX"),
            League(slug: "ksa.1", name: "Saudi Pro League")
        ]),
        LeagueGroup(sport: .football, name: "National teams", leagues: [
            League(slug: "uefa.nations", name: "Nations League"),
            League(slug: "fifa.world", name: "World Cup")
        ]),
        LeagueGroup(sport: .football, name: "Junior national teams", leagues: [
            League(slug: "uefa.euro_u21", name: "U21 Euro"),
            League(slug: "uefa.euro_u21_qual", name: "U21 Euro qualifying"),
            League(slug: "uefa.euro.u19", name: "U19 Euro"),
            League(slug: "fifa.world.u20", name: "U20 World Cup"),
            League(slug: "fifa.world.u17", name: "U17 World Cup")
        ]),
        LeagueGroup(sport: .hockey, name: "Ice hockey", leagues: [
            League(slug: SHL.leagueSlug, name: "SHL"),
            League(slug: ESPN.nhlSlug, name: "NHL"),
            League(slug: WorldJuniors.leagueSlug, name: "World Juniors")
        ]),
        LeagueGroup(sport: .rugby, name: "Rugby union, Europe", leagues: [
            League(slug: "rugby/267979", name: "Prem Rugby (England)"),
            League(slug: "rugby/270559", name: "Top 14 (France)"),
            League(slug: "rugby/270557", name: "United Rugby Championship"),
            League(slug: "rugby/271937", name: "Champions Cup"),
            League(slug: "rugby/272073", name: "Challenge Cup")
        ]),
        LeagueGroup(sport: .rugby, name: "Rugby union, rest of the world", leagues: [
            League(slug: "rugby/242041", name: "Super Rugby Pacific"),
            League(slug: "rugby/270563", name: "NPC (New Zealand)"),
            League(slug: "rugby/289262", name: "Major League Rugby (USA)"),
            League(slug: "rugby/289279", name: "URBA Top 14 (Argentina)")
        ]),
        LeagueGroup(sport: .rugby, name: "Rugby union, national teams", leagues: [
            League(slug: "rugby/180659", name: "Six Nations"),
            League(slug: WorldRugby.championshipSlug, name: "Nations Championship"),
            League(slug: WorldRugby.cupSlug, name: "Nations Cup"),
            League(slug: "rugby/244293", name: "Rugby Championship"),
            League(slug: "rugby/164205", name: "Rugby World Cup"),
            League(slug: "rugby/289234", name: "Test matches"),
            League(slug: "rugby/289237", name: "Women's Rugby World Cup")
        ]),
        LeagueGroup(sport: .rugby, name: "Rugby league", leagues: [
            League(slug: "rugby-league/3", name: "NRL")
        ])
    ]

    static func leagueName(slug: String) -> String? {
        all.lazy.flatMap { $0.leagues }.first { $0.slug == slug }?.name
    }
}
