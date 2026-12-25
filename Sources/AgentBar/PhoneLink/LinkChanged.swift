import Foundation

/// What a session's turn changed in its project, file by file. Asked for by a phone that
/// has the conversation open (`wantChanged`), never part of the snapshot.
struct LinkChanged: Codable, Equatable {
    struct File: Codable, Equatable, Identifiable, Hashable {
        var path: String
        /// Where it was before it was moved.
        var was: String?
        /// git's letter: A new, M changed, D deleted, R moved, T turned into another kind.
        var status: String
        var added: Int
        var removed: Int
        var binary = false
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
    }
    var session: String
    /// When the turn began.
    var since: Double = 0
    var files: [File] = []
    /// Over every file, also those past the end of the list.
    var total = 0
    var added = 0
    var removed = 0

    /// "Changed 6 files".
    var title: String { "Changed \(total) file\(total == 1 ? "" : "s")" }
}

/// The lines of one of them. Asked for when it is opened.
struct LinkChangedFile: Codable, Equatable {
    /// One place in the file: how it was, how it is, and where that begins.
    struct Hunk: Codable, Equatable { var old: String; var new: String; var was: Int; var line: Int }
    var session: String
    var path: String
    var hunks: [Hunk] = []
    /// Why there is nothing to read, in a person's words.
    var note: String?
}
