import CryptoKit
import Foundation

/// Notifications for the iPhone app. What they say is sealed on the Mac with a key only
/// the paired phone has, and opened there by a small extension: Apple, and a relay,
/// carry a line that says nothing.
///
/// What earns one is AgentBar's rule 2: something wants an answer, or it happened while
/// the person was away. A finished turn is not news.
enum LinkPushKind: String, Codable, CaseIterable, Identifiable {
    /// A request or a question waits.
    case waits
    /// A turn ended in an error.
    case failed
    /// A tripwire fired, or a decoy was touched.
    case alarm
    /// Everything that was running has finished. Once, not per agent.
    case quiet
    /// A usage limit is close, or was just reset.
    case limit
    /// An agent put a picture or a page before the person (`agentbar show`).
    case shown
    var id: String { rawValue }
}

/// Whether the Mac can send, for the phone's settings.
struct LinkPushState: Codable, Equatable {
    var ready = false
    /// In a person's words, when it cannot. Empty when it can.
    var problem = ""
    /// The id under which the Mac answers `PhoneMessage.testPush`.
    static let testID = "push-test"
}

/// What a phone asks for. Sent whenever any of it changes; the last one counts.
struct LinkPushWish: Codable, Equatable {
    /// APNs device token, hex. Empty while iOS has not given one or the person said no.
    var token = ""
    /// The Live Activity's own tokens: to start one, and to update the one running.
    var startToken = ""
    var activityToken = ""
    /// WidgetKit's push token.
    var widgetToken = ""
    /// "development" or "production": which of Apple's two doors the tokens belong to.
    var environment = "production"
    var kinds: Set<LinkPushKind> = [.waits, .failed, .alarm, .shown]
    /// Only while nobody is at the Mac.
    var onlyAway = true
    /// Say which agent and project, and nothing of the request itself.
    var discreet = false
    /// Minutes since midnight on the phone's clock; nil for no quiet hours.
    var quietFrom: Int?
    var quietTo: Int?
    /// The phone's offset from GMT, for the quiet hours.
    var gmtOffset = 0
    /// Requests still come through in the quiet hours.
    var waitsThroughQuiet = false
    /// Nothing until then.
    var mutedUntil: Double?
    /// Project names this phone does not want to hear about.
    var mutedProjects: Set<String> = []
    /// While its Live Activity runs, a request opens the island instead of sending a
    /// notification. An older phone does not say.
    var island: Bool?
    /// An agent goes round in circles. Not a `LinkPushKind`, because a Mac that does not know
    /// one would not understand the rest of the wish either. An older phone does not say.
    var stuck: Bool?
    /// When the person wants to hear that their day is ready, in minutes since midnight on
    /// the phone's clock. Nil when they do not, and from an older phone.
    var dayAt: Int?

    /// How long after that the Mac may still say it. Later, the phone says it by itself.
    static let dayWindow = 10

    /// The phone's date ("2026-12-26") while the Mac may say that this day is ready. It never
    /// reaches over midnight: the day after has nothing in it yet.
    func dayDue(at now: Date) -> String? {
        guard let at = dayAt, (mutedUntil ?? 0) <= now.timeIntervalSince1970 else { return nil }
        let s = Int(now.timeIntervalSince1970) + gmtOffset, m = (s / 60 % 1440 + 1440) % 1440
        guard m >= at, m < at + Self.dayWindow else { return nil }
        return Self.date(now, gmtOffset: gmtOffset)
    }

    static func date(_ now: Date, gmtOffset: Int) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: gmtOffset) ?? .current
        let d = c.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    }

    /// Whether the phone's clock is inside its quiet hours. A span may cross midnight.
    func isQuiet(at now: Date) -> Bool {
        guard let a = quietFrom, let b = quietTo, a != b else { return false }
        let m = ((Int(now.timeIntervalSince1970) + gmtOffset) / 60 % 1440 + 1440) % 1440
        return a < b ? (a ..< b).contains(m) : m >= a || m < b
    }

    func wants(_ k: LinkPushKind, project: String, at now: Date) -> Bool {
        kinds.contains(k) && hears(of: project, at: now, throughQuiet: k == .waits && waitsThroughQuiet)
    }
    func wantsStuck(project: String, at now: Date) -> Bool { stuck == true && hears(of: project, at: now) }

    private func hears(of project: String, at now: Date, throughQuiet: Bool = false) -> Bool {
        (mutedUntil ?? 0) <= now.timeIntervalSince1970 && !mutedProjects.contains(project) && (throughQuiet || !isQuiet(at: now))
    }
}

/// One notification, as the phone reads it.
struct LinkPushNote: Codable, Equatable {
    var kind: LinkPushKind
    var title: String
    var body: String
    /// `LinkAsk.id`, session and project, where there is one.
    var ask: String?
    var session: String?
    var project: String?
    var agent: String?         // "claude"
    /// What kind of answer a request wants. No more than Siri says aloud, so it may stand
    /// on a lock screen where the request itself may not.
    var wants: LinkAsk.Kind?
    /// `LinkShow.id`, for what an agent shows.
    var show: String?
    /// Of the kind `failed`: the agent has not stopped, it goes round in circles.
    var stuck: Bool?
    /// The phone's date, for the word that its day is ready. The kind is `quiet` then, which
    /// every phone knows.
    var day: String?
    /// How many wait in all, for the badge.
    var waiting = 0
    var ts: Double = 0
    /// Ids of notifications that no longer mean anything: answered elsewhere.
    var gone: [String] = []
    /// Which paired Mac said it. Written on the phone, by whose key opened it, and never sent.
    var mac: String?

