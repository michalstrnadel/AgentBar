import Foundation

/// What a model's tokens would cost at the provider's list API prices, per million.
/// An estimate on purpose: a subscription does not bill per token, so the number
/// answers "what would this have cost on the API", which is the only figure that
/// can be compared across plans, days and providers.
///
/// Bundled, never fetched: AgentBar makes no call it was not asked to make, and a
/// price table that changes a few times a year does not earn one. A model this
/// table does not know is counted in tokens and left out of the dollars, and the
/// report says so, rather than guessing a rate.
struct ModelPrice: Equatable {
    var input: Double
    var output: Double
    /// Writing the prompt cache for five minutes.
    var cacheWrite: Double
    /// For an hour: twice the input, on every row Anthropic publishes.
    var cacheWriteHour: Double { input * 2 }
    var cacheRead: Double

    func cost(_ w: Weight) -> Double {
        (Double(w.input) * input + Double(w.output) * output
            + Double(w.cacheWrite - w.cacheWriteHour) * cacheWrite + Double(w.cacheWriteHour) * cacheWriteHour
            + Double(w.cacheRead) * cacheRead) / 1_000_000
    }
}

enum ModelPrices {
    /// Anthropic list prices. Cache writes are 1.25× input; cache reads are the
    /// published figure where it differs from the usual tenth of input. Checked
    /// 2026-12-25 against platform.claude.com/docs/en/about-claude/pricing.md.
    /// Haiku 5.5 costs five times as much for prompts over 100,000 tokens; the ledger
    /// keeps sums, not prompts, so it is counted at the lower rate.
    private static let claude: [(prefix: String, price: ModelPrice)] = [
        ("claude-fable-5-2", .init(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.20)),
        ("claude-mythos-5-2", .init(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.20)),
        ("claude-fable-5-1", .init(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 0.25)),
        ("claude-mythos-5-1", .init(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 0.25)),
        ("claude-fable-5", .init(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 1)),
        ("claude-mythos-5", .init(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 1)),
        ("claude-opus-5-6", .init(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.20)),
        ("claude-opus-5-5", .init(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.20)),
        ("claude-opus-5", .init(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        ("claude-opus-4-8", .init(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        ("claude-opus-4-7", .init(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        ("claude-opus-4-6", .init(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        ("claude-opus-4-5", .init(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.5)),
        ("claude-opus-4-1", .init(input: 15, output: 75, cacheWrite: 18.75, cacheRead: 1.5)),
        ("claude-opus-4", .init(input: 15, output: 75, cacheWrite: 18.75, cacheRead: 1.5)),
        ("claude-sonnet-5-6", .init(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.10)),
        ("claude-sonnet-5-5", .init(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.10)),
        ("claude-sonnet-5", .init(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.2)),
        ("claude-sonnet-4-6", .init(input: 3, output: 15, cacheWrite: 3.75, cacheRead: 0.3)),
        ("claude-sonnet-4-5", .init(input: 3, output: 15, cacheWrite: 3.75, cacheRead: 0.3)),
        ("claude-sonnet-4", .init(input: 3, output: 15, cacheWrite: 3.75, cacheRead: 0.3)),
        ("claude-3-7-sonnet", .init(input: 3, output: 15, cacheWrite: 3.75, cacheRead: 0.3)),
        ("claude-haiku-5-5", .init(input: 0.10, output: 0.50, cacheWrite: 0.125, cacheRead: 0.01)),
        ("claude-haiku-4-5", .init(input: 1, output: 5, cacheWrite: 1.25, cacheRead: 0.1)),
        ("claude-3-5-haiku", .init(input: 0.8, output: 4, cacheWrite: 1, cacheRead: 0.08)),
    ]

    /// OpenAI's standard list prices for the models Codex runs. Checked 2026-12-26 against
    /// developers.openai.com/api/docs/pricing. By the exact name the logs write and no
    /// other: a model that is not on that page stays in tokens. Left out as well: the -pro
    /// models, for which it names no price for cached input. A request of more than 272,000
    /// tokens costs more, and Fast mode does; the ledger keeps sums, not requests, so both are
    /// counted at the lower rate. Where the page names no price for a cache write there is no
    /// charge for one, and what was written is input like any other.
    private static let openAI: [String: ModelPrice] = [
        "gpt-6.3-astra": .init(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.40),
        "gpt-6.2-astra": .init(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.40),
        "gpt-6-astra": .init(input: 10, output: 50, cacheWrite: 12.5, cacheRead: 1),
        "gpt-6.2-sol": .init(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.10),
        "gpt-6.1-sol": .init(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.10),
        "gpt-6-sol": .init(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.20),
        "gpt-6.1-terra": .init(input: 1, output: 5, cacheWrite: 1.25, cacheRead: 0.05),
        "gpt-6-luna": .init(input: 0.10, output: 0.50, cacheWrite: 0.125, cacheRead: 0.01),
        "gpt-5.6-sol": .init(input: 5, output: 30, cacheWrite: 6.25, cacheRead: 0.50),
        "gpt-5.6-terra": .init(input: 2, output: 12, cacheWrite: 2.5, cacheRead: 0.20),
        "gpt-5.6-luna": .init(input: 0.20, output: 1.20, cacheWrite: 0.25, cacheRead: 0.02),
        "gpt-5.5": .init(input: 5, output: 30, cacheWrite: 5, cacheRead: 0.50),
        "gpt-5.4": .init(input: 2.5, output: 15, cacheWrite: 2.5, cacheRead: 0.25),
        "gpt-5.4-mini": .init(input: 0.75, output: 4.5, cacheWrite: 0.75, cacheRead: 0.075),
        "gpt-5.4-nano": .init(input: 0.20, output: 1.25, cacheWrite: 0.20, cacheRead: 0.02),
        "gpt-5.3-codex": .init(input: 1.75, output: 14, cacheWrite: 1.75, cacheRead: 0.175),
        "gpt-5.2": .init(input: 1.75, output: 14, cacheWrite: 1.75, cacheRead: 0.175),
        "gpt-5.1": .init(input: 1.25, output: 10, cacheWrite: 1.25, cacheRead: 0.125),
    ]

    /// The longest matching prefix wins, so `claude-opus-4-8` never falls through
    /// to `claude-opus-4`; a dated suffix (`-20250514`) matches its family.
    static func price(for model: String) -> ModelPrice? {
        if let p = openAI[model] { return p }
        let m = model.lowercased()
        return claude
            .filter { m.hasPrefix($0.prefix) && boundary(m, after: $0.prefix) }
            .max { $0.prefix.count < $1.prefix.count }?.price
    }

    /// `claude-opus-5` must not claim `claude-opus-5-5`: a prefix only counts when the
    /// next character starts a date or a tag, never another version digit.
    private static func boundary(_ model: String, after prefix: String) -> Bool {
        guard model.count > prefix.count else { return true }
        let next = model[model.index(model.startIndex, offsetBy: prefix.count)...]
        if next.hasPrefix("-") {
            let rest = next.dropFirst()
            // "-20250514" (a date) or "-latest"/"[1m]" style tags are the same model;
            // "-5" is a different one.
            return !(rest.first?.isNumber ?? false) || rest.prefix(while: \.isNumber).count >= 6
        }
        return !(next.first?.isNumber ?? false) && next.first != "."
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5";
    /// anything else (gpt-6-luna) as it came.
    static func displayName(_ model: String) -> String {
        guard model.hasPrefix("claude-") else { return model }
        let parts = model.dropFirst("claude-".count).split(separator: "-").map(String.init)
            .filter { !($0.count >= 6 && $0.allSatisfy(\.isNumber)) }
        guard let family = parts.first, !family.allSatisfy(\.isNumber) else { return model }
        let version = parts.dropFirst().filter { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? name : "\(name) \(version)"
    }

    static func cost(model: String, _ w: Weight) -> Double? {
        price(for: model)?.cost(w)
    }
}
