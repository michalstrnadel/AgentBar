import CryptoKit
import Foundation
@testable import AgentBar

/// Two of these make a pipe in memory.
final class Wire: LinkPipe {
    var onOpen: (() -> Void)?, onFrame: ((Data) -> Void)?, onClose: ((String) -> Void)?, onDrain: (() -> Void)?
    /// Set by a test that plays a slow road.
    var backlog = 0
    weak var other: Wire?
    var closed = false
    /// What went through this end: work is counted, not timed.
    private(set) var frames = 0, bytes = 0
    func start() {}
    func send(_ f: Data) { frames += 1; bytes += f.count; DispatchQueue.main.async { [weak other] in other?.onFrame?(f) } }
    func close() { guard !closed else { return }; closed = true; onClose?("closed") }
}

/// Its half of the protocol, over any pipe: the real handshake, the real frames.
@MainActor final class PhoneOnAPipe {
    let wire: LinkPipe
    /// The Mac's end when the pipe is only memory.
    let mac = Wire()
    let signing = P256.Signing.PrivateKey()
    let pairing: PhonePairing
    private var channel: LinkChannel?
    private var hello = Data(), mine = Curve25519.KeyAgreement.PrivateKey()
    var got: [MacMessage] = []
    /// What it would show: the whole, and every difference since.
    private(set) var picture: LinkSnapshot?

    init(_ pipe: LinkPipe? = nil) {
        let mine = Wire()
        wire = pipe ?? mine
        pairing = PhonePairing(id: "phone", name: "iPhone", key: LinkRandom.bytes(32), signingKey: signing.publicKey.x963Representation, pairedAt: 0)
        mine.other = mac; mac.other = mine
        wire.onFrame = { [weak self] f in MainActor.assumeIsolated { self?.frame(f) } }
    }
    func connect() {
        hello = LinkProtocol.encode(LinkHandshake.ClientHello(v: 1, mode: .paired, who: "phone", key: mine.publicKey.rawRepresentation))
        wire.send(hello)
    }
    private func frame(_ f: Data) {
        if channel == nil {
            guard let s = LinkProtocol.decode(LinkHandshake.ServerHello.self, f),
                  let k = try? LinkHandshake.keys(mine: mine, theirs: s.key, secret: pairing.key, clientHello: hello, serverHello: f) else { return }
            channel = LinkChannel(keys: k, isMac: false)
            say(.ping)
        } else if let p = try? channel!.open(f), let m = LinkProtocol.decode(MacMessage.self, p) {
            got.append(m)
            switch m {
            case .snapshot(let s): picture = s
            case .changes(let c): picture = picture.flatMap(c.applied)
            default: break
            }
        }
    }
    func say(_ m: PhoneMessage) { if let f = try? channel!.seal(LinkProtocol.encode(m)) { wire.send(f) } }
    func act(_ a: LinkAction, id: String, signed: Bool) throws {
        var c = LinkCommand(id: id, body: LinkProtocol.encode(a))
        if signed { c.proof = try signing.signature(for: LinkSigning.message(binding: channel!.binding, id: id, body: c.body)).derRepresentation }
        say(.command(c))
    }
    /// A minute: the main queue, where the hub answers, is shared with the whole suite.
    func until<T>(_ pick: (MacMessage) -> T?) async throws -> T? {
        for _ in 0 ..< 1_200 { if let x = got.compactMap(pick).last { return x }; try await Task.sleep(for: .milliseconds(50)) }
        return nil
    }
}