    /// The `session` of a test, which is about none.
    static let test = "test"

    /// Under which the phone files it, so that a later one can take it back.
    var id: String { ask ?? day.map(Self.dayID) ?? "\(stuck == true ? "stuck" : kind.rawValue)|\(session ?? "")" }
    /// The same whoever says it, the Mac or the phone itself, so a day is said once.
    static func dayID(_ day: String) -> String { "day|" + day }
}

extension LinkPushNote {
    /// The evening's word. Nil for a day with nothing in it. `by` is when the figures are
    /// from, where that is not now: they are never put as the last word on the day.
    static func dayReady(_ d: LinkDay, on day: String, by: String? = nil, discreet: Bool) -> LinkPushNote? {
        guard d.sessions > 0, d.agentSeconds >= 60 else { return nil }
        let m = Int(d.agentSeconds / 60), h = m / 60
        var body = (h == 0 ? "\(m) min" : m % 60 == 0 ? "\(h) h" : "\(h) h \(m % 60) min") + " of agent work in \(d.sessions) session\(d.sessions == 1 ? "" : "s")"
        if !discreet, let c = d.spend?.all.cost, c >= 0.01 {
            body += ", " + ((d.spend?.all.unpriced ?? 0) > 0 ? "over " : "") + c.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))) + " at API prices"
        }
        return LinkPushNote(kind: .quiet, title: "Your day is ready", body: body + (by.map { " by \($0)" } ?? " so far"), day: day)
    }
}

extension LinkPushNote {
    /// A request, in the same words whether the Mac sends them or the phone finds it by
    /// itself. The body is what will run, change or be answered, and nothing around it.
    static func asked(_ a: LinkAsk, project: String, agent: String?) -> LinkPushNote {
        let body: String
        switch a.kind {
        case .edit: body = a.edits.map { e in LinkDiff.lines(String(e.old.prefix(2_000)), String(e.new.prefix(2_000))).map { "\($0.sign) \($0.text)" }.joined(separator: "\n") }.joined(separator: "\n\n")
        case .question: body = a.questions.map(\.text).joined(separator: "\n")
        default: body = a.body
        }
        return LinkPushNote(kind: .waits, title: "\(a.agentName) \(a.kind.wants(file: (a.path as NSString).lastPathComponent))",
                            body: body.count > 1_400 ? body.prefix(1_399) + "…" : body,
                            ask: a.id, session: a.session, project: project, agent: agent, wants: a.kind, ts: a.ts)
    }
}

extension LinkAsk.Kind {
    /// After the agent's name. A file is named only where the whole request may be read.
    func wants(file: String = "") -> String {
        switch self {
        case .command: return "wants to run a command"
        case .edit: return "wants to edit \(file.isEmpty ? "a file" : file)"
        case .write: return "wants to write \(file.isEmpty ? "a file" : file)"
        case .question: return "has a question for you"
        case .plan: return "has a plan for you to read"
        case .other: return "needs your approval"
        }
    }
}

/// A change line by line: what goes, what comes, what stays.
enum LinkDiff {
    static func lines(_ old: String, _ new: String) -> [(sign: Character, text: String)] {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n"), b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var gone = Set<Int>(), came = Set<Int>()
        for c in b.difference(from: a) { switch c { case .remove(let o, _, _): gone.insert(o); case .insert(let o, _, _): came.insert(o) } }
        var out: [(Character, String)] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, gone.contains(i) { out.append(("−", a[i])); i += 1 }
            else if j < b.count, came.contains(j) { out.append(("+", b[j])); j += 1 }
            else { if i < a.count { out.append((" ", a[i])) }; i += 1; j += 1 }
        }
        return out
    }
}

enum LinkPushSeal {
    /// In the APNs payload's own dictionary, beside `aps`.
    static let field = "sealed"
    /// What Apple and the lock screen see if the extension never runs.
    static let cover = "Something happened on your Mac"

    /// Not the pairing key itself: the extension holds only this, so what runs on a
    /// locked phone cannot speak to the Mac.
    static func key(pairing: Data) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing), info: Data("agentbar push v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    /// The same for the same thing, and a stranger to Apple: a request in the Live Activity
    /// and the name a notification is filed under are this and not what they stand for.
    static func hashed(_ s: String, key: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: key)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// APNs takes 4 KB. A long command is cut here and said to be.
    static func seal(_ note: LinkPushNote, key: Data) -> String? {
        var n = note
        for limit in [1_400, 700, 300, 80] {
            if n.body.count > limit { n.body = String(n.body.prefix(limit - 1)) + "…" }
            guard let box = try? ChaChaPoly.seal(LinkProtocol.encode(n), using: SymmetricKey(data: key)) else { return nil }
            let text = box.combined.base64EncodedString()
            if text.utf8.count <= 3_000 { return text }
        }
        return nil
    }

    static func open(_ text: String, key: Data) -> LinkPushNote? {
        guard let d = Data(base64Encoded: text), let box = try? ChaChaPoly.SealedBox(combined: d),
              let plain = try? ChaChaPoly.open(box, using: SymmetricKey(data: key)) else { return nil }
        return LinkProtocol.decode(LinkPushNote.self, plain)
    }
}
