import Foundation

/// Reads the chain `LedgerSeal` writes and says what it proves: intact, broken at a
/// named line, or partial — and, when partial, exactly which part is unproven.
///
/// Three verdicts and not two, because the honest answer is often "some of it":
/// rows the CLI wrote carry a link but no seal (it has no key), rows from before
/// 1.67 carry neither, and a Mac whose Keychain item was replaced holds seals it can
/// no longer check. None of that is tampering, and none of it may be reported as
/// proof either. A break is reserved for what only an edit, a removal, an insertion,
/// a reordering or a cut produces.
///
/// The CLI's `agentbar ledger verify` makes the same walk without the key; its
/// report and exit codes mirror `Report.summary` and `exitCode`.
enum LedgerVerify {
    enum Status: String, Equatable {
        /// No file, or nothing in it.
        case empty
        case intact
        /// Nothing contradicts the record, but not all of it is proven.
        case partial
        case broken
    }

    struct Break: Equatable {
        /// The file's line, as an editor numbers it; 0 when it is about the file as a whole.
        var line: Int
        var why: String
    }

    /// One linked line: when it was written, what it hashes to, whether it is sealed.
    struct Mark: Equatable {
        var line: Int
        var ts: TimeInterval
        var hash: String
        var sealed: Bool
        /// A decision rather than a checkpoint.
        var row: Bool
    }

    struct Checkpoint: Equatable {
        var line: Int
        var reason: String
        var ts: TimeInterval
        var dropped: Int
        var sealed: Bool
    }

    struct Report: Equatable {
        var status: Status = .empty
        var lines = 0
        /// Lines that are not checkpoints.
        var rows = 0
        /// Lines before the chain began (written before 1.67).
        var preChain = 0
        var sealed = 0
        /// Seals that were checked against the key and matched.
        var sealsChecked = 0
        /// Seals present but not checkable: no key here.
        var uncheckedSeals = 0
        /// Seals made under a key this Mac no longer has.
        var oldKey = 0
        /// Linked lines without a seal.
        var unsealed = 0
        /// …of which after the last seal, so covered by nothing.
        var unsealedTail = 0
        /// Lines after the chain began that carry no link at all.
        var unlinked = 0
        var firstUnlinked = 0
        var firstBreak: Break?
        /// What keeps a whole record from being proven, one phrase each.
        var gaps: [String] = []
        /// Things worth saying that prove and disprove nothing ("emptied on …").
        var facts: [String] = []
        /// The hash of the file's last line and its number: the chain head.
        var head = ""
        var headLine = 0
        var lastSealedLine = 0
        /// Lines whose seal was checked against the key and matched, and the last.
        var checkedLines: Set<Int> = []
        var lastCheckedLine = 0
        var marks: [Mark] = []
        var checkpoints: [Checkpoint] = []
        /// Rows by what they record: `decision` for a verdict on a request, else the
        /// event's kind (`rewind`, `stop`, `resume`, `trip`, `tamper`).
        var kinds: [String: Int] = [:]
        /// Rows that record something that happened to the work rather than a verdict.
        var events: Int { kinds.filter { $0.key != "decision" }.values.reduce(0, +) }

        /// The head as people quote it.
        var shortHead: String { String(head.prefix(12)) }

        var exitCode: Int32 {
            switch status {
            case .empty, .intact: return 0
            case .broken: return 1
            case .partial: return 2
            }
        }

        /// One sentence: the verdict, then what qualifies it.
        var summary: String {
            switch status {
            case .empty:
                return "No decisions recorded yet."
            case .broken:
                let b = firstBreak ?? Break(line: 0, why: "unknown")
                return b.line > 0 ? "Broken at line \(b.line): \(b.why)." : "Broken: \(b.why)."
            case .intact, .partial:
                let sealedRows = marks.filter { $0.row && $0.sealed }.count
                let breakdown = events > 0 ? " (" + LedgerVerify.breakdown(kinds) + ")" : ""
                var parts = ["\(rows) row\(rows == 1 ? "" : "s")\(breakdown), \(sealedRows) sealed"]
                let covered = unsealed - unsealedTail
                if covered > 0 {
                    parts.append("\(covered) written without the key, each covered by a later seal")
                }
                if preChain > 0, status == .intact {
                    parts.append("\(preChain) from before the chain began, unchanged since it did")
                }
                parts += facts
                let head = status == .intact ? "Intact" : "Partial"
                let rest = status == .partial ? gaps + parts : parts
                return "\(head): " + rest.joined(separator: "; ") + "."
            }
        }
    }

