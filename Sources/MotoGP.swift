import Foundation

/// Client for the feed behind motogp.com, for the MotoGP class. Like the others, it is public but undocumented.
enum MotoGP {
    private static let base = "https://api.motogp.pulselive.com/motogp/"
    /// The MotoGP class in the results, the same every season.
    private static let category = "e8c110ad-64aa-4e8e-8a86-f2f152f6a942"
    private static let hour: TimeInterval = 3600

    // MARK: Requests

    static func schedule() async throws -> [RaceSession] {
        var sessions: [RaceSession] = []
        for year in Racing.years {
            // A megabyte, and it only changes when the calendar does.
            let events = try await get("v1/events?seasonYear=\(year)", as: [Lossy<EventDTO>].self, maxAge: 12 * hour)
            sessions += events.compactMap { $0.value }.flatMap { $0.sessions(year: year) }
        }
        // One at a time, as the feed can turn away those who ask for a lot at once. The latest matter most.
        sessions.sort { $0.start > $1.start }
        for index in sessions.indices where sessions[index].phase == .finished && Racing.isRecent(sessions[index].start) {
            let id = sessions[index].id
            await sessions[index].loadOrder { try await order(id) }
        }
        return sessions
    }

    /// The results have IDs of their own, so they are looked up by season, event and session.
    private static func order(_ id: String) async throws -> [RaceSession.Entrant] {
        let parts = id.components(separatedBy: ":")
        guard parts.count == 4, let year = Int(parts[1]) else { return [] }
        guard let season = try await seasons().first(where: { $0.year == year }) else { return [] }
        let events = try await get("v1/results/events?seasonUuid=\(season.id)", as: [ResultEventDTO].self, maxAge: hour / 6)
        guard let event = events.first(where: { $0.short_name == parts[2] && $0.test != true }) else { return [] }
        let sessions = try await get(
            "v1/results/sessions?eventUuid=\(event.id)&categoryUuid=\(category)", as: [ResultSessionDTO].self, maxAge: hour / 6
        )
        // A race that was stopped and started again is listed twice.
        guard let session = sessions.last(where: { $0.name == parts[3] }) else { return [] }
        return try await get("v1/results/session/\(session.id)/classification?test=false", as: ClassificationDTO.self)
            .classification.compactMap { $0.value?.entrant }
    }

    private static func seasons() async throws -> [SeasonDTO] {
        try await get("v1/results/seasons", as: [SeasonDTO].self, maxAge: 24 * hour)
    }

    /// The latest season that has started.
    static func table() async throws -> LeagueTable? {
        for season in try await seasons().sorted(by: { $0.year > $1.year }).prefix(2) {
            func standings(_ type: String) async throws -> StandingsDTO.Lists {
                try await get(
                    "v2/results/world-standings?season=\(season.id)&category=\(category)&type=\(type)", as: StandingsDTO.self
                ).classification
            }
            do {
                let riders = try await standings("rider").rider ?? []
                let teams = try await standings("team").team ?? []
                return LeagueTable(
                    season: String(season.year), columns: [LeagueTable.won, Racing.points],
                    groups: [
                        LeagueTable.Group(name: "Riders", rows: riders.compactMap { $0.value?.row }),
                        LeagueTable.Group(name: "Teams", rows: teams.compactMap { $0.value?.row })
                    ]
                )
            } catch let error as URLError where error.code == .fileDoesNotExist {
                continue
            }
        }
        return nil
    }

