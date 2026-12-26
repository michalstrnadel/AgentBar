import Foundation

/// Covers what looks like a key, a token or a password in text on its way to the paired
/// iPhone. The families are the ones the rewind tape hides (`Scripts/hooks/snapshot.js`),
/// tightened for prose: an instruction file that says "token: see the docs" holds no
/// token, and one marked by mistake cannot be edited from the phone.
enum SecretMask {
    static let cover = LinkWorks.cover

    static func holds(_ s: String) -> Bool { mask(s) != s }

    /// Only what is a key or a credential by its form. For a page: its code and the pictures
    /// inside it are full of long random words, and must stay whole.
    static func maskKnown(_ s: String) -> String {
        var out = s
        for r in known { out = replace(r, in: out) { _, _ in cover } }
        // The word before the credential stays, so the line still says what it was.
        for r in credentials { out = replace(r, in: out) { m, t in t.substring(with: m.range(at: 1)) + cover + t.substring(with: m.range(at: 3)) } }
        return out
    }

    static func mask(_ s: String) -> String {
        var out = maskKnown(s)
        out = replace(named, in: out) { m, t in
            let value = t.substring(with: m.range(at: 3))
            guard isValue(value, assigned: t.substring(with: m.range(at: 2)).contains("=")) else { return nil }
            return t.substring(with: m.range(at: 1)) + t.substring(with: m.range(at: 2)) + cover
        }
        return replace(opaque, in: out) { m, t in isOpaque(t.substring(with: m.range)) ? cover : nil }
    }

    /// `password = hunter2` is one; `token: the one from the docs`, `$TOKEN` and
    /// `op://vault/item` are not.
    static func isValue(_ raw: String, assigned: Bool) -> Bool {
        let v = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`,;.)"))
        guard v.count >= 6, !v.contains(cover), !v.hasPrefix("[hidden") else { return false }
        let low = v.lowercased()
        if "$<{%*[(".contains(v.first!) || low.hasPrefix("your") || low.hasPrefix("op://") || low.hasPrefix("http")
            || low.hasPrefix("process.env") || low.hasPrefix("os.environ") || v.hasPrefix("...")
            || low.hasPrefix("xxx") || low.hasPrefix("example") { return false }
        // A path or a call names where a secret lives, not the secret.
        if v.contains("/") && !v.contains(where: \.isNumber) || v.contains("(") { return false }
        let mixed = v.contains(where: \.isNumber) && v.contains(where: \.isLetter)
        return mixed || (assigned && v.count >= 8 && !v.allSatisfy { $0.isLetter || "_-.".contains($0) })
    }

    /// Long and random: a stretch of mixed case and digits no word or path has. A
    /// commit id is plain hex, and is not a secret.
    static func isOpaque(_ s: String) -> Bool {
        s.split(whereSeparator: { "-_/+=".contains($0) }).contains { run in
            run.count >= 24 && run.contains(where: \.isUppercase) && run.contains(where: \.isLowercase)
                && run.filter(\.isNumber).count >= 3
        }
    }

    private static func regex(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }

    private static let known = [
        regex(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)"#),
        regex(#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        regex(#"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#),
        regex(#"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#),
        regex(#"\bsk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{16,}\b"#),
        regex(#"\bxox[abprs]-[A-Za-z0-9-]{10,}\b"#),
        regex(#"\bAIza[0-9A-Za-z_-]{30,}"#),
        regex(#"\bnpm_[A-Za-z0-9]{30,}\b"#),
        regex(#"\b[rs]k_(?:live|test)_[A-Za-z0-9]{16,}\b"#),
        regex(#"\bglpat-[A-Za-z0-9_-]{20,}"#),
        regex(#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#),
    ]
    private static let credentials = [
        regex(#"(\b(?:Bearer|Basic)\s+)((?=[A-Za-z0-9._~+/=-]*[0-9])[A-Za-z0-9._~+/=-]{12,})()"#),
        regex(#"(://[^/\s:@]+:)([^@\s/$<{]+)(@)"#),
        regex(#"(https?://hooks\.slack\.com/services/[A-Za-z0-9]+/[A-Za-z0-9]+/)([A-Za-z0-9]+)()"#),
        regex(#"(https?://(?:[a-z]+\.)?discord(?:app)?\.com/api/webhooks/\d+/)([A-Za-z0-9_-]+)()"#),
    ]
    private static let named = regex(
        #"((?:password|passwd|passphrase|pwd|secret|token|api[_-]?key|access[_-]?key|heslo)[A-Za-z_]*["'`]?)(\s*[=:]\s*|\s+=\s+)("[^"\n]*"|'[^'\n]*'|`[^`\n]*`|[^\s"'`&|]+)"#,
        [.caseInsensitive])
    private static let opaque = regex(#"[A-Za-z0-9+/_=-]{32,}"#)

    private static func replace(_ r: NSRegularExpression, in s: String,
                                _ with: (NSTextCheckingResult, NSString) -> String?) -> String {
        let t = s as NSString
        let hits = r.matches(in: s, range: NSRange(location: 0, length: t.length))
        guard !hits.isEmpty else { return s }
        let out = NSMutableString(string: s)
        for m in hits.reversed() { if let new = with(m, t) { out.replaceCharacters(in: m.range, with: new) } }
        return out as String
    }
}
