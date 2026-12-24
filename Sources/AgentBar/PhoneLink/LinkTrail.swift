import Foundation

// What was done on a one-use computer, to look back at while it is open. Asked for with
// `PhoneMessage.wantTrail`; a Mac that does not know the word answers nothing, and the
// phone then shows none. Pictures and files come like any other picture (`wantPicture`),
// by the names below.

/// One thing somebody did, in plain words. Never what was typed.
struct LinkStep: Codable, Equatable, Identifiable, Hashable {
    /// For the symbol beside it. One a phone does not know is drawn as a dot.
    enum Kind: String { case start, click, scroll, type, key, open, run, put, get }
    var id: Int
    var ts: Double
    /// The person's own hand, on the phone; otherwise the agent's.
    var yours: Bool
    var kind: String
    /// "Clicked", "Opened example.com".
    var what: String
    /// The screen after it, if that had changed.
    var picture: Int?
}

/// A file taken out of it. It stays on the Mac when the computer goes.
struct LinkHanded: Codable, Equatable, Identifiable, Hashable {
    /// What fits through `wantPicture`; a larger one is only on the Mac.
    static let most = 20_000_000
    var id: String
    var name: String
    var bytes: Int
}

struct LinkTrail: Codable, Equatable {
    var computer: String
    /// Oldest first.
    var steps: [LinkStep] = []
    var files: [LinkHanded] = []

    static let prefix = "computer/"
    static func pictureID(_ computer: String, _ picture: Int) -> String { "\(prefix)\(computer)/step/\(picture)" }
    static func fileID(_ computer: String, _ n: Int) -> String { "\(prefix)\(computer)/file/\(n)" }
}
