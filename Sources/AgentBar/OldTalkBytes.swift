import Foundation

/// Text as it is compared, byte by byte: small letters without accents, so that "priserne"
/// finds "Příšerně". Written for transcripts, which are gigabytes of mostly ASCII: sixteen
/// bytes at a time where they are plain, a table for the letters that are not.
enum OldTalkBytes {
    /// What each two-byte character (U+0080 to U+07FF) and the Latin block at U+1E00 become:
    /// a length and up to three bytes. An accent on its own becomes nothing.
    private static let table: [UInt8] = {
        var t = [UInt8](repeating: 0, count: (0x800 + 0x100) * 4)
        for slot in 0x80 ..< 0x900 {
            let cp = slot < 0x800 ? slot : 0x1E00 + slot - 0x800
            guard let u = Unicode.Scalar(UInt32(cp)) else { continue }
            let own = Array(String(Character(u)).utf8)
            var to = Array(SessionSwitch.fold(String(Character(u))).utf8)
            if to.count > own.count { to = own }
            if (0x300 ... 0x36F).contains(cp) { to = [] }
            t[slot * 4] = UInt8(to.count)
            for (i, b) in to.prefix(3).enumerated() { t[slot * 4 + 1 + i] = b }
        }
        return t
    }()

    /// Writes `n` bytes of `src` to `dst`, which has room for as many. How many came out.
    static func fold(_ src: UnsafePointer<UInt8>, _ n: Int, into dst: UnsafeMutablePointer<UInt8>) -> Int {
        table.withUnsafeBufferPointer { t in
            var i = 0, o = 0
            let a = SIMD16<UInt8>(repeating: 65), span = SIMD16<UInt8>(repeating: 25), bit = SIMD16<UInt8>(repeating: 32), none = SIMD16<UInt8>()
            while i < n {
                while i + 16 <= n {
                    let v = UnsafeRawPointer(src + i).loadUnaligned(as: SIMD16<UInt8>.self)
                    if v.max() >= 0x80 { break }
                    let low = v | none.replacing(with: bit, where: (v &- a) .<= span)
                    UnsafeMutableRawPointer(dst + o).storeBytes(of: low, as: SIMD16<UInt8>.self)
                    i += 16; o += 16
                }
                let end = min(n, i + 16)
                while i < end {
                    let b = src[i]
                    if b < 0x80 { dst[o] = b &- 65 <= 25 ? b | 32 : b; i += 1; o += 1; continue }
                    var slot = 0, len = 1
                    if b & 0xE0 == 0xC0, i + 1 < n { slot = Int(b & 0x1F) << 6 | Int(src[i + 1] & 0x3F); len = 2 }
                    else if b == 0xE1, i + 2 < n, (0xB8 ... 0xBB).contains(src[i + 1]) {
                        slot = 0x800 + (Int(src[i + 1]) - 0xB8) << 6 + Int(src[i + 2] & 0x3F); len = 3
                    }
                    if slot >= 0x80, slot < 0x900 {
                        for k in 0 ..< Int(t[slot * 4]) { dst[o] = t[slot * 4 + 1 + k]; o += 1 }
                    } else { for k in 0 ..< len { dst[o] = src[i + k]; o += 1 } }
                    i += len
                }
            }
            return o
        }
    }

    static func fold(_ s: String) -> [UInt8] {
        let a = Array(s.utf8)
        guard !a.isEmpty else { return [] }
        return [UInt8](unsafeUninitializedCapacity: a.count) { b, n in n = a.withUnsafeBufferPointer { fold($0.baseAddress!, a.count, into: b.baseAddress!) } }
    }

    /// The words of a search, folded.
    static func words(_ s: String) -> [[UInt8]] { LinkWords.split(s).map(fold).filter { !$0.isEmpty } }

    /// As it stands inside a string of JSON.
    static func escaped(_ w: [UInt8]) -> [UInt8] { w.flatMap { $0 == 34 || $0 == 92 ? [92, $0] : [$0] } }

    static func has(_ word: [UInt8], _ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        n >= word.count && memmem(p, n, word, word.count) != nil
    }

    static func hasAll(_ words: [[UInt8]], _ text: String) -> Bool {
        let f = fold(text)
        return f.withUnsafeBufferPointer { b in words.allSatisfy { w in b.baseAddress.map { has(w, $0, f.count) } ?? false } }
    }
}
