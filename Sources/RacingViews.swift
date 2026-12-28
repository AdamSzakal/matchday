import AppKit
import SwiftUI

/// A session with its first three, or when it starts.
struct RaceRow: View {
    let session: RaceSession
    let showsLeague: Bool

    var body: some View {
        Button {
            if let link = session.link { NSWorkspace.shared.open(link) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Text(session.event).lineLimit(1)
                    Spacer(minLength: 0)
                    status
                }
                if !session.order.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(session.order, id: \.self) { EntrantLine(entrant: $0) }
                    }
                }
                Text(footnote)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, Layout.inset)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(highlights: session.link != nil))
        .help(session.link == nil ? "" : "Open race page")
    }

    /// "F1 · Race", or for a rally the days it is on.
    private var footnote: String {
        var parts = showsLeague ? [session.leagueName] : []
        if let end = session.end, session.phase == .upcoming {
            parts.append("Until \(end.formatted(.dateTime.weekday(.wide).day().month(.wide)))")
        } else {
            parts.append(session.title)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var status: some View {
        switch session.phase {
        case .upcoming, .live:
            // Nobody expects a time of a rally.
            if session.kind != .rally {
                Text(session.startTime)
                    .font(.body.monospacedDigit())
                    .foregroundColor(session.timeConfirmed ? .primary : .secondary)
            }
        case .finished:
            if session.order.isEmpty {
                Text("No result yet").font(.caption).foregroundColor(.secondary)
            }
        case .off:
            Text(session.statusText).font(.caption).foregroundColor(.orange)
        }
    }
}

struct EntrantLine: View {
    let entrant: RaceSession.Entrant

    var body: some View {
        HStack(spacing: 8) {
            Text(String(entrant.position))
                .foregroundColor(.secondary)
                .frame(width: 10, alignment: .leading)
            // Cars have several drivers, and so no flag.
            if entrant.flag != nil { Crest(url: entrant.flag) }
            Text(entrant.name)
                .fontWeight(entrant.position == 1 ? .semibold : nil)
            Spacer(minLength: 4)
            Text(entrant.gap).foregroundColor(.secondary)
        }
        .font(.callout.monospacedDigit())
        .lineLimit(1)
    }
}
