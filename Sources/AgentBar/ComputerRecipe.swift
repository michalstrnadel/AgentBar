import CryptoKit
import Foundation

/// The image's recipe, `Scripts/computer/`, which ships inside the app. Its version is
/// what is in it: a changed recipe is a new image, and the old one goes.
struct ComputerRecipe: Equatable {
    static let repository = "agentbar-computer"
    static let files = ["Dockerfile", "browser.json", "computer-desk", "computer-fence", "openbox.xml"]
    /// Measured on 2026-12-24, arm64; what the person agrees to in Settings.
    static let download = "about 320 MB"
    static let onDisk = "about 1.2 GB"

    var folder: URL
    var version: String
    var tag: String { Self.repository + ":" + version }

    init?(folder: URL) {
        var h = SHA256()
        for f in Self.files {
            guard let d = try? Data(contentsOf: folder.appendingPathComponent(f)) else { return nil }
            h.update(data: Data((f + "\n\(d.count)\n").utf8))
            h.update(data: d)
        }
        self.folder = folder
        version = Self.hex(Data(h.finalize()), 12, hashed: true)
    }

    static var bundled: ComputerRecipe? {
        Bundle.main.resourceURL.flatMap { ComputerRecipe(folder: $0.appendingPathComponent("computer", isDirectory: true)) }
    }

    static func hex(_ d: Data, _ n: Int, hashed: Bool = false) -> String {
        String((hashed ? d : Data(SHA256.hash(data: d))).map { String(format: "%02x", $0) }.joined().prefix(n))
    }
}

/// How far a first build is, from what the engine prints, in words for a person.
struct ComputerProgress {
    private var total = 0.0
    private var got = 0.0
    private var unpacked = 0, packages = 0
    private(set) var note = "Setting up for the first time"

    /// True when the note changed.
    mutating func read(_ raw: String) -> Bool {
        // "#7 41.3 Get:112 http://deb.debian.org/debian trixie/main arm64 chromium arm64 143.0 [71.2 MB]"
        var w = raw.split(separator: " ").map(String.init)
        if w.first?.hasPrefix("#") == true { w.removeFirst() }
        if let f = w.first, Double(f) != nil { w.removeFirst() }
        let before = note
        if w.starts(with: ["Need", "to", "get"]), w.count > 4 {
            total = Self.megabytes(w[3], w[4]) ?? 0
            got = 0
        } else if let f = w.first, f.hasPrefix("Get:"), total > 0, w.count > 3, w[w.count - 2].hasPrefix("["), w[w.count - 1].hasSuffix("]") {
            got += Self.megabytes(String(w[w.count - 2].dropFirst()), String(w[w.count - 1].dropLast())) ?? 0
            // In tens: each change is sent to the phone.
            let shown = min(Int(got / 10) * 10, Int(total))
            note = "Downloading, \(shown) of \(Int(total)) MB"
        } else if w.count > 3, w[1] == "upgraded," || w[1] == "upgraded", w[3] == "newly" {
            packages = Int(w[2]) ?? 0
        } else if w.starts(with: ["Setting", "up"]), packages > 0 {
            unpacked += 1
            note = "Installing, \(min(99, unpacked * 100 / packages / 10 * 10)) %"
        } else if raw.contains("exporting to image") || raw.contains("exporting to oci") {
            note = "Almost ready"
        }
        return note != before
    }

    static func megabytes(_ n: String, _ unit: String) -> Double? {
        guard let v = Double(n.replacingOccurrences(of: ",", with: "")) else { return nil }
        switch unit { case "MB": return v; case "kB": return v / 1000; case "B": return v / 1_000_000; case "GB": return v * 1000; default: return nil }
    }
}
