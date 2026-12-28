import AppKit
import SwiftUI

// MARK: - The page

struct FantasyView: View {
    @ObservedObject private var fantasy = FantasyStore.shared

    var body: some View {
        VStack(spacing: 0) {
            FantasyBar(fantasy: fantasy)
            Divider()
            if fantasy.showsLeagues {
                FantasyLeagues(fantasy: fantasy)
            } else if !fantasy.hasLoaded {
                FantasyPlaceholder(hasFailed: fantasy.hasFailed)
            } else if let shown = fantasy.gameweek, shown.isNext {
                FantasyDeadline(fantasy: fantasy, gameweek: shown)
            } else {
                FantasyPoints(fantasy: fantasy)
            }
        }
    }
}

/// Which gameweek, and what to show of it.
struct FantasyBar: View {
    @ObservedObject var fantasy: FantasyStore

    var body: some View {
        HStack(spacing: 8) {
            Picker("Gameweek", selection: Binding(get: { fantasy.shownGameweek?.id ?? 0 }, set: fantasy.choose)) {
                if fantasy.shownGameweek == nil { Text("Gameweek").tag(0) }
                ForEach(fantasy.gameweeks, id: \.id) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
            Picker("Show", selection: $fantasy.showsLeagues) {
                Text("Team").tag(false)
                Text("Leagues").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// The outline of the page until it has loaded.
struct FantasyPlaceholder: View {
    let hasFailed: Bool

    var body: some View {
        if hasFailed {
            FantasyMessage(text: "Couldn't load your fantasy team")
        } else {
            VStack(spacing: Layout.spacing) {
                FantasySummary(points: 10, place: "2nd in League name")
                FantasySectionCard(section: FantasySection(title: "Playing", rows: (0..<11).map {
                    FantasyRow(id: $0, name: "Player name", club: Team(id: "", name: "", shortName: "", abbreviation: ""), value: "10")
                }), page: nil)
            }
            .pageLayout()
            .skeleton()
        }
    }
}

struct FantasyMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Team

/// A gameweek whose deadline has passed.
struct FantasyPoints: View {
    @ObservedObject var fantasy: FantasyStore

    var body: some View {
        if let points = fantasy.points, let team = fantasy.team, let gameweek = fantasy.gameweek {
            ScrollView {
                VStack(spacing: Layout.spacing) {
                    FantasySummary(points: points, place: fantasy.place)
                    ForEach(fantasy.sections) { section in
                        FantasySectionCard(section: section, page: team.game.page("entry/\(team.id)/event/\(gameweek.id)"))
                    }
                }
                .pageLayout()
            }
        } else {
            FantasyMessage(text: "Your team wasn't in the game yet")
        }
    }
}

/// The gameweek whose deadline is next.
struct FantasyDeadline: View {
    @ObservedObject var fantasy: FantasyStore
    let gameweek: FantasyGameweek

    var body: some View {
        let game = fantasy.team?.game
        ScrollView {
            VStack(spacing: Layout.spacing) {
                Card(title: "Deadline") {
                    HStack(spacing: 8) {
                        Text(deadline)
                            .font(.title2.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: 0)
                        if gameweek.deadline > Date() {
                            Button("Make transfers") { game?.page("transfers").map { _ = NSWorkspace.shared.open($0) } }
                        }
                    }
                    .padding(.horizontal, Layout.inset)
                    .padding(.vertical, 8)
                }
                if let squad = fantasy.squadSection {
                    FantasySectionCard(section: squad, page: game?.page("my-team"))
                }
            }
            .pageLayout()
        }
    }

    private var deadline: String {
        let date = gameweek.deadline, calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow \(time)" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " " + time
    }
}

struct FantasySummary: View {
    let points: Int
    let place: String

    var body: some View {
        Card(title: "") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(points == 1 ? "1 point" : "\(points) points")
                    .font(.title2.monospacedDigit().weight(.semibold))
                Spacer(minLength: 0)
                Text(place)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 8)
        }
    }
}

struct FantasySectionCard: View {
    let section: FantasySection
    /// Where a click on a player goes.
    let page: URL?

    var body: some View {
        Card(title: section.title, detail: section.detail, tint: section.isLive ? .green : .primary) {
            VStack(spacing: 0) {
                ForEach(section.rows) { row in
                    Button {
                        if let page = page { NSWorkspace.shared.open(page) }
                    } label: {
                        FantasyPlayerRow(row: row)
                    }
                    .buttonStyle(RowButtonStyle())
                    .help("Open your team's page")
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct FantasyPlayerRow: View {
    let row: FantasyRow

    var body: some View {
        HStack(spacing: 6) {
            Crest(url: row.club.logo)
            Text(row.name).layoutPriority(1)
            if row.isCaptain {
                Text("C")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Color.primary.opacity(0.16)))
                    .accessibilityLabel("Captain")
            }
            Spacer(minLength: 4)
            Text(row.note)
                .font(.caption)
                .foregroundColor(row.isDoubtful ? .orange : .secondary)
            if !row.value.isEmpty {
                Text(row.value)
                    .font(.callout.monospacedDigit().weight(row.isWaiting ? .regular : .semibold))
                    .foregroundColor(row.isWaiting ? .secondary : .primary)
                    .fixedSize()
                    .frame(minWidth: 20, alignment: .trailing)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, Layout.inset)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Leagues

struct FantasyLeagues: View {
    @ObservedObject var fantasy: FantasyStore

    var body: some View {
        let tables = fantasy.tableLeagues, ranked = fantasy.rankedLeagues
        if !fantasy.hasLoadedLeagues || !fantasy.hasLoaded {
            if fantasy.hasFailed {
                FantasyMessage(text: "Couldn't load your leagues")
            } else {
                FantasyTableCard(fantasy: fantasy, table: .placeholder).pageLayout().skeleton()
            }
        } else if tables.isEmpty && ranked.isEmpty {
            FantasyMessage(text: "No leagues in this gameweek")
        } else {
            ScrollView {
                VStack(spacing: Layout.spacing) {
                    ForEach(tables) { league in
                        if let table = fantasy.table(of: league) {
                            FantasyTableCard(fantasy: fantasy, table: table)
                        } else {
                            FantasyTableCard(fantasy: fantasy, table: .placeholder(of: league)).skeleton()
                        }
                    }
                    if !ranked.isEmpty {
                        // The site only counts these once a day.
                        Card(title: "Large leagues", detail: fantasy.leagueGameweek?.isFinal == true ? "" : "Not live") {
                            VStack(spacing: 0) { ForEach(ranked) { rankRow($0) } }.padding(.vertical, 4)
                        }
                    }
                }
                .pageLayout()
            }
        }
    }

    private func rankRow(_ league: FantasyLeague) -> some View {
        Button {
            fantasy.team?.game.page("leagues/\(league.id)/standings/c").map { _ = NSWorkspace.shared.open($0) }
        } label: {
            HStack(spacing: 8) {
                Text(league.name)
                Spacer(minLength: 0)
                Text((league.rank ?? 0).formatted()).fontWeight(.semibold)
            }
            .font(.callout.monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .help("Open the league's page")
    }
}

struct FantasyTableCard: View {
    @ObservedObject var fantasy: FantasyStore
    let table: FantasyTable

    var body: some View {
        Card(title: table.league.name) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    column("To play", 48).help("Players whose match hasn't started")
                    column("GW", 34).help("Points this gameweek")
                    column("Total", 48).help("Points this season")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, Layout.inset)
                .padding(.top, 6)
                .padding(.bottom, 2)

                ForEach(table.rows) { row in
                    Button {
                        guard let game = fantasy.team?.game, let gameweek = fantasy.leagueGameweek,
                              let page = game.page("entry/\(row.id)/event/\(gameweek.id)") else { return }
                        NSWorkspace.shared.open(page)
                    } label: {
                        self.row(row, isOwn: row.id == fantasy.team?.id)
                    }
                    .buttonStyle(RowButtonStyle())
                    .help("Open the team's page")
                }
            }
            .padding(.bottom, 4)
        }
    }

    private func row(_ row: FantasyTable.Row, isOwn: Bool) -> some View {
        HStack(spacing: 0) {
            Text(String(row.rank))
                .foregroundColor(.secondary)
                .frame(width: 18, alignment: .leading)
            Image(systemName: row.move > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: 7))
                .foregroundColor(.secondary)
                .opacity(row.move == 0 ? 0 : 1)
                .frame(width: 14, alignment: .leading)
                .accessibilityLabel(row.move == 0 ? "" : row.move > 0 ? "Up \(row.move)" : "Down \(-row.move)")
            Text(row.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            column(String(row.toPlay), 48).foregroundColor(.secondary)
            column(String(row.points), 34)
            column(row.total.formatted(), 48).font(.callout.monospacedDigit().weight(.semibold))
        }
        .font(.callout.monospacedDigit().weight(isOwn ? .semibold : .regular))
        .lineLimit(1)
        .padding(.horizontal, Layout.inset)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(isOwn ? 0.2 : 0))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func column(_ text: String, _ width: CGFloat) -> some View {
        Text(text).frame(width: width, alignment: .trailing)
    }
}

private extension FantasyTable {
    static let placeholder = placeholder(of: FantasyLeague(id: 0, name: "League name", isPrivate: true, size: 8, rank: nil, firstGameweek: 1))

    /// As long as the real one.
    static func placeholder(of league: FantasyLeague) -> FantasyTable {
        FantasyTable(league: league, rows: (1...max(1, league.size)).map {
            Row(id: -$0, name: "Team name", rank: $0, move: 0, toPlay: 1, points: 10, total: 1000)
        })
    }
}

// MARK: - Settings

struct FantasySettings: View {
    @ObservedObject private var fantasy = FantasyStore.shared

    var body: some View {
        Card(title: "Your fantasy team") {
            if let team = fantasy.team {
                HStack(spacing: 8) {
                    Text(team.name).lineLimit(1)
                    Spacer()
                    Button {
                        fantasy.remove()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(IconButtonStyle())
                    .help("Remove")
                    .accessibilityLabel("Remove \(team.name)")
                }
                .padding(.horizontal, Layout.inset)
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Link to your Points page", text: $fantasy.link)
                            .textFieldStyle(.roundedBorder)
                            .help("Open Points on the game's website and copy the address")
                        Text(fantasy.searchState == .failed ? "No team found at that address" : "Premier League, Allsvenskan or Eliteserien")
                            .font(.caption)
                            .foregroundColor(fantasy.searchState == .failed ? .orange : .secondary)
                    }
                    .padding(Layout.inset)
                    if let found = fantasy.found {
                        Divider()
                        addRow(found)
                    } else if fantasy.searchState == .loading {
                        Divider()
                        addRow(FantasyTeam(game: .premierLeague, id: 0, name: "Team name", firstGameweek: 1)).skeleton()
                    }
                }
            }
        }
    }

    private func addRow(_ team: FantasyTeam) -> some View {
        Button {
            fantasy.add(team)
        } label: {
            HStack(spacing: 8) {
                Text(team.name).lineLimit(1)
                Spacer()
                Image(systemName: "plus.circle").foregroundColor(.secondary)
            }
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel("Add \(team.name)")
    }
}

/// Among the other notifications, once there is a team.
struct FantasyToggles: View {
    @ObservedObject private var fantasy = FantasyStore.shared

    var body: some View {
        if fantasy.team != nil {
            Toggle("Fantasy goals and assists", isOn: $fantasy.notifyGoals)
            Toggle("Fantasy deadline", isOn: $fantasy.notifyDeadline)
        }
    }
}