    /// The whole check. `key` nil checks the links and counts the seals unchecked;
    /// `head` nil skips the check against the Keychain's head.
    static func verify(_ data: Data?, key: Data?, head: LedgerSeal.Head?) -> Report {
        var r = Report()
        let lines = data.map(LedgerSeal.lines(of:)) ?? []
        guard let data, !lines.isEmpty else {
            if let head {
                r.status = .broken
                r.firstBreak = Break(line: 0, why: "the ledger is gone or empty, but AgentBar had sealed "
                                     + "\(head.line) line\(head.line == 1 ? "" : "s") of it (last on \(day(head.ts)))")
            }
            return r
        }

        struct Parsed {
            let number: Int
            let offset: Int
            let bytes: Data
            let hash: String
            let object: [String: Any]?
            let seal: (body: Data, mac: String)?
            var prev: String? { object?["prev"] as? String }
            var isCheckpoint: Bool { object?["kind"] as? String == "checkpoint" }
            var reason: String { object?["reason"] as? String ?? "" }
            var ts: TimeInterval { Session.plausibleTime(object?["ts"]) }
        }
        let parsed = lines.map { l -> Parsed in
            let o = try? JSONSerialization.jsonObject(with: l.bytes) as? [String: Any]
            return Parsed(number: l.number, offset: l.offset, bytes: l.bytes,
                          hash: LedgerSeal.hash(l.bytes), object: o,
                          seal: LedgerSeal.unsealed(l.bytes))
        }

        // Where the current key's seals begin: the last key change it sealed itself.
        var macOK: [Int: Bool] = [:]
        var segment = 0
        if let key {
            for p in parsed where p.prev != nil {
                if let s = p.seal { macOK[p.number] = LedgerSeal.mac(s.body, key: key) == s.mac }
                if p.isCheckpoint, p.reason == "rekey", macOK[p.number] == true { segment = p.number }
            }
        }
        // Every seal failing and no head to say this key ever sealed this file: the
        // seals were made under a key this Mac no longer has. With a head, the same
        // picture is an edit of every row, and is reported as one.
        let checkable = macOK.filter { $0.key >= segment }
        let foreignKey = head == nil && !checkable.isEmpty && checkable.values.allSatisfy { !$0 }

        func breakAt(_ line: Int, _ why: String) {
            if r.firstBreak == nil { r.firstBreak = Break(line: line, why: why) }
        }

        var chainStarted = false
        var previous: Parsed?
        for (i, p) in parsed.enumerated() {
            defer { previous = p }
            r.lines += 1
            if !p.isCheckpoint {
                r.rows += 1
                let kind = Self.kind(of: p.object)
                r.kinds[kind, default: 0] += 1
                if let gap = Self.eventGap(kind, p.object, line: p.number) { r.gaps.append(gap) }
            }
            guard let prev = p.prev else {
                if chainStarted {
                    r.unlinked += 1
                    if r.firstUnlinked == 0 { r.firstUnlinked = p.number }
                } else {
                    r.preChain += 1
                }
                continue
            }
            let expected = previous?.hash ?? ""
            if prev != expected {
                breakAt(p.number, previous.map { "it does not follow line \($0.number) — a row was changed, "
                                                + "removed, inserted or moved there" }
                                  ?? "the lines that came before it are gone")
            }
            if p.isCheckpoint {
                let before = LedgerSeal.hash(data.prefix(p.offset))
                if p.object?["before"] as? String != before {
                    breakAt(p.number, "the lines above this checkpoint changed after it was written")
                }
                let when = day(p.ts)
                switch p.reason {
                case "start":
                    if chainStarted { breakAt(p.number, "it starts the chain again after it had begun") }
                case "rekey":
                    if p.seal == nil { breakAt(p.number, "a change of key that nobody sealed") }
                case "prune":
                    let dropped = p.object?["dropped"] as? Int ?? 0
                    if p.seal == nil {
                        r.gaps.append("\(dropped) row\(dropped == 1 ? " was" : "s were") pruned on \(when) "
                                      + "by something without the key (line \(p.number))")
                    }
                    let note = p.object?["priorNote"] as? String ?? ""
                    switch p.object?["prior"] as? String ?? "" {
                    case "broken":
                        breakAt(p.number, "before the prune on \(when) the record was already broken"
                                + (note.isEmpty ? "" : " (\(note.trimmingCharacters(in: CharacterSet(charactersIn: "."))))"))
                    case "partial":
                        r.facts.append("before the prune on \(when) part of it could not be proven")
                    case "unchecked":
                        r.facts.append("the prune on \(when) could not check what it dropped")
                    default:
                        break
                    }
                case "forget":
                    if i != 0 { breakAt(p.number, "the record was emptied in the middle of itself") }
                    let n = p.object?["dropped"] as? Int ?? 0
                    r.facts.append("emptied by agentbar forget on \(when) (\(n) row\(n == 1 ? "" : "s"))")
                default:
                    r.gaps.append("line \(p.number) is a checkpoint this version does not know")
                }
                r.checkpoints.append(Checkpoint(line: p.number, reason: p.reason, ts: p.ts,
                                                dropped: p.object?["dropped"] as? Int ?? 0,
                                                sealed: p.seal != nil))
            }
            chainStarted = true
            if p.seal != nil {
                r.sealed += 1
                r.lastSealedLine = p.number
                if key == nil {
                    r.uncheckedSeals += 1
                } else if p.number < segment || foreignKey {
                    r.oldKey += 1
                } else if macOK[p.number] == true {
                    r.sealsChecked += 1
                    r.checkedLines.insert(p.number)
                    r.lastCheckedLine = p.number
                } else {
                    breakAt(p.number, "its seal does not match — the line was changed after AgentBar wrote it")
                }
            } else {
                r.unsealed += 1
            }
            r.marks.append(Mark(line: p.number, ts: p.ts, hash: p.hash, sealed: p.seal != nil,
                                row: !p.isCheckpoint))
        }
        r.head = parsed.last?.hash ?? ""
        r.headLine = parsed.last?.number ?? 0
        r.unsealedTail = r.marks.filter { !$0.sealed && $0.line > r.lastSealedLine }.count

        if let head {
            if parsed.contains(where: { $0.hash == head.hash }) {
                // Still there.
            } else if let cp = parsed.first(where: { $0.isCheckpoint && $0.object?["replaced"] as? String == head.hash }) {
                if cp.seal == nil {
                    r.gaps.append("what AgentBar last sealed was replaced on \(day(cp.ts)) "
                                  + "by something without the key (line \(cp.number))")
                }
            } else {
                breakAt(0, "the last line AgentBar sealed (line \(head.line), \(day(head.ts))) is no longer "
                        + "in the file — it was cut short or replaced")
            }
        }

        if r.unsealedTail > 0 {
            let n = r.unsealedTail
            r.gaps.append(r.sealed == 0
                ? "\(n) row\(n == 1 ? "" : "s") linked but not sealed — nothing that wrote them holds the key"
                : "the last \(n) row\(n == 1 ? " is" : "s are") linked but not sealed yet")
        }
        if r.uncheckedSeals > 0 {
            r.gaps.append("\(r.uncheckedSeals) seal\(r.uncheckedSeals == 1 ? "" : "s") not checked — no key here")
        }
        if r.oldKey > 0 {
            r.gaps.append("\(r.oldKey) row\(r.oldKey == 1 ? "" : "s") sealed under a key this Mac no longer has")
        }
        if r.unlinked > 0 {
            r.gaps.append("\(r.unlinked) row\(r.unlinked == 1 ? "" : "s") with no link (first at line \(r.firstUnlinked)) "
                          + "— written by something older than AgentBar 1.67, or by hand")
        }
        if !chainStarted {
            r.gaps.append("the chain has not begun: \(r.preChain) row\(r.preChain == 1 ? "" : "s") from before AgentBar 1.67")
        }

        if r.firstBreak != nil { r.status = .broken }
        else if !r.gaps.isEmpty { r.status = .partial }
        else { r.status = .intact }
        return r
    }

