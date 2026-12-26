import Darwin
import Foundation

/// One document, read for the phone. It was fit to go when it was listed; that is all asked
/// again here, of the file that is there now, and what is read comes from the same open file
/// that was asked. So nothing can be put in its place in between.
enum WorkFile {
    struct Refusal: Error, Equatable { var text: String; init(_ t: String) { text = t } }
    static let gone = Refusal("It is no longer on your Mac.")
    static let changed = Refusal("It is not the document it was, so it stays on your Mac.")
    static let writing = Refusal("It is being written right now. Try again in a moment.")
    static let secret = Refusal("It holds a private key, so it stays on your Mac.")
    static let unreadable = Refusal("Your Mac could not read it. It may be asking there whether AgentBar may open that folder.")

    /// `path` as `WorkRules.real` gave it.
    static func read(_ path: String, kind: LinkWorks.Kind, on g: WorkRules.Ground, most: Int = LinkWorks.most) -> Result<Data, Refusal> {
        guard WorkRules.isAllowed(path, on: g), WorkRules.kind(path) == kind else { return .failure(changed) }
        // A link anywhere on the way there stops it, and a pipe does not hold it up.
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(errno == ENOENT || errno == ENOTDIR ? gone : errno == ELOOP ? changed : unreadable) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var a = stat(), b = stat()
        guard fstat(fd, &a) == 0, isPlain(a) else { return .failure(changed) }
        guard a.st_size <= most else { return .failure(Refusal(LinkWorks.tooLarge(Int(a.st_size)))) }
        guard let data = try? file.read(upToCount: most + 1), fstat(fd, &b) == 0 else { return .failure(unreadable) }
        guard data.count == Int(a.st_size), b.st_size == a.st_size, b.st_mtimespec.tv_sec == a.st_mtimespec.tv_sec, b.st_mtimespec.tv_nsec == a.st_mtimespec.tv_nsec else { return .failure(writing) }
        guard looks(data, kind) else { return .failure(changed) }
        return covered(data, kind)
    }

    /// The person's own ordinary file, by one name only: another name for it could be a secret's.
    static func isPlain(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFREG && s.st_uid == getuid() && s.st_nlink == 1 && s.st_size > 0 }

    /// Whether the bytes are what the name says.
    static func looks(_ d: Data, _ kind: LinkWorks.Kind) -> Bool {
        let head = [UInt8](d.prefix(1_024))
        func starts(_ b: [UInt8]) -> Bool { head.starts(with: b) }
        let old = starts([0xD0, 0xCF, 0x11, 0xE0]), zip = starts([0x50, 0x4B, 3, 4])
        switch kind {
        case .pdf: return d.prefix(1_024).range(of: Data("%PDF-".utf8)) != nil
        case .word: return zip || old || starts(Array("{\\rtf".utf8))
        case .sheet, .slides: return zip || old
        case .picture:
            return starts([0x89, 0x50, 0x4E, 0x47]) || starts([0xFF, 0xD8, 0xFF]) || starts(Array("GIF8".utf8))
                || starts(Array("RIFF".utf8)) && head.dropFirst(8).starts(with: Array("WEBP".utf8)) || head.dropFirst(4).starts(with: Array("ftyp".utf8))
        // Text has no zero in it, whichever way it is written, but for UTF-16, which says so.
        case .page, .markdown, .table, .text: return !d.contains(0) || starts([0xFF, 0xFE]) || starts([0xFE, 0xFF])
        }
    }

    /// Words go with what looks like a secret covered, as a memory does; a private key keeps
    /// all of it here. A PDF, an Office file or a picture is not looked into.
    static func covered(_ d: Data, _ kind: LinkWorks.Kind) -> Result<Data, Refusal> {
        guard [.page, .markdown, .table, .text].contains(kind) else { return .success(d) }
        guard let s = String(data: d, encoding: .utf8) ?? (d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) ? String(data: d, encoding: .utf16) : String(data: d, encoding: .windowsCP1250))
        else { return .failure(changed) }
        guard s.range(of: #"-----BEGIN [A-Z ]*PRIVATE KEY-----\s*[A-Za-z0-9+/=]{20}"#, options: .regularExpression) == nil else { return .failure(secret) }
        let out = kind == .page ? SecretMask.maskKnown(s) : SecretMask.mask(s)
        return .success(out == s ? d : Data(out.utf8))
    }
}
