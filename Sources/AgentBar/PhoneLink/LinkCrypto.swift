import CryptoKit
import Foundation

/// The encryption between the Mac and the phone, done here rather than left to TLS so
/// the same bytes can cross the Wi-Fi, a tailnet or a relay, and whatever carries them
/// sees only ciphertext.
///
/// Every connection starts with one clear message each way: a version, who is calling,
/// and a fresh X25519 key. Both ends then derive two keys from the exchange **and** the
/// secret they already share (the QR code's while pairing, the pairing's after that),
/// salted with a hash of both messages. An eavesdropper lacks the exchange, a man in the
/// middle lacks the secret, and a stolen secret does not open yesterday's recording.
/// There is no separate proof: the first frame that opens is it.
enum LinkHandshake {
    enum Mode: String, Codable { case pairing, paired }

    struct ClientHello: Codable, Equatable {
        var v: Int
        var mode: Mode
        /// The offer's id while pairing, the phone's id after.
        var who: String
        var key: Data
    }

    struct ServerHello: Codable, Equatable {
        var v: Int
        var key: Data
    }

    struct Keys {
        var phoneToMac: SymmetricKey
        var macToPhone: SymmetricKey
        /// Names this connection: a signature over it is good here and nowhere else.
        var binding: Data
        /// What a pairing leaves behind on both sides.
        var pairing: Data
        /// Six digits both screens show while pairing.
        var code: String
    }

    static func keys(mine: Curve25519.KeyAgreement.PrivateKey, theirs: Data, secret: Data,
                     clientHello: Data, serverHello: Data) throws -> Keys {
        let shared = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
        var ikm = shared.withUnsafeBytes { Data($0) }
        ikm.append(secret)
        var transcript = Data("agentbar.link.v1".utf8)
        for part in [clientHello, serverHello] {
            var n = UInt32(part.count).bigEndian
            transcript.append(Data(bytes: &n, count: 4))
            transcript.append(part)
        }
        let salt = Data(SHA256.hash(data: transcript))
        func derive(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                                   info: Data(info.utf8), outputByteCount: 32)
        }
        let digits = derive("code").withUnsafeBytes { raw in raw.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        return Keys(phoneToMac: derive("phone-to-mac"), macToPhone: derive("mac-to-phone"),
                    binding: derive("binding").withUnsafeBytes { Data($0) },
                    pairing: derive("pairing").withUnsafeBytes { Data($0) },
                    code: String(format: "%06llu", digits % 1_000_000))
    }
}

/// One direction each way, numbered. A frame that is replayed, dropped, reordered or
/// touched does not open, and one that does not open ends the connection.
struct LinkChannel {
    enum Failure: Error { case badFrame, exhausted }

    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    let binding: Data

    init(keys: LinkHandshake.Keys, isMac: Bool) {
        sendKey = isMac ? keys.macToPhone : keys.phoneToMac
        receiveKey = isMac ? keys.phoneToMac : keys.macToPhone
        binding = keys.binding
    }

    private static func nonce(_ n: UInt64) throws -> ChaChaPoly.Nonce {
        var be = n.bigEndian
        return try ChaChaPoly.Nonce(data: Data(count: 4) + Data(bytes: &be, count: 8))
    }

    mutating func seal(_ plain: Data) throws -> Data {
        guard sent < .max else { throw Failure.exhausted }
        let box = try ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        return box.ciphertext + box.tag
    }

    mutating func open(_ frame: Data) throws -> Data {
        guard frame.count >= 16, received < .max else { throw Failure.badFrame }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(received), ciphertext: frame.dropLast(16),
                                           tag: frame.suffix(16))
        let plain = try ChaChaPoly.open(box, using: receiveKey)
        received += 1
        return plain
    }
}

