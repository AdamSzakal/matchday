import AppKit
import SwiftUI

// All view state lives in Store. That avoids @State, which is a macro from
// Xcode 27 on and may not build with only the Command Line Tools installed.

struct RootView: View {
    static let width: CGFloat = 340
    static let height: CGFloat = 480

    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 0) {
            Picker("Page", selection: $store.page) {
                ForEach(Page.allCases) { page in
                    Text(page.rawValue).tag(page)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider()

            FooterView(store: store)
        }
        .frame(width: RootView.width, height: RootView.height)
    }

    @ViewBuilder
    private var content: some View {
        switch store.page {
        case .matches:
            VStack(spacing: 0) {
                TeamFilter(store: store)
                MatchesView(store: store)
            }
        case .results:
            VStack(spacing: 0) {
                TeamFilter(store: store)
                ResultsView(store: store)
            }
        case .teams: TeamsView(store: store)
        case .settings: SettingsView(store: store)
        }
    }
}

struct FooterView: View {
    @ObservedObject var store: Store

    var body: some View {
        HStack(spacing: 8) {
            Text(status)
                .font(.caption)
                .foregroundColor(store.errorMessage == nil ? .secondary : .orange)
                .lineLimit(1)
            Spacer()
            if store.isLoading {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    store.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")
                .accessibilityLabel("Refresh")
                .disabled(store.teams.isEmpty)
            }
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    private var status: String {
        if let message = store.errorMessage { return message }
        if let date = store.lastUpdated {
            return "Updated \(date.formatted(date: .omitted, time: .shortened))"
        }
        return store.isLoading ? "Loading…" : ""
    }
}

// MARK: - Matches and results

struct TeamFilter: View {
    @ObservedObject var store: Store

    var body: some View {
        if store.teams.count > 1 {
            LabeledPicker(label: "Show", selection: $store.teamFilter) {
                Text("All teams").tag(String?.none)
                Divider()
                ForEach(store.teams) { team in
                    Text(team.name).tag(Optional(team.id))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 2)
        }
    }
}

struct MatchesView: View {
    @ObservedObject var store: Store

    var body: some View {
        let live = store.filtered(store.liveMatches)
        let days = store.byDay(Array(store.filtered(store.upcomingMatches).prefix(200)))

        if store.teams.isEmpty {
            EmptyNote(
                title: "No teams yet",
                text: "Follow a team to see its fixtures and live scores here.",
                buttonTitle: "Choose teams"
            ) { store.page = .teams }
        } else if live.isEmpty && days.isEmpty {
            EmptyNote(
                title: store.isLoading ? "Loading fixtures…" : "No fixtures published",
                text: store.isLoading ? "" : "New matches appear here once they are scheduled.",
                buttonTitle: nil
            ) {}
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !live.isEmpty {
                        SectionTitle(text: "Live now")
                        ForEach(live) { MatchRow(match: $0) }
                    }
                    DayList(days: days)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
            }
        }
    }
}

struct ResultsView: View {
    @ObservedObject var store: Store

    var body: some View {
        let days = store.byDay(Array(store.filtered(store.finishedMatches).prefix(200)))

        if days.isEmpty {
            EmptyNote(
                title: store.isLoading ? "Loading results…" : "No results yet",
                text: store.isLoading ? "" : "Finished matches for your teams appear here.",
                buttonTitle: nil
            ) {}
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    DayList(days: days)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
            }
        }
    }
}

struct DayList: View {
    let days: [DayGroup]

