import Foundation

/// The iPhones paired with this Mac, and the keys that prove it is them. One Keychain
/// item for the list, this device only (`SecretItem`).
struct PhonePairing: Codable, Equatable {
    /// The phone's random id, made when it was installed.
    var id: String
    var name: String
    var key: Data
    /// The public half of the key its Face ID guards (`LinkSigning`).
    var signingKey: Data
    var pairedAt: Double
    /// What it wants to be notified about, and where. Goes when the pairing goes.
    var wish: LinkPushWish?
}

final class PhonePairings {
    static let shared = PhonePairings(known: .standard)
    private let item: SecretItem
    private var cached: [PhonePairing]?
    /// Where it is said, outside the Keychain, that there is one (`someKey`).
    private let known: UserDefaults?

    init(file: URL? = AgentBarHome.isSandbox ? AgentBarHome.url("paired-phones.json") : nil, known: UserDefaults? = nil) {
        self.known = known
        item = SecretItem(service: "com.michalstrnadel.agentbar.iphone", account: "paired-phones", file: file)
    }

    /// Whether there are any, without asking the Keychain.
    static let someKey = "phoneAppPaired"

    var all: [PhonePairing] {
        if let cached { return cached }
        let list = item.read().flatMap { LinkProtocol.decode([PhonePairing].self, $0) } ?? []
        cached = list
        return list
    }

    /// False when it could not be kept: then the phone is told so, not shown as paired.
    @discardableResult
    func add(_ p: PhonePairing) -> Bool { write(all.filter { $0.id != p.id } + [p]) }

    @discardableResult
    func remove(_ id: String) -> Bool { write(all.filter { $0.id != id }) }

    /// Written only when it says something new: a phone repeats it on every connection.
    @discardableResult
    func setWish(_ wish: LinkPushWish, for id: String) -> Bool {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return false }
        guard all[i].wish != wish else { return true }
        var list = all
        list[i].wish = wish
        return write(list)
    }

    /// For whoever paired before `someKey` was kept. Only ever says that there is one: an
    /// empty answer may be a Keychain that would not be read.
    func noteAny() { if known != nil, !all.isEmpty { note(true) } }

    private func note(_ some: Bool) {
        guard let known, known.bool(forKey: Self.someKey) != some else { return }
        known.set(some, forKey: Self.someKey)
        PhoneInvite.onChange?()
    }

    private func write(_ list: [PhonePairing]) -> Bool {
        let ok = item.write(LinkProtocol.encode(list))
        if ok {
            cached = list
            note(!list.isEmpty)
        }
        return ok
    }
}
