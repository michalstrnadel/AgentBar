import Darwin
import Foundation

/// What a one-use computer may reach: the internet, and nothing nearer. Loaded into its
/// network from outside (`Scripts/computer/computer-fence`), by something that has the
/// right to and is gone before the computer is used. No exception leads to this Mac:
/// pages it serves come in over the line AgentBar holds (`ComputerTunnel`).
enum ComputerFence {
    /// Every range that is not the public internet, and OrbStack's own `0.250.250.0/24`,
    /// where the Mac answers, is inside the first.
    static let near = ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
                       "192.0.0.0/24", "192.168.0.0/16", "198.18.0.0/15", "224.0.0.0/4", "240.0.0.0/4"]

    /// `resolver`: the engine's name server, the one thing nearby it may ask, on port 53.
    /// IPv6 is closed whole: there a home device has a public address, and no list of
    /// ranges tells it from the internet.
    static func rules(resolvers: [String], nets: [String]) -> String {
        let blocked = (near + nets.filter { cidr($0) && !near.contains($0) }).joined(separator: ", ")
        let dns = resolvers.filter(address).flatMap {
            ["    ip daddr \($0) udp dport 53 accept", "    ip daddr \($0) tcp dport 53 accept"]
        }
        return (["table inet agentbar {",
                 "  set near { type ipv4_addr; flags interval; auto-merge; elements = { \(blocked) } }",
                 "  chain out {",
                 "    type filter hook output priority 0; policy drop;",
                 "    oif \"lo\" accept"] + dns + [
                 "    meta nfproto ipv6 reject",
                 "    ip daddr @near reject",
                 "    meta nfproto ipv4 accept",
                 "  }",
                 "  chain in {",
                 "    type filter hook input priority 0; policy drop;",
                 "    iif \"lo\" accept",
                 "    ct state established,related accept",
                 "  }",
                 "}", ""]).joined(separator: "\n")
    }

    /// Read back from the kernel, not taken from an exit code.
    static func holds(_ listed: String) -> Bool {
        listed.contains("hook output") && listed.contains("hook input")
            && listed.components(separatedBy: "policy drop").count == 3 && listed.contains("@near reject")
            && listed.contains("192.168.0.0/16")
    }

    /// The networks this Mac is on, for one with public addresses (a university, a VPN).
    static func nets() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found = Set<String>()
        for p in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), let m = i.ifa_netmask,
                  i.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            func value(_ s: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                s.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            if let n = net(value(a), mask: value(m)) { found.insert(n) }
        }
        return found.sorted()
    }

    /// Nil for a mask that would close the internet, or is none.
    static func net(_ address: UInt32, mask: UInt32) -> String? {
        let bits = mask.nonzeroBitCount
        guard bits >= 8, mask.leadingZeroBitCount == 0, bits == 32 || mask << UInt32(bits) == 0 else { return nil }
        let n = address & mask
        return "\(n >> 24).\(n >> 16 & 255).\(n >> 8 & 255).\(n & 255)/\(bits)"
    }

    static func address(_ s: String) -> Bool {
        var a = in_addr()
        return inet_pton(AF_INET, s, &a) == 1
    }

    static func cidr(_ s: String) -> Bool {
        let p = s.split(separator: "/", omittingEmptySubsequences: false)
        return p.count == 2 && address(String(p[0])) && (Int(p[1]).map { (8...32).contains($0) } ?? false)
    }

    /// The IPv4 name servers in a resolv.conf; one of its own (127.…) needs no rule.
    static func resolvers(_ resolv: String) -> [String] {
        resolv.split(whereSeparator: \.isNewline).compactMap { l in
            let w = l.split(separator: " ")
            guard w.count >= 2, w[0] == "nameserver", address(String(w[1])), !w[1].hasPrefix("127.") else { return nil }
            return String(w[1])
        }
    }
}
