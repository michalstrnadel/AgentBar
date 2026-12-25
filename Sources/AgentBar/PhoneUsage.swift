import Foundation

/// The usage page's answer (`LinkUsageDetail`), put together from what is already kept: the
/// limits' history, the token counts in the logs, and who was working when. Nothing is
/// worked out until a phone has the page open, never on the main thread, and one answer
/// serves everybody who asks within half a minute.
final class PhoneUsage {
    static let shared = PhoneUsage()
    static let keep: TimeInterval = 30

    private let queue = DispatchQueue(label: "agentbar.phone.usage", qos: .userInitiated)
    private var last: (made: LinkUsageDetail, of: [String])?
    private var waiting: [(LinkUsageDetail) -> Void] = []

    /// Main queue only, and answers there.
    func want(sessions: [Session], now: Date = Date(), done: @escaping (LinkUsageDetail) -> Void) {
        let readings = UsageCenter.shared.readings, sign = readings.map(UsageCenter.signature)
        if let l = last, l.of == sign, now.timeIntervalSince1970 - l.made.ts < Self.keep { done(l.made); return }
        waiting.append(done)
        guard waiting.count == 1 else { return }
        let ledger = CostLedger.shared, buckets = ledger.snapshot, recent = ledger.recent, since = ledger.recentSince
        queue.async { [weak self] in
            let detail = UsageDetailMaker(readings: readings, samples: UsageHistory.shared.all(now: now), slices: CostLedger.slices(recent),
                                          slicesSince: since, buckets: buckets,
                                          stretches: Self.stretches(HistoryStore.cached(), live: sessions, now: now.timeIntervalSince1970), now: now,
                                          runsOut: { UsagePace.shared.forecast(provider: $0, window: $1, now: now.timeIntervalSince1970)?.runsOutAt.timeIntervalSince1970 }).make()
            DispatchQueue.main.async {
                guard let self else { return }
                self.last = (detail, sign)
                let all = self.waiting
                self.waiting = []
                all.forEach { $0(detail) }
            }
        }
    }

    /// When each session worked. The turn under way is in no record yet, and a row does not
    /// say when it began: it counts from the end of the last one, and for half an hour at most.
    static func stretches(_ records: [HistoryStore.Record], live: [Session], now: Double) -> [UsageDetailMaker.Stretch] {
        var out: [UsageDetailMaker.Stretch] = [], ended: [String: Double] = [:]
        for r in records {
            guard let provider = UsageCenter.provider(forAgent: r.agent), let spans = r.spans else { continue }
            let project = r.cwd.isEmpty ? r.project : CostLedger.projectName(r.cwd)
            for s in spans where now - s.end < 40 * 86_400 {
                out.append(.init(provider: provider, project: project, session: r.sessionId, agent: r.agent, start: s.start, end: s.end))
            }
            ended[r.sessionId] = spans.last?.end
        }
        for s in live where s.state.isWorking {
            guard let provider = UsageCenter.provider(forAgent: s.agentID) else { continue }
            out.append(.init(provider: provider, project: s.cwd.isEmpty ? s.project : CostLedger.projectName(s.cwd), session: s.id, agent: s.agentID,
                             start: max(ended[s.id] ?? 0, s.startedAt, now - 1800), end: now))
        }
        return out
    }
}

/// The arithmetic, pure. A provider says "you are at 62 %" and nothing about whose work that
/// was. So each rise between two readings is shared out by the tokens the logs hold for that
/// moment, weighed at API prices because a limit counts an expensive model for more; where
/// there are no logs, by who was working; and where nobody was, it is `unseen`.
struct UsageDetailMaker {
    struct Stretch { var provider, project, session, agent: String; var start, end: Double }

    var readings: [UsageCenter.Reading]
    var samples: [UsageHistory.Sample]
    var slices: [CostLedger.Slice]
    /// From when `slices` are whole.
    var slicesSince: Double
    var buckets: [CostLedger.Key: CostLedger.Bucket]
    var stretches: [Stretch]
    var now: Date
    var runsOut: (String, UsageWindow) -> Double? = { _, _ in nil }

    /// What bounds the answer, however many projects a week has seen.
    static let points = 48, takers = 6, sittings = 5, models = 4, spans = 4, providers = 8
    /// A provider's figure trails the work by a few minutes.
    static let lag: Double = 300
    static let unseen = "\u{0}unseen", others = "\u{0}others"

