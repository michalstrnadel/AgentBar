import Darwin
import Foundation

/// Reads transcripts from beginning to end for the words of a search. Most of one is what
/// tools gave back, and those lines are passed over by their first bytes; the rest is
/// compared as bytes, and only a line that has the words is taken apart. One per thread:
/// it keeps its two buffers, and they are all the memory it takes.
final class OldTalkReader {
    static let chunk = 1 << 20
    /// A line longer than this is a picture or a whole file. It is passed over.
    static let longestLine = 4 << 20
    /// Lines that had the words and turned out to say them elsewhere (a file's name, a
    /// time) before a conversation is given up.
    static let tries = 200

    private var raw: UnsafeMutablePointer<UInt8>, room = OldTalkReader.chunk * 2
    private var folded: UnsafeMutablePointer<UInt8>, foldedRoom = 1 << 16

    init() { raw = .allocate(capacity: room); folded = .allocate(capacity: foldedRoom) }
    deinit { raw.deallocate(); folded.deallocate() }

    private struct Place { var at: UInt64; var length: Int }

    /// The latest line that has all the words, or a conversation whose project has them.
    func find(_ words: [[UInt8]], in f: OldTalks.File, stop: () -> Bool) -> LinkOldHit? {
        let fd = open(f.url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var project: String?
        var left = words
        var places: [Place] = []
        let isCodex = f.agent == "codex"
        let whole = walk(fd, stop: stop) { at, p, n in
            if project == nil {
                // In the first lines of either kind of transcript.
                guard let c = Self.cwd(p, n) else { if at > 256 << 10 { project = "" }; return self.note(p, n, at, isCodex, left, &places) }
                project = OldTalks.projectName("", c)
                left = words.filter { w in !OldTalkBytes.hasAll([w], project!) }
                // By its project alone: the end is where it is read from.
                if left.isEmpty { return false }
            }
            return self.note(p, n, at, isCodex, left, &places)
        }
        guard whole || left.isEmpty, project != nil || !places.isEmpty else { return nil }
        let name = project.flatMap { $0.isEmpty ? nil : $0 } ?? Self.folder(f)
        if left.isEmpty { return ending(f, name) }
        for place in places.reversed().prefix(Self.tries) {
            if stop() { return nil }
            guard let text = Self.read(fd, place.at, place.length) else { continue }
            for l in Self.words(f.agent, PhoneTalk.Row(at: place.at, text: Substring(text)), limit: 200_000).reversed() where OldTalkBytes.hasAll(left, l.text) {
                return hit(f, name, l, Self.excerpt(l.text, left), at: place.at)
            }
        }
        return nil
    }

    private func hit(_ f: OldTalks.File, _ project: String, _ l: LinkTalk.Line, _ text: String, at: UInt64) -> LinkOldHit {
        LinkOldHit(id: f.id, agent: f.agent, agentName: Agent.byID(f.agent).name, project: project, ts: l.ts ?? f.changed, line: text, mine: l.kind == .you, at: at)
    }

    /// Found by its project: its last words from the person, or whatever was said last.
    private func ending(_ f: OldTalks.File, _ project: String) -> LinkOldHit? {
        let lines = PhoneTalk.rows(f.url, bytes: 256 << 10).flatMap { r in Self.words(f.agent, r, limit: 2_000).map { (r.at, $0) } }
        guard let (at, l) = lines.last(where: { $0.1.kind == .you }) ?? lines.last else { return nil }
        return hit(f, project, l, Self.excerpt(l.text, []), at: at)
    }

    /// Whether this line may hold the words, kept for a closer look.
    private func note(_ p: UnsafePointer<UInt8>, _ n: Int, _ at: UInt64, _ codex: Bool, _ words: [[UInt8]], _ out: inout [Place]) -> Bool {
        guard Self.isTalk(p, n, codex) else { return true }
        if n > foldedRoom {
            folded.deallocate()
            foldedRoom = max(n, foldedRoom * 2)
            folded = .allocate(capacity: foldedRoom)
        }
        let m = OldTalkBytes.fold(p, n, into: folded)
        let words = words.map(OldTalkBytes.escaped)
        guard words.allSatisfy({ OldTalkBytes.has($0, folded, m) }) else { return true }
        // "message" or "version" is in the frame of every line; it counts where something is said.
        let said = Self.said(folded, m)
        guard words.allSatisfy({ w in said.contains { OldTalkBytes.has(w, folded + $0.lowerBound, $0.count) } }) else { return true }
        // The latest are the ones looked at.
        if out.count == Self.tries * 2 { out.removeFirst(Self.tries) }
        out.append(Place(at: at, length: n))
        return true
    }

    // MARK: - Lines

    private static func has(_ s: StaticString, _ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        n >= s.utf8CodeUnitCount && memmem(p, n, s.utf8Start, s.utf8CodeUnitCount) != nil
    }

    /// Something a person or an agent said, as far as the line's shape tells.
    static func isTalk(_ p: UnsafePointer<UInt8>, _ n: Int, _ codex: Bool) -> Bool {
        let head = min(n, 2_048)
        if codex { return has("\"type\":\"message\"", p, head) }
        // What a tool gave back comes in the person's name, and is most of the file.
        if has("\"tool_result\"", p, head) || has("\"isSidechain\":true", p, head) { return false }
        guard has("\"type\":\"user\"", p, n) || has("\"type\":\"assistant\"", p, n) else { return false }
        return has("\"type\":\"text\"", p, n) || has("\"content\":\"", p, n)
    }

    /// Where in a line the words themselves are.
    static func said(_ p: UnsafePointer<UInt8>, _ n: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for key in ["\"text\":\"", "\"content\":\""] as [StaticString] {
            var from = 0
            while from < n, let hit = memmem(p + from, n - from, key.utf8Start, key.utf8CodeUnitCount) {
                let start = UnsafeRawPointer(p).distance(to: UnsafeRawPointer(hit)) + key.utf8CodeUnitCount
                var end = start
                while end < n, p[end] != 34 { end += p[end] == 92 ? 2 : 1 }
                out.append(start ..< min(end, n))
                from = min(end, n) + 1
            }
        }
        return out
    }

    /// The folder the session ran in, out of a line that names it.
    static func cwd(_ p: UnsafePointer<UInt8>, _ n: Int) -> String? {
        let key: StaticString = "\"cwd\":\""
        guard let hit = memmem(p, n, key.utf8Start, key.utf8CodeUnitCount) else { return nil }
        let from = UnsafeRawPointer(p).distance(to: UnsafeRawPointer(hit)) + key.utf8CodeUnitCount
        var end = from
        while end < n, p[end] != 34 { end += p[end] == 92 ? 2 : 1 }
        guard end < n, end > from, end - from < 4_096 else { return nil }
        let json = Data([91, 34]) + Data(bytes: p + from, count: end - from) + Data([34, 93])
        return (try? JSONSerialization.jsonObject(with: json) as? [String])?.first
    }

    /// Claude Code names a project's folder after its path; the end of it will do.
    private static func folder(_ f: OldTalks.File) -> String {
        f.agent == "codex" ? "" : OldTalks.projectName("", f.url.deletingLastPathComponent().lastPathComponent.split(separator: "-").last.map(String.init) ?? "")
    }

    /// What was said in this line, covered; no tools.
    static func words(_ agent: String, _ row: PhoneTalk.Row, limit: Int) -> [LinkTalk.Line] {
        let cut = PhoneTalk.Cut(words: limit, covered: true)
        return (agent == "codex" ? PhoneTalk.codex([row], cut) : PhoneTalk.claude([row], cut)).filter { $0.kind == .you || $0.kind == .said }
    }

    /// The words and a little around them, on one line.
    static func excerpt(_ s: String, _ words: [[UInt8]], limit: Int = OldTalks.excerpt) -> String {
        var from = s.startIndex
        if let w = words.first {
            let q = String(decoding: w, as: UTF8.self)
            if let r = s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
                from = s.index(r.lowerBound, offsetBy: -limit / 3, limitedBy: s.startIndex) ?? s.startIndex
                // From the beginning of a word.
                if from > s.startIndex, let gap = s[from ..< r.lowerBound].firstIndex(where: \.isWhitespace) { from = gap }
            }
        }
        let piece = s[from...].prefix(limit * 3).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let more = piece.count > limit || s.index(from, offsetBy: limit * 3, limitedBy: s.endIndex) ?? s.endIndex < s.endIndex
        return (from > s.startIndex ? "…" : "") + (more ? piece.prefix(limit - 1) + "…" : piece)
    }

