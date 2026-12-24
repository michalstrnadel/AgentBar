import Darwin
import Foundation

/// What the agents on this Mac remember, as one list for the paired iPhone: each real
/// file once, however many agents reach it and by however many links. The Mac hands out
/// the ids and only an id comes back; a path from the phone is never read.
///
/// Every method runs on `queue`, off the main thread: a project folder may sit behind a
/// permission prompt or on a slow disk.
final class AgentMemoryStore {
    static let shared = AgentMemoryStore()
    static let limit = 200 * 1024
    static let most = 400

    let queue = DispatchQueue(label: "agentbar.phone-memory", qos: .userInitiated)

    struct Entry {
        var memory: LinkMemory
        /// As the agents name it, and the file it is in the end.
        var link: URL
        var file: URL
        var fence: URL?
        var lock: String?
        /// The project's folder, for the ledger.
        var top: String
    }

    private(set) var entries: [String: Entry] = [:]
    /// By file and its stamp: a file that did not change is not read again.
    private var read: [String: (stamp: Stamp, text: AgentMemoryText?, secret: Bool)] = [:]

    struct Stamp: Equatable { var mtime: Double; var ctime: Double; var size: Int; var inode: UInt64 }

    // MARK: - The list

    func list(_ places: AgentMemoryPlaces, projects: [AgentMemoryPlaces.Project]) -> [LinkMemory] {
        var found = places.everywhere()
        var known = Set<String>()
        for p in projects where known.count < 40 && known.insert(p.cwd).inserted { found += places.project(p) }

        var merged: [String: Entry] = [:], order: [String] = [], texts: [String: AgentMemoryText] = [:]
        for f in found {
            guard let file = Self.resolve(f.url) else { continue }
            let id = Self.id(file)
            if var e = merged[id] {
                e.memory.agents = AgentMemoryPlaces.order.filter { e.memory.agents.contains($0) || f.agents.contains($0) }
                if f.project == nil { e.memory.project = nil; e.top = "" }
                if f.fence == nil { e.fence = nil }
                e.lock = e.lock ?? f.lock
                merged[id] = e
                continue
            }
            let m = LinkMemory(id: id, agents: AgentMemoryPlaces.order.filter(f.agents.contains), kind: f.kind, title: "", summary: "",
                               project: f.project, place: Self.place(f.url, home: places.home), changedAt: 0, bytes: 0, locked: nil)
            merged[id] = Entry(memory: m, link: f.url, file: file, fence: f.fence, lock: f.lock, top: f.top)
            order.append(id)
        }

        var out: [LinkMemory] = []
        for id in order {
            guard var e = merged[id], e.fence == nil || Self.visible(e.file, fence: e.fence!, home: places.home),
                  let s = Self.stat(e.file), s.regular, !s.elsewhere else { merged[id] = nil; continue }
            let (text, secret) = glance(e, s.stamp)
            e.memory.agents = places.here(e.memory.agents)
            e.memory.changedAt = s.stamp.mtime
            e.memory.bytes = s.stamp.size
            e.memory.locked = Self.lock(e, s, text: text, secret: secret, home: places.home)
            let name = e.link.lastPathComponent
            e.memory.title = text.map { $0.title.isEmpty ? name : $0.title } ?? name
            e.memory.summary = text?.summary ?? ""
            texts[id] = text
            merged[id] = e
            out.append(e.memory)
        }
        read = read.filter { k, _ in merged[k] != nil }
        out = Self.trimmed(out)
        entries = [:]
        for m in out { entries[m.id] = merged[m.id] }
        for i in out.indices { out[i].links = links(texts[out[i].id], from: out[i].id); entries[out[i].id]?.memory = out[i] }
        return out
    }

    /// What holds everywhere, then project by project as they were last used; in each the
    /// instructions, the index, the notes with the newest first. Too many, and it is the
    /// oldest notes that go.
    static func trimmed(_ all: [LinkMemory]) -> [LinkMemory] {
        var kept = all
        if all.count > most {
            let rank = { (m: LinkMemory) in m.kind == .memory ? m.changedAt : .infinity }
            let ids = Set(all.enumerated().sorted { (rank($0.element), -$0.offset) > (rank($1.element), -$1.offset) }.prefix(most).map(\.element.id))
            kept = all.filter { ids.contains($0.id) }
        }
        var groups: [String] = []
        for m in kept where !groups.contains(m.project ?? "") { groups.append(m.project ?? "") }
        if let i = groups.firstIndex(of: "") { groups.remove(at: i); groups.insert("", at: 0) }
        let kinds: [LinkMemory.Kind] = [.instructions, .index, .memory]
        return groups.flatMap { g in
            kinds.flatMap { k -> [LinkMemory] in
                let some = kept.filter { ($0.project ?? "") == g && $0.kind == k }
                return k == .memory ? some.sorted { $0.changedAt > $1.changedAt } : some
            }
        }
    }

    private func glance(_ e: Entry, _ stamp: Stamp) -> (AgentMemoryText?, Bool) {
        let id = e.memory.id
        if let r = read[id], r.stamp == stamp { return (r.text, r.secret) }
        var text: AgentMemoryText?, secret = false
        if e.file.pathExtension != "sqlite", let d = Self.bytes(e.file, most: Self.limit)?.data, let s = Self.string(d) {
            let masked = SecretMask.mask(s)
            secret = masked != s
            text = AgentMemoryText(masked, file: e.link.lastPathComponent, kind: e.memory.kind)
        }
        read[id] = (stamp, text, secret)
        return (text, secret)
    }

