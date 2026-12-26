import Foundation

/// What one session has finished that a person would open: artifacts it published on
/// claude.ai, and documents it wrote on the Mac. Asked for by a phone that has the
/// conversation open (`wantWorks`), never part of the snapshot. An older Mac is silent.
struct LinkWorks: Codable, Equatable {
    struct Artifact: Codable, Equatable, Hashable, Identifiable {
        /// Only what `link` lets through is ever opened, on either side.
        var url: String
        var title: String
        /// When its newest version was published.
        var ts: Double
        var id: String { url }
        var link: URL? { LinkWorks.artifact(url) }
    }
    struct File: Codable, Equatable, Hashable, Identifiable {
        /// Out of the Mac's own list. It says nothing about where the file is.
        var id: String
        var name: String
        /// The folder it is in, by its last name only.
        var folder: String
        /// `Kind`; one a phone does not know is a plain document to it.
        var kind: String
        var bytes: Int
        var ts: Double
        /// It was listed before and is no longer on the Mac.
        var gone: Bool?
        var tooLarge: Bool { bytes > LinkWorks.most }
        var known: Kind? { Kind(rawValue: kind) }
    }
    enum Kind: String, CaseIterable { case pdf, word, sheet, slides, page, markdown, table, text, picture }

    var session: String
    /// Both newest first.
    var artifacts: [Artifact] = []
    var files: [File] = []
    var isEmpty: Bool { artifacts.isEmpty && files.isEmpty }

    /// In front of a document's id in `wantPicture`, whose road its bytes take.
    static let prefix = "work/"
    static let most = 20_000_000
    /// Stands where the Mac covered what looked like a secret.
    static let cover = "[hidden secret]"
    static func tooLarge(_ bytes: Int) -> String {
        "It is \(bytes / 1_000_000) MB, and at most \(most / 1_000_000) MB can come to your iPhone. Open it on your Mac."
    }

    /// The one shape an artifact's address has: `https://claude.ai/artifact/` and 22 letters
    /// and digits, or in the older form a UUID, which also stood under `/code/`. Nothing before,
    /// between or after, so no other host, port, name, query or path can pass for one.
    static func artifact(_ s: String) -> URL? {
        guard s.utf8.count < 100, s.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return nil }
        let id: Substring
        if s.hasPrefix("https://claude.ai/artifact/") { id = s.dropFirst(27) }
        else if s.hasPrefix("https://claude.ai/code/artifact/") { id = s.dropFirst(32) } else { return nil }
        let short = id.count == 22 && id.allSatisfy { $0.isLetter || $0.isNumber }
        guard short || id.count == 36 && UUID(uuidString: String(id)) != nil else { return nil }
        return URL(string: s)
    }
}