    private var t: Double { now.timeIntervalSince1970 }
    /// The slices go back only so far, however long they have been kept.
    private var whole: Double { max(slicesSince, t - CostLedger.recentDays * 86_400) }

    func make() -> LinkUsageDetail {
        var list = readings.prefix(Self.providers).map { r in
            let windows = r.windows.filter { !$0.expired(now: now) }.prefix(Self.spans)
            return LinkUsageDetail.Provider(name: r.provider, asOf: r.asOf?.timeIntervalSince1970.rounded(),
                                            spans: windows.isEmpty ? logged(r.provider) : windows.map { limit(r, $0) })
        }
        // One whose logs say it worked, and that says nothing about a limit.
        for p in ["Claude", "Codex"] where !list.contains(where: { $0.name == p }) {
            let s = logged(p)
            if !s.isEmpty { list.append(.init(name: p, asOf: nil, spans: s)) }
        }
        return LinkUsageDetail(ts: t.rounded(), providers: list, days: days())
    }

    // MARK: - A limit

    private func limit(_ r: UsageCenter.Reading, _ w: UsageWindow) -> LinkUsageDetail.Span {
        let reset = w.resetsAt?.timeIntervalSince1970, stale = r.isStale(now: now)
        let at = min(t, stale ? r.asOf?.timeIntervalSince1970 ?? t : t)
        let (start, seen) = course(r.provider, w, until: at)
        // A window called by a model's name counts that model only.
        let family = ["opus", "sonnet", "haiku", "fable"].first { w.name.lowercased().contains($0) }
        let mine = slices.filter { $0.provider == r.provider && $0.start + CostLedger.sliceLength > start && (family == nil || $0.model.lowercased().contains(family!)) }
        let shared = share(seen, mine, stretches.filter { $0.provider == r.provider && $0.end > start })
        let kept = Self.thinned(seen)
        let level = seen.last { $0.t <= at - LinkOutlook.lately }?.used
        let outlook = stale ? nil : LinkOutlook.make(used: w.usedPercent, resetsAt: reset, length: w.duration, recentOut: runsOut(r.provider, w),
                                                     recentRise: level.map { w.usedPercent - $0 }, now: t)
        var span = LinkUsageDetail.Span(name: w.name, start: start.rounded(), end: reset?.rounded(), used: Self.tenth(min(100, max(0, w.usedPercent))),
                                        course: kept.map { .init(t: seen[$0].t.rounded(), used: Self.tenth(seen[$0].used)) }, outlook: outlook,
                                        takers: [], models: [], byTime: shared.byTime ? true : nil)
        let logs = tally(r.provider, from: start, mine: mine, family: family)
        span.takers = takers(shared, logs, kept)
        fill(&span, logs)
        return span
    }

    /// From the window's start to the last reading: only this window's own, no sample of the
    /// one before. Without a known length it starts where its readings do.
    private func course(_ provider: String, _ w: UsageWindow, until at: Double) -> (start: Double, points: [LinkUsageDetail.Point]) {
        let reset = w.resetsAt?.timeIntervalSince1970
        let known = reset.flatMap { r in w.duration.map { r - $0 } }
        var own: [LinkUsageDetail.Point] = []
        for s in samples where s.p == provider && s.w == w.name && s.t <= at && s.t >= (known ?? t - 35 * 86_400) {
            // A reset moves by seconds from reading to reading; by more, it is another window.
            if let reset, let r = s.r, abs(r - reset) > 600 { continue }
            own.append(.init(t: s.t, used: s.u))
        }
        own.sort { $0.t < $1.t }
        if known == nil, let i = own.indices.dropFirst().last(where: { own[$0].used < own[$0 - 1].used - 5 }) { own.removeFirst(i) }
        let start = known ?? own.first?.t ?? at
        if known != nil, own.first.map({ $0.t > start }) ?? true { own.insert(.init(t: start, used: 0), at: 0) }
        if let l = own.last, l.t >= at { own.removeLast() }
        own.append(.init(t: at, used: w.usedPercent))
        return (start, own)
    }

    /// Which points go over: evenly through the time, the first and the last always.
    static func thinned(_ p: [LinkUsageDetail.Point]) -> [Int] {
        guard p.count > points, let a = p.first?.t, let b = p.last?.t, b > a else { return Array(p.indices) }
        var out = [0], slot = 0
        for i in p.indices.dropFirst() {
            let s = Int((p[i].t - a) / (b - a) * Double(points - 2))
            if s > slot || i == p.count - 1 { out.append(i); slot = s }
        }
        return out
    }

