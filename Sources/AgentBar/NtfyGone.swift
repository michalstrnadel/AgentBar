import Foundation

/// Requests used to be answered on any phone through ntfy (Settings ▸ Phone). The iPhone app
/// took its place. This clears up what that left on the Mac, its settings and the
/// access token, and keeps in mind who had it on, so that they are told where to go instead.
struct NtfyGone {
    static let shared = NtfyGone(defaults: .standard, token: SecretItem(
        service: "com.michalstrnadel.agentbar.phone", account: "ntfy",
        file: AgentBarHome.isSandbox ? AgentBarHome.url("ntfy-token") : nil))

    /// Its own five and no other: whatever else begins with "phone" belongs to the iPhone app.
    static let keys = ["phoneEnabled", "phoneServer", "phoneWhen", "phoneDetail", "phoneTopic"]
    static let toldKey = "ntfyGoneToSay"

    let defaults: UserDefaults
    let token: SecretItem

    /// Once, at launch. The Keychain is asked only where the feature left something, and when
    /// it refuses, the topic stays as the reminder to ask again next time.
    func clear() {
        guard Self.keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return }
        if defaults.bool(forKey: "phoneEnabled") { defaults.set(true, forKey: Self.toldKey) }
        defaults.removeObject(forKey: "phoneEnabled")
        guard token.delete() else {
            if defaults.object(forKey: "phoneTopic") == nil { defaults.set("", forKey: "phoneTopic") }
            return
        }
        Self.keys.forEach { defaults.removeObject(forKey: $0) }
    }

    /// Whether the iPhone App page still has it to say.
    var isToSay: Bool { defaults.bool(forKey: Self.toldKey) }

    /// They closed the line, or paired an iPhone.
    func said() { defaults.removeObject(forKey: Self.toldKey) }
}
