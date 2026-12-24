import Foundation

/// Whether the name of a new link can be found yet. `cloudflared` says it is connected up to
/// some seconds before Cloudflare's name servers know the name, and whoever asks in between
/// is told that there is no such name and remembers it for a minute. So this asks those
/// servers themselves, past every memory on the way, and not before a moment has passed.
struct PageShareName {
    enum Said: Equatable { case there, notYet, silent }

    var first: TimeInterval = 2
    var again: TimeInterval = 2
    /// After so long without the name it will not come.
    var most: TimeInterval = 40
    /// A network that lets nobody ask: then the time that nearly always does.
    var blind: TimeInterval = 8
    /// Off the main queue.
    var ask: (_ host: String) -> Said = PageShareName.asked

    /// `done` on the main queue: true once it is there, or likely is and nobody can say.
    func comes(_ url: String, _ done: @escaping (Bool) -> Void) {
        guard let host = URL(string: url)?.host else { done(false); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let start = ProcessInfo.processInfo.systemUptime
            var ok = false
            Thread.sleep(forTimeInterval: first)
            while true {
                let said = ask(host), gone = ProcessInfo.processInfo.systemUptime - start
                if said == .there || (said == .silent && gone >= blind) { ok = true; break }
                if gone >= most { break }
                Thread.sleep(forTimeInterval: again)
            }
            DispatchQueue.main.async { done(ok) }
        }
    }

    private static func asked(_ host: String) -> Said {
        func dig(_ a: [String]) -> String { WorkDiff.run("/usr/bin/dig", ["+time=2", "+tries=1"] + a, in: "/", timeout: 6) ?? "" }
        let zone = host.split(separator: ".").suffix(2).joined(separator: ".")
        guard let server = dig(["+short", "NS", zone]).split(separator: "\n").map(String.init).first(where: { $0.hasSuffix(".") && !$0.hasPrefix(";") }) else { return .silent }
        return read(dig(["+noall", "+comments", "+answer", "@" + server, host, "A"]))
    }

    static func read(_ out: String) -> Said {
        if out.range(of: #"\sIN\s+A\s+\d"#, options: .regularExpression) != nil { return .there }
        return out.contains("status: NXDOMAIN") || out.contains("status: NOERROR") ? .notYet : .silent
    }
}