    /// Only to memories on the list, and a bare name only within its own folder.
    private func links(_ t: AgentMemoryText?, from id: String) -> [String] {
        guard let t, let e = entries[id] else { return [] }
        let folder = e.file.deletingLastPathComponent()
        var out: [String] = []
        for n in t.names {
            let near = entries.values.first {
                $0.file.deletingLastPathComponent() == folder && $0.memory.id != id
                    && ($0.file.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(n) == .orderedSame
                        || $0.memory.title.caseInsensitiveCompare(n) == .orderedSame)
            }
            if let near { out.append(near.memory.id) }
        }
        for p in t.paths where !p.contains("://") {
            let plain = p.removingPercentEncoding ?? p
            guard !plain.hasPrefix("~") else { continue }
            let u = plain.hasPrefix("/") ? URL(fileURLWithPath: plain) : folder.appendingPathComponent(plain)
            if let f = Self.resolve(u), entries[Self.id(f)] != nil { out.append(Self.id(f)) }
        }
        var seen: Set<String> = [id]
        return out.filter { seen.insert($0).inserted }
    }

    // MARK: - One of them

    func text(_ id: String, home: URL) -> LinkMemoryText {
        func no(_ why: String) -> LinkMemoryText { LinkMemoryText(id: id, text: "", digest: Data(), missing: why) }
        guard let e = entries[id], let f = Self.resolve(e.link), f == e.file,
              e.fence == nil || Self.visible(f, fence: e.fence!, home: home) else { return no("It is not there any more") }
        guard let (d, _) = Self.bytes(f, most: Self.limit) else { return no("This Mac could not read it") }
        guard f.pathExtension != "sqlite", let s = Self.string(d) else { return no(e.lock ?? "It is not plain text") }
        // Of what was read, which is all of it unless the file is too long to change here.
        return LinkMemoryText(id: id, text: SecretMask.mask(s), digest: LinkMemoryText.digest(of: d), missing: nil)
    }

    // MARK: - Files

    /// Why a file can only be read on the phone.
    static func lock(_ e: Entry, _ s: Facts, text: AgentMemoryText?, secret: Bool, home: URL) -> String? {
        if let l = e.lock { return l }
        if text == nil { return "It is not plain text" }
        if !s.mine { return "It belongs to another user of this Mac" }
        if s.stamp.size > limit { return "It is too long to change from here" }
        if s.names > 1 { return "It is one file under several names" }
        if let fence = e.fence, !inside(e.file, fence) { return "It is a link out of its project" }
        if secret { return "It holds something that looks like a secret" }
        if access(e.file.path, W_OK) != 0 || access(e.file.deletingLastPathComponent().path, W_OK) != 0 { return "It is read only on this Mac" }
        return nil
    }

    static func id(_ file: URL) -> String { LinkMemoryText.digest(of: Data(file.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// The file at the end of every link, or nil when there is none.
    static func resolve(_ u: URL) -> URL? {
        guard let p = realpath(u.path, nil) else { return nil }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    static func inside(_ f: URL, _ fence: URL) -> Bool {
        guard let r = resolve(fence)?.path else { return false }
        return f.path.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// A repository's file may link to notes kept elsewhere in the home folder, and those
    /// can be read. Not to anything in a hidden folder (`~/.ssh`), nor outside the home,
    /// nor to a file that is not notes.
    static func visible(_ f: URL, fence: URL, home: URL) -> Bool {
        if inside(f, fence) { return true }
        guard inside(f, home), let h = resolve(home), ["md", "mdc"].contains(f.pathExtension.lowercased()) else { return false }
        return !f.pathComponents.dropFirst(h.pathComponents.count).contains { $0.hasPrefix(".") }
    }

    static func place(_ u: URL, home: URL) -> String {
        let h = home.standardizedFileURL.path, p = u.standardizedFileURL.path
        return PhoneSnapshot.plain(p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p)
    }

    struct Facts {
        var stamp: Stamp
        var regular: Bool
        var mine: Bool
        var names: Int
        var mode: mode_t
        /// Its bytes are in iCloud: looking would download it.
        var elsewhere: Bool

        init(_ s: Darwin.stat) {
            stamp = Stamp(mtime: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9,
                          ctime: Double(s.st_ctimespec.tv_sec) + Double(s.st_ctimespec.tv_nsec) / 1e9,
                          size: Int(s.st_size), inode: s.st_ino)
            regular = s.st_mode & S_IFMT == S_IFREG
            mine = s.st_uid == getuid()
            names = Int(s.st_nlink)
            mode = s.st_mode & 0o7777
            elsewhere = s.st_flags & UInt32(SF_DATALESS) != 0
        }
    }

    static func stat(_ f: URL) -> Facts? {
        var s = Darwin.stat()
        return lstat(f.path, &s) == 0 ? Facts(s) : nil
    }

    /// Opened without following a link and without waiting on a pipe.
    static func bytes(_ f: URL, most: Int) -> (data: Data, facts: Facts)? {
        let fd = open(f.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var s = Darwin.stat()
        guard fstat(fd, &s) == 0 else { return nil }
        let facts = Facts(s)
        guard facts.regular, !facts.elsewhere else { return nil }
        guard let d = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: most) ?? Data() else { return nil }
        return (d, facts)
    }

    /// UTF-8, or nil. A read that stopped at the limit may have cut a character in two.
    static func string(_ d: Data) -> String? {
        guard !d.contains(0) else { return nil }
        if let s = String(data: d, encoding: .utf8) { return s }
        guard d.count == limit else { return nil }
        return (1...3).lazy.compactMap { String(data: d.dropLast($0), encoding: .utf8) }.first
    }
}