    private static func get<T: Decodable>(_ path: String, as type: T.Type, maxAge: TimeInterval = 0) async throws -> T {
        guard let url = URL(string: base + path) else { throw URLError(.badURL) }
        let data = maxAge > 0
            ? try await RacingCache.shared.data(url, maxAge: maxAge) : try await Web.data(for: URLRequest(url: url))
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Feed format

    fileprivate static func id(_ year: Int, _ event: String, _ session: String) -> String {
        "motogp:\(year):\(event):\(session)"
    }

    /// The nations on the grid, now and in recent years. The feed has two letters, and flags go by three.
    private static let flagCodes = [
        "AR": "arg", "AT": "aut", "AU": "aus", "BE": "bel", "BR": "bra", "CO": "col", "CZ": "cze", "DE": "ger",
        "ES": "esp", "FI": "fin", "FR": "fra", "GB": "gbr", "ID": "ina", "IT": "ita", "JP": "jpn", "MY": "mas",
        "NL": "ned", "PT": "por", "TH": "tha", "TR": "tur", "US": "usa", "ZA": "rsa"
    ]

    private struct EventDTO: Decodable {
        struct Broadcast: Decodable {
            struct Category: Decodable { let acronym: String? }
            let shortname: String
            let date_start: String
            let status: String?
            let category: Category?
        }

        let id: String
        let kind: String
        let shortname: String
        let additional_name: String?
        let name: String
        let status: String?
        let date_end: String
        let broadcasts: [Lossy<Broadcast>]?

        func sessions(year: Int) -> [RaceSession] {
            guard kind == "GP", let lastDay = ISODate.date(from: date_end) else { return [] }
            let isOff = status?.hasPrefix("CANCEL") == true || status?.hasPrefix("POSTPONE") == true
            let place = (additional_name ?? "").trimmingCharacters(in: .whitespaces)
            let title = place.isEmpty ? name.capitalized : (place.count > 3 ? place.capitalized : place) + " GP"

            func session(_ code: String, _ start: Date, timeConfirmed: Bool = true, status: String? = nil) -> RaceSession? {
                let kind: RaceSession.Kind, name: String
                switch code {
                // The second one decides who starts first.
                case "Q2": (kind, name) = (.qualifying, "Qualifying")
                case "SPR": (kind, name) = (.sprint, "Sprint")
                case "RAC": (kind, name) = (.race, "Race")
                default: return nil
                }
                // The calendar is kept for hours, so the clock has to tell. Races take 45 minutes.
                let isOver = status == "FINISHED" || -start.timeIntervalSinceNow > hour
                return RaceSession(
                    id: MotoGP.id(year, shortname, code), leagueSlug: Racing.motoGPSlug, event: title,
                    kind: kind, title: name, start: start, timeConfirmed: timeConfirmed,
                    phase: isOff ? .off : isOver ? .finished : .upcoming,
                    statusText: isOff ? (self.status ?? "").capitalized : "",
                    link: URL(string: isOver
                        ? "https://www.motogp.com/en/gp-results/\(year)/\(shortname.lowercased())/motogp/\(code.lowercased())/classification"
                        : "https://www.motogp.com/en/calendar")
                )
            }

            let sessions = (broadcasts ?? []).compactMap { $0.value }.filter { $0.category?.acronym == "MGP" }.compactMap { item in
                ISODate.date(from: item.date_start).flatMap { session(item.shortname, $0, status: item.status) }
            }
            // The timetable comes a few weeks before the race, which is on the last day.
            return sessions.isEmpty ? [session("RAC", lastDay, timeConfirmed: false)].compactMap { $0 } : sessions
        }
    }

    /// "+2.200", or empty for the winner.
    private static func gap(_ text: String?) -> String {
        guard let text = text, let seconds = Double(text), seconds > 0 else { return "" }
        return "+" + text
    }

    private struct SeasonDTO: Decodable {
        let id: String
        let year: Int
    }

    private struct ResultEventDTO: Decodable {
        let id: String
        let short_name: String
        let test: Bool?
    }

    private struct ResultSessionDTO: Decodable {
        let id: String
        let type: String
        let number: Int?

        /// "Q2". A race that has a number was started more than once.
        var name: String { type == "RAC" || type == "SPR" ? type : type + (number.map(String.init) ?? "") }
    }

    private struct RiderDTO: Decodable {
        struct Country: Decodable { let iso: String? }
        let full_name: String
        let country: Country?

        var flag: URL? { country?.iso.flatMap { MotoGP.flagCodes[$0] }.flatMap { Racing.flag($0) } }
    }

    private struct ClassificationDTO: Decodable {
        struct Entry: Decodable {
            struct Gap: Decodable { let first: String? }
            /// None for those who didn't finish.
            let position: Int
            let rider: RiderDTO
            let gap: Gap?

            var entrant: RaceSession.Entrant {
                RaceSession.Entrant(
                    position: position, name: rider.full_name, shortName: Racing.shortened(rider.full_name),
                    flag: rider.flag, gap: MotoGP.gap(gap?.first)
                )
            }
        }
        let classification: [Lossy<Entry>]
    }

    private struct StandingsDTO: Decodable {
        struct Rider: Decodable {
            let position: Int
            let rider: RiderDTO
            let points: Int
            let race_wins: Int?

            var row: LeagueTable.Row {
                Racing.row(
                    position, rider.full_name, flag: rider.flag,
                    values: [race_wins.map(String.init) ?? "–", String(points)]
                )
            }
        }

        struct TeamEntry: Decodable {
            let position: Int
            let team: String
            let points: Int

            var row: LeagueTable.Row { Racing.row(position, team, values: ["", String(points)]) }
        }

        struct Lists: Decodable {
            let rider: [Lossy<Rider>]?
            let team: [Lossy<TeamEntry>]?
        }
        let classification: Lists
    }
}
