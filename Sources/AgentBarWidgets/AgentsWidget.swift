import SwiftUI
import WidgetKit

/// How many sessions wait on you and how many work, with the waiting ones named.
/// A tap brings the session forward (`agentbar://focus`); it never answers it.
struct AgentsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "agentbar.agents", provider: FeedProvider()) { entry in
            AgentsView(entry: entry).widgetBackground()
        }
        .configurationDisplayName("Agents")
        .description("Which agents wait on you, and how many are working.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct AgentsView: View {
    let entry: FeedEntry
    @Environment(\.widgetFamily) private var family

    private static let waitingColor = Color.orange

    var body: some View {
        if let feed = entry.feed {
            content(feed).widgetURL(WidgetLinks.focus)
        } else {
            FeedNotice(entry: entry)
        }
    }

    private func content(_ feed: WidgetFeed) -> some View {
        let a = feed.agents
        let rows = family == .systemSmall ? 2 : family == .systemMedium ? 3 : WidgetFeed.rowLimit
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                count(a.waiting, "waiting", color: a.waiting > 0 ? Self.waitingColor : .secondary)
                count(a.working, "working", color: .primary)
                Spacer(minLength: 0)
            }
            if a.waiting == 0 && a.working == 0 {
                Text(a.total == 0 ? "No sessions" : "Nothing needs you")
                    .font(.caption).foregroundColor(.secondary)
            }
            ForEach(Array(a.waitingRows.prefix(rows).enumerated()), id: \.offset) { _, row in
                line(row, waiting: true)
            }
            if family != .systemSmall {
                ForEach(Array(a.workingRows.prefix(max(0, rows - a.waitingRows.count)).enumerated()),
                        id: \.offset) { _, row in
                    line(row, waiting: false)
                }
            }
            Spacer(minLength: 0)
            StaleLine(feed: feed, now: entry.date)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func count(_ n: Int, _ word: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text("\(n)").font(.system(size: family == .systemSmall ? 26 : 22, weight: .semibold).monospacedDigit())
                .foregroundColor(color)
            Text(word).font(.caption).foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private func line(_ row: WidgetFeed.Row, waiting: Bool) -> some View {
        let body = HStack(spacing: 5) {
            Circle().fill(waiting ? Self.waitingColor : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.project.isEmpty ? row.agent : row.project)
                    .font(.caption).fontWeight(.medium).lineLimit(1)
                Text(family == .systemSmall ? row.what : "\(row.agent) · \(row.what)")
                    .font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
            .privacySensitive()
        }
        // Small widgets take one link for the whole face; the bigger ones a link per row.
        if family == .systemSmall {
            body
        } else {
            Link(destination: WidgetLinks.focus(row.id)) { body }
        }
    }
}
