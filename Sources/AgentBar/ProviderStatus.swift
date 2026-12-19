import Foundation

/// Whether the providers behind the agents are having a bad day, from their public
/// status pages: when an agent starts erroring, the first question is "is it me or
/// them", and this answers it without opening a browser.
///
/// A network call, so it is off until switched on in Settings ▸ Usage, and then it
/// asks four public status pages every five minutes and sends nothing but the GET.
/// Shown quietly — a line in the usage report and the menu, never anything that
/// unfolds — and only while something is wrong; "all operational" is not news.
final class ProviderStatus {
    static let shared = ProviderStatus()

    struct Page: Equatable {
        let provider: String
        let url: URL
    }

    static let pages: [Page] = [
        Page(provider: "Anthropic", url: URL(string: "https://status.anthropic.com/api/v2/status.json")!),
        Page(provider: "OpenAI", url: URL(string: "https://status.openai.com/api/v2/status.json")!),
        Page(provider: "GitHub", url: URL(string: "https://www.githubstatus.com/api/v2/status.json")!),
        Page(provider: "Cursor", url: URL(string: "https://status.cursor.com/api/v2/status.json")!),
    ]

    struct Status: Equatable {
        let provider: String
        /// Statuspage's indicator: none, minor, major, critical, maintenance.
        let indicator: String
        let description: String
        var isTrouble: Bool { indicator != "none" }
    }

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "providerStatusEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "providerStatusEnabled") }
    }

    private(set) var statuses: [Status] = []
    private var timer: Timer?
    var onChange: (() -> Void)?

    /// Only the providers with something wrong.
    var trouble: [Status] { statuses.filter(\.isTrouble) }

    func sync() {
        if Self.enabled {
            guard timer == nil else { return }
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refresh() }
        } else {
            timer?.invalidate()
            timer = nil
            if !statuses.isEmpty { statuses = []; onChange?() }
        }
    }

    private func refresh() {
        let group = DispatchGroup()
        var got: [Status] = []
        let lock = NSLock()
        for page in Self.pages {
            group.enter()
            var req = URLRequest(url: page.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            req.setValue("AgentBar", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: req) { data, _, _ in
                defer { group.leave() }
                guard let data, let s = Self.parse(data, provider: page.provider) else { return }
                lock.lock(); got.append(s); lock.unlock()
            }.resume()
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, Self.enabled else { return }
            let ordered = Self.pages.compactMap { p in got.first { $0.provider == p.provider } }
            if ordered != self.statuses { self.statuses = ordered; self.onChange?() }
        }
    }

    /// Statuspage's `status.json`: `{"status": {"indicator": "minor", "description": "…"}}`.
    static func parse(_ data: Data, provider: String) -> Status? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let s = o["status"] as? [String: Any],
              let indicator = s["indicator"] as? String
        else { return nil }
        return Status(provider: provider, indicator: indicator,
                      description: s["description"] as? String ?? indicator)
    }

    /// Which status page answers for an agent's provider, so a row can be dimmed by
    /// the right outage. Nil for agents whose provider has no page here.
    static func provider(forUsage usage: String) -> String? {
        switch usage {
        case "Claude": return "Anthropic"
        case "Codex": return "OpenAI"
        case "Copilot": return "GitHub"
        case "Cursor": return "Cursor"
        default: return nil
        }
    }
}
