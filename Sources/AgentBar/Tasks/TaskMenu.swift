import Cocoa

/// The tasks lined up for the agents, in both menus and only while there are any, and
/// **What Comes Next…** in a row's right-click menu. Writing one is the launcher's
/// (`LauncherPanel+Line`); nothing here opens a window of its own.
final class TaskMenu: NSObject {
    static let shared = TaskMenu()

    private struct Pick { var id: String; var change: LinkTaskChange }
    private var queue: TaskQueue { TaskQueue.shared }

    // MARK: - In the menus

    func items(_ q: TaskQueue = .shared, now: Date = Date()) -> [NSMenuItem] {
        guard !q.tasks.isEmpty else { return [] }
        let open = q.tasks.filter(\.isOpen)
        let parent = NSMenuItem(title: "Tasks" + (open.isEmpty ? "" : " · \(open.count)"), action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: nil)
        let sub = NSMenu()
        sub.autoenablesItems = false
        if let held = q.held, open.contains(where: { $0.state == .waiting }) {
            sub.addItem(line(held))
            if q.link.asks == true { sub.addItem(row("Go On", "play", .init(id: "", change: .goOn(id: nil)))) }
            sub.addItem(.separator())
        }
        for t in q.tasks { sub.addItem(item(t, q, now)) }
        sub.addItem(.separator())
        if q.link.mayDoze == true { sub.addItem(line("The Mac may fall asleep before then")) }
        if q.tasks.contains(where: { $0.state == .done }) { sub.addItem(row("Clear Finished", "checkmark", .init(id: "", change: .clear))) }
        let most = NSMenuItem(title: "While You Are Away", action: nil, keyEquivalent: ""), pick = NSMenu()
        for n in [3, 6, Desks.limit] {
            let i = NSMenuItem(title: "Start up to \(n)", action: #selector(mostPicked(_:)), keyEquivalent: "")
            i.target = self; i.tag = n; i.state = TaskQueue.most == n ? .on : .off
            pick.addItem(i)
        }
        most.submenu = pick
        sub.addItem(most)
        parent.submenu = sub
        return [parent]
    }

    private func item(_ t: QueuedTask, _ q: TaskQueue, _ now: Date) -> NSMenuItem {
        let item = NSMenuItem(title: Self.title(t), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: Self.symbol(t.state), accessibilityDescription: nil)
        item.toolTip = t.text
        let sub = NSMenu()
        sub.autoenablesItems = false
        sub.addItem(line(Agent.byID(t.agent).name + " in " + t.project))
        sub.addItem(line(Self.status(t, now: now)))
        sub.addItem(.separator())
        func add(_ title: String, _ symbol: String, _ c: LinkTaskChange) { sub.addItem(row(title, symbol, .init(id: t.id, change: c))) }
        switch t.state {
        case .waiting:
            let edit = NSMenuItem(title: "Edit…", action: #selector(editPicked(_:)), keyEquivalent: "")
            edit.target = self; edit.representedObject = t.id
            edit.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
            sub.addItem(edit)
            sub.addItem(when(t, now))
            let line = q.tasks.filter { $0.state == .waiting }.map(\.id), at = line.firstIndex(of: t.id) ?? 0
            if at > 0 { add("Move Up", "arrow.up", .move(id: t.id, before: line[at - 1])) }
            if at < line.count - 1 { add("Move Down", "arrow.down", .move(id: t.id, before: at + 2 < line.count ? line[at + 2] : nil)) }
            add("Take Back", "xmark", .takeBack(id: t.id))
        case .failed, .unsure:
            add("Try Again", "arrow.clockwise", .again(id: t.id))
            add("Go On Without It", "forward", .goOn(id: t.id))
        case .done: add("Take Off the List", "xmark", .takeBack(id: t.id))
        default: break
        }
        if let id = t.session, let s = LauncherPanel.sessions().first(where: { $0.id == id }) {
            let go = NSMenuItem(title: "Go to Its Session", action: #selector(sessionPicked(_:)), keyEquivalent: "")
            go.target = self; go.representedObject = s.id
            go.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
            sub.addItem(go)
        }
        item.submenu = sub
        return item
    }

    private func when(_ t: QueuedTask, _ now: Date) -> NSMenuItem {
        let item = NSMenuItem(title: "Start", action: nil, keyEquivalent: ""), sub = NSMenu()
        item.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        var d = LinkTaskDraft(text: t.text, agent: t.agent, project: PhoneStart.id(t.cwd), follows: t.follows, model: t.model, lane: t.lane)
        func add(_ title: String, _ w: LinkTaskWhen) {
            d.when = w
            let i = row(title, nil, .init(id: t.id, change: .edit(id: t.id, rev: t.rev, d)))
            i.state = t.when == w ? .on : .off
            sub.addItem(i)
        }
        add("Next in Line", .next)
        if t.when == .refill || TaskRefill.next(for: t.agent, model: t.model, UsageCenter.shared.readings, now: now) != nil {
            add("When \(Agent.byID(t.agent).name)’s Limit Refills", .refill)
        }
        for m in Self.moments(now) { add(m.title, .at(m.at.timeIntervalSince1970)) }
        if case .at(let at) = t.when, !sub.items.contains(where: { $0.state == .on }) { add("At " + Self.clock(at, now: now), .at(at)) }
        item.submenu = sub
        return item
    }

    /// This evening's eleven and tomorrow's seven, by the clock on the wall here.
    static func moments(_ now: Date, _ cal: Calendar = .current) -> [(title: String, at: Date)] {
        func next(_ h: Int) -> Date? { cal.nextDate(after: now, matching: DateComponents(hour: h, minute: 0), matchingPolicy: .nextTime) }
        return [23, 7].compactMap { h in
            next(h).map { d in ((cal.isDate(d, inSameDayAs: now) ? (h == 23 ? "Tonight" : "Today") : "Tomorrow") + " at " + time(d), d) }
        }
    }

    static func title(_ t: QueuedTask) -> String { PhoneSnapshot.cut(ApprovalRequest.oneLine(PhoneSnapshot.plain(t.text)), 44) }

    static func status(_ t: QueuedTask, now: Date = Date()) -> String {
        switch t.state {
        case .waiting:
            if !t.why.isEmpty { return t.why }
            switch t.when {
            case .at(let at) where at > now.timeIntervalSince1970: return "Starts " + clock(at, now: now)
            case .refill where (t.refill?.resetsAt ?? 0) > now.timeIntervalSince1970: return "Starts when the limit refills, " + clock(t.refill!.resetsAt, now: now)
            default: return t.follows == nil ? "Next in line" : "After this turn"
            }
        case .handing: return "On its way"
        case .working: return "Working"
        case .needsYou: return "Waits for your answer"
        case .done: return "Done"
        case .failed, .unsure: return t.why
        case .unknown: return ""
        }
    }

    private static func symbol(_ s: LinkTask.State) -> String {
        switch s {
        case .waiting, .unknown: return "clock"
        case .handing, .working: return "ellipsis"
        case .needsYou, .unsure: return "questionmark"
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        }
    }

    private static func time(_ d: Date) -> String { DateFormatter.localizedString(from: d, dateStyle: .none, timeStyle: .short) }
    static func clock(_ t: Double, now: Date, _ cal: Calendar = .current) -> String {
        let d = Date(timeIntervalSince1970: t)
        if cal.isDate(d, inSameDayAs: now) { return time(d) }
        if let next = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: next) { return "tomorrow at " + time(d) }
        let f = DateFormatter(); f.dateFormat = "EEEE"
        return f.string(from: d) + " at " + time(d)
    }

    private func line(_ s: String) -> NSMenuItem {
        let i = NSMenuItem(title: PhoneSnapshot.cut(s, 80), action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }
    private func row(_ title: String, _ symbol: String?, _ p: Pick) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
        i.target = self; i.representedObject = p
        i.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return i
    }

    // MARK: - At a row

    /// Only where a follow-up can be handed in: anywhere else there is just a new task.
    func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard s.state.waitsOnHuman ? s.takesPrompts || Desks.shared.desk(of: s) != nil : TaskWorld().promptBlock(s) == nil else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        let n = queue.tasks.filter { $0.follows == s.id && $0.state == .waiting }.count
        let i = NSMenuItem(title: "What Comes Next…" + (n > 0 ? " (\(n) in line)" : ""), action: #selector(nextPicked(_:)), keyEquivalent: "")
        i.target = self; i.representedObject = s.id
        i.image = NSImage(systemSymbolName: "text.append", accessibilityDescription: nil)
        i.toolTip = "Write a prompt that goes in when this turn is over"
        out.addItem(i)
        return out
    }

    // MARK: - Picked

    @objc private func picked(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? Pick else { return }
        if !queue.change(p.change, via: "mac").ok { NSSound.beep() }
    }
    @objc private func mostPicked(_ sender: NSMenuItem) { TaskQueue.most = sender.tag }
    @objc private func editPicked(_ sender: NSMenuItem) {
        if let t = queue.tasks.first(where: { $0.id == sender.representedObject as? String }) { LauncherPanel.shared.show(line: .edit(t)) }
    }
    @objc private func nextPicked(_ sender: NSMenuItem) {
        if let s = LauncherPanel.sessions().first(where: { $0.id == sender.representedObject as? String }) { LauncherPanel.shared.show(line: .after(s)) }
    }
    @objc private func sessionPicked(_ sender: NSMenuItem) {
        if let s = LauncherPanel.sessions().first(where: { $0.id == sender.representedObject as? String }) {
            AgentActions.focus(s, requests: LauncherPanel.requests())
        }
    }
}
