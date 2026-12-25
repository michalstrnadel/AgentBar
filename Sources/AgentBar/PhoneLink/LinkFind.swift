import Foundation

// The pull request of a session's branch, and looking through old conversations. In a file
// of their own; every field another version may not know is optional where it is carried.

/// A pull request, as the repository's own host tells it. To look at, nothing more.
struct LinkPull: Codable, Equatable, Hashable {
    var number: Int
    /// "draft", "open", "merged" or "closed".
    var state: String
    /// Its checks failed. Only said of one that is still open.
    var failing = false
    var url: String

    var name: String { "PR #\(number)" }
    var word: String { failing ? "checks failing" : state }
    var text: String { "\(name), \(word)" }
    /// The page, or nil when the address is not the plain address of this very pull request.
    var page: URL? { Self.page(url, number: number) }

    static func page(_ s: String, number: Int, host: String? = nil) -> URL? {
        guard s.utf8.count <= 300, s.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 }), let u = URLComponents(string: s),
              u.scheme == "https", let h = u.host, host == nil || h.lowercased() == host?.lowercased(),
              u.user == nil, u.password == nil, u.port == nil, u.query == nil, u.fragment == nil, u.percentEncodedPath == u.path else { return nil }
        let p = u.path.split(separator: "/", omittingEmptySubsequences: false)
        guard p.count == 5, p[0].isEmpty, !p[1].isEmpty, !p[2].isEmpty, p[3] == "pull", p[4] == "\(number)", number > 0 else { return nil }
        return u.url
    }
}

/// One old conversation that has the words in it.
struct LinkOldHit: Codable, Equatable, Hashable, Identifiable {
    /// Made by the Mac; never a path.
    var id: String
    var agent: String
    var agentName: String
    var project: String
    /// When the line was said.
    var ts: Double
    /// The line that matches, short, secrets covered.
    var line: String
    /// Whether the person said it.
    var mine: Bool
    /// Where in the conversation it stands.
    var at: UInt64
}

/// What was found so far. Several of these answer one question; the last has `done`.
struct LinkFound: Codable, Equatable {
    /// The words asked for, so that an answer to earlier ones is not taken for this one's.
    var words: String
    var hits: [LinkOldHit] = []
    var done = false
    /// There may be more than these: it stopped at its limit, or took too long.
    var short = false
    /// Why nothing was looked for, in a person's words.
    var missing: String?
}

/// Which part of an old conversation to read.
struct LinkOldAsk: Codable, Equatable, Hashable {
    enum Part: String, Codable { case around, before, after }
    var id: String
    var at: UInt64
    var part = Part.around
}

/// Some of an old conversation, secrets covered.
struct LinkOldTalk: Codable, Equatable {
    var ask: LinkOldAsk
    var lines: [LinkTalk.Line] = []
    /// The line that was looked for.
    var found: String?
    /// Where it goes on in either direction; nil at its beginning and its end.
    var earlier: UInt64?
    var later: UInt64?
    var missing: String?
}

/// Where the words of a search stand in a text, however they are written.
enum LinkWords {
    static let shortest = 2, most = 8, longest = 200

    static func split(_ s: String) -> [String] {
        Array(s.prefix(longest).split(whereSeparator: \.isWhitespace).map(String.init).prefix(most))
    }
    /// Worth asking: one letter is in everything.
    static func enough(_ s: String) -> Bool { split(s).contains { $0.count >= shortest } }

    static func ranges(of words: String, in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        for w in split(words) {
            var from = text.startIndex
            while out.count < 40, let r = text.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from ..< text.endIndex), !r.isEmpty {
                out.append(r); from = r.upperBound
            }
        }
        return out
    }
}

extension LinkOldTalk {
    /// With the next page of the same conversation, at the end it was asked for from. Nil when
    /// that is not what it is.
    func joined(_ p: LinkOldTalk) -> LinkOldTalk? {
        guard p.ask.id == ask.id else { return nil }
        var t = self
        let known = Set(lines.map(\.id)), new = p.lines.filter { !known.contains($0.id) }
        switch p.ask.part {
        case .around: return nil
        case .before: guard p.ask.at == earlier else { return self }; t.lines = new + lines; t.earlier = p.earlier
        case .after: guard p.ask.at == later else { return self }; t.lines = lines + new; t.later = p.later
        }
        return t
    }
}
