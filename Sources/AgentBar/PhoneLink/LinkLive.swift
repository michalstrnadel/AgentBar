import Foundation

/// The fast line: a short-lived address of this Mac, told only through the mailbox. What
/// goes over it is the same sealed link; the address by itself opens nothing.
struct LinkLive: Codable, Equatable {
    static let suffix = ".trycloudflare.com"
    var address: String?
    /// Why there is none, in a person's words.
    var problem: String?

    /// Only the kind of address it should be, whatever was said.
    static func url(_ address: String) -> URL? {
        guard var c = URLComponents(string: address), c.scheme == "https", let h = c.host, h.hasSuffix(suffix), h.count > suffix.count,
              c.port == nil, c.user == nil, c.password == nil else { return nil }
        c.scheme = "wss"; c.path = "/"; c.query = nil; c.fragment = nil
        return c.url
    }
}
