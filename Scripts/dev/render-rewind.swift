// Render harness for Rewind: draws the REAL hero row (with its ↺ line) and the REAL
// Rewind page into PNGs, from a demo project with real points, so the look can be
// reviewed without launching the app. Run through render-rewind.sh, which builds
// the project and the state root this reads (AGENTBAR_HOME, DEMO_PROJECT).
import AppKit

@main
enum RenderRewind {
    static func main() {
        let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
        let project = ProcessInfo.processInfo.environment["DEMO_PROJECT"] ?? ""
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rewind-harness-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let now = Int(Date().timeIntervalSince1970)
        let row: [String: Any] = [
            "agent": "claude", "state": "tool", "label": "Editing", "project": "parser",
            "cwd": project, "sessionId": "demo1", "pid": 1, "started": true, "ts": now,
            "started_at": now - 1260, "prompt": "tidy up the tokenizer and drop the old cache", "costUsd": 2.27,
        ]
        let url = tmp.appendingPathComponent("demo1.json")
        try! JSONSerialization.data(withJSONObject: row).write(to: url)
        guard let s = Session(fileURL: url) else { fatalError("session did not decode") }

        // The row, with the status the engine gives for this project right now.
        let status = Rewind.status(cwd: project, session: "demo1") ?? Rewind.Status(isProtected: false)
        print("status:", status)
        RewindStatusCache.shared.prime(s.id, status)
        let hero = IslandRowView(session: s, mark: nil, style: .hero, onClick: { _ in })
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 150))
        panel.wantsLayer = true
        panel.layer?.backgroundColor = NSColor.black.cgColor
        hero.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(hero)
        NSLayoutConstraint.activate([
            hero.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 12),
            hero.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -12),
            hero.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
        ])
        snap(panel, to: "\(out)/rewind-hero.png")

        // The page, loaded the way a click loads it, then a moment for the dry run.
        let pane = RewindPane(frame: NSRect(x: 0, y: 0, width: 720, height: 600))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = pane
        pane.load(target: Rewind.Target(id: s.id, cwd: s.cwd, project: s.project))
        let until = Date().addingTimeInterval(4)
        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        snap(pane, to: "\(out)/rewind-page.png")
        // The stopped island: the one line and the way out, as the panel draws it.
        let stopped = IslandStoppedView(agents: 3,
                                        state: .init(paused: true, since: Date().addingTimeInterval(-130), frozen: 2),
                                        width: 416, onResume: {})
        let dark = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 110))
        dark.wantsLayer = true
        dark.layer?.backgroundColor = NSColor.black.cgColor
        dark.addSubview(stopped)
        NSLayoutConstraint.activate([
            stopped.leadingAnchor.constraint(equalTo: dark.leadingAnchor, constant: 12),
            stopped.topAnchor.constraint(equalTo: dark.topAnchor, constant: 12),
        ])
        let w2 = NSWindow(contentRect: dark.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w2.contentView = dark
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        snap(dark, to: "\(out)/stopped.png")
        print("wrote \(out)/rewind-hero.png, \(out)/rewind-page.png, \(out)/stopped.png")
    }

    static func snap(_ v: NSView, to path: String) {
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
