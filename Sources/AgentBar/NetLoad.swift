import Darwin
import Foundation

/// How much goes through the Mac's own network ports: the kernel's running sums, asked with
/// one `sysctl`. Counts of bytes only, never where they go.
enum NetLoad {
    struct Sums: Equatable { var down: UInt64; var up: UInt64 }

    /// Wi-Fi and cables (`en…`). A tunnel's traffic goes through one of them too, and would
    /// count twice; what stays on this Mac does not count.
    static func counts(_ name: String) -> Bool { name.hasPrefix("en") && name.dropFirst(2).allSatisfy(\.isNumber) && name.count > 2 }

    static func sums() -> Sums? {
        // The list with 64-bit sums; the ordinary one starts again after four gigabytes.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += size / 4
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &bytes, &size, nil, 0) == 0 else { return nil }
        var out = Sums(down: 0, up: 0), at = 0
        bytes.withUnsafeBytes { raw in
            while at + MemoryLayout<if_msghdr>.size <= size {
                let head = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
                guard head.ifm_msglen > 0 else { return }
                if Int32(head.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= size {
                    let m = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(m.ifm_index), &name) != nil, counts(String(cString: name)) {
                        out.down &+= m.ifm_data.ifi_ibytes; out.up &+= m.ifm_data.ifi_obytes
                    }
                }
                at += Int(head.ifm_msglen)
            }
        }
        return out
    }

    /// Bytes a second. Nil when a port went away in between, since then the sums are smaller.
    static func pace(from a: Sums, to b: Sums, seconds: Double) -> (down: Double, up: Double)? {
        guard seconds > 0.05, b.down >= a.down, b.up >= a.up else { return nil }
        return (Double(b.down - a.down) / seconds, Double(b.up - a.up) / seconds)
    }
}
