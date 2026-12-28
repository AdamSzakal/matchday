import AppKit
import SwiftUI
import WebKit

// All view state lives in Store. That avoids @State, which is a macro from
// Xcode 27 on and may not build with only the Command Line Tools installed.

struct RootView: View {
    static let width: CGFloat = 340
    static let height: CGFloat = 480

    @ObservedObject var store: Store
    @ObservedObject private var fantasy = FantasyStore.shared

    init(store: Store) { self.store = store }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 24)
                .padding(12)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            UpdateNotice()

            Divider()

            FooterView(store: store)
        }
        .frame(width: RootView.width, height: RootView.height)
    }

    @ViewBuilder
    private var header: some View {
        if store.page == .settings {
            HStack {
                Text(Page.settings.rawValue).font(.headline)
                Spacer()
                Button("Done") { store.toggleSettings() }
            }
        } else {
            // All tabs are as wide as the widest, so there is only room for three.
            Picker("Page", selection: $store.page) {
                ForEach(tabs) { page in
                    Text(page.rawValue).tag(page)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var tabs: [Page] { fantasy.team == nil ? [.matches, .results] : [.matches, .results, .fantasy] }

    @ViewBuilder
    private var content: some View {
        switch store.page {
        case .matches:
            VStack(spacing: 0) {
                MatchFilterMenu(store: store)
                MatchesView(store: store)
            }
        case .results:
            VStack(spacing: 0) {
                MatchFilterMenu(store: store, offersTables: true)
                if store.showsTables {
                    TablesView(store: store)
                } else {
                    ResultsView(store: store)
                }
            }
        case .fantasy: FantasyView()
        case .settings: SettingsView(store: store)
        }
    }
}

/// Shown on every page while a newer version is out.
struct UpdateNotice: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let release = updater.available {
            Divider()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Matchday \(release.version) is available")
                        .font(.callout.weight(.semibold))
                    if case .failed(let message) = updater.state {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.orange)
                    } else {
                        Button("What's new") { NSWorkspace.shared.open(release.page) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                .lineLimit(1)
                Spacer()
                if updater.state == .installing {
                    ProgressView().controlSize(.small)
                    Text("Updating…").foregroundColor(.secondary)
                } else {
                    Button("Update") { Task { await updater.install() } }
                        .help("Install the new version and restart Matchday")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.12))
        }
    }
}

/// The version, and a way to look for a newer one right away.
struct VersionRow: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        HStack(spacing: 8) {
            Text("Version \(updater.currentVersion)")
            Spacer()
            switch updater.state {
            case .checking: ProgressView().controlSize(.small)
            case .upToDate: Text("Up to date").foregroundColor(.secondary)
            // With an update at hand, the notice shows what went wrong.
            case .failed(let message) where updater.available == nil:
                Text(message).font(.caption).foregroundColor(.orange)
            default: EmptyView()
            }
            Button("Check for updates") { Task { await updater.check() } }
                .disabled(updater.state == .checking || updater.state == .installing)
        }
    }
}

struct FooterView: View {
    @ObservedObject var store: Store
    @ObservedObject private var fantasy = FantasyStore.shared

    init(store: Store) { self.store = store }

