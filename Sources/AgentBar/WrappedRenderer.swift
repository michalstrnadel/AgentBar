import AppKit

/// Draws AgentBar Wrapped: a year as a short run of slides, and the Agent Arena
/// card on its own.
///
/// Your Day is one card because it is read every evening; a year is looked at once
/// and passed around, so it is a sequence — a few facts a slide, each slide pushed
/// in from the right by the next. Same paper, same ink, same type as Your Day
/// (`WrapStyle`): no glows, no badges, no colour that is not an agent's own.
///
/// **One deterministic function of time** — `draw(at:wrap:size:in:)` — is the
/// window, the GIF and the MP4, like `WrapRenderer`: the frame at 7.3 s looks the
/// same every time it is drawn. Portrait only (9:16); the canvas is flipped and laid
/// out in units of `u`, its width over 1080.
enum WrappedRenderer {
    typealias S = WrapStyle

    enum Slide: Equatable {
        case intro, approvals, handsOff, agents, projects, persona, arena, summary, empty, pending
    }

    /// How long each slide is on screen, entering included.
    static let slideSeconds: Double = 4.2
    /// How long the next slide takes to push the last one out.
    static let transition: Double = 0.5
    /// The summary is held this much longer before a video ends or loops.
    static let finalHold: Double = 1.6

    /// The slides a year has something to say on, in order. A slide with nothing
    /// behind it is left out rather than shown with zeroes.
    static func slides(_ w: Wrapped) -> [Slide] {
        if w.pending { return [.pending] }
        if w.isEmpty { return [.empty] }
        var out: [Slide] = [.intro]
        if w.answered + w.byRules + w.autoRefused > 0 { out.append(.approvals) }
        if w.handsOff >= 60 || w.night >= 60 || w.longest >= 60 { out.append(.handsOff) }
        out.append(.agents)
        if !w.projects.isEmpty { out.append(.projects) }
        out += [.persona, .arena, .summary]
        return out
    }

    /// The whole sequence, end to end.
    static func duration(_ w: Wrapped) -> Double {
        Double(slides(w).count) * slideSeconds + finalHold
    }

    /// When slide `i` starts to enter.
    static func enters(_ i: Int) -> Double { i == 0 ? 0 : Double(i) * slideSeconds - transition }

    /// Which slide is current at `t`: the last one that has finished entering.
    static func index(at t: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return max(0, min(count - 1, Int((t + 1e-9) / slideSeconds)))
    }

    struct Frame {
        /// Seconds since this slide started to enter.
        let s: Double
        let size: CGSize
        let still: Bool
        var W: CGFloat { size.width }
        var H: CGFloat { size.height }
        var u: CGFloat { W / 1080 }
        var m: CGFloat { 96 * u }
        var inner: CGFloat { W - 2 * m }
        func a(_ delay: Double, _ dur: Double = 0.6) -> Double { still ? 1 : S.appear(s, delay, dur) }
        func p(_ delay: Double, _ dur: Double = 1.0) -> Double { S.easeOut(a(delay, dur)) }
        func rise(_ a: Double, _ by: CGFloat = 40) -> CGFloat { CGFloat(1 - S.easeOut(a)) * by * u }
        /// Where a slide's body starts and stops: under the header, over the footer.
        var top: CGFloat { 250 * u }
        var bottom: CGFloat { H - 170 * u }
    }

    // MARK: - The sequence

