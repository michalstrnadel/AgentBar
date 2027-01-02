import Foundation

/// Reads some of an old conversation around a place in its file, or from there on in either
/// direction, whatever the size of the whole.
enum OldTalkPage {
    static let most = 50, budget = 48_000, textLimit = 6_000
    /// Read on from there, as one scrolls: more at once, so that a night of work is a few pages.
    static let mostOn = 160, budgetOn = 96_000
    /// Looked through for something to show before it says "go on" with nothing.
    static let window: UInt64 = 384 << 10, farthest: UInt64 = 16 << 20

    static func read(_ f: OldTalks.File, _ ask: LinkOldAsk) -> LinkOldTalk {
        var out = LinkOldTalk(ask: ask)
        guard let h = try? FileHandle(forReadingFrom: f.url) else { out.missing = OldTalks.gone; return out }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0, at = min(ask.at, size)
        var before: [LinkTalk.Line] = [], after: [LinkTalk.Line] = []
        if ask.part != .after { (before, out.earlier) = side(h, f, from: at, size: size, back: true, most: ask.part == .around ? most / 2 : mostOn) }
        if ask.part != .before { (after, out.later) = side(h, f, from: at, size: size, back: false, most: ask.part == .around ? most / 2 : mostOn) }
        out.lines = before + after
        if ask.part == .around {
            // The words came from this line; a run of tools may begin it.
            let own = after.filter { place($0) == at }
            out.found = (own.first { $0.kind == .you || $0.kind == .said } ?? own.first)?.id
        }
        if out.lines.isEmpty, out.earlier == nil, out.later == nil { out.missing = "There is nothing to read in it" }
        return out
    }

    /// Where in the file a line's row starts.
    static func place(_ l: LinkTalk.Line) -> UInt64? { PhoneTalk.place(l) }

    private static func side(_ h: FileHandle, _ f: OldTalks.File, from: UInt64, size: UInt64, back: Bool, most: Int) -> ([LinkTalk.Line], UInt64?) {
        var edge = from, all: [LinkTalk.Line] = [], step = window
        while back ? edge > 0 : edge < size {
            let lo = back ? (edge > step ? edge - step : 0) : edge, hi = back ? edge : min(size, edge + step)
            let r = autoreleasepool { rows(h, lo, hi, size) }
            let cut = PhoneTalk.Cut(words: textLimit, covered: true)
            let lines = f.agent == "codex" ? PhoneTalk.codex(r.rows, cut) : PhoneTalk.claude(r.rows, cut)
            all = back ? lines + all : all + lines
            edge = back ? r.start : r.end
            if all.count >= most || (back ? from - edge : edge - from) >= farthest { break }
            step = min(step * 2, 4 << 20)
        }
        // Whole rows only: one that is cut in two could not be gone on from.
        var left = most > Self.most ? budgetOn : budget, kept: [LinkTalk.Line] = [], stopped: UInt64?
        for l in back ? all.reversed() : all {
            left -= l.text.utf8.count
            if !kept.isEmpty, kept.count >= most || left < 0, place(l) != place(kept.last!) { stopped = place(back ? kept.last! : l); break }
            kept.append(l)
        }
        if back { kept.reverse() }
        if let stopped { return (kept, stopped) }
        return (kept, back ? (edge > 0 ? edge : nil) : (edge < size ? edge : nil))
    }

    /// The whole lines between two places, and how far they reach. Where no line ends, the
    /// place moves on all the same, so that nothing is asked for twice.
    static func rows(_ h: FileHandle, _ lo: UInt64, _ hi: UInt64, _ size: UInt64) -> (rows: [PhoneTalk.Row], start: UInt64, end: UInt64) {
        guard hi > lo, (try? h.seek(toOffset: lo > 0 ? lo - 1 : 0)) != nil,
              let d = try? h.read(upToCount: Int(hi - lo) + (lo > 0 ? 1 : 0)), !d.isEmpty else { return ([], lo, hi) }
        var from = d.startIndex, at = lo
        if lo > 0 {
            // From the end of the line before, which is the byte before this place when it starts one.
            guard let nl = d.firstIndex(of: 10) else { return ([], lo, hi) }
            from = nl + 1; at = lo + UInt64(nl - d.startIndex)
        }
        let start = at
        var out: [PhoneTalk.Row] = []
        while from < d.endIndex {
            let nl = d[from...].firstIndex(of: 10)
            if nl == nil, hi < size { break }
            let end = nl ?? d.endIndex
            if end > from { out.append(.init(at: at, text: Substring(String(decoding: d[from ..< end], as: UTF8.self)))) }
            at += UInt64(end - from) + (nl == nil ? 0 : 1)
            from = nl.map { $0 + 1 } ?? d.endIndex
        }
        // Only the end of one line, or the beginning of one: past it.
        return (out, start == hi || (out.isEmpty && at == start) ? lo : start, out.isEmpty && at == start ? hi : at)
    }
}