    var body: some View {
        ForEach(days) { group in
            SectionTitle(text: title(for: group.day))
            ForEach(group.matches) { MatchRow(match: $0) }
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

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, 12)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

struct MatchRow: View {
    let match: Match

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
                    status
                        .frame(width: 76, alignment: .trailing)
                }
                ForEach(goalLines, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(match.leagueName)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(match.phase == .live ? Color.green.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(match.link == nil ? "" : "Open match page")
    }

    @ViewBuilder
    private var status: some View {
        switch match.phase {
        case .upcoming:
            Text(match.kickoffTime)
                .font(.body.monospacedDigit())
                .foregroundColor(match.timeConfirmed ? .primary : .secondary)
        case .live:
            HStack(spacing: 5) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text(match.statusText)
                    .font(.body.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
            }
        case .finished:
            Text(match.statusText)
                .foregroundColor(.secondary)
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
            if let url = url, let image = crests.images[url] {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Circle().fill(Color.secondary.opacity(0.15))
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
        .task(id: url) { crests.load(url) }
    }
}

/// AsyncImage can't show SHL's crests, which are SVG. NSImage can.
@MainActor
final class CrestStore: ObservableObject {
    static let shared = CrestStore()

    @Published private(set) var images: [URL: NSImage] = [:]
    private var loading = Set<URL>()

    func load(_ url: URL?) {
        guard let url = url, images[url] == nil, loading.insert(url).inserted else { return }
        Task {
            if let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) {
                images[url] = image
            }
            loading.remove(url)
        }
    }

    /// The teams' crests side by side as a square PNG, or nil if none has loaded.
    func notificationImage(for teams: [Team]) -> Data? {
        let crests = teams.compactMap { $0.logo.flatMap { images[$0] } }.filter { $0.size.width > 0 && $0.size.height > 0 }
        let side: CGFloat = 256
        guard !crests.isEmpty, let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        // White, as dark crests would disappear on a dark banner.
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()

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
        return bitmap.representation(using: .png, properties: [:])
    }
}

// MARK: - Teams

struct TeamsView: View {
    @ObservedObject var store: Store

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !store.teams.isEmpty {
                    SectionTitle(text: "Your teams")
                    // Its own stack, as a team can also be in the league list below,
                    // and a lazy stack leaves rows with a repeated ID blank.
                    VStack(spacing: 2) {
                        ForEach(store.teams) { team in
                            FollowedTeamRow(store: store, team: team)
                        }
                    }
                }

                SectionTitle(text: "Add teams")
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
                    TextField("Filter teams", text: $store.search)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)

                leagueList
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 10)
        }
        .onAppear { store.loadLeagueIfNeeded() }
    }

    @ViewBuilder
    private var leagueList: some View {
        switch store.leagueState {
        case .idle, .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding()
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
                ForEach(store.filteredLeagueTeams) { team in
                    LeagueTeamRow(store: store, team: team)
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
                .buttonStyle(.borderless)
                .help("Show this team first in the menu bar")
                .accessibilityLabel("Move \(team.name) to the top")
            }
            Button {
                store.toggle(team)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Stop following")
            .accessibilityLabel("Stop following \(team.name)")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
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
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(following ? "Stop following \(team.name)" : "Follow \(team.name)")
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Menu bar shows")
            Picker("Menu bar shows", selection: $store.menuBarMode) {
                ForEach(MenuBarMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .padding(.horizontal, 6)

            SectionTitle(text: "Notify me about")
            Group {
                Toggle("Kick-off and face-off", isOn: $store.notifyKickoff)
                Toggle("Goals and tries", isOn: $store.notifyGoals)
                Toggle("Full time", isOn: $store.notifyFullTime)
            }
            .padding(.horizontal, 6)

            SectionTitle(text: "General")
            Toggle("Open at login", isOn: $store.launchAtLogin)
                .padding(.horizontal, 6)

            Spacer()

            Text("Scores come from ESPN, superettan.se (Superettan and Svenska Cupen) and shl.se. Live matches update every 20 seconds.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(6)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Shared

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

struct EmptyNote: View {
    let title: String
    let text: String
    let buttonTitle: String?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            if !text.isEmpty {
                Text(text)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let buttonTitle = buttonTitle {
                Button(buttonTitle, action: action)
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