    // MARK: - Whose it was

    struct Who: Hashable { var project, session: String }
    struct Shared {
        /// Points so far, at each point of the course.
        var projects: [String: [Double]] = [:]
        var sessions: [Who: Double] = [:]
        var byTime = false
    }

    private func share(_ course: [LinkUsageDetail.Point], _ slices: [CostLedger.Slice], _ stretches: [Stretch]) -> Shared {
        var sum: [Who: Double] = [:], out = Shared(), tokens = 0.0, time = 0.0
        let slots = Dictionary(grouping: slices) { Int($0.start / CostLedger.sliceLength) }
        for i in course.indices {
            if i > 0 {
                let a = course[i - 1], b = course[i], rise = b.used - a.used
                if rise > 0 {
                    var by = Self.weights(slots, from: a.t - Self.lag, to: b.t)
                    if !by.isEmpty { tokens += rise } else {
                        for s in stretches {
                            let both = min(s.end, b.t) - max(s.start, a.t - UsageAttribution.grace)
                            if both > 0 { by[Who(project: s.project, session: s.session), default: 0] += both }
                        }
                        if !by.isEmpty { time += rise }
                    }
                    if by.isEmpty { by = [Who(project: Self.unseen, session: ""): 1] }
                    let all = by.values.reduce(0, +)
                    for (w, x) in by { sum[w, default: 0] += rise * x / all }
                } else if rise < 0, a.used > 0 {
                    // Given some back by the provider: everybody's part shrinks alike.
                    sum = sum.mapValues { $0 * b.used / a.used }
                }
            }
            for (w, x) in sum { out.projects[w.project, default: Array(repeating: 0, count: course.count)][i] += x }
        }
        out.sessions = sum
        out.byTime = time > tokens
        return out
    }

    /// By price where every model has one, by tokens otherwise: never the two together.
    private static func weights(_ slots: [Int: [CostLedger.Slice]], from a: Double, to b: Double) -> [Who: Double] {
        let length = CostLedger.sliceLength
        var found: [(CostLedger.Slice, Double)] = []
        for i in Int(a / length) ... max(Int(a / length), Int(b / length)) {
            for s in slots[i] ?? [] {
                let part = (min(b, s.start + length) - max(a, s.start)) / length
                if part > 0 { found.append((s, part)) }
            }
        }
        let priced = found.allSatisfy { ModelPrices.price(for: $0.0.model) != nil }
        var out: [Who: Double] = [:]
        for (s, part) in found {
            let w = s.bucket.weight, x = priced ? ModelPrices.cost(model: s.model, w) ?? 0 : Double(w.total)
            if x > 0 { out[Who(project: s.project, session: s.session), default: 0] += x * part }
        }
        return out
    }

    // MARK: - Tokens and dollars

    struct Sum {
        var tokens = 0, cost: Double?, unpriced = 0
        /// Tokens without a known price, said only when there are any.
        var left: Int? { unpriced > 0 ? unpriced : nil }
        mutating func add(_ model: String, _ w: Weight) {
            tokens += w.total
            if let c = ModelPrices.cost(model: model, w) { cost = (cost ?? 0) + c } else { unpriced += w.total }
        }
        mutating func add(_ s: Sum) {
            tokens += s.tokens; unpriced += s.unpriced
            if let c = s.cost { cost = (cost ?? 0) + c }
        }
        static func of(_ all: some Sequence<Sum>) -> Sum { all.reduce(into: Sum()) { $0.add($1) } }
    }
    struct Tally {
        var projects: [String: Sum] = [:], sessions: [Who: Sum] = [:], models: [String: Sum] = [:]
        var reach: [Who: (from: Double, to: Double)] = [:]
        var all = Sum()
    }

