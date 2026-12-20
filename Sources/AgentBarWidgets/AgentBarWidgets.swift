import SwiftUI
import WidgetKit

// AgentBar's widgets for the desktop and Notification Center.
// Copyright (c) 2026 Michal Strnadel. MIT licensed.
//
// A separate, sandboxed binary (AgentBar.app/Contents/PlugIns/AgentBarWidgets.appex)
// that may read exactly one folder, ~/.agentbar/widget/, and draws what the app wrote
// there (`WidgetFeed`). It answers nothing and runs nothing: a tap opens an
// `agentbar://` link that only shows things.

@main
struct AgentBarWidgets: WidgetBundle {
    var body: some Widget {
        AgentsWidget()
        UsageWidget()
    }
}

// MARK: - Timeline

struct FeedEntry: TimelineEntry {
    let date: Date
    /// Nil when the app has never written a feed this build understands.
    let feed: WidgetFeed?
}

struct FeedProvider: TimelineProvider {
    /// How often a widget re-reads the file without being told to. The app asks for
    /// a reload when something worth seeing changes; this only catches the app
    /// having quit, so the widget can say its numbers are old.
    static let refresh: TimeInterval = 10 * 60

    func placeholder(in context: Context) -> FeedEntry { FeedEntry(date: Date(), feed: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (FeedEntry) -> Void) {
        // The gallery shows the real thing when there is one, a sample otherwise.
        let feed = FeedFile.read()
        completion(FeedEntry(date: Date(), feed: feed ?? (context.isPreview ? .sample : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FeedEntry>) -> Void) {
        let now = Date()
        let feed = FeedFile.read()
        var entries = [FeedEntry(date: now, feed: feed)]
        // One more entry at the moment the numbers turn stale, so the widget says so
        // even if macOS is slow to ask again.
        if let feed, !feed.isStale(now: now) {
            entries.append(FeedEntry(date: feed.ts.addingTimeInterval(WidgetFeed.staleAfter + 1), feed: feed))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(Self.refresh))))
    }
}

enum FeedFile {
    /// The real home: inside the sandbox `NSHomeDirectory()` is the container.
    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    static var url: URL { WidgetFeed.url(root: realHome.appendingPathComponent(".agentbar", isDirectory: true)) }

    static func read() -> WidgetFeed? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return WidgetFeed.decode(data)
    }
}

// MARK: - Shared pieces

enum WidgetLinks {
    /// The session that most needs you comes forward; a waiting request stays answerable
    /// where it is (`URLCommands.focus` hands nothing back to the terminal).
    static let focus = URL(string: "agentbar://focus")!
    static let usage = URL(string: "agentbar://settings/usage")!

    static func focus(_ id: String) -> URL {
        var c = URLComponents()
        c.scheme = "agentbar"
        c.host = "focus"
        c.queryItems = [URLQueryItem(name: "session", value: id)]
        return c.url ?? focus
    }
}

extension View {
    /// macOS 14 asks every widget for its background this way; earlier systems draw
    /// their own and would ignore it.
    @ViewBuilder func widgetBackground() -> some View {
        if #available(macOS 14.0, *) {
            containerBackground(.background, for: .widget)
        } else {
            padding()
        }
    }
}

/// What a widget says when there is nothing to draw, or the numbers are old.
struct FeedNotice: View {
    let entry: FeedEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AgentBar").font(.headline)
            Text("Open AgentBar to fill this in.")
                .font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct StaleLine: View {
    let feed: WidgetFeed
    let now: Date

    var body: some View {
        if feed.isStale(now: now) {
            (Text("As of ") + Text(feed.ts, style: .time) + Text(" · AgentBar isn't running"))
                .font(.caption2).foregroundColor(.secondary).lineLimit(2)
        }
    }
}

extension WidgetFeed {
    /// What the gallery shows before the app has written anything.
    static var sample: WidgetFeed {
        let now = Date()
        var f = WidgetFeed(ts: now)
        f.agents = Agents(waiting: 1, working: 2, total: 4,
                          waitingRows: [Row(id: "sample-1", agent: "Claude Code", project: "web-app",
                                            what: "needs approval")],
                          workingRows: [Row(id: "sample-2", agent: "Codex", project: "api", what: "Running tests"),
                                        Row(id: "sample-3", agent: "Claude Code", project: "docs", what: "Editing")])
        f.providers = [
            Provider(name: "Claude", windows: [
                Window(name: "5h", used: 42, resetsAt: now.addingTimeInterval(2 * 3600), expected: 60),
                Window(name: "weekly", used: 31, resetsAt: now.addingTimeInterval(4 * 86400), expected: 43),
            ]),
            Provider(name: "Codex", windows: [
                Window(name: "5h", used: 18, resetsAt: now.addingTimeInterval(3 * 3600), expected: 40),
            ]),
        ]
        f.spendToday = 12.40
        return f
    }
}