    /// The sequence `t` seconds in. Past the end, the summary, still.
    static func draw(at t: Double, wrap w: Wrapped, size: CGSize, in ctx: CGContext) {
        let list = slides(w)
        let i = index(at: t, count: list.count)
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: size))
        S.fill(CGRect(origin: .zero, size: size), S.paper)
        // Entering: the next slide pushes this one out to the left.
        var next: (Int, Double)?
        if i + 1 < list.count, t >= enters(i + 1) {
            next = (i + 1, S.easeOut((t - enters(i + 1)) / transition * 1.0))
        }
        let shift = CGFloat(next?.1 ?? 0) * size.width
        body(list[i], wrap: w, frame: Frame(s: t - enters(i), size: size, still: false), dx: -shift, ctx: ctx)
        if let (j, _) = next {
            body(list[j], wrap: w, frame: Frame(s: t - enters(j), size: size, still: false),
                 dx: size.width - shift, ctx: ctx)
        }
        let progress = Double(i) + (next?.1 ?? 0)
        chrome(w, frame: Frame(s: t, size: size, still: false), count: list.count, at: progress)
        ctx.restoreGState()
    }

    /// One slide, finished — the Save Card PNG is the summary drawn this way.
    static func drawStill(_ slide: Slide, wrap w: Wrapped, size: CGSize, in ctx: CGContext) {
        let list = slides(w)
        let f = Frame(s: 99, size: size, still: true)
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: size))
        S.fill(CGRect(origin: .zero, size: size), S.paper)
        body(slide, wrap: w, frame: f, dx: 0, ctx: ctx)
        chrome(w, frame: f, count: list.count, at: Double(list.firstIndex(of: slide) ?? list.count - 1))
        ctx.restoreGState()
    }

    /// The header — what this is and the span it covers — with a thin line per
    /// slide under it, and the signature at the foot. They stay put while the
    /// slides move under them.
    private static func chrome(_ w: Wrapped, frame f: Frame, count: Int, at progress: Double) {
        let top = 104 * f.u
        let font = S.font(30 * f.u, .semibold)
        S.text("AgentBar Wrapped", font, S.ink, x: f.m, y: top, width: f.inner)
        S.text(w.spanLine, font, S.secondary, x: f.m, y: top, width: f.inner, align: .right)
        let y = top + font.pointSize * 1.25 + 26 * f.u
        let gap = 10 * f.u
        let n = max(1, count)
        let segment = (f.inner - gap * CGFloat(n - 1)) / CGFloat(n)
        for k in 0..<n {
            let x = f.m + CGFloat(k) * (segment + gap)
            S.fill(CGRect(x: x, y: y, width: segment, height: max(1, 3 * f.u)), S.hairline)
            let fill = CGFloat(S.clamp(progress + 1 - Double(k)))
            if fill > 0 {
                S.fill(CGRect(x: x, y: y, width: segment * fill, height: max(1, 3 * f.u)), S.ink)
            }
        }
        S.signature(height: f.H, u: f.u, m: f.m, inner: f.inner, square: false, alpha: 1)
    }

    private static func body(_ slide: Slide, wrap w: Wrapped, frame f: Frame, dx: CGFloat, ctx: CGContext) {
        guard dx > -f.W, dx < f.W else { return }
        ctx.saveGState()
        ctx.translateBy(x: dx, y: 0)
        switch slide {
        case .intro: intro(w, f)
        case .approvals: approvals(w, f)
        case .handsOff: handsOff(w, f)
        case .agents: agents(w, f)
        case .projects: projects(w, f)
        case .persona: persona(w, f)
        case .arena: arena(w.arena, f, span: "On this Mac, \(w.partial ? "since \(Wrapped.shortDate(w.since ?? w.start, in: w.timeZone))" : "in \(w.year)").")
        case .summary: summary(w, f)
        case .empty: empty(w, f)
        case .pending:
            S.text("Adding up the year…", S.font(40 * f.u, .regular), S.secondary, x: f.m, y: f.top + 80 * f.u,
                   width: f.inner)
        }
        ctx.restoreGState()
    }

    // MARK: - Pieces

    /// A slide's opening: a small line saying what it is, the one big number, and a
    /// sentence under it. Returns where the rest may start.
    private static func opening(_ f: Frame, kicker: String, big: String, widest: String? = nil,
                                maxSize: CGFloat = 200, sub: String, top: CGFloat? = nil) -> CGFloat {
        var y = top ?? f.top + 40 * f.u
        let ka = f.a(0.05, 0.5)
        y += S.text(kicker, S.font(34 * f.u, .semibold), S.secondary, x: f.m, y: y + f.rise(ka, 20), width: f.inner,
                    alpha: CGFloat(ka))
        y += 34 * f.u
        let font = S.fitting(widest ?? big, max: maxSize * f.u, width: f.inner, weight: .semibold, tracking: -35)
        let ba = f.a(0.12, 0.35)
        y += S.text(big, font, S.ink, x: f.m - 4 * f.u, y: y + f.rise(ba, 30), width: f.W * 2, tracking: -35,
                    lineHeight: 0.95, alpha: CGFloat(ba))
        y += 22 * f.u
        let sa = f.a(0.35)
        y += S.text(sub, S.font(38 * f.u, .regular), S.secondary, x: f.m, y: y + f.rise(sa, 16), width: f.inner,
                    lineHeight: 1.25, alpha: CGFloat(sa))
        return y
    }

    struct Row {
        let label: String
        let value: String
        var detail: String = ""
        /// An agent whose colour marks the row.
        var agent: String? = nil
    }

    /// Label and detail on the left, the value on the right, hairlines between.
    @discardableResult
    private static func rows(_ f: Frame, _ items: [Row], y: CGFloat, delay: Double = 0.55) -> CGFloat {
        let rowH = 124 * f.u
        let fit = max(0, Int((f.bottom - y) / rowH))
        let label = S.font(34 * f.u, .regular)
        let value = S.font(40 * f.u, .semibold)
        let detail = S.font(26 * f.u, .regular)
        var end = y
        for (i, r) in items.prefix(fit).enumerated() {
            let a = f.a(delay + Double(i) * 0.08, 0.45)
            let ry = y + CGFloat(i) * rowH
            S.fill(CGRect(x: f.m, y: ry, width: f.inner, height: max(1, 2 * f.u)), S.hairline.withAlphaComponent(CGFloat(a)))
            let dy = f.rise(a, 12)
            var x = f.m
            if let id = r.agent {
                S.pill(CGRect(x: x, y: ry + 34 * f.u + dy, width: 20 * f.u, height: 20 * f.u),
                       S.onPaper(id).withAlphaComponent(CGFloat(a)), radius: 4 * f.u)
                x += 36 * f.u
            }
            let vw = S.measure(r.value, value).width
            S.text(r.value, value, S.ink, x: f.W - f.m - vw - 2 * f.u, y: ry + 24 * f.u + dy, width: vw + 4 * f.u,
                   alpha: CGFloat(a))
            let room = f.W - f.m - vw - 32 * f.u - x
            S.text(clip(r.label, label, room), label, S.ink, x: x, y: ry + 24 * f.u + dy, width: room, alpha: CGFloat(a))
            if !r.detail.isEmpty {
                S.text(clip(r.detail, detail, f.W - f.m - x), detail, S.tertiary, x: x, y: ry + 72 * f.u + dy,
                       width: f.W - f.m - x, alpha: CGFloat(a))
            }
            end = ry + rowH
        }
        return end
    }

    /// `s` cut with an ellipsis until it fits in `width` on one line.
    static func clip(_ s: String, _ font: NSFont, _ width: CGFloat) -> String {
        guard S.measure(s, font).width > width else { return s }
        var t = s
        while t.count > 2, S.measure(t + "…", font).width > width { t.removeLast() }
        return t.trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func plural(_ n: Int, _ word: String) -> String {
        "\(S.grouped(n)) \(word)\(n == 1 ? "" : "s")"
    }

    private static func when(_ t: TimeInterval) -> String {
        "\(DayWrap.clock(t)), \(WrapRenderer.dayName(t))"
    }

    // MARK: - Slides

    private static func intro(_ w: Wrapped, _ f: Frame) {
        let p = f.p(0.12, 1.1)
        let timed = w.agentSeconds > 0
        let big = timed ? Wrapped.hours(w.agentSeconds * p) : S.grouped(Int((Double(w.sessions) * p).rounded()))
        // Sized for the widest string the count passes through ("99h 59m" on its
        // way to "1,284h"), so it neither changes size nor runs off the edge.
        let widest: String? = {
            guard timed else { return nil }
            let h = Int(w.agentSeconds / 3_600)
            let passing = w.agentSeconds >= 100 * 3_600 ? "99h 59m" : h > 0 ? "\(h)h 59m" : "59m"
            let final = Wrapped.hours(w.agentSeconds)
            let f = S.font(100, .semibold)
            return S.measure(passing, f).width > S.measure(final, f).width ? passing : final
        }()
        var sub = timed ? "of agent time across \(plural(w.sessions, "session"))" : "sessions finished"
        sub += ", on \(plural(w.activeDays, "day"))."
        let y = opening(f, kicker: "\(w.year), with your agents", big: big, widest: widest, sub: sub)
        var items: [Row] = []
        if w.partial, let since = w.since {
            items.append(Row(label: "Measured since \(Wrapped.shortDate(since, in: w.timeZone))", value: "\(plural(w.activeDays, "day"))",
                             detail: "AgentBar keeps a month of history; the year starts with its record"))
        }
        if w.bestDaySeconds > 0 {
            items.append(Row(label: "Busiest day", value: HistoryDigest.duration(w.bestDaySeconds),
                             detail: WrapRenderer.dayName(w.bestDay + 43_200)))
        }
        if w.peak >= 2 {
            items.append(Row(label: "Most at once", value: "\(w.peak) agents", detail: when(w.peakAt)))
        }
        if w.prompts > 0 {
            items.append(Row(label: "Prompts you typed", value: S.grouped(w.prompts),
                             detail: "where the agent keeps them"))
        }
        if w.failed > 0 {
            items.append(Row(label: "Sessions that failed", value: S.grouped(w.failed),
                             detail: "of \(S.grouped(w.sessions))"))
        }
        let end = rows(f, items, y: y + 70 * f.u)
        months(w, f, y: end + 90 * f.u)
    }

    /// The year as twelve flat columns, one a month, in ink. A month before the
    /// record began is drawn as a dotted footprint and left unlabelled by any
    /// number: there is nothing to say about it.
    private static func months(_ w: Wrapped, _ f: Frame, y: CGFloat) {
        let chartH = min(300 * f.u, f.bottom - y - 70 * f.u)
        guard chartH > 120 * f.u, let peak = w.months.compactMap({ $0 }).max(), peak > 0 else { return }
        let la = f.a(0.9, 0.5)
        S.text("Through the year", S.font(28 * f.u, .semibold), S.secondary, x: f.m, y: y, width: f.inner,
               alpha: CGFloat(la))
        let top = y + 70 * f.u, bottom = top + chartH
        let gap = 14 * f.u
        let bw = (f.inner - gap * 11) / 12
        let best = w.months.indices.max { (w.months[$0] ?? 0) < (w.months[$1] ?? 0) }
        S.fill(CGRect(x: f.m, y: bottom, width: f.inner, height: max(1, 2 * f.u)), S.hairline.withAlphaComponent(CGFloat(la)))
        for (i, v) in w.months.enumerated() {
            let x = f.m + CGFloat(i) * (bw + gap)
            let letter = String("JFMAMJJASOND"[String.Index(utf16Offset: i, in: "JFMAMJJASOND")])
            S.text(letter, S.font(24 * f.u, i == best ? .semibold : .regular), i == best ? S.ink : S.tertiary,
                   x: x - 20 * f.u, y: bottom + 14 * f.u, width: bw + 40 * f.u, align: .center, alpha: CGFloat(la))
            guard let v else {
                // No record: three small dots where the column would stand.
                for k in 0..<3 {
                    S.circle(CGPoint(x: x + bw / 2, y: bottom - CGFloat(k + 1) * 16 * f.u), 2.5 * f.u,
                             S.tertiary.withAlphaComponent(0.6 * CGFloat(la)))
                }
                continue
            }
            let g = CGFloat(S.easeOut(f.a(0.95 + Double(i) * 0.04, 0.5)))
            let h = v > 0 ? max(4 * f.u, chartH * CGFloat(v / peak)) * g : 0
            S.fill(CGRect(x: x, y: bottom - h, width: bw, height: h), i == best ? S.ink : S.mix(S.paper, S.ink, 0.38))
        }
    }

    private static func approvals(_ w: Wrapped, _ f: Frame) {
        let p = f.p(0.12, 1.0)
        let yours = w.answered > 0
        let n = yours ? w.answered : w.byRules > 0 ? w.byRules : w.autoRefused
        let sub = yours ? "requests you answered yourself."
            : w.byRules > 0 ? "requests your rules answered for you." : "calls Claude Code's auto mode stopped."
        var y = opening(f, kicker: "Your approvals", big: S.grouped(Int((Double(n) * p).rounded())),
                        widest: S.grouped(n), sub: sub)
        // Yes and no, as one flat bar: green for allowed, red for denied.
        let verdicts = w.allowed + w.denied
        if verdicts > 0 {
            let ba = f.a(0.45, 0.5)
            let grow = CGFloat(S.easeOut(f.a(0.45, 0.9)))
            y += 64 * f.u
            let h = 22 * f.u
            let allowW = f.inner * CGFloat(Double(w.allowed) / Double(verdicts)) * grow
            let denyW = f.inner * CGFloat(Double(w.denied) / Double(verdicts)) * grow
            S.fill(CGRect(x: f.m, y: y, width: f.inner, height: h), S.hairline.withAlphaComponent(CGFloat(ba)))
            S.fill(CGRect(x: f.m, y: y, width: allowW, height: h), S.added.withAlphaComponent(CGFloat(ba)))
            S.fill(CGRect(x: f.W - f.m - denyW, y: y, width: denyW, height: h), S.removed.withAlphaComponent(CGFloat(ba)))
            y += h + 18 * f.u
            let lf = S.font(30 * f.u, .regular)
            S.text("Allowed \(S.grouped(w.allowed))", lf, S.added, x: f.m, y: y, width: f.inner, alpha: CGFloat(ba))
            S.text("Denied \(S.grouped(w.denied))", lf, S.removed, x: f.m, y: y, width: f.inner, align: .right,
                   alpha: CGFloat(ba))
            y += lf.pointSize * 1.3
        }
        var items: [Row] = []
        if w.waited >= 60 {
            items.append(Row(label: "Agents waited on you", value: HistoryDigest.duration(w.waited),
                             detail: "blocked until you answered, all told"))
        }
        if let m = w.medianWait {
            items.append(Row(label: "Half your answers came within", value: S.shortWait(m)))
        }
        if w.byRules > 0, yours {
            items.append(Row(label: "Answered by your rules", value: S.grouped(w.byRules),
                             detail: "rules you wrote, every firing in the ledger"))
        }
        if w.autoRefused > 0 {
            items.append(Row(label: "Stopped by auto mode", value: S.grouped(w.autoRefused),
                             detail: "Claude Code refused these itself"))
        }
        rows(f, items, y: y + 60 * f.u, delay: 0.7)
    }

    private static func handsOff(_ w: Wrapped, _ f: Frame) {
        let p = f.p(0.12, 1.1)
        let y: CGFloat
        if w.handsOff >= 60 {
            y = opening(f, kicker: "Hands off", big: HistoryDigest.duration(w.handsOff * p),
                        widest: HistoryDigest.duration(w.handsOff),
                        sub: "the longest your agents worked with nothing from you — from \(when(w.handsOffAt)).")
        } else if w.longest >= 60 {
            y = opening(f, kicker: "Hands off", big: HistoryDigest.duration(w.longest * p),
                        widest: HistoryDigest.duration(w.longest),
                        sub: "the longest single run, by \(Agent.byID(w.longestAgent).name).")
        } else {
            y = opening(f, kicker: "Night shift", big: HistoryDigest.duration(w.night * p),
                        widest: HistoryDigest.duration(w.night), sub: "of agent time after 10 pm.")
        }
        var items: [Row] = []
        if w.handsOffOf > 0, w.handsOffAway >= 60 {
            let share = Int((w.handsOffAway / w.handsOffOf * 100).rounded())
            items.append(Row(label: "Work with nothing from you", value: Wrapped.hours(w.handsOffAway),
                             detail: "\(share) % of the busy time where your prompts are known"))
        }
        if w.night >= 60, w.handsOff >= 60 || w.longest >= 60 {
            items.append(Row(label: "Night shift", value: Wrapped.hours(w.night), detail: "agent time between 10 pm and 5 am"))
        }
        if w.nightTogether >= 60 {
            items.append(Row(label: "Together at night", value: Wrapped.hours(w.nightTogether),
                             detail: "up to \(w.nightPeak) agents at once"))
        }
        if w.longest >= 60, w.handsOff >= 60 {
            items.append(Row(label: "Longest single run", value: HistoryDigest.duration(w.longest),
                             detail: Agent.byID(w.longestAgent).name, agent: w.longestAgent))
        }
        rows(f, items, y: y + 70 * f.u)
    }

    private static func agents(_ w: Wrapped, _ f: Frame) {
        guard let top = w.agents.first else { return }
        let bySeconds = w.agentSeconds > 0
        let total = bySeconds ? w.agentSeconds : Double(max(1, w.sessions))
        func part(_ a: DayWrap.AgentShare) -> Double { (bySeconds ? a.seconds : Double(a.sessions)) / total }
        let share = "\(Int((part(top) * 100).rounded())) %"
        var y = opening(f, kicker: "Agent split", big: top.name, maxSize: 190,
                        sub: bySeconds ? "did \(share) of the agent time — \(Wrapped.hours(top.seconds))."
                            : "ran \(share) of the sessions.")
        // One flat bar, a stretch per agent in its own colour, growing left to right.
        y += 64 * f.u
        let grow = CGFloat(S.easeOut(f.a(0.45, 1.0)))
        var x = f.m
        let h = 40 * f.u
        S.fill(CGRect(x: f.m, y: y, width: f.inner, height: h), S.hairline)
        for a in w.agents {
            let wd = f.inner * CGFloat(part(a)) * grow
            guard wd > 0.5 else { continue }
            S.fill(CGRect(x: x, y: y, width: wd, height: h), S.onPaper(a.id))
            x += wd
        }
        y += h + 40 * f.u
        let items = w.agents.prefix(6).map { a in
            Row(label: a.name, value: bySeconds ? Wrapped.hours(a.seconds) : plural(a.sessions, "session"),
                detail: "\(Int((part(a) * 100).rounded())) % · \(plural(a.sessions, "session"))", agent: a.id)
        }
        rows(f, Array(items), y: y, delay: 0.7)
    }

    private static func projects(_ w: Wrapped, _ f: Frame) {
        guard let first = w.projects.first else { return }
        let y = opening(f, kicker: "Top projects", big: first.name, maxSize: 170,
                        sub: first.seconds > 0
                            ? "\(Wrapped.hours(first.seconds)) of agent time, on \(plural(first.sessions, "day"))."
                            : "worked on \(plural(first.sessions, "day")).")
        let items = w.projects.enumerated().dropFirst().map { i, p in
            Row(label: "\(i + 1).  \(p.name)", value: p.seconds > 0 ? Wrapped.hours(p.seconds) : "—",
                detail: plural(p.sessions, "day"))
        }
        rows(f, Array(items), y: y + 70 * f.u)
    }

    private static func persona(_ w: Wrapped, _ f: Frame) {
        // Clawd first, at a size that is a character rather than a watermark, then
        // the title and what earned it — lower on the page than a number slide,
        // because there is less of it.
        let a = f.a(0.05, 0.6)
        let px = 14 * f.u
        S.clawd(S.clawdPoses(.think).first ?? "", origin: CGPoint(x: f.m, y: f.top + 220 * f.u + f.rise(a, 20)),
                pixel: px, alpha: CGFloat(a))
        _ = opening(f, kicker: "This year you were", big: w.persona.title, maxSize: 150, sub: w.persona.reason,
                    top: f.top + 480 * f.u)
    }

    private static func summary(_ w: Wrapped, _ f: Frame) {
        var y = f.top + 40 * f.u
        let ka = f.a(0.05, 0.5)
        y += S.text("\(w.year) in AgentBar", S.font(34 * f.u, .semibold), S.secondary, x: f.m, y: y, width: f.inner,
                    alpha: CGFloat(ka))
        y += 50 * f.u
        var cells: [(String, String)] = [
            ("Agent time", w.agentSeconds > 0 ? Wrapped.hours(w.agentSeconds) : "—"),
            ("Sessions", S.grouped(w.sessions)),
        ]
        if let s = w.spend, s.hasData { cells += [("Estimated spend at API prices", s.spent), ("Days at work", S.grouped(w.activeDays))] }
        if w.answered > 0 { cells += [("You answered", S.grouped(w.answered)), ("You said no", S.grouped(w.denied))] }
        else if w.byRules > 0 { cells += [("Rules answered", S.grouped(w.byRules)), ("Days at work", S.grouped(w.activeDays))] }
        if w.handsOff >= 60 { cells.append(("Longest hands-off", HistoryDigest.duration(w.handsOff))) }
        else if w.longest >= 60 { cells.append(("Longest run", HistoryDigest.duration(w.longest))) }
        if w.night >= 60 { cells.append(("Night shift", Wrapped.hours(w.night))) }
        if let top = w.agents.first { cells.append(("Top agent", top.name)) }
        if let p = w.projects.first { cells.append(("Top project", p.name)) }
        if cells.count % 2 == 1 { cells.append(("Days at work", S.grouped(w.activeDays))) }

        let colW = (f.inner - 40 * f.u) / 2
        let cellH = 205 * f.u
        for (i, c) in cells.prefix(10).enumerated() {
            let a = f.a(0.15 + Double(i) * 0.07, 0.45)
            let col = i % 2, row = i / 2
            let x = f.m + CGFloat(col) * (colW + 40 * f.u)
            let cy = y + CGFloat(row) * cellH + f.rise(a, 14)
            if col == 0 {
                S.fill(CGRect(x: f.m, y: y + CGFloat(row) * cellH, width: f.inner, height: max(1, 2 * f.u)),
                       S.hairline.withAlphaComponent(CGFloat(a)))
            }
            S.text(c.0, S.font(30 * f.u, .regular), S.secondary, x: x, y: cy + 30 * f.u, width: colW, alpha: CGFloat(a))
            let vf = S.fitting(c.1, max: 84 * f.u, width: colW, weight: .semibold, tracking: -25)
            S.text(c.1, vf, S.ink, x: x, y: cy + 80 * f.u, width: colW * 2, tracking: -25, alpha: CGFloat(a))
        }
        y += CGFloat((min(10, cells.count) + 1) / 2) * cellH
        S.fill(CGRect(x: f.m, y: y, width: f.inner, height: max(1, 2 * f.u)), S.hairline.withAlphaComponent(CGFloat(f.a(0.6))))
        let pa = f.a(0.75, 0.5)
        let line = NSMutableAttributedString(string: "You were \(w.persona.title). ", attributes: [
            .font: S.font(38 * f.u, .semibold), .foregroundColor: S.ink.withAlphaComponent(CGFloat(pa))])
        line.append(NSAttributedString(string: w.persona.reason, attributes: [
            .font: S.font(38 * f.u, .regular), .foregroundColor: S.secondary.withAlphaComponent(CGFloat(pa))]))
        S.rich(line, x: f.m, y: y + 40 * f.u + f.rise(pa, 12), width: f.inner, lineHeight: 1.25)
    }

    private static func empty(_ w: Wrapped, _ f: Frame) {
        _ = opening(f, kicker: "\(w.year), with your agents", big: "A quiet year.", maxSize: 140,
                    sub: "Nothing has finished since AgentBar's record began. Come back when your agents have worked.")
    }

    // MARK: - Agent Arena

    /// The arena: each ranked agent's four numbers in a block, then the ones with
    /// too little to compare, by name. Ordered by turns finished, and nothing else.
    static func arena(_ arena: AgentArena, _ f: Frame, span: String) {
        var y = f.top + 40 * f.u
        let ka = f.a(0.05, 0.5)
        y += S.text("Agent Arena", S.font(34 * f.u, .semibold), S.secondary, x: f.m, y: y + f.rise(ka, 20),
                    width: f.inner, alpha: CGFloat(ka))
        y += 26 * f.u
        let sa = f.a(0.2)
        y += S.text("\(span) Ordered by turns finished; an agent with fewer than \(AgentArena.minTurns) "
                    + "turns is listed, not ranked.",
                    S.font(32 * f.u, .regular), S.secondary, x: f.m, y: y + f.rise(sa, 14), width: f.inner,
                    lineHeight: 1.25, alpha: CGFloat(sa))
        y += 50 * f.u
        let blockH = 236 * f.u
        let room = max(0, Int((f.bottom - 90 * f.u - y) / blockH))
        if arena.ranked.isEmpty {
            S.text("Not enough data yet.", S.font(64 * f.u, .semibold), S.ink, x: f.m, y: y + 20 * f.u,
                   width: f.inner, alpha: CGFloat(f.a(0.35)))
            y += 120 * f.u
        }
        for (i, e) in arena.ranked.prefix(min(room, 5)).enumerated() {
            let a = f.a(0.35 + Double(i) * 0.1, 0.5)
            let by = y + f.rise(a, 14)
            S.fill(CGRect(x: f.m, y: y, width: f.inner, height: max(1, 2 * f.u)), S.hairline.withAlphaComponent(CGFloat(a)))
            // The agent: its mark, its name, its turns.
            let nameFont = S.font(46 * f.u, .semibold)
            var x = f.m
            let side = 46 * f.u
            if e.id == "claude" {
                let px = side / 12
                S.clawd(S.clawdPoses(.think).first ?? "", origin: CGPoint(x: x, y: by + 30 * f.u + 2 * px),
                        pixel: px, alpha: CGFloat(a))
                x += 22 * px + 18 * f.u
            } else if let mark = S.mark(for: e.id), mark.size.width <= mark.size.height * 1.3 {
                let ratio = mark.size.width / max(1, mark.size.height)
                let mw = side * ratio
                S.image(mark, in: CGRect(x: x, y: by + 32 * f.u + (side - mw / ratio) / 2, width: mw, height: mw / ratio),
                        alpha: CGFloat(a))
                x += mw + 18 * f.u
            } else {
                // A mark drawn as a wide scene (an animation's strip) reads as noise
                // at this size: the agent's colour instead.
                S.pill(CGRect(x: x + 6 * f.u, y: by + 42 * f.u, width: 30 * f.u, height: 30 * f.u),
                       S.onPaper(e.id).withAlphaComponent(CGFloat(a)), radius: 5 * f.u)
                x += 54 * f.u
            }
            S.text(e.name, nameFont, S.ink, x: x, y: by + 26 * f.u, width: f.inner * 0.6, alpha: CGFloat(a))
            S.text(plural(e.turns, "turn"), S.font(32 * f.u, .regular), S.secondary, x: f.m, y: by + 36 * f.u,
                   width: f.inner, align: .right, alpha: CGFloat(a))
            // The four numbers, in four columns.
            let cols: [(String, String)] = [
                ("Median turn", e.medianTurn.map(AgentArena.turnLength) ?? "—"),
                ("Waited on you", e.waitedShare.map(AgentArena.percent) ?? "—"),
                ("Ended in error", "\(e.errors) of \(S.grouped(e.sessions))"),
                ("Cost / work hour", e.costPerHour.map(AgentArena.dollars) ?? "—"),
            ]
            let cw = f.inner / 4
            for (k, c) in cols.enumerated() {
                let cx = f.m + CGFloat(k) * cw
                S.text(c.0, S.font(24 * f.u, .regular), S.tertiary, x: cx, y: by + 112 * f.u, width: cw - 12 * f.u,
                       alpha: CGFloat(a))
                let vf = S.fitting(c.1, max: 42 * f.u, width: cw - 16 * f.u, weight: .semibold, tracking: -10)
                S.text(c.1, vf, S.ink, x: cx, y: by + 148 * f.u, width: cw, tracking: -10, alpha: CGFloat(a))
            }
            y += blockH
        }
        let rest = arena.unranked + arena.ranked.dropFirst(min(room, 5))
        if !rest.isEmpty {
            let a = f.a(0.9, 0.5)
            S.fill(CGRect(x: f.m, y: y, width: f.inner, height: max(1, 2 * f.u)), S.hairline.withAlphaComponent(CGFloat(a)))
            let lead = arena.unranked.isEmpty ? "Also here: " : "Not enough data: "
            S.text(lead + AgentArena.notEnough(Array(rest.prefix(6))), S.font(28 * f.u, .regular), S.tertiary,
                   x: f.m, y: y + 26 * f.u, width: f.inner, lineHeight: 1.3, alpha: CGFloat(a))
        }
    }

    /// The arena as a card of its own: the header names the span, the signature
    /// sits at the foot — the PNG "Save Agent Arena…" writes.
    static func drawArenaCard(_ a: AgentArena, title: String, span: String, size: CGSize, in ctx: CGContext) {
        let f = Frame(s: 99, size: size, still: true)
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: size))
        S.fill(CGRect(origin: .zero, size: size), S.paper)
        let top = 104 * f.u
        let font = S.font(30 * f.u, .semibold)
        S.text("AgentBar", font, S.ink, x: f.m, y: top, width: f.inner)
        S.text(title, font, S.secondary, x: f.m, y: top, width: f.inner, align: .right)
        S.fill(CGRect(x: f.m, y: top + font.pointSize * 1.25 + 26 * f.u, width: f.inner, height: max(1, 2 * f.u)),
               S.hairline)
        arena(a, f, span: span)
        S.signature(height: f.H, u: f.u, m: f.m, inner: f.inner, square: false, alpha: 1)
        ctx.restoreGState()
    }

    // MARK: - To a bitmap

    static func bitmap(pixels: CGSize, _ draw: (CGContext) -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width),
                                         pixelsHigh: Int(pixels.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let g = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let cg = g.cgContext
        cg.translateBy(x: 0, y: pixels.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw(cg)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// What VoiceOver reads for the sequence.
    static func spoken(_ w: Wrapped) -> String {
        if w.pending { return "AgentBar Wrapped. Adding up the year." }
        if w.isEmpty { return "AgentBar Wrapped, \(w.spanLine). Nothing has finished yet." }
        var parts = ["AgentBar Wrapped, \(w.spanLine)."]
        if w.agentSeconds > 0 { parts.append("\(Wrapped.hours(w.agentSeconds)) of agent time across \(w.sessions) sessions.") }
        if w.answered > 0 { parts.append("You answered \(w.answered) requests: \(w.allowed) allowed, \(w.denied) denied.") }
        if let top = w.agents.first { parts.append("Top agent \(top.name).") }
        parts.append("You were \(w.persona.title). \(w.persona.reason)")
        parts += w.arena.ranked.map(AgentArena.spoken)
        return parts.joined(separator: " ")
    }
}