    // MARK: - The file

    private static func read(_ fd: Int32, _ at: UInt64, _ n: Int) -> String? {
        var d = Data(count: n)
        let got = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, n, off_t(at)) }
        // Written anew under our hands: not the line it was.
        return got == n ? String(decoding: d, as: UTF8.self) : nil
    }

    /// Every whole line with where it starts. False when stopped before the end.
    private func walk(_ fd: Int32, stop: () -> Bool, _ line: (UInt64, UnsafePointer<UInt8>, Int) -> Bool) -> Bool {
        var kept = 0, base: UInt64 = 0, skipping = false
        while true {
            if stop() { return false }
            if room - kept < Self.chunk {
                // A long line; the buffer goes back to its size with the reader.
                let bigger = UnsafeMutablePointer<UInt8>.allocate(capacity: room * 2)
                memcpy(bigger, raw, kept)
                raw.deallocate(); raw = bigger; room *= 2
            }
            let got = Darwin.read(fd, raw + kept, Self.chunk)
            if got < 0, errno == EINTR { continue }
            let there = kept + max(0, got)
            var from = 0
            // What is kept has been looked through for its end already.
            var look = kept
            while look < there, let nl = memchr(raw + look, 10, there - look) {
                let end = UnsafeRawPointer(raw).distance(to: UnsafeRawPointer(nl))
                if skipping { skipping = false } else if end > from, !line(base + UInt64(from), raw + from, end - from) { return false }
                from = end + 1; look = from
            }
            if got <= 0 {
                // Without a line's end: whole all the same, or still being written, and then no JSON.
                if !skipping, there > from { _ = line(base + UInt64(from), raw + from, there - from) }
                return true
            }
            kept = there - from
            if kept > Self.longestLine || skipping { skipping = true; from = there; kept = 0 }
            base += UInt64(from)
            if kept > 0, from > 0 { memmove(raw, raw + from, kept) }
        }
    }
}
