import Foundation

/// Reads the pages of fiawec.com, which has no feed. The results are those of the Hypercar class, and come once the
/// race is over.
enum WEC {
    private static let site = "https://www.fiawec.com/en/"
    private static let hour: TimeInterval = 3600

    // MARK: Requests

    static func schedule() async throws -> [RaceSession] {
        var races: [String] = []
        for year in Racing.years {
            do {
                races += raceNames(in: try await page("season/\(year)", maxAge: 12 * hour), year: year)
            } catch let error as URLError where error.code == .fileDoesNotExist {
                // Next year's isn't out.
                continue
            }
        }
        let loaded = await Racing.each(races) { try await sessions(race: $0) }
        guard loaded.count == races.count else { throw URLError(.cannotLoadFromNetwork) }
        return loaded.flatMap { $0 }
    }

    /// "6-hours-of-monza-2026"
    private static func raceNames(in page: String, year: Int) -> [String] {
        let names = page.components(separatedBy: "/en/race/").dropFirst().compactMap { $0.components(separatedBy: "\"").first }
        return Set(names).filter { $0.hasSuffix("-\(year)") && !$0.contains("prologue") }.sorted()
    }

    private static func sessions(race: String) async throws -> [RaceSession] {
        let path = "race/\(race)"
        var found = sessions(in: try await page(path, maxAge: 12 * hour), race: race)
        // The links to the results show up during the weekend.
        if found.contains(where: { abs($0.session.start.timeIntervalSinceNow) < 4 * 24 * hour }) {
            found = sessions(in: try await page(path, maxAge: 4 * 60), race: race)
        }
        var result: [RaceSession] = []
        for (item, resultsPath) in found {
            var session = item
            if session.phase == .finished, Racing.isRecent(session.start), let resultsPath = resultsPath {
                await session.loadOrder { entrants(in: try await page(resultsPath, maxAge: 0)) }
                if !session.order.isEmpty {
                    session.link = URL(string: site + resultsPath)
                }
            }
            result.append(session)
        }
        return result
    }

    static func table() async throws -> LeagueTable? {
        let page = try await self.page("page/manufacturers-classification", maxAge: 0)
        // Each championship has a button that folds its table.
        let groups = page.components(separatedBy: "btn-collapse-angle").dropFirst().compactMap { part -> LeagueTable.Group? in
            let name = HTML.text("<" + (part.components(separatedBy: "</button").first ?? ""))
            let rows = HTML.rows(in: part.components(separatedBy: "</table").first ?? "").compactMap(row)
            return rows.isEmpty ? nil : LeagueTable.Group(name: shortened(championship: name), rows: rows)
        }
        guard !groups.isEmpty else { return nil }
        let title = page.components(separatedBy: "<title>").dropFirst().first ?? ""
        let season = title.components(separatedBy: .decimalDigits.inverted).first { $0.count == 4 } ?? ""
        return LeagueTable(season: season, columns: [Racing.points], groups: groups)
    }