    /// Counted by the quarter hour where those are whole. A long window from before then
    /// has whole days to go by; a short one has nothing to say yet, and says nothing.
    private func tally(_ provider: String, from start: Double, mine: [CostLedger.Slice], family: String?) -> Tally? {
        var out = Tally()
        func add(_ project: String, _ model: String, _ w: Weight) {
            out.projects[project, default: Sum()].add(model, w); out.models[model, default: Sum()].add(model, w); out.all.add(model, w)
        }
        for s in mine {
            let who = Who(project: s.project, session: s.session), r = out.reach[who]
            out.reach[who] = (min(r?.from ?? .infinity, max(s.start, start)), max(r?.to ?? 0, min(t, s.start + CostLedger.sliceLength)))
        }
        if whole <= start {
            for s in mine where s.start >= start - CostLedger.sliceLength / 2 {
                add(s.project, s.model, s.bucket.weight)
                out.sessions[Who(project: s.project, session: s.session), default: Sum()].add(s.model, s.bucket.weight)
            }
        } else {
            guard t - start > LinkOutlook.day else { return nil }
            let from = CostLedger.dayString(Date(timeIntervalSince1970: start))
            for (k, b) in buckets where k.provider == provider && k.day >= from && (family == nil || k.model.lowercased().contains(family!)) { add(k.project, k.model, b.weight) }
        }
        return out.all.tokens > 0 ? out : nil
    }

    /// The most first: by dollars only where every token has a price.
    private static func ranked(_ d: [String: Sum]) -> [(key: String, value: Sum)] {
        let priced = d.values.allSatisfy { $0.unpriced == 0 }
        func size(_ s: Sum) -> Double { priced ? s.cost ?? 0 : Double(s.tokens) }
        return d.sorted { (size($0.value), $0.value.tokens, $1.key) > (size($1.value), $1.value.tokens, $0.key) }
    }

    private func fill(_ span: inout LinkUsageDetail.Span, _ logs: Tally?) {
        guard let logs else { return }
        span.tokens = logs.all.tokens; span.cost = logs.all.cost.map(Self.cents); span.unpriced = logs.all.left
        let ranked = Self.ranked(logs.models)
        span.models = ranked.prefix(Self.models).map { .init(name: ModelPrices.displayName($0.key), tokens: $0.value.tokens, cost: $0.value.cost.map(Self.cents), unpriced: $0.value.left) }
        if ranked.count > Self.models {
            let rest = Sum.of(ranked.dropFirst(Self.models).map(\.value))
            span.models.append(.init(name: "Others", tokens: rest.tokens, cost: rest.cost.map(Self.cents), unpriced: rest.left))
        }
    }

    /// Ranked, the small ones folded into one, the unseen last.
    private func takers(_ shared: Shared, _ logs: Tally?, _ kept: [Int]) -> [LinkUsageDetail.Taker] {
        let named = shared.projects.filter { $0.key != Self.unseen }.sorted { ($0.value.last ?? 0, $1.key) > ($1.value.last ?? 0, $0.key) }
        func course(_ c: [Double]) -> [Double] { kept.map { Self.tenth(c[$0]) } }
        func taker(_ id: String, _ name: String, _ c: [Double], _ s: Sum?) -> LinkUsageDetail.Taker {
            .init(id: id, name: name, used: Self.tenth(c.last ?? 0), tokens: s?.tokens, cost: s?.cost.map(Self.cents), unpriced: s?.left, course: course(c), sittings: [])
        }
        // Less than half a point is nobody's news alone.
        let own = named.prefix(Self.takers).filter { ($0.value.last ?? 0) >= 0.5 }
        var out = own.map { p -> LinkUsageDetail.Taker in
            var x = taker(p.key, Self.title(p.key), p.value, logs?.projects[p.key])
            x.sittings = sittings(p.key, points: shared.sessions, logs)
            return x
        }
        let rest = named.dropFirst(own.count)
        if rest.reduce(0, { $0 + ($1.value.last ?? 0) }) >= 0.5 {
            var c = Array(repeating: 0.0, count: rest.first!.value.count), s = Sum()
            for (k, v) in rest {
                for i in c.indices { c[i] += v[i] }
                if let l = logs?.projects[k] { s.add(l) }
            }
            out.append(taker(Self.others, Self.folded(rest.count), c, s.tokens > 0 ? s : nil))
        }
        if let u = shared.projects[Self.unseen], (u.last ?? 0) >= 0.5 {
            var x = taker(Self.unseen, "Not seen on this Mac", u, nil)
            x.unseen = true
            out.append(x)
        }
        return out
    }

