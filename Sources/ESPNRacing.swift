import Foundation

/// ESPN's feed for F1, IndyCar and NASCAR. The slugs hold its whole path: "racing/f1".
enum ESPNRacing {
    static let f1Slug = "racing/f1"
    static let indyCarSlug = "racing/irl"
    static let nascarSlug = "racing/nascar-premier"

    static func schedule(_ slug: String) async throws -> [RaceSession] {
        var sessions: [RaceSession] = []
        for year in Racing.years { sessions += try await self.sessions(slug, dates: String(year)) }
        return sessions
    }

    private static func sessions(_ slug: String, dates: String) async throws -> [RaceSession] {
        try await ESPN.get("\(slug)/scoreboard", ["dates": dates], as: EventsDTO.self)
            .events.compactMap { $0.value }.flatMap { $0.sessions(slug: slug) }
    }

    static func table(_ slug: String) async throws -> LeagueTable? {
        let table = try await ESPN.get("\(slug)/standings", [:], as: TableDTO.self, base: ESPN.tableBase)
        let groups = (table.children ?? []).filter { !($0.standings?.entries ?? []).isEmpty }
        guard let season = groups.first?.standings?.season else { return nil }
        // Only NASCAR's counts the wins.
        let hasWins = groups.contains { $0.standings?.entries?.first?.value?.stat("wins") != nil }
        return LeagueTable(
            season: season,
            columns: hasWins ? [LeagueTable.won, Racing.points] : [Racing.points],
            groups: groups.map { group in
                let entries = (group.standings?.entries ?? []).compactMap { $0.value }
                let rows = entries.compactMap { $0.row(hasWins: hasWins) }.sorted { $0.position < $1.position }
                return LeagueTable.Group(name: groups.count > 1 ? group.title : "", rows: rows)
            }
        )
    }

    // MARK: Feed format

    private struct EventsDTO: Decodable {
        let events: [Lossy<EventDTO>]
    }

    private struct FlagDTO: Decodable { let href: String? }

    private struct AthleteDTO: Decodable {
        let displayName: String
        let shortName: String?
        let flag: FlagDTO?
    }

    private struct EventDTO: Decodable {
        struct Session: Decodable {
            struct Kind: Decodable { let abbreviation: String? }
            struct Competitor: Decodable {
                let order: Int?
                let athlete: AthleteDTO?
            }
            let id: String
            let date: String
            let type: Kind?
            let timeValid: Bool?
            let status: StatusDTO?
            let competitors: [Lossy<Competitor>]?
        }

        let id: String
        let name: String
        let shortName: String?
        let competitions: [Lossy<Session>]
        let links: [Lossy<LinkDTO>]?

        func sessions(slug: String) -> [RaceSession] {
            competitions.compactMap { $0.value.flatMap { session($0, slug: slug) } }
        }

        private func session(_ session: Session, slug: String) -> RaceSession? {
            guard var start = ESPN.date(from: session.date) else { return nil }
            let kind: RaceSession.Kind, title: String
            switch session.type?.abbreviation {
            case "Race", nil: (kind, title) = (.race, "Race")
            case "SR": (kind, title) = (.sprint, "Sprint")
            case "Qual": (kind, title) = (.qualifying, "Qualifying")
            case "SS": (kind, title) = (.qualifying, "Sprint qualifying")
            // Practice.
            default: return nil
            }

            // Midnight in New York stands for a time that isn't set, though F1 has sessions then. Noon is on the right
            // day in more time zones.
            var timeConfirmed = session.timeValid ?? true
            if slug != ESPNRacing.f1Slug, ESPN.easternCalendar.startOfDay(for: start) == start {
                timeConfirmed = false
                start.addTimeInterval(12 * 3600)
            }

            var phase = session.status?.phase ?? .upcoming
            if phase == .live { phase = .upcoming }
            var order: [RaceSession.Entrant] = []
            if phase == .finished {
                let competitors = (session.competitors ?? []).compactMap { $0.value }
                order = competitors.compactMap { competitor in
                    guard let position = competitor.order, let athlete = competitor.athlete else { return nil }
                    return RaceSession.Entrant(
                        position: position, name: athlete.displayName, shortName: athlete.shortName ?? athlete.displayName,
                        flag: athlete.flag?.href.flatMap { URL(string: $0) }
                    )
                }
                order = Array(order.sorted { $0.position < $1.position }.prefix(3))
            }
            return RaceSession(
                id: "\(slug):\(session.id)", leagueSlug: slug,
                event: (shortName ?? name).replacingOccurrences(of: "NASCAR Cup Series at ", with: ""),
                kind: kind, title: title, start: start, timeConfirmed: timeConfirmed,
                phase: phase, statusText: phase == .off ? session.status?.text ?? "" : "", order: order, link: link(slug: slug, phase: phase)
            )
        }

        /// The link for IndyCar and NASCAR is to a shop for tickets.
        private func link(slug: String, phase: MatchPhase) -> URL? {
            let page = (links ?? []).compactMap { $0.value?.href }.first { $0.contains("espn.com/") }
            if let page = page { return URL(string: page) }
            let series = slug == ESPNRacing.nascarSlug ? "sprint" : "indycar"
            return URL(string: phase == .finished
                ? "https://www.espn.com/racing/raceresults/_/series/\(series)/raceId/\(id)"
                : "https://www.espn.com/racing/schedule/_/series/\(series)")
        }
    }

    private struct TableDTO: Decodable {
        struct Group: Decodable {
            struct Standings: Decodable {
                let season: String?
                let entries: [Lossy<Entry>]?
            }
            let name: String?
            let standings: Standings?

            /// "Drivers" instead of "Driver Standings".
            var title: String { (name ?? "").replacingOccurrences(of: " Standings", with: "s") }
        }

        struct Entry: Decodable {
            struct Stat: Decodable {
                /// The name differs between drivers and teams.
                let type: String?
                let displayValue: String?
            }
            struct Constructor: Decodable { let displayName: String }
            let athlete: AthleteDTO?
            let team: Constructor?
            let stats: [Lossy<Stat>]

            func stat(_ type: String) -> String? { stats.first { $0.value?.type == type }?.value?.displayValue }

            func row(hasWins: Bool) -> LeagueTable.Row? {
                guard let position = stat("rank").flatMap({ Int($0) }),
                      let name = athlete?.displayName ?? team?.displayName else { return nil }
                return Racing.row(
                    position, name, flag: athlete?.flag?.href.flatMap { URL(string: $0) },
                    values: (hasWins ? [stat("wins")] : []).map { $0 ?? "–" } + [stat("points") ?? "–"]
                )
            }
        }

        let children: [Group]?
    }
}
