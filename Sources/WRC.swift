import Foundation

/// Rallies from Wikipedia, as wrc.com turns away apps. The season's article has the calendar, the winners and the
/// standings. It has no times, and the winner comes when somebody has written it down.
enum WRC {
    private static let day: TimeInterval = 24 * 3600

    static func schedule() async throws -> [RaceSession] {
        var rallies: [RaceSession] = []
        for year in Racing.years {
            // Next year's may not be written.
            guard let article = try await article(season(year)) else { continue }
            let flags = self.flags(in: article)
            rallies += await Racing.each(self.rallies(in: article, year: year)) { item in
                guard let report = item.report, Racing.isRecent(item.rally.start) else { return item.rally }
                var rally = item.rally
                await rally.loadOrder { entrants(in: try await self.article(report) ?? "", flags: flags) }
                // The rally's own article can be behind.
                if rally.order.first?.name != item.rally.order.first?.name { rally.order = item.rally.order }
                return rally
            }
        }
        return rallies
    }

    /// The latest season that has started.
    static func table() async throws -> LeagueTable? {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        for season in [year, year - 1] {
            guard let article = try await article(self.season(season)) else { continue }
            let groups = ["Drivers", "Manufacturers"].compactMap { name -> LeagueTable.Group? in
                let rows = standings(in: article, after: "World Rally Championship for \(name)==")
                return rows.isEmpty ? nil : LeagueTable.Group(name: name, rows: rows)
            }
            if !groups.isEmpty {
                return LeagueTable(season: String(season), columns: [Racing.points], groups: groups)
            }
        }
        return nil
    }

    private static func season(_ year: Int) -> String { "\(year) World Rally Championship" }

    /// The source of an article, or nil if there is none.
    private static func article(_ title: String) async throws -> String? {
        struct Response: Decodable {
            struct Parse: Decodable { let wikitext: String }
            struct Failure: Decodable { let code: String }
            let parse: Parse?
            let error: Failure?
        }
        var parts = URLComponents(string: "https://en.wikipedia.org/w/api.php")
        let query = ["action": "parse", "prop": "wikitext", "redirects": "1", "format": "json", "formatversion": "2", "page": title]
        parts?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts?.url else { throw URLError(.badURL) }
        let response = try JSONDecoder().decode(Response.self, from: try await Web.data(for: URLRequest(url: url)))
        if response.error?.code == "missingtitle" { return nil }
        guard let text = response.parse?.wikitext else { throw URLError(.cannotParseResponse) }
        // The sources are full of characters that mean something in tables.
        return text
            .replacingOccurrences(of: "<ref[^>/]*/>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<ref[\\s\\S]*?</ref>", with: "", options: .regularExpression)
    }

    // MARK: Article format

    /// The rallies, each with the title of its own article once there is a winner.
    private static func rallies(in article: String, year: Int) -> [(rally: RaceSession, report: String?)] {
        // Round, rally, driver, co-driver, team, time and article.
        var results: [String: (winner: RaceSession.Entrant, report: String?)] = [:]
        for cells in rows(in: article, after: "Season summary==") where cells.count > 6 {
            guard let rally = target(cells[1]), let name = label(cells[2]), let flag = flag(cells[2]) else { continue }
            let winner = RaceSession.Entrant(position: 1, name: name, shortName: Racing.shortened(name), flag: Racing.flag(flag))
            results[rally] = (winner, target(cells[6]))
        }

        // Round, first day, last day and rally.
        return rows(in: article, after: "!Start date").compactMap { cells in
            guard cells.count > 3, Int(cells[0]) != nil, let id = target(cells[3]), let name = label(cells[3]),
                  let start = date(cells[1], year), let end = date(cells[2], year) else { return nil }
            let result = results[id]
            let isOver = result != nil || -end.timeIntervalSinceNow > day
            var page = URLComponents(string: "https://en.wikipedia.org")
            page?.path = "/wiki/\((result?.report ?? season(year)).replacingOccurrences(of: " ", with: "_"))"
            let rally = RaceSession(
                id: "wrc:\(year):\(id)", leagueSlug: Racing.wrcSlug, event: name, kind: .rally, title: "Rally",
                start: start, end: end, timeConfirmed: false, phase: isOver ? .finished : .upcoming,
                order: result.map { [$0.winner] } ?? [], link: page?.url
            )
            return (rally, result?.report)
        }
    }

