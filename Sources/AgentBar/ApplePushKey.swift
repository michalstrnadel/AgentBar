import CryptoKit
import Foundation

/// The owner's own key for Apple's push service: the `.p8` from their developer account,
/// its Key ID and the Team ID. Kept in the Keychain (`SecretItem`), never shown again
/// and never written to a log or an error. Read once; Apple gets only tokens signed
/// with it.
struct ApplePushKey: Codable, Equatable {
    var pem: String
    var keyID: String
    var teamID: String

    enum Problem: Error { case file, keyID, teamID, keychain
        var words: String {
            switch self {
            case .file: return "That is not a push key. Choose the AuthKey file Apple gave you, ending in .p8."
            case .keyID: return "A Key ID is ten letters and digits. It is in the file's name, after AuthKey_."
            case .teamID: return "A Team ID is ten letters and digits. It is under Membership details in your Apple developer account."
            case .keychain: return "The Keychain did not keep the key. Unlock it and try again."
            }
        }
    }

    init(pem: String, keyID: String, teamID: String) throws {
        func ten(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return t.count == 10 && t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? t : nil
        }
        guard pem.utf8.count < 4_096, (try? P256.Signing.PrivateKey(pemRepresentation: pem)) != nil else { throw Problem.file }
        guard let k = ten(keyID) else { throw Problem.keyID }
        guard let t = ten(teamID) else { throw Problem.teamID }
        self.pem = pem; self.keyID = k; self.teamID = t
    }

    /// "AuthKey_ABC123DEFG.p8" names its own Key ID.
    static func keyID(fromFile name: String) -> String? {
        guard let r = name.range(of: #"(?<=AuthKey_)[A-Z0-9]{10}(?=[^A-Z0-9]|$)"#, options: .regularExpression) else { return nil }
        return String(name[r])
    }

    // MARK: - Tokens

    /// ES256, as Apple's provider tokens are: when it was made, and by whom.
    func token(at now: Date) -> String? {
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { return nil }
        let head = #"{"alg":"ES256","kid":"\#(keyID)"}"#
        let claims = #"{"iss":"\#(teamID)","iat":\#(Int(now.timeIntervalSince1970))}"#
        let body = Base64URL.encode(Data(head.utf8)) + "." + Base64URL.encode(Data(claims.utf8))
        guard let sig = try? key.signature(for: Data(body.utf8)) else { return nil }
        return body + "." + Base64URL.encode(sig.rawRepresentation)
    }

    // MARK: - Kept

    static let store = SecretItem(service: "com.michalstrnadel.agentbar.apns", account: "push-key",
                                  file: AgentBarHome.isSandbox ? AgentBarHome.url("apns-key.json") : nil)

    static func load(_ item: SecretItem = store) -> ApplePushKey? { item.read().flatMap { LinkProtocol.decode(Self.self, $0) } }
    func save(_ item: SecretItem = store) throws { guard item.write(LinkProtocol.encode(self)) else { throw Problem.keychain } }
}

/// One signed token, used again for forty minutes: Apple refuses one older than an hour,
/// and a sender that makes them more often than every twenty minutes.
struct ApplePushToken {
    static let life: TimeInterval = 40 * 60
    private var made: (token: String, at: Date, key: ApplePushKey)?

    mutating func current(_ key: ApplePushKey, now: Date) -> String? {
        if let m = made, m.key == key, (0 ..< Self.life).contains(now.timeIntervalSince(m.at)) { return m.token }
        guard let t = key.token(at: now) else { return nil }
        made = (t, now, key)
        return t
    }
    /// Apple said it is too old: a clock that jumped.
    mutating func forget() { made = nil }
}