    var body: some View {
        HStack(spacing: 8) {
            Text(status)
                .font(.caption)
                .foregroundColor(errorMessage == nil ? .secondary : .orange)
                .lineLimit(1)
            Spacer()
            if isFantasy ? fantasy.isLoading : store.isLoading {
                // As large as the button it replaces.
                ProgressView().controlSize(.small).frame(width: 16, height: 16)
            } else {
                Button {
                    store.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(IconButtonStyle())
                .help("Refresh")
                .accessibilityLabel("Refresh")
                .disabled(store.followsNothing && fantasy.team == nil)
            }
            Button {
                store.toggleSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(IconButtonStyle())
            .help("Settings")
            .accessibilityLabel("Settings")
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    private var isFantasy: Bool { store.page == .fantasy }

    private var errorMessage: String? {
        isFantasy && fantasy.hasFailed ? "Fantasy couldn't be loaded" : store.errorMessage
    }

    private var status: String {
        if let message = errorMessage { return message }
        guard let date = isFantasy ? fantasy.lastUpdated : store.lastUpdated else { return "" }
        return "Updated \(date.formatted(date: .omitted, time: .shortened))"
    }
}

// MARK: - Matches and results

struct MatchFilterMenu: View {
    @ObservedObject var store: Store
    var offersTables = false

    var body: some View {
        let hasChoice = store.teams.count + store.leagues.count > 1
        if hasChoice || (offersTables && !store.followsNothing) {
            HStack(spacing: 8) {
                if hasChoice { menu }
                Spacer(minLength: 0)
                if offersTables {
                    Picker("Results as", selection: $store.showsTables) {
                        Text("Matches").tag(false)
                        Text("Table").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
        }
    }

    private var menu: some View {
        Picker("Show", selection: $store.filter) {
            Text(store.leagues.isEmpty ? "All teams" : "Everything").tag(MatchFilter.all)
            Divider()
            ForEach(store.teams) { team in
                Text(team.name).tag(MatchFilter.team(team.id))
            }
            if !store.leagues.isEmpty {
                Divider()
                ForEach(store.leagues) { league in
                    Text(league.name).tag(MatchFilter.league(league.slug))
                }
            }
        }
        .labelsHidden()
    }
}

struct MatchesView: View {
    @ObservedObject var store: Store
    @ObservedObject private var racing = RacingStore.shared

    init(store: Store) { self.store = store }

    var body: some View {
        let live = store.filtered(store.liveMatches)
        let days = store.byDay(store.filtered(store.upcomingMatches), store.filtered(racing.upcoming))

        if store.followsNothing {
            NoTeams(store: store)
        } else if live.isEmpty && days.isEmpty {
            NoMatches(store: store, title: "No upcoming matches")
        } else {
            ScrollView {
                LazyVStack(spacing: Layout.spacing) {
                    if !live.isEmpty {
                        MatchCard(store: store, title: "Live now", matches: live, isLive: true)
                    }
                    DayList(store: store, days: days)
                }
                .pageLayout()
            }
        }
    }
}

struct ResultsView: View {
    @ObservedObject var store: Store
    @ObservedObject private var racing = RacingStore.shared

    init(store: Store) { self.store = store }

    var body: some View {
        let days = store.byDay(store.filtered(store.finishedMatches), store.filtered(racing.finished), latestFirst: true)

        if store.followsNothing {
            NoTeams(store: store)
        } else if days.isEmpty {
            NoMatches(store: store, title: "No results yet")
        } else {
            ScrollView {
                LazyVStack(spacing: Layout.spacing) {
                    DayList(store: store, days: days)
                }
                .pageLayout()
            }
        }
    }
}

/// What a new user sees first, and anyone who has removed everything.
struct NoTeams: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sportscourt")
                .font(.system(size: 28))
                .foregroundColor(.secondary)
            VStack(spacing: 4) {
                Text("Follow your teams").font(.headline)
                Text("Their live scores show in the menu bar. You can also follow whole leagues and motorsport.")
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Choose teams") {
                store.isAdding = true
                store.page = .settings
            }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Stands in for a list without matches: the outline of one until the first load is over.
struct NoMatches: View {
    @ObservedObject var store: Store
    let title: String

    var body: some View {
        if store.isLoading || !store.hasLoaded {
            VStack(spacing: Layout.spacing) {
                ForEach(0..<3) { _ in
                    Card(title: "Saturday, 1 January") { MatchRow(match: .placeholder, showsLeague: false) }
                }
            }
            .pageLayout()
            .skeleton()
        } else {
            Text(store.errorMessage == nil ? title : "Couldn't load matches")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TablesView: View {
    @ObservedObject var store: Store

    var body: some View {
        let tables = store.shownTables

        if store.followsNothing {
            NoTeams(store: store)
        } else if !tables.isEmpty {
            ScrollView {
                LazyVStack(spacing: Layout.spacing) {
                    ForEach(tables, id: \.slug) { item in
                        ForEach(item.table.groups, id: \.self) { group in
                            TableCard(store: store, league: store.leagueName(slug: item.slug), table: item.table, group: group)
                        }
                    }
                }
                .pageLayout()
            }
        } else if store.isLoadingTables {
            TableCard(store: store, league: "League name", table: .placeholder, group: LeagueTable.placeholder.groups[0])
                .pageLayout()
                .skeleton()
        } else {
            Text(store.hasFailedTables ? "Couldn't load the table" : "No table for this season")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TableCard: View {
    @ObservedObject var store: Store
    let league: String
    let table: LeagueTable
    let group: LeagueTable.Group

    var body: some View {
        // Teams in motorsport have no crests.
        let hasCrests = group.rows.contains { $0.team.logo != nil } || table == .placeholder
        Card(title: group.name.isEmpty ? league : "\(league), \(group.name)", detail: table.season) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    ForEach(table.columns, id: \.self) { column in
                        Text(column.title)
                            .frame(width: column.width, alignment: .trailing)
                            .help(column.meaning)
                            .accessibilityLabel(column.meaning)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, Layout.inset)
                .padding(.top, 6)
                .padding(.bottom, 2)

                ForEach(group.rows, id: \.self) { row in
                    TableRow(
                        columns: table.columns, row: row, isFollowed: store.isFollowing(row.team), hasCrest: hasCrests
                    )
                }
            }
            .padding(.bottom, 4)
        }
    }
}

struct TableRow: View {
    let columns: [LeagueTable.Column]
    let row: LeagueTable.Row
    let isFollowed: Bool
    let hasCrest: Bool

    var body: some View {
        HStack(spacing: 0) {
            Text(String(row.position))
                .foregroundColor(.secondary)
                .frame(width: 22, alignment: .leading)
            if hasCrest {
                Crest(url: row.team.logo)
                    .padding(.trailing, 6)
            }
            Text(row.team.shortName)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns.indices, id: \.self) { index in
                Text(index < row.values.count ? row.values[index] : "")
                    .fontWeight(index == columns.count - 1 ? .semibold : nil)
                    .frame(width: columns[index].width, alignment: .trailing)
            }
        }
        .font(.callout.monospacedDigit().weight(isFollowed ? .semibold : .regular))
        .lineLimit(1)
        .padding(.horizontal, Layout.inset)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(isFollowed ? 0.2 : 0))
        .accessibilityElement(children: .combine)
    }
}

struct DayList: View {
    @ObservedObject var store: Store
    let days: [DayGroup]

    var body: some View {
        ForEach(days) { group in
            MatchCard(store: store, title: title(for: group.day), matches: group.matches, races: group.races)
        }
    }

    private func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInTomorrow(day) { return "Tomorrow" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

/// Followed teams' matches in full, then the other matches of followed leagues on one line each, then races.
struct MatchCard: View {
    @ObservedObject var store: Store
    let title: String
    let matches: [Match]
    var races: [RaceSession] = []
    var isLive = false

    var body: some View {
        let own = store.ownMatches(matches)
        // A league they all share is named once, at the top.
        let names = own.map { $0.leagueName } + races.map { $0.leagueName }
        let league = names.first ?? ""
        let isShared = names.allSatisfy { $0 == league }
        let groups = store.leagueMatches(matches)

        Card(title: title, detail: isShared ? league : "", tint: isLive ? .green : .primary) {
            VStack(spacing: 0) {
                ForEach(own) { match in
                    if match.id != own.first?.id { line }
                    MatchRow(match: match, showsLeague: !isShared)
                }
                ForEach(groups, id: \.league.id) { group in
                    if !own.isEmpty || group.league != groups.first?.league { line }
                    if store.showsOneLeague {
                        CompactMatchList(matches: group.matches)
                    } else {
                        LeagueFold(
                            store: store, league: group.league, matches: group.matches,
                            id: "\(title)|\(group.league.slug)", isOpenByDefault: isLive
                        )
                    }
                }
                ForEach(races) { race in
                    if !matches.isEmpty || race.id != races.first?.id { line }
                    RaceRow(session: race, showsLeague: !isShared)
                }
            }
        }
    }

    private var line: some View { Divider().padding(.horizontal, Layout.inset) }
}

/// One line for a league, which opens to show its matches.
struct LeagueFold: View {
    @ObservedObject var store: Store
    let league: FollowedLeague
    let matches: [Match]
    let id: String
    let isOpenByDefault: Bool

    var body: some View {
        let isOpen = store.isOpen(group: id, byDefault: isOpenByDefault)
        let count = matches.count == 1 ? "1 match" : "\(matches.count) matches"

        VStack(spacing: 0) {
            Button {
                store.flip(group: id)
            } label: {
                HStack(spacing: 6) {
                    Text(league.name).lineLimit(1)
                    Spacer()
                    Text(count).foregroundColor(.secondary)
                    Chevron(isOpen: isOpen)
                }
                .font(.callout)
                .padding(.horizontal, Layout.inset)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel("\(league.name), \(count)")
            .accessibilityHint(isOpen ? "Hides the matches" : "Shows the matches")

            if isOpen { CompactMatchList(matches: matches) }
        }
    }
}

struct CompactMatchList: View {
    let matches: [Match]

    var body: some View {
        // Left out for all or none of the rows, to keep the scores in line.
        let hasNotes = matches.contains { !$0.compactNote.isEmpty }
        VStack(spacing: 0) {
            ForEach(matches) { CompactMatchRow(match: $0, hasNotes: hasNotes) }
        }
        .padding(.vertical, 4)
    }
}

/// A match on one line, with the score or the kick-off between the teams.
struct CompactMatchRow: View {
    let match: Match
    let hasNotes: Bool

    var body: some View {
        Button {
            if let link = match.link { NSWorkspace.shared.open(link) }
        } label: {
            HStack(spacing: 6) {
                Text(match.home.team.shortName)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Crest(url: match.home.team.logo)
                Text(middle)
                    .font(.callout.monospacedDigit().weight(match.phase == .upcoming ? .regular : .semibold))
                    .frame(width: 44)
                Crest(url: match.away.team.logo)
                Text(match.away.team.shortName)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasNotes {
                    Text(match.compactNote)
                        .font(.caption.monospacedDigit())
                        .foregroundColor(match.phase == .live ? .primary : .secondary)
                        .minimumScaleFactor(0.7)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(highlights: match.link != nil))
        .help(match.link == nil ? "" : "Open match page")
    }

    private var middle: String {
        switch match.phase {
        case .upcoming: return match.kickoffTime
        case .live, .finished: return "\(match.home.score ?? 0)–\(match.away.score ?? 0)"
        case .off: return "–"
        }
    }
}

struct MatchRow: View {
    let match: Match
    let showsLeague: Bool
    @ObservedObject private var fantasy = FantasyStore.shared

    init(match: Match, showsLeague: Bool) {
        self.match = match
        self.showsLeague = showsLeague
    }

    var body: some View {
        Button {
            if let link = match.link { NSWorkspace.shared.open(link) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(spacing: 4) {
                        SideLine(side: match.home, dimmed: lost(match.home, to: match.away))
                        SideLine(side: match.away, dimmed: lost(match.away, to: match.home))
                    }
                    if match.phase != .finished {
                        status
                            .frame(width: 76, alignment: .trailing)
                    }
                }
                ForEach(goalLines + [fantasy.line(for: match)].compactMap { $0 }, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !footnote.isEmpty {
                    Text(footnote)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(highlights: match.link != nil))
        .help(match.link == nil ? "" : "Open match page")
    }

    /// The league, and how the match ended if that wasn't in normal time.
    private var footnote: String {
        var parts = showsLeague ? [match.leagueName] : []
        if match.phase == .finished { parts.append(match.unusualEnding) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private var status: some View {
        switch match.phase {
        case .upcoming:
            Text(match.kickoffTime)
                .font(.body.monospacedDigit())
                .foregroundColor(match.timeConfirmed ? .primary : .secondary)
        case .live:
            Text(match.statusText)
                .font(.body.monospacedDigit().weight(.semibold))
                .lineLimit(1)
        case .finished:
            EmptyView()
        case .off:
            Text(match.statusText)
                .font(.caption)
                .foregroundColor(.orange)
        }
    }

    private func lost(_ side: Side, to other: Side) -> Bool {
        guard match.phase == .finished else { return false }
        let mine = side.score ?? 0
        let theirs = other.score ?? 0
        if mine != theirs { return mine < theirs }
        return (side.shootout ?? 0) < (other.shootout ?? 0)
    }

    /// One line per team that has scored: "ARS: Saka 23', Havertz 60' (pen)".
    private var goalLines: [String] {
        [match.home.team, match.away.team].compactMap { team -> String? in
            let goals = match.goals.filter { $0.teamID == team.id }
            guard !goals.isEmpty else { return nil }
            let list = goals.map { goal -> String in
                let base = "\(goal.scorer) \(goal.minute)"
                guard let note = goal.note else { return base }
                return "\(base) (\(note))"
            }
            return "\(team.abbreviation): " + list.joined(separator: ", ")
        }
    }
}

struct SideLine: View {
    let side: Side
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Crest(url: side.team.logo)
            Text(side.team.shortName)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let score = side.score {
                Text(scoreText(score))
                    .font(.body.monospacedDigit().weight(.semibold))
            }
        }
        .foregroundColor(dimmed ? .secondary : .primary)
    }

    private func scoreText(_ score: Int) -> String {
        if let shootout = side.shootout { return "\(score) (\(shootout))" }
        return String(score)
    }
}

struct Crest: View {
    let url: URL?
    @ObservedObject private var crests = CrestStore.shared

    var body: some View {
        Group {
            if let image = crests.icon(url, side: 18) {
                Image(nsImage: image)
            } else {
                Circle().fill(Color.secondary.opacity(0.15))
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
        .task(id: url) { crests.load(url) }
    }
}

/// Loads and scales crests. AsyncImage can't show SHL's, which are SVG.
@MainActor
final class CrestStore: ObservableObject {
    static let shared = CrestStore()

    /// In the size they were loaded, often 500 pixels.
    @Published private var images: [URL: NSImage] = [:]
    private var icons: [String: NSImage] = [:]
    private var mainColors: [URL: NSColor?] = [:]
    private var loading = Set<URL>()

    func load(_ url: URL?) {
        guard let url = url, images[url] == nil, loading.insert(url).inserted else { return }
        Task {
            if let (data, _) = try? await URLSession.shared.data(from: url), let image = await Self.image(from: data) {
                images[url] = image
            }
            loading.remove(url)
        }
    }

    /// The crest scaled to fit a square, or nil until it has loaded. It has a version for each kind of screen,
    /// because macOS 12 makes large images jagged when it shrinks them itself.
    func icon(_ url: URL?, side: CGFloat) -> NSImage? {
        guard let url = url, let image = images[url] else { return nil }
        let key = "\(side) \(url)"
        if let icon = icons[key] { return icon }
        let icon = Self.scaled(image, side: side)
        icons[key] = icon
        return icon
    }

    /// The crest in solid white or black, scaled like `icon`.
    func mark(_ url: URL?, side: CGFloat, isWhite: Bool) -> NSImage? {
        guard let url = url, let image = images[url] else { return nil }
        let key = "\(isWhite ? "white" : "black") \(side) \(url)"
        if let mark = icons[key] { return mark }
        guard let mark = LogoPixels(image)?.mark(isWhite: isWhite) else { return nil }
        let icon = Self.scaled(mark, side: side)
        icons[key] = icon
        return icon
    }

    func mainColor(_ url: URL?) -> NSColor? {
        guard let url = url, let image = images[url] else { return nil }
        if let known = mainColors[url] { return known }
        let color = LogoPixels(image)?.mainColor
        mainColors[url] = .some(color)
        return color
    }

    private static func scaled(_ image: NSImage, side: CGFloat) -> NSImage {
        let scale = side / max(image.size.width, image.size.height)
        let icon = NSImage(size: NSSize(width: image.size.width * scale, height: image.size.height * scale))
        // Halved step by step, so that every pixel of the original counts.
        var source = image
        for density in [8, 4, 2, 1] as [CGFloat] {
            guard let bitmap = Self.bitmap(width: icon.size.width * density, height: icon.size.height * density, draw: {
                source.draw(in: $0)
            }) else { return image }
            source = NSImage(size: bitmap.size)
            source.addRepresentation(bitmap)
            if density <= 2, let version = bitmap.copy() as? NSBitmapImageRep {
                version.size = icon.size
                icon.addRepresentation(version)
            }
        }
        return icon
    }

    static func bitmap(width: CGFloat, height: CGFloat, draw: (NSRect) -> Void) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: max(1, Int(width.rounded())), pixelsHigh: max(1, Int(height.rounded())),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        draw(NSRect(origin: .zero, size: bitmap.size))
        return bitmap
    }

    /// macOS 12 can't read SVG images, but its web view can.
    private static func image(from data: Data) async -> NSImage? {
        if let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 { return image }
        guard String(decoding: data.prefix(1000), as: UTF8.self).contains("<svg") else { return nil }
        return await SVGRenderer().image(from: data)
    }

    /// The teams' crests side by side as a square PNG, or nil if none has loaded.
    func notificationImage(for teams: [Team]) -> Data? {
        let crests = teams.compactMap { $0.logo.flatMap { images[$0] } }.filter { $0.size.width > 0 && $0.size.height > 0 }
        let side: CGFloat = 256
        guard !crests.isEmpty else { return nil }
        let bitmap = Self.bitmap(width: side, height: side) { square in
            // White, as dark crests would disappear on a dark banner.
            NSColor.white.setFill()
            square.fill()

            let margin: CGFloat = 12
            let slot = (side - margin) / CGFloat(crests.count) - margin
            for (index, crest) in crests.enumerated() {
                let scale = min(slot / crest.size.width, (side - 2 * margin) / crest.size.height)
                let size = NSSize(width: crest.size.width * scale, height: crest.size.height * scale)
                let center = margin + slot / 2 + CGFloat(index) * (slot + margin)
                crest.draw(in: NSRect(
                    x: center - size.width / 2, y: (side - size.height) / 2, width: size.width, height: size.height
                ))
            }
        }
        return bitmap?.representation(using: .png, properties: [:])
    }
}

/// Draws an SVG image with an off-screen web view.
@MainActor
final class SVGRenderer: NSObject, WKNavigationDelegate {
    private let side: CGFloat = 256
    private var loaded: CheckedContinuation<Bool, Never>?

    func image(from svg: Data) async -> NSImage? {
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        // There is no public way to get a transparent background.
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = self
        let page = """
            <body style="margin:0"><img style="width:100vw;height:100vh;object-fit:contain" \
            src="data:image/svg+xml;base64,\(svg.base64EncodedString())">
            """
        let isLoaded = await withCheckedContinuation { continuation in
            loaded = continuation
            view.loadHTMLString(page, baseURL: nil)
        }
        guard isLoaded else { return nil }
        return try? await view.takeSnapshot(configuration: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }

    private func finish(_ success: Bool) {
        loaded?.resume(returning: success)
        loaded = nil
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var store: Store

    var body: some View {
        ScrollView {
            VStack(spacing: Layout.spacing) {
                if !store.teams.isEmpty {
                    Card(title: "Your teams") {
                        VStack(spacing: 2) {
                            ForEach(store.teams) { team in
                                FollowedTeamRow(store: store, team: team)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if !store.leagues.isEmpty {
                    Card(title: "Your leagues") {
                        VStack(spacing: 2) {
                            ForEach(store.leagues) { league in
                                FollowedLeagueRow(store: store, league: league)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                addCard
                FantasySettings()

                Card(title: "Menu bar shows") {
                    Picker("Menu bar shows", selection: $store.menuBarMode) {
                        ForEach(MenuBarMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .padding(Layout.inset)
                }

                if store.menuBarMode != .iconOnly {
                    Card(title: "Score in the menu bar") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Score in the menu bar", selection: $store.scoreLayout) {
                                ForEach(ScoreLayout.allCases) { layout in
                                    Text(layout.title).tag(layout)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            if let match = store.menuBarMatch ?? store.finishedMatches.first {
                                ScoreExample(match: match, layout: store.scoreLayout)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Layout.inset)
                    }
                }

                Card(title: "Notify me about") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Kick-off, face-off and race start", isOn: $store.notifyKickoff)
                        Toggle("Goals and tries", isOn: $store.notifyGoals)
                        Toggle("Full time and race results", isOn: $store.notifyFullTime)
                        FantasyToggles()
                    }
                    .padding(Layout.inset)
                }

                Card(title: "General") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Open at login", isOn: $store.launchAtLogin)
                        Divider()
                        VersionRow()
                    }
                    .padding(Layout.inset)
                }
            }
            .pageLayout()
        }
    }

    /// Folded until needed, as its list of teams is longer than the rest of the page.
    private var addCard: some View {
        Card(title: "") {
            VStack(spacing: 0) {
                Button {
                    store.isAdding.toggle()
                } label: {
                    HStack {
                        Text("Add teams or a league")
                        Spacer()
                        Chevron(isOpen: store.isAdding)
                    }
                    .padding(.horizontal, Layout.inset)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityValue(store.isAdding ? "Open" : "Closed")

                if store.isAdding {
                    Divider()
                    leaguePicker
                    Divider()
                    WholeLeagueRow(store: store)
                        .padding(.vertical, 4)
                    if store.sport != .motorsport {
                        Divider().padding(.horizontal, Layout.inset)
                        leagueList
                            .padding(.vertical, 4)
                            .onAppear { store.loadLeagueIfNeeded() }
                    }
                }
            }
        }
    }

    private var leaguePicker: some View {
        VStack(spacing: 8) {
            LabeledPicker(label: "Sport", selection: $store.sport) {
                ForEach(Sport.allCases) { sport in
                    Text(sport.rawValue).tag(sport)
                }
            }
            LabeledPicker(label: "League", selection: $store.leagueSlug) {
                ForEach(LeagueGroup.all.filter { $0.sport == store.sport }) { group in
                    Section(group.name) {
                        ForEach(group.leagues) { league in
                            Text(league.name).tag(league.slug)
                        }
                    }
                }
            }
            if store.sport != .motorsport {
                TextField("Filter teams", text: $store.search)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .padding(Layout.inset)
    }

    @ViewBuilder
    private var leagueList: some View {
        switch store.leagueState {
        case .idle, .loading:
            VStack(spacing: 2) {
                ForEach(0..<20) { _ in LeagueTeamRow(store: store, team: Match.placeholder.home.team) }
            }
            .skeleton()
        case .failed:
            VStack(spacing: 8) {
                Text("Couldn't load this league.")
                    .foregroundColor(.secondary)
                Button("Try again") { store.loadLeague() }
            }
            .frame(maxWidth: .infinity)
            .padding()
        case .loaded:
            if store.filteredLeagueTeams.isEmpty {
                Text("No teams found.")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
            } else {
                VStack(spacing: 2) {
                    ForEach(store.filteredLeagueTeams) { team in
                        LeagueTeamRow(store: store, team: team)
                    }
                }
            }
        }
    }
}

struct FollowedTeamRow: View {
    @ObservedObject var store: Store
    let team: Team

    var body: some View {
        HStack(spacing: 8) {
            Crest(url: team.logo)
            Text(team.name).lineLimit(1)
            Spacer()
            if store.teams.first?.id != team.id {
                Button {
                    store.moveToTop(team)
                } label: {
                    Image(systemName: "arrow.up.to.line")
                }
                .buttonStyle(IconButtonStyle())
                .help("Show this team first in the menu bar")
                .accessibilityLabel("Move \(team.name) to the top")
            }
            Button {
                store.toggle(team)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(IconButtonStyle())
            .help("Stop following")
            .accessibilityLabel("Stop following \(team.name)")
        }
        .padding(.horizontal, Layout.inset)
        .padding(.vertical, 4)
    }
}

struct FollowedLeagueRow: View {
    @ObservedObject var store: Store
    let league: FollowedLeague

    var body: some View {
        HStack(spacing: 8) {
            Text(league.name).lineLimit(1)
            Spacer()
            Button {
                store.toggleAlerts(for: league)
            } label: {
                Image(systemName: league.notifies ? "bell.fill" : "bell.slash")
            }
            .buttonStyle(IconButtonStyle())
            .help(league.notifies ? "Notifications are on" : "Notifications are off")
            .accessibilityLabel("Notifications for \(league.name)")
            .accessibilityValue(league.notifies ? "On" : "Off")
            Button {
                store.toggleLeague(league.slug)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(IconButtonStyle())
            .help("Stop following")
            .accessibilityLabel("Stop following \(league.name)")
        }
        .padding(.horizontal, Layout.inset)
        .padding(.vertical, 4)
    }
}

/// Follows every match of the chosen league, apart from the teams followed one by one.
struct WholeLeagueRow: View {
    @ObservedObject var store: Store

    var body: some View {
        let following = store.isFollowing(league: store.leagueSlug)
        let whole = store.sport == .motorsport ? "Whole series" : "Whole league"
        Button {
            store.toggleLeague(store.leagueSlug)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet")
                    .foregroundColor(.secondary)
                    .frame(width: 18)
                Text(whole)
                Spacer()
                Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundColor(following ? .green : .secondary)
            }
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(following ? "Stop following the \(whole.lowercased())" : "Follow the \(whole.lowercased())")
    }
}

struct LeagueTeamRow: View {
    @ObservedObject var store: Store
    let team: Team

    var body: some View {
        let following = store.isFollowing(team)
        Button {
            store.toggle(team)
        } label: {
            HStack(spacing: 8) {
                Crest(url: team.logo)
                Text(team.name).lineLimit(1)
                Spacer()
                Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundColor(following ? .green : .secondary)
            }
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(following ? "Stop following \(team.name)" : "Follow \(team.name)")
    }
}

/// Shows the chosen layout with one of the user's own matches.
struct ScoreExample: View {
    @ObservedObject private var crests = CrestStore.shared
    let match: Match
    let layout: ScoreLayout

    var body: some View {
        Image(nsImage: ScoreBug.image(match, layout: layout))
            .accessibilityLabel("Example: \(match.fullScore)")
    }
}

// MARK: - Shared

/// Points down when the rows below it are showing.
struct Chevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundColor(.secondary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
    }
}

/// A box around one section of a page, with a title unless that is empty.
struct Card<Content: View>: View {
    let title: String
    var detail = ""
    var tint: Color = .primary
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Text(detail).font(.caption)
                }
                .lineLimit(1)
                .foregroundColor(.secondary)
                .padding(.horizontal, Layout.inset)
            }
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(shape)
                .background(shape.fill(tint.opacity(tint == .primary ? 0.05 : 0.12)))
                .overlay(shape.strokeBorder(tint.opacity(tint == .primary ? 0.08 : 0.25)))
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8) }
}

enum Layout {
    /// Around and between cards.
    static let spacing: CGFloat = 12
    /// From a card's edge to what is in it.
    static let inset: CGFloat = 10
}

/// A menu with a small label, left aligned so that stacked ones line up.
struct LabeledPicker<Value: Hashable, Options: View>: View {
    let label: String
    @Binding var selection: Value
    @ViewBuilder let options: () -> Options

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 40, alignment: .leading)
                .accessibilityHidden(true)
            Picker(label, selection: $selection, content: options)
                .labelsHidden()
            Spacer(minLength: 0)
        }
    }
}

/// Lights up the whole row under the pointer, to show that all of it can be clicked.
struct RowButtonStyle: ButtonStyle {
    var highlights = true

    func makeBody(configuration: Configuration) -> some View {
        HoverHighlight(isOn: highlights, isPressed: configuration.isPressed) { configuration.label }
    }
}

/// For buttons that are only an icon: brightens it and puts a box behind it under the pointer.
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconHighlight(icon: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct IconHighlight: View {
    let icon: ButtonStyleConfiguration.Label
    let isPressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var hover = Hover()

    var body: some View {
        let isLit = isEnabled && (hover.isInside || isPressed)
        icon
            .foregroundColor(isLit ? .primary : .secondary)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: 22, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(!isLit ? 0 : isPressed ? 0.2 : 0.12))
            )
            .contentShape(Rectangle())
            .onHover { hover.isInside = $0 }
            // The box reaches outside the icon's place in the row, so that rows stay as tall as they are.
            .padding(-3)
    }
}

/// Does the job of @State, see the top of this file.
private final class Hover: ObservableObject {
    @Published var isInside = false
}

private struct HoverHighlight<Content: View>: View {
    let isOn: Bool
    let isPressed: Bool
    @ViewBuilder let content: () -> Content
    @StateObject private var hover = Hover()

    var body: some View {
        content()
            .background(Color.primary.opacity(!isOn ? 0 : isPressed ? 0.12 : hover.isInside ? 0.06 : 0))
            .onHover { hover.isInside = $0 }
    }
}

extension View {
    /// Space around a page of cards. Scroll bars that are always shown take up the right margin,
    /// so the width is what the cards have without one and only shrinks as much as it must.
    func pageLayout() -> some View {
        frame(maxWidth: RootView.width - 2 * Layout.spacing)
            .padding(.leading, Layout.spacing)
            .padding(.vertical, Layout.spacing)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Gray shapes in place of the text, for rows that haven't loaded yet.
    func skeleton() -> some View {
        redacted(reason: .placeholder)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private extension Match {
    /// How a finished match ended, or empty if that was in normal time.
    var unusualEnding: String { ["FT", "Final"].contains(statusText) ? "" : statusText }

    /// What the one-line row says after the teams.
    var compactNote: String {
        switch phase {
        case .upcoming: return ""
        case .live, .off: return statusText
        case .finished: return unusualEnding
        }
    }

    /// Gives skeleton rows the size of real ones.
    static let placeholder: Match = {
        let team = Team(id: "", name: "Team name", shortName: "Team name", abbreviation: "", logo: nil)
        return Match(
            id: "", kickoff: .distantPast, timeConfirmed: true, leagueSlug: "", leagueName: "",
            home: Side(team: team), away: Side(team: team), phase: .upcoming, statusText: "", goals: [], link: nil
        )
    }()
}

private extension LeagueTable {
    static let placeholder = LeagueTable(
        season: "2026-27", columns: standardColumns,
        groups: [Group(name: "", rows: (1...12).map {
            Row(position: $0, team: Match.placeholder.home.team, values: ["10", "10", "10", "10", "+10", "10"])
        })]
    )
}