/// What the Mac's QR code holds: how to find it, which offer this is, and a one-time
/// secret. `agentbar-pair:1.<service>.<offer>.<secret>.<hosts>`, base64url fields.
struct LinkOffer: Equatable {
    static let scheme = "agentbar-pair:"
    static let lifetime: TimeInterval = 120

    var service: String
    var id: String
    var secret: Data
    var hosts: [String]

    static func make(service: String, hosts: [String]) -> LinkOffer {
        LinkOffer(service: service, id: UUID().uuidString, secret: LinkRandom.bytes(32), hosts: hosts)
    }

    var text: String {
        let fields = [Data(service.utf8), Data(id.utf8), secret, Data(hosts.joined(separator: ",").utf8)]
        return Self.scheme + (["\(LinkProtocol.version)"] + fields.map(Base64URL.encode)).joined(separator: ".")
    }

    init(service: String, id: String, secret: Data, hosts: [String]) {
        self.service = service; self.id = id; self.secret = secret; self.hosts = hosts
    }

    init?(text raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(Self.scheme) else { return nil }
        let p = t.dropFirst(Self.scheme.count).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 5, p[0] == "\(LinkProtocol.version)",
              let service = Base64URL.decode(p[1]).flatMap({ String(data: $0, encoding: .utf8) }), !service.isEmpty,
              let id = Base64URL.decode(p[2]).flatMap({ String(data: $0, encoding: .utf8) }), !id.isEmpty,
              let secret = Base64URL.decode(p[3]), secret.count == 32,
              let hosts = Base64URL.decode(p[4]).flatMap({ String(data: $0, encoding: .utf8) })
        else { return nil }
        self.init(service: service, id: id, secret: secret,
                  hosts: hosts.split(separator: ",").map(String.init))
    }
}

/// The signature on a command that lets something happen. The key lives in the phone's
/// Secure Enclave and signs only after Face ID; the Mac kept its public half when the
/// two were paired.
enum LinkSigning {
    static func message(binding: Data, id: String, body: Data) -> Data {
        var m = Data("agentbar.command.v1".utf8)
        for part in [binding, Data(id.utf8), body] {
            var n = UInt32(part.count).bigEndian
            m.append(Data(bytes: &n, count: 4))
            m.append(part)
        }
        return m
    }

    static func verify(_ command: LinkCommand, binding: Data, publicKey: Data) -> Bool {
        guard let proof = command.proof,
              let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: proof)
        else { return false }
        return key.isValidSignature(sig, for: message(binding: binding, id: command.id, body: command.body))
    }
}

/// The relay's meeting point for a pair, worked out by both from the pairing key, so
/// nothing has to be registered and the relay cannot tell whose it is.
enum LinkRoom {
    static func id(pairing: Data) -> String {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing), salt: Data("agentbar.relay.v1".utf8),
                               info: Data("room".utf8), outputByteCount: 32)
            .withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }
}

enum LinkRandom {
    static func bytes(_ n: Int) -> Data {
        SymmetricKey(size: .init(bitCount: n * 8)).withUnsafeBytes { Data($0) }
    }
}

enum Base64URL {
    static func encode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ s: String) -> Data? {
        guard s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
}

/// Frames on a stream: a 32-bit big-endian length, then that many bytes.
struct LinkFrames {
    static let limit = 2 * 1_048_576
    private var buffer = Data()

    static func frame(_ d: Data) -> Data {
        var n = UInt32(d.count).bigEndian
        return Data(bytes: &n, count: 4) + d
    }

    mutating func append(_ d: Data) { buffer.append(d) }

    /// The next whole frame, nil when more bytes are needed. Throws on a length that is
    /// not ours, before anything is buffered for it.
    mutating func next(limit: Int = LinkFrames.limit) throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let n = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, n <= limit else { throw LinkChannel.Failure.badFrame }
        guard buffer.count >= 4 + n else { return nil }
        let out = Data(buffer.dropFirst(4).prefix(n))
        buffer = Data(buffer.dropFirst(4 + n))
        return out
    }
}
