import SwiftUI
import WidgetKit

/// The limits per provider — spent, where an even pace would be, when it resets or
/// runs out — and what today cost at API prices.
struct UsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "agentbar.usage", provider: FeedProvider()) { entry in
            UsageView(entry: entry).widgetBackground()
        }
        .configurationDisplayName("Usage")
        .description("Your agents' limits, your pace against them, and today's spend.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct UsageView: View {
    let entry: FeedEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let feed = entry.feed {
            content(feed).widgetURL(WidgetLinks.usage)
        } else {
            FeedNotice(entry: entry)
        }
    }

    private var meterLimit: Int {
        switch family {
        case .systemSmall: return 2
        case .systemMedium: return 4
        default: return 8
        }
    }

    private func content(_ feed: WidgetFeed) -> some View {
        let meters = feed.providers.flatMap { p in p.windows.map { (p, $0) } }.prefix(meterLimit)
        let columns = family == .systemMedium && meters.count > 2 ? 2 : 1
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Usage").font(.caption).fontWeight(.semibold).foregroundColor(.secondary)
                Spacer(minLength: 4)
                if let spend = feed.spendToday {
                    Text(Self.dollars(spend) + (feed.unpricedToday ? "+" : "") + " today")
                        .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                }
            }
            if meters.isEmpty {
                Text("No provider publishes a limit right now.")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                let grid = Array(meters)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: columns),
                          alignment: .leading, spacing: 8) {
                    ForEach(Array(grid.enumerated()), id: \.offset) { _, m in
                        Meter(provider: m.0, window: m.1, now: entry.date, compact: family == .systemSmall)
                    }
                }
            }
            Spacer(minLength: 0)
            StaleLine(feed: feed, now: entry.date)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func dollars(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.maximumFractionDigits = v >= 100 ? 0 : 2
        return f.string(from: NSNumber(value: v)) ?? String(format: "$%.2f", v)
    }
}

/// One window: a bar of what is spent with a tick where an even pace would be.
struct Meter: View {
    let provider: WidgetFeed.Provider
    let window: WidgetFeed.Window
    let now: Date
    let compact: Bool

    private var ahead: Bool { (window.expected.map { window.used - $0 } ?? 0) >= 8 }
    private var tint: Color { window.used >= 90 ? .red : ahead ? .orange : .accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(provider.name) \(window.name)").font(.caption).lineLimit(1)
                Spacer(minLength: 2)
                Text("\(Int(window.used.rounded()))%").font(.caption.monospacedDigit())
                    .foregroundColor(window.used >= 90 ? .red : .primary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(tint).frame(width: g.size.width * CGFloat(window.used / 100))
                    if let e = window.expected {
                        Rectangle().fill(Color.primary.opacity(0.55))
                            .frame(width: 1.5, height: g.size.height + 4)
                            .offset(x: g.size.width * CGFloat(min(100, e) / 100) - 0.75)
                    }
                }
            }
            .frame(height: 5)
            detail.font(.caption2).foregroundColor(.secondary).lineLimit(1)
        }
        .opacity(provider.stale ? 0.55 : 1)
    }

    @ViewBuilder private var detail: some View {
        if let out = window.runsOutAt, out > now {
            Text("runs out ") + Text(out, style: .time)
        } else if let reset = window.resetsAt, reset > now {
            if compact || reset.timeIntervalSince(now) < 18 * 3600 {
                Text("resets ") + Text(reset, style: .time)
            } else {
                Text("resets " + Self.weekday(reset))
            }
        } else {
            Text(" ")
        }
    }

    /// A weekday is a word, and every other word here is English — the app's rule
    /// (`UsageCenter.when`). Clock times stay with the system.
    static func weekday(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEE"
        return f.string(from: d)
    }
}
