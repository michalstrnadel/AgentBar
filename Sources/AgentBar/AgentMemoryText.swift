import Foundation

/// What a memory file says about itself: its name, one line on what is in it, and the
/// files it points to. Pure; works on text already masked (`SecretMask`).
struct AgentMemoryText: Equatable {
    var title: String
    var summary: String
    /// As written: a `[[name]]`, or a relative path.
    var names: [String] = []
    var paths: [String] = []

    /// `file` is the name on disk, for a file that does not name itself.
    init(_ text: String, file: String, kind: LinkMemory.Kind) {
        let (front, body) = Self.front(text)
        let lines = body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let prose = Self.prose(lines)
        let heading = prose.first { $0.hasPrefix("# ") }.map { Self.words(String($0.dropFirst(2))) } ?? ""
        let name = front["name"] ?? front["title"] ?? ""
        // `feedback_no-slop` is an id; a heading says it better, and spaces will do.
        if name.contains(" ") { title = name }
        else if !heading.isEmpty { title = heading }
        else if kind == .index { title = "Memory index" }
        else { title = Self.spoken(name.isEmpty ? file : name) }
        summary = front["description"] ?? Self.sentence(prose)
        title = PhoneSnapshot.cut(PhoneSnapshot.plain(title), 80)
        summary = PhoneSnapshot.cut(PhoneSnapshot.plain(summary), 200)
        names = Self.all(#"\[\[([^\]\n|#]{1,120})(?:[|#][^\]\n]*)?\]\]"#, body)
        paths = Self.all(#"\]\(<?([^)>\s#]+?\.(?:mdc|md))(?:#[^)]*)?>?\)"#, body)
            + Self.all(#"(?:^|\s)@([\w./~-]+\.md)\b"#, body)
    }

    /// The simple `key: value` lines between the `---` marks.
    static func front(_ text: String) -> ([String: String], String) {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "")
        guard t.hasPrefix("---\n"), let end = t.range(of: "\n---", range: t.index(t.startIndex, offsetBy: 3)..<t.endIndex) else { return ([:], t) }
        var out: [String: String] = [:]
        let inside = t.index(t.startIndex, offsetBy: 4) <= end.lowerBound ? String(t[t.index(t.startIndex, offsetBy: 4)..<end.lowerBound]) : ""
        for line in inside.components(separatedBy: "\n") {
            guard let c = line.firstIndex(of: ":"), line.first?.isLetter == true else { continue }
            var v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            if v.count > 1, let q = v.first, q == v.last, "\"'".contains(q) { v = String(v.dropFirst().dropLast()) }
            if !v.isEmpty, !["|", ">", "|-", ">-"].contains(v) { out[String(line[..<c]).lowercased()] = v }
        }
        let rest = t[end.upperBound...]
        return (out, String(rest.firstIndex(of: "\n").map { rest[rest.index(after: $0)...] } ?? ""))
    }

    /// The lines outside code and comments.
    private static func prose(_ lines: [String]) -> [String] {
        var code = false, comment = false
        return lines.filter { l in
            if l.hasPrefix("```") || l.hasPrefix("~~~") { code.toggle(); return false }
            if code { return false }
            if l.hasPrefix("<!--") { comment = !l.contains("-->"); return false }
            if comment { comment = !l.contains("-->"); return false }
            return true
        }
    }

    /// The first line that says something, with the lines it was wrapped over.
    private static func sentence(_ lines: [String]) -> String {
        var out = ""
        for l in lines {
            let skip = l.isEmpty || l.hasPrefix("#") || l.hasPrefix("|") || l.hasPrefix("@") || l.allSatisfy { "-=*_ ".contains($0) }
            if skip { if out.isEmpty { continue } else { break } }
            let item = l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("> ")
            if item, !out.isEmpty { break }
            let w = words(item ? String(l.dropFirst(2)) : l)
            out += out.isEmpty ? w : " " + w
            if let r = out.range(of: #"[.!?](\s|$)"#, options: .regularExpression), out.distance(from: out.startIndex, to: r.lowerBound) > 20 {
                return String(out[...r.lowerBound])
            }
            if out.count > 200 { break }
        }
        return out
    }

    /// Without the marks: links by their words, no stars, no backticks.
    static func words(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\[\[([^\]|]*)(?:\|[^\]]*)?\]\]"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\*\*|__|`"#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func spoken(_ name: String) -> String {
        // CLAUDE.md is called that; reply-in-czech.md is "Reply in czech".
        let base = (name as NSString).deletingPathExtension
        if base == base.uppercased() || base.contains(".") { return name }
        let t = base.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private static func all(_ pattern: String, _ s: String) -> [String] {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
        let t = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: t.length)).prefix(300).map {
            t.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
    }
}