    // MARK: - What a row records

    /// The event kinds this version knows how to read back (`docs/protocol.md`,
    /// "events.d"), in the order a summary names them.
    static let eventKinds = ["rewind", "stop", "resume", "trip", "tamper", "prompt", "awake", "memory", "share", "desk", "computer", "clean", "control", "fix", "merge", "line"]

    /// The fields without which an event row does not say what happened.
    static let requiredFields: [String: [String]] = [
        "rewind": ["to"], "trip": ["wire", "action"], "tamper": ["file", "change"],
        "prompt": ["session", "text"], "awake": ["change"], "memory": ["file", "change"], "share": ["port", "change"],
        "desk": ["change", "desk"], "computer": ["change"], "clean": ["points", "bytes"], "control": ["session", "change"],
        "fix": ["session", "change"], "merge": ["pull", "commit"], "line": ["change"],
    ]

    /// `decision` for a verdict on a request; otherwise the row's `event`.
    static func kind(of object: [String: Any]?) -> String {
        guard let e = object?["event"] as? String, !e.isEmpty else { return "decision" }
        return e
    }

    /// Why an event row does not say what it claims to, or nil when it does. Not a
    /// break: nothing here shows an edit — an older or newer writer, or a hand, is
    /// enough — so it is something the record does not prove, and is said as such.
    static func eventGap(_ kind: String, _ object: [String: Any]?, line: Int) -> String? {
        guard kind != "decision" else { return nil }
        guard eventKinds.contains(kind) else {
            return "line \(line) records a `\(kind)` event this version does not know"
        }
        let detail = (object?["detail"] as? String).flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        guard let detail, detail["kind"] as? String == kind else {
            return "line \(line) says it records a \(kind) but its own fields do not"
        }
        let missing = (requiredFields[kind] ?? []).filter { detail[$0] == nil }
        guard missing.isEmpty else {
            return "line \(line) records a \(kind) without its \(missing.joined(separator: " or "))"
        }
        return nil
    }