    /// Position, position in class, number, driver, co-driver, team, car, time and gap.
    private static func entrants(in article: String, flags: [String: String]) -> [RaceSession.Entrant] {
        rows(in: article, after: "Classification==").compactMap { cells in
            guard cells.count > 8, let position = Int(cells[0]), let name = label(cells[3]) else { return nil }
            return RaceSession.Entrant(
                position: position, name: name, shortName: Racing.shortened(name),
                flag: flags[name].flatMap { Racing.flag($0) }, gap: position == 1 ? "" : cells[8]
            )
        }
    }

    private static func standings(in article: String, after heading: String) -> [LeagueTable.Row] {
        var rows: [LeagueTable.Row] = []
        for cells in self.rows(in: article, after: heading) {
            // Those who are level share a cell for the position, and maybe one for the points.
            let position = cells.first.flatMap { Int($0) }
            guard let column = cells.prefix(2).firstIndex(where: { flag($0) != nil }), let name = label(cells[column]),
                  let place = position ?? rows.last?.position else { continue }
            guard let points = cells.last.flatMap({ Int($0) }).map(String.init) ?? rows.last?.values.last else { continue }
            rows.append(Racing.row(place, name, flag: flag(cells[column]).flatMap { Racing.flag($0) }, values: [points]))
        }
        return rows
    }

    /// The cells of the first table after a text. Each cell has a line of its own.
    private static func rows(in article: String, after heading: String) -> [[String]] {
        guard let start = article.range(of: heading)?.upperBound else { return [] }
        let table = article[start...].components(separatedBy: "\n|}").first ?? ""
        return table.components(separatedBy: "\n|-").map { row in
            row.components(separatedBy: "\n").filter { $0.hasPrefix("|") || $0.hasPrefix("!") }.map { line in
                line.dropFirst()
                    // The style of the cell: align=center|
                    .replacingOccurrences(of: "^[^\\[\\]{}|]*\\|(?!\\|)", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "'''", with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
        }
    }

    /// What a link shows: "Rally" in [[Article|Rally]] and [[Rally]].
    private static func label(_ cell: String) -> String? { link(cell)?.components(separatedBy: "|").last }
    private static func target(_ cell: String) -> String? { link(cell)?.components(separatedBy: "|").first }

    private static func link(_ cell: String) -> String? {
        guard let range = cell.range(of: "(?<=\\[\\[)[^\\]]+(?=\\]\\])", options: .regularExpression) else { return nil }
        return String(cell[range])
    }

    /// "SWE" in {{flagicon|SWE}}
    private static func flag(_ cell: String) -> String? {
        guard let range = cell.range(of: "(?<=\\{\\{flagicon\\|)[A-Z]{3}(?=[|}])", options: .regularExpression) else { return nil }
        return String(cell[range])
    }

    /// The flag of everyone who is named next to one.
    private static func flags(in article: String) -> [String: String] {
        var flags: [String: String] = [:]
        for part in article.components(separatedBy: "{{flagicon|").dropFirst() {
            guard let end = part.range(of: "\n")?.lowerBound ?? part.indices.last else { continue }
            let line = String(part[..<end])
            if let name = label(line), line.dropFirst(3).hasPrefix("}}") { flags[name] = String(line.prefix(3)) }
        }
        return flags
    }

    /// From "22 January". The day is the same wherever the user is.
    private static func date(_ text: String, _ year: Int) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMMM yyyy"
        return formatter.date(from: "\(text) \(year)")
    }
}
