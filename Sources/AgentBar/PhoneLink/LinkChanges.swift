import Foundation

// Only what moved. A picture of thirty sessions is forty kilobytes and one of them saying
// "Editing" is one, so a phone that says it can (`PhoneMessage.takesChanges`) gets the whole
// once on every connection and from then on the difference to what it was sent last. One
// that never says so keeps getting the whole, and a Mac that does not know the word ignores
// it. Every difference is tried by the sender before it goes out: what does not lead
// exactly to the new picture is not sent, the whole is.

/// How a list of things with an id became another.
struct LinkMoved<Item: Codable & Equatable & Identifiable>: Codable, Equatable where Item.ID == String {
    /// Places in the old list of those that changed; the first of `items` are these.
    var at: [Int] = []
    /// The changed ones, whole, then the new ones.
    var items: [Item] = []
    /// Places in the old list with the new ones after it. Nil when nobody moved or left.
    var order: [Int]?

    init?(from old: [Item], to new: [Item]) {
        let place = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh: [Item] = [], order: [Int] = []
        for n in new {
            if let i = place[n.id] {
                order.append(i)
                if old[i] != n { at.append(i); items.append(n) }
            } else { order.append(old.count + fresh.count); fresh.append(n) }
        }
        items += fresh
        if order != Array(0 ..< old.count + fresh.count) { self.order = order }
        guard applied(to: old) == new else { return nil }
    }

    /// Nil when this is not a difference to that list.
    func applied(to old: [Item]) -> [Item]? {
        guard at.count <= items.count, at.allSatisfy(old.indices.contains) else { return nil }
        var all = old
        for (i, x) in zip(at, items) { all[i] = x }
        all += items.dropFirst(at.count)
        guard let order else { return all }
        guard order.allSatisfy(all.indices.contains) else { return nil }
        return order.map { all[$0] }
    }
}

/// How a list of rows became another: some went from the top, some changed, some came at
/// the bottom. A terminal that scrolls, a conversation that goes on.
struct LinkShift<Row: Codable & Hashable>: Codable, Equatable {
    /// Gone from the top.
    var drop = 0
    /// How many there are now.
    var count: Int
    /// Places in the new list of `rows`.
    var at: [Int] = []
    var rows: [Row] = []

    init(from old: [Row], to new: [Row]) {
        count = new.count
        let a = old.map(\.hashValue), b = new.map(\.hashValue)
        // The shift that leaves the least to send. One that keeps nothing is no shift.
        var best = -1
        for d in 0 ... min(a.count, 80) {
            var same = 0
            for i in 0 ..< min(a.count - d, b.count) where a[i + d] == b[i] { same += 1 }
            if same > best { best = same; drop = d }
            if same == b.count { break }
        }
        for i in new.indices where !(old.indices.contains(i + drop) && old[i + drop] == new[i]) { at.append(i); rows.append(new[i]) }
    }

    func applied(to old: [Row]) -> [Row]? {
        guard at.count == rows.count, drop >= 0, count >= 0, count <= old.count + rows.count, drop <= old.count else { return nil }
        var out = Array(old.dropFirst(drop).prefix(count)).map(Optional.some)
        out += Array(repeating: nil, count: count - out.count)
        for (i, r) in zip(at, rows) { guard out.indices.contains(i) else { return nil }; out[i] = r }
        let whole = out.compactMap { $0 }
        return whole.count == count ? whole : nil
    }
}

/// The difference between two pictures of the Mac. Nothing but the time when nothing moved.
struct LinkChanges: Codable, Equatable {
    /// The time of the picture it is a difference to. A phone may have skipped one it could
    /// not read, and a later difference would then fit the wrong picture.
    var from: Double
    var ts: Double
    var sessions: LinkMoved<LinkSession>?
    var asks: LinkMoved<LinkAsk>?
    /// Their last line changes every few seconds while they work.
    var desks: LinkMoved<LinkDesk>?
    /// Everything else, when any of it moved, with these three lists empty. Whatever a
    /// later version adds to the picture is in here by itself.
    var rest: LinkSnapshot?

    init?(from old: LinkSnapshot, to new: LinkSnapshot) {
        from = old.ts; ts = new.ts
        if old.sessions != new.sessions { guard let m = LinkMoved(from: old.sessions, to: new.sessions) else { return nil }; sessions = m }
        if old.asks != new.asks { guard let m = LinkMoved(from: old.asks, to: new.asks) else { return nil }; asks = m }
        if old.desks != new.desks { guard let m = LinkMoved(from: old.desks, to: new.desks) else { return nil }; desks = m }
        let r = Self.rest(new)
        if Self.rest(old) != r { rest = r }
    }

    private static func rest(_ s: LinkSnapshot) -> LinkSnapshot {
        var r = s
        r.ts = 0; r.sessions = []; r.asks = []; r.desks = []
        return r
    }

    /// Nil when it does not fit: then the whole has to be asked for again.
    func applied(to old: LinkSnapshot) -> LinkSnapshot? {
        guard from == old.ts else { return nil }
        var s = rest ?? old
        s.ts = ts
        s.sessions = old.sessions; s.asks = old.asks; s.desks = old.desks
        if let m = sessions { guard let l = m.applied(to: old.sessions) else { return nil }; s.sessions = l }
        if let m = asks { guard let l = m.applied(to: old.asks) else { return nil }; s.asks = l }
        if let m = desks { guard let l = m.applied(to: old.desks) else { return nil }; s.desks = l }
        return s
    }
}

/// A desk's screen, by the rows that changed.
struct LinkScreenChange: Codable, Equatable {
    var lines: LinkShift<[LinkScreen.Run]>
    /// The new screen without its lines: where the cursor is, its size, its title.
    var rest: LinkScreen

    init?(from old: LinkScreen, to new: LinkScreen) {
        guard old.desk == new.desk else { return nil }
        lines = LinkShift(from: old.lines, to: new.lines)
        rest = new; rest.lines = []
        guard applied(to: old) == new else { return nil }
    }
    func applied(to old: LinkScreen) -> LinkScreen? {
        guard old.desk == rest.desk, let l = lines.applied(to: old.lines) else { return nil }
        var s = rest; s.lines = l
        return s
    }
}

/// A conversation, by the lines that came.
struct LinkTalkChange: Codable, Equatable {
    var session: String
    var lines: LinkShift<LinkTalk.Line>
    var missing: String?
    var earlier: UInt64?

    init?(from old: LinkTalk, to new: LinkTalk) {
        guard old.session == new.session else { return nil }
        session = new.session; missing = new.missing; earlier = new.earlier
        lines = LinkShift(from: old.lines, to: new.lines)
        guard applied(to: old) == new else { return nil }
    }
    func applied(to old: LinkTalk) -> LinkTalk? {
        guard old.session == session, let l = lines.applied(to: old.lines) else { return nil }
        return LinkTalk(session: session, lines: l, missing: missing, earlier: earlier)
    }
}