    /// "9 decisions, 2 rewinds, 1 stop" — known kinds first, in protocol order.
    static func breakdown(_ kinds: [String: Int]) -> String {
        let order = ["decision"] + eventKinds
        let rest = kinds.keys.filter { !order.contains($0) }.sorted()
        return (order + rest).compactMap { k -> String? in
            guard let n = kinds[k], n > 0 else { return nil }
            return "\(n) \(noun(k, n))"
        }.joined(separator: ", ")
    }

    static func noun(_ kind: String, _ n: Int) -> String {
        switch kind {
        case "tamper": return n == 1 ? "hook change" : "hook changes"
        case "awake": return n == 1 ? "keep-awake change" : "keep-awake changes"
        case "memory": return n == 1 ? "memory change" : "memory changes"
        case "share": return n == 1 ? "page share" : "page shares"
        case "desk": return n == 1 ? "background session" : "background sessions"
        case "fix": return n == 1 ? "check-fixing event" : "check-fixing events"
        case "control": return n == 1 ? "agent change" : "agent changes"
        case "computer": return n == 1 ? "one-use computer change" : "one-use computer changes"
        case "line": return n == 1 ? "fast line change" : "fast line changes"
        case "clean": return n == 1 ? "backup cleaning" : "backup cleanings"
        default: return n == 1 ? kind : kind + "s"
        }
    }

    // MARK: - For a period

    /// What the Trust Receipt prints: the chain head as of the period's end, and
    /// how the record up to it stands.
    struct Stamp: Equatable {
        var status: Status
        /// The first twelve hex digits of the last linked line written by the end.
        var head: String
        /// Decisions in the period, and how many of them are sealed.
        var rows: Int
        var sealed: Int
        var brokenAt: Int?
    }

    static func stamp(_ r: Report, from start: TimeInterval, to end: TimeInterval) -> Stamp? {
        guard let last = r.marks.last(where: { $0.ts <= end }) else { return nil }
        let inside = r.marks.filter { $0.row && $0.ts >= start && $0.ts <= end }
        // A break after the period's last line leaves the period's own rows as they were.
        var status = r.status != .broken ? r.status : r.gaps.isEmpty ? .intact : .partial
        if let b = r.firstBreak, b.line == 0 || b.line <= last.line { status = .broken }
        return Stamp(status: status, head: String(last.hash.prefix(12)), rows: inside.count,
                     sealed: inside.filter(\.sealed).count,
                     brokenAt: status == .broken ? r.firstBreak?.line : nil)
    }

    static func day(_ ts: TimeInterval) -> String {
        guard ts > 0 else { return "an unknown day" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }
}