    private func sittings(_ project: String, points: [Who: Double]?, _ logs: Tally?) -> [LinkUsageDetail.Sitting] {
        var reach = logs?.reach.filter { $0.key.project == project } ?? [:]
        let from = points == nil ? 0 : reach.values.map(\.from).min() ?? 0
        for s in stretches where s.project == project && points?[Who(project: project, session: s.session)] != nil && s.end > from && reach[Who(project: project, session: s.session)] == nil {
            reach[Who(project: project, session: s.session)] = (s.start, s.end)
        }
        let agents = Dictionary(stretches.map { ($0.session, $0.agent) }, uniquingKeysWith: { a, _ in a })
        typealias Sitting = LinkUsageDetail.Sitting
        // In steps with their types said: older compilers give up on it as one chain.
        let all: [Sitting] = reach.map { (who: Who, r: (from: Double, to: Double)) -> Sitting in
            let l = logs?.sessions[who]
            let used: Double? = points.map { Self.tenth($0[who] ?? 0) }
            return Sitting(id: who.session, agent: agents[who.session] ?? "", from: r.from.rounded(), to: r.to.rounded(),
                           used: used, tokens: l?.tokens, cost: l?.cost.map(Self.cents), unpriced: l?.left)
        }
        let seen = all.filter { (x: Sitting) -> Bool in
            if let used = x.used, used < 0.5 { return (x.tokens ?? 0) > 0 }
            return true
        }
        let priced = all.allSatisfy { $0.unpriced == nil }
        let sorted = seen.sorted { (a: Sitting, b: Sitting) -> Bool in
            let ua: Double = a.used ?? 0, ub: Double = b.used ?? 0
            if ua != ub { return ua > ub }
            let ca: Double = a.cost ?? 0, cb: Double = b.cost ?? 0
            if priced, ca != cb { return ca > cb }
            let ta = a.tokens ?? 0, tb = b.tokens ?? 0
            return ta != tb ? ta > tb : a.id < b.id
        }
        return Array(sorted.prefix(Self.sittings))
    }

    // MARK: - No limit stated

    /// Today and the last seven days, by tokens alone.
    private func logged(_ provider: String) -> [LinkUsageDetail.Span] {
        let today = Calendar.current.startOfDay(for: now)
        return [("today", 0), ("week", -6)].compactMap { name, back in
            guard let start = Calendar.current.date(byAdding: .day, value: back, to: today) else { return nil }
            let from = start.timeIntervalSince1970, key = CostLedger.dayString(start)
            var logs = Tally()
            for (k, b) in buckets where k.provider == provider && k.day >= key {
                logs.projects[k.project, default: Sum()].add(k.model, b.weight); logs.models[k.model, default: Sum()].add(k.model, b.weight); logs.all.add(k.model, b.weight)
            }
            guard logs.all.tokens > 0 else { return nil }
            let mine = slices.filter { $0.provider == provider && $0.start >= from }
            if whole <= from, let t = tally(provider, from: from, mine: mine, family: nil) { logs.sessions = t.sessions; logs.reach = t.reach }
            let ranked = Self.ranked(logs.projects)
            var span = LinkUsageDetail.Span(name: name, start: from, end: nil, used: nil, course: [], outlook: nil, takers: [], models: [])
            span.takers = ranked.prefix(Self.takers).map { k, s in
                .init(id: k, name: Self.title(k), used: nil, tokens: s.tokens, cost: s.cost.map(Self.cents), unpriced: s.left, course: [], sittings: sittings(k, points: nil, logs))
            }
            if ranked.count > Self.takers {
                let rest = Sum.of(ranked.dropFirst(Self.takers).map(\.value))
                span.takers.append(.init(id: Self.others, name: Self.folded(ranked.count - Self.takers), used: nil, tokens: rest.tokens,
                                         cost: rest.cost.map(Self.cents), unpriced: rest.left, course: [], sittings: []))
            }
            fill(&span, logs)
            return span
        }
    }

    private func days() -> [LinkUsageDetail.Day] {
        let s = CostSummary.make(buckets, days: 7, now: now)
        guard s.hasData else { return [] }
        return s.days.compactMap { d in
            CostLedger.day(d.day).map { .init(start: $0.timeIntervalSince1970, tokens: d.tokens, cost: d.cost > 0 ? Self.cents(d.cost) : nil, unpriced: d.unpriced > 0 ? d.unpriced : nil) }
        }
    }

    private static func folded(_ n: Int) -> String { n == 1 ? "1 other" : "\(n) others" }
    private static func title(_ project: String) -> String { project.isEmpty ? "No project" : PhoneSnapshot.cut(project, 60) }
    private static func tenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private static func cents(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}
