import Foundation

/// "What did it change?", for a paired iPhone that has a conversation open. The figures are
/// Rewind's (`snapshot.js diff`): the project now against the point its turn began at. It
/// writes nothing, and nothing in the person's repository is touched.
///
/// Lines leave this Mac only when a file is opened, with what looks like a secret covered.
/// A file that is itself a secret, or holds a private key, is named and not shown.
enum PhoneChanges {
    static let secret = "This looks like a secret, so its lines stay on your Mac."
    static let long = "Too long to show here. Open it on your Mac."
    static let binary = "Not text, so there are no lines to show."
    static let moved = "Only moved. Its lines are the same."
    static let empty = "No lines changed."
    static let gone = "It has changed since. Go back and look again."
    static let busy = "Your Mac was busy with this project. Go back and try again."

    /// Asks the engine; replaced in tests.
    static var engine: (_ cwd: String, _ session: String, _ file: String?) -> [String: Any]? = { cwd, session, file in
        Rewind.call(["diff", cwd, session, "turn"] + (file.map { [$0] } ?? []), timeout: 20)
    }
    /// One at a time: each reads a whole project.
    private static let queue = DispatchQueue(label: "agentbar.phone-changes", qos: .userInitiated)
    /// Being worked out for whom, so that a phone that asks again does not pile up.
    private static var asked: Set<String> = []
    /// The files named to the phones, as they are really called, by session: only what was
    /// on a list can be opened. Main queue, like everything here but the reading.
    private static var listed: [String: [String: String]] = [:]

    static func answer(_ m: PhoneMessage, to peer: PhoneHub.Peer, sessions: [Session]) {
        let me = "\(ObjectIdentifier(peer).hashValue)|"
        switch m {
        case .wantChanged(let id):
            // Another Mac's work, a folder without git, no turn yet: nothing to say.
            guard let s = local(id, sessions) else { peer.send(.changed(LinkChanged(session: id))); return }
            guard asked.insert(me + id).inserted else { return }
            queue.async { [weak peer] in
                let o = peer == nil ? nil : engine(s.cwd, s.id, nil)
                DispatchQueue.main.async {
                    asked.remove(me + id)
                    // Busy for a moment: what the phone has is still the best there is.
                    guard let o, o["busy"] as? Bool != true else { return }
                    let (c, names) = list(o, session: id)
                    listed = listed.filter { k, _ in sessions.contains { $0.id == k } }
                    listed[id] = names
                    peer?.send(.changed(c))
                }
            }
        case .wantChangedFile(let id, let path):
            guard let s = local(id, sessions), let real = listed[id]?[path] else {
                peer.send(.changedFile(LinkChangedFile(session: id, path: path, note: gone))); return
            }
            guard asked.insert(me + id + "|" + path).inserted else { return }
            queue.async { [weak peer] in
                let f = peer == nil ? nil : file(engine(s.cwd, s.id, real), session: id, path: path, real: real)
                DispatchQueue.main.async {
                    asked.remove(me + id + "|" + path)
                    if let f { peer?.send(.changedFile(f)) }
                }
            }
        default: break
        }
    }

    private static func local(_ id: String, _ sessions: [Session]) -> Session? {
        sessions.first { $0.id == id && $0.entrypoint != "cloud" && !$0.cwd.isEmpty }
    }

    // MARK: - Pure

    /// The list, and what each file on it is really called: a name may hold what a screen
    /// would hide or turn around.
    static func list(_ o: [String: Any], session: String) -> (LinkChanged, [String: String]) {
        var out = LinkChanged(session: session), names: [String: String] = [:]
        guard let c = SessionDetail.changes(o), !c.isEmpty else { return (out, names) }
        out.since = c.since.timeIntervalSince1970
        (out.total, out.added, out.removed) = (c.total, c.added, c.removed)
        for f in c.files {
            let shown = PhoneSnapshot.plain(f.path)
            guard names[shown] == nil else { continue }
            names[shown] = f.path
            out.files.append(.init(path: shown, was: f.was.map(PhoneSnapshot.plain), status: f.status, added: f.added, removed: f.removed, binary: f.binary))
        }
        return (out, names)
    }

    static func file(_ o: [String: Any]?, session: String, path: String, real: String) -> LinkChangedFile {
        var out = LinkChangedFile(session: session, path: path)
        let lines = ChangedLines(o)
        if ComputerCopy.isSecret(real) || lines.file.map({ $0.was.map(ComputerCopy.isSecret) ?? false }) ?? false || lines.holdsKey { out.note = secret; return out }
        if let why = lines.why { out.note = why; return out }
        // Masked as whole texts, so a name on one line and its value on the next are seen
        // together. A cover never spans lines: keys that do were turned away above.
        out.hunks = lines.hunks.map { h in
            func side(_ gone: Character) -> String { SecretMask.mask(h.lines.filter { $0.first != gone }.map { visible(String($0.dropFirst())) }.joined(separator: "\n")) }
            return .init(old: side("+"), new: side("-"), was: h.was, line: h.line)
        }
        return out
    }

    /// Code as it can be read: its tabs stay, a character that hides or turns text does not.
    private static func visible(_ s: String) -> String { s.contains("\t") ? s.split(separator: "\t", omittingEmptySubsequences: false).map { PhoneSnapshot.plain(String($0)) }.joined(separator: "\t") : PhoneSnapshot.plain(s) }
}

/// One file's lines as the engine gives them, for the phone and for the Session page.
struct ChangedLines: Equatable {
    struct Hunk: Equatable {
        /// Where it begins, as the file was and as it is.
        var was: Int
        var line: Int
        /// Each with its sign in front: " ", "+" or "-".
        var lines: [String]
    }
    var file: SessionDetail.FileChange?
    var hunks: [Hunk] = []
    var holdsKey = false
    /// Why there are none to show.
    var why: String?

    init(_ o: [String: Any]?) {
        guard let o, o["protected"] as? Bool == true else { why = PhoneChanges.gone; return }
        file = (o["file"] as? [String: Any]).flatMap(SessionDetail.fileChange)
        holdsKey = o["key"] as? Bool == true
        hunks = (o["hunks"] as? [[String: Any]] ?? []).compactMap { h in
            guard let l = h["lines"] as? [String] else { return nil }
            return Hunk(was: (h["was"] as? NSNumber)?.intValue ?? 0, line: (h["line"] as? NSNumber)?.intValue ?? 0, lines: l)
        }
        why = o["busy"] as? Bool == true ? PhoneChanges.busy
            : file == nil ? PhoneChanges.gone
            : file!.binary ? PhoneChanges.binary
            : o["long"] as? Bool == true ? PhoneChanges.long
            : !hunks.isEmpty ? nil : file!.was != nil ? PhoneChanges.moved : PhoneChanges.empty
    }

    static func load(cwd: String, session: String, whole: Bool, file: String) -> ChangedLines {
        ChangedLines(Rewind.call(["diff", cwd, session, whole ? "whole" : "turn", file], timeout: 20))
    }
}
