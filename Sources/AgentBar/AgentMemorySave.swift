import Darwin
import Foundation

/// Changing a memory from the paired iPhone: the text the person confirmed with Face ID,
/// in place of exactly the text they read. Checked against the disk as it is at that
/// moment, kept once as it was, and swapped in whole.
extension AgentMemoryStore {
    enum Saved: Equatable { case saved(place: String, top: String), same, no(String) }

    static let mostBackups = 60

    func save(_ id: String, text: String, base: Data, home: URL, backups: URL, now: Date = Date()) -> Saved {
        guard let e = entries[id] else { return .no("It is not on this Mac's list any more") }
        // The same link has to lead to the same file as when it was listed.
        guard let f = Self.resolve(e.link), f == e.file else { return .no("It moved since you read it") }
        guard let (old, facts) = Self.bytes(f, most: Self.limit + 1) else { return .no("This Mac could not read it") }
        let now0 = Self.string(old)
        if let why = Self.lock(e, facts, text: now0.map { AgentMemoryText($0, file: "", kind: e.memory.kind) },
                               secret: now0.map(SecretMask.holds) ?? false, home: home) { return .no(why) }
        guard LinkMemoryText.digest(of: old) == base else { return .no("It changed on the Mac since you read it") }
        let new = Data(text.utf8)
        guard new.count <= Self.limit else { return .no("It is too long to send from here") }
        guard text.unicodeScalars.allSatisfy({ $0.value >= 32 || $0 == "\n" || $0 == "\t" || $0 == "\r" }) else {
            return .no("It holds a character that is not text")
        }
        guard new != old else { return .same }
        guard Self.keep(old, id: id, name: f.lastPathComponent, in: backups, now: now) else {
            return .no("The copy of the old text could not be kept, so nothing was changed")
        }
        guard Self.swap(f, new, was: old, mode: facts.mode) else { return .no("This Mac could not write it") }
        return .saved(place: e.memory.place, top: e.top)
    }

    /// Written beside the file and moved over it, with its permissions and attributes: a
    /// reader sees the old text or the new, never half.
    private static func swap(_ f: URL, _ new: Data, was old: Data, mode: mode_t) -> Bool {
        let tmp = f.deletingLastPathComponent().appendingPathComponent(".\(f.lastPathComponent).agentbar-\(UUID().uuidString.prefix(8))")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var ok = (try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: new)) != nil
        let from = open(f.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if from >= 0 { _ = fcopyfile(from, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)); close(from) }
        ok = ok && fchmod(fd, mode) == 0 && fsync(fd) == 0
        close(fd)
        // An agent may have written it in the meantime, and its words come first.
        ok = ok && bytes(f, most: limit + 1)?.data == old && rename(tmp.path, f.path) == 0
        if !ok { unlink(tmp.path) }
        return ok
    }

    /// The text as it was, in a folder only this user can open; the newest sixty stay.
    static func keep(_ d: Data, id: String, name: String, in dir: URL, now: Date) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let u = dir.appendingPathComponent("\(stamp.string(from: now))-\(id.prefix(8))-\(name)")
        guard fm.createFile(atPath: u.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return false }
        let all = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        for old in all.dropLast(mostBackups) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
        return true
    }
}