    private static func page(_ path: String, maxAge: TimeInterval) async throws -> String {
        guard let url = URL(string: site + path) else { throw URLError(.badURL) }
        let data = maxAge > 0
            ? try await RacingCache.shared.data(url, maxAge: maxAge) : try await Web.data(for: URLRequest(url: url))
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Page format

    /// What the page has for search engines. The dates are right, but the times are those at the track with the time
    /// zone of France.
    private struct RaceDTO: Decodable {
        struct Session: Decodable {
            /// "Race - 6 Hours of Monza"
            let name: String
            let startDate: String
        }
        let name: String
        let subEvent: [Session]
    }

    /// The sessions, each with the path to its results if they are out.
    private static func sessions(in page: String, race: String) -> [(session: RaceSession, results: String?)] {
        let scripts = page.components(separatedBy: "application/ld+json\">").dropFirst()
        let event = scripts.lazy.compactMap { script in
            script.components(separatedBy: "</script>").first
                .flatMap { try? JSONDecoder().decode(RaceDTO.self, from: Data($0.utf8)) }
        }.first
        guard let event = event else { return [] }
        let name = event.name
            .replacingOccurrences(of: "^WEC ", with: "", options: .regularExpression)
            .replacingOccurrences(of: " \\d{4}$", with: "", options: .regularExpression)
        let timetable = self.timetable(in: page)

        return event.subEvent.compactMap { item in
            let kind: RaceSession.Kind
            if item.name.hasPrefix("Race") {
                kind = .race
            } else if item.name.hasPrefix("Hyperpole"), item.name.contains("HYPERCAR"), !item.name.hasPrefix("Hyperpole 1") {
                // Le Mans has two, and the second one decides who starts first.
                kind = .qualifying
            } else {
                return nil
            }
            let entry = timetable.first { item.name.hasPrefix($0.title + " - ") }
            // Until there is a time, noon is on the right day in most time zones.
            let timeConfirmed = entry?.start != nil
            guard let start = entry?.start ?? ISODate.date(from: item.startDate.prefix(10) + "T12:00:00Z") else { return nil }

            // The page doesn't say when a session is over.
            let length = kind == .race ? Self.length(of: name) : hour / 2
            let session = RaceSession(
                id: "wec:\(race):\(kind == .race ? "race" : "hyperpole")", leagueSlug: Racing.wecSlug, event: name,
                kind: kind, title: kind == .race ? "Race" : "Hyperpole", start: start, timeConfirmed: timeConfirmed,
                phase: -start.timeIntervalSinceNow > length ? .finished : .upcoming,
                link: URL(string: "\(site)race/\(race)")
            )
            return (session, entry?.results)
        }
    }

    /// The sessions as the page shows them, each with its time and results if there are any yet.
    private static func timetable(in page: String) -> [(title: String, start: Date?, results: String?)] {
        page.components(separatedBy: "<div class=\"fw-bold lh-sm").dropFirst().map { part in
            func find(_ pattern: String) -> String? {
                part.range(of: pattern, options: .regularExpression).map { HTML.text(String(part[$0])) }
            }
            return (
                title: HTML.text("<" + (part.components(separatedBy: "</div").first ?? "")),
                start: find("(?<=data-timestamp=\")\\d+").flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) },
                results: find("page/resultats-1\\?raceId=\\d+&amp;sessionId=\\d+")
            )
        }
    }

    /// Most names say how long the race is. The one that is 1812 km takes about ten hours.
    private static func length(of race: String) -> TimeInterval {
        if race.contains("1812") { return 10 * hour }
        let hours = race.range(of: "\\d+(?= Hours)", options: .regularExpression).flatMap { Double(race[$0]) }
        return (hours ?? 6) * hour
    }

    private static func entrants(in page: String) -> [RaceSession.Entrant] {
        let isRace = page.contains(">Laps<") && page.contains("Total time")
        return HTML.rows(in: page).compactMap { cells in
            // Position, picture, number, team, laps, time and gap. Qualifying has the time before the laps.
            guard cells.count > 6, let position = Int(cells[0]) else { return nil }
            let name = "\(cells[2]) \(capitalized(cells[3]))"
            var gap = cells[6]
            if gap == "-" { gap = "" } else if isRace, gap.first?.isNumber == true { gap = "+" + gap }
            return RaceSession.Entrant(position: position, name: name, shortName: name, gap: gap)
        }
    }

    /// Manufacturers have a position, a name and points. Teams and drivers also have a picture and a number.
    private static func row(_ cells: [String]) -> LeagueTable.Row? {
        guard cells.count > 2, let position = Int(cells[0]), let points = cells.last else { return nil }
        guard cells[1].isEmpty, cells.count > 4 else { return Racing.row(position, capitalized(cells[1]), values: [points]) }
        let crew = cells[3].components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        // "Brendon HARTLEY, Ryō HIRAKAWA" becomes "Hartley, Hirakawa".
        let surnames = crew.map { driver -> String in
            let words = driver.components(separatedBy: " ")
            let surname = words.dropFirst().filter { $0 == $0.uppercased() }
            return surname.isEmpty || words[0] == words[0].uppercased() ? capitalized(driver) : surname.joined(separator: " ").capitalized
        }
        let name = "\(cells[2]) \(surnames.joined(separator: ", "))"
        return Racing.row(position, name, values: [points])
    }

    /// The page has names in capitals. Short words are left as they are, since most are abbreviations: "BMW M Team WRT".
    private static func capitalized(_ name: String) -> String {
        name.components(separatedBy: " ").map { $0.count > 4 || $0 == "TEAM" ? $0.capitalized : $0 }.joined(separator: " ")
    }

    private static func shortened(championship: String) -> String {
        let group = championship.contains("LMGT3") ? "LMGT3" : "Hypercar"
        for kind in ["Manufacturers", "Teams", "Drivers"] where championship.contains(kind) { return "\(group) \(kind.lowercased())" }
        return championship
    }
}

/// Just enough to read tables.
enum HTML {
    /// The text of each cell, for rows that have any besides headings.
    static func rows(in page: String) -> [[String]] {
        page.components(separatedBy: "<tr").dropFirst().compactMap { part in
            let row = part.components(separatedBy: "</tr").first ?? ""
            let cells = row.components(separatedBy: "<td").dropFirst().map { cell in
                text("<td" + (cell.components(separatedBy: "</td").first ?? ""))
            }
            return cells.isEmpty ? nil : cells
        }
    }

    static func text(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        for (code, character) in [("&nbsp;", " "), ("&#039;", "'"), ("&quot;", "\""), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: character)
        }
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
