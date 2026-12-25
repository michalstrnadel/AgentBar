import AppKit
import ImageIO
import Testing
@testable import AgentBar

/// `agentbar show`: what an agent hands over is checked, redrawn, kept for a while and
/// answered. Temporary folders and a local server only.
@MainActor @Suite(.serialized) struct ShowTests {
    private func session(_ id: String, pid: Int = 0, cwd: String = "", ts: Int = 1_000) throws -> Session {
        let dir = temporaryFolder("row")
        let url = dir.appendingPathComponent(id + ".json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "tool", "project": "webshop", "cwd": cwd, "pid": pid, "ts": ts, "started": true]).write(to: url)
        return try #require(Session(fileURL: url))
    }

    private func image(_ w: Int, _ h: Int, noise: Bool = false) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if noise { let p = try #require(c.data); arc4random_buf(p, w * h * 4) }
        return try #require(c.makeImage())
    }

    private func encoded(_ i: CGImage, _ type: String = "public.png", _ props: [CFString: Any] = [:]) throws -> Data {
        let d = NSMutableData(), out = try #require(CGImageDestinationCreateWithData(d, type as CFString, 1, nil))
        CGImageDestinationAddImage(out, i, props as CFDictionary)
        try #require(CGImageDestinationFinalize(out))
        return d as Data
    }

    private func ask(_ more: [String: Any], id: String = "1-2", now: Date = Date()) -> Result<ShowRequest, ShowRequest.Refusal> {
        var o: [String: Any] = ["id": id, "ts": Int(now.timeIntervalSince1970), "pid": 7, "cwd": "/w", "kind": "picture"]
        o.merge(more) { _, b in b }
        return ShowRequest.parse(try! JSONSerialization.data(withJSONObject: o), id: id, now: now)
    }
    private func refused<T>(_ r: Result<T, ShowRequest.Refusal>) -> Bool { if case .failure = r { return true }; return false }

    // MARK: - The request

    @Test func aRequestIsCheckedFieldByField() throws {
        let page: [String: Any] = ["kind": "page", "port": 3000, "path": "/a?b", "width": 390, "height": 844]
        #expect(try ask(page).get().what == .page(port: 3000, path: "/a?b", width: 390, height: 844, full: false))
        for bad: [String: Any] in [["port": 80], ["port": 60_000], ["port": "3000"], ["port": true], ["path": "//x y"], ["path": "@evil.com/"], ["path": "x"],
                                   ["path": "/\\evil.com"], ["width": 100], ["height": 9_000], ["kind": "command"], ["ts": 5]] {
            #expect(refused(ask(page.merging(bad) { _, b in b })), "\(bad)")
        }
        #expect(refused(ShowRequest.parse(Data("[]".utf8), id: "1-2")))
        #expect(refused(ask([:], id: "../x")))
        #expect(!ShowRequest.validID("1-2/../3") && !ShowRequest.validID("1") && !ShowRequest.validID("-") && ShowRequest.validID("1766570000000-123"))
    }

    @Test func wordsArePlainAndCut() throws {
        let r = try ask(["title": "a\u{202E}b\u{1B}[31m\n c" + String(repeating: "x", count: 200), "note": 5]).get()
        #expect(r.title.hasPrefix("ab[31m cx") && r.title.count == ShowRequest.titleLimit)
        #expect(r.note == "")
    }

    @Test func aPathNeverBecomesAnotherHost() {
        #expect(ShowRequest.pageURL(port: 3000, path: "//evil.com/x")?.host == "localhost")
        #expect(ShowRequest.pageURL(port: 3000, path: ":80@evil.com") == nil)
        for bad in ["http://evil.com:3000/", "https://localhost:3000/", "http://localhost:3001/", "http://localhost/", "http://a@localhost:3000/",
                    "http://localhost.evil.com:3000/", "http://10.0.0.1:3000/", "file:///etc/passwd"] {
            #expect(!ShowRequest.isPage(URL(string: bad), port: 3000), "\(bad)")
        }
        #expect(ShowRequest.isPage(URL(string: "http://127.0.0.1:3000/x"), port: 3000) && ShowRequest.isPage(URL(string: "http://[::1]:3000/"), port: 3000))
        #expect(ShowPage.refusal(for: URL(string: "about:srcdoc"), mainFrame: false, port: 3000) == nil)
        #expect(ShowPage.refusal(for: URL(string: "about:blank"), mainFrame: true, port: 3000) != nil)
    }

    @Test func theNearestAgentAskedNotTheOneItsEnvironmentNames() throws {
        let outer = try session("outer", pid: 100, cwd: "/w"), inner = try session("inner", pid: 200, cwd: "/w"), deep = try session("deep", cwd: "/w/app")
        let parents: [Int32: Int32] = [7: 300, 300: 200, 200: 100, 100: 1]
        var r = try ask(["session": "outer", "cwd": "/w/app/src"]).get()
        #expect(ShowRequest.owner(r, sessions: [outer, inner, deep], parent: { parents[$0] })?.id == "inner")
        #expect(ShowRequest.owner(r, sessions: [outer, inner, deep], parent: { _ in nil })?.id == "outer")
        r.session = ""
        #expect(ShowRequest.owner(r, sessions: [outer, inner, deep], parent: { _ in nil })?.id == "deep")
        r.cwd = "/elsewhere"
        #expect(ShowRequest.owner(r, sessions: [outer, inner, deep], parent: { _ in nil }) == nil)
    }

    // MARK: - Files

    @Test func onlyARegularFileOfOnesOwnIsRead() throws {
        let d = temporaryFolder("own"), f = d.appendingPathComponent("a"), l = d.appendingPathComponent("l"), h = d.appendingPathComponent("h"), p = d.appendingPathComponent("p")
        try Data("hello".utf8).write(to: f)
        #expect(OwnFile.read(f, limit: 5) == Data("hello".utf8))
        #expect(OwnFile.read(f, limit: 4) == nil)
        try FileManager.default.createSymbolicLink(at: l, withDestinationURL: f)
        #expect(OwnFile.read(l, limit: 99) == nil)
        #expect(mkfifo(p.path, 0o600) == 0 && OwnFile.read(p, limit: 99) == nil && OwnFile.read(d, limit: 99) == nil)
        #expect(link(f.path, h.path) == 0 && OwnFile.read(h, limit: 99) == nil)
        #expect(!OwnFile.folder(l))
    }

    @Test func aPictureComesOutNewAndWithoutItsPast() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50.08, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any],
                                    kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret-comment"] as [CFString: Any],
                                    kCGImagePropertyOrientation: 6]
        let raw = try encoded(image(60, 40), "public.jpeg", gps) + Data("trailing-secret".utf8)
        let before = try #require(CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(raw as CFData, nil)!, 0, nil) as? [CFString: Any])
        #expect(before[kCGImagePropertyGPSDictionary] != nil)
        let m = try ShowPicture.make(from: raw).get()
        // Turned upright, so its sides change places.
        #expect(m.width == 40 && m.height == 60 && m.ext == "png")
        let after = try #require(CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(m.data as CFData, nil)!, 0, nil) as? [CFString: Any])
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect(m.data.range(of: Data("secret".utf8)) == nil)
        #expect(!refused(ShowPicture.make(from: try encoded(image(30, 30), "public.heic"))))
    }

    @Test func whatIsNoPictureIsRefused() throws {
        let png = try encoded(image(400, 400, noise: true))
        #expect(refused(ShowPicture.make(from: Data())) && refused(ShowPicture.make(from: Data("<svg/>".utf8))))
        #expect(refused(ShowPicture.make(from: png.prefix(png.count / 2))))
        for type in ["public.jpeg", "public.heic"] {
            let half = try encoded(image(400, 400, noise: true), type)
            #expect(refused(ShowPicture.make(from: half.prefix(half.count / 2))), "\(type)")
        }
        // A real 1 x 1 WebP, whole and then without its last bytes.
        let webp = try #require(Data(base64Encoded: "UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoBAAEAAwA0JaQAA3AA/vuUAAA="))
        #expect(!refused(ShowPicture.make(from: webp)) && refused(ShowPicture.make(from: webp.dropLast(6))))
        for type in ["com.compuserve.gif", "public.tiff"] {
            let other = try encoded(image(9, 9), type)
            #expect(refused(ShowPicture.make(from: other)), "\(type)")
        }
        // A head that promises 50 000 x 50 000 pixels.
        var bomb = try encoded(image(9, 9))
        bomb.replaceSubrange(16..<24, with: [0, 0, 0xC3, 0x50, 0, 0, 0xC3, 0x50])
        #expect(refused(ShowPicture.make(from: bomb)))
    }

    @Test func aBigPictureIsMadeSmallEnough() throws {
        let m = try ShowPicture.make(from: image(5_000, 3_000, noise: true)).get()
        #expect(m.width * m.height <= ShowPicture.keepPixels && m.ext == "jpg" && m.data.count <= ShowPicture.sharp * 2)
        #expect(ShowPicture.fitted(1_000, 40_000).1 == ShowPicture.keepSide)
    }

    // MARK: - Keeping

    private func show(_ id: String = ShowStore.newID(), ts: Double = Date().timeIntervalSince1970, session: String? = nil) -> LinkShow {
        LinkShow(id: id, ts: ts, title: "t", note: "", session: session, width: 1, height: 1)
    }

    @Test func fortyAreKeptForAWeek() async throws {
        let dir = temporaryFolder("shows"), s = ShowStore(dir: dir), made = ShowPicture.Made(data: Data([1, 2, 3]), ext: "png", width: 1, height: 1)
        var told = 0
        s.onChange = {}; s.onShown = { _ in told += 1 }
        let now = Date().timeIntervalSince1970
        for i in 0..<45 { s.add(show(ts: now - 100 + Double(i), session: i == 44 ? "a" : nil), made) { _ in } }
        #expect(await eventually { told == 45 })
        #expect(s.shows.count == 40 && s.last(session: "a") != nil && s.shows[0].ts > s.shows[39].ts)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 80)
        // The next run finds them, and takes away what does not belong.
        try Data("x".utf8).write(to: dir.appendingPathComponent("stray.png"))
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent(ShowStore.newID() + ".json").path, withDestinationPath: "/etc/passwd")
        let again = ShowStore(dir: dir)
        again.onChange = {}
        again.load()
        #expect(again.shows == s.shows)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 80)
        again.prune(now: Date(timeIntervalSince1970: now + 8 * 86_400))
        #expect(again.shows.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
    }

    @Test func thePhoneGetsItInPiecesThatFit() async {
        let data = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0) }), pieces = ShowStore.pieces("x", data)
        #expect(pieces.count == 3 && pieces.filter(\.done).count == 1 && pieces.last?.done == true)
        #expect(pieces.compactMap(\.chunk).reduce(Data(), +) == data)
        #expect(pieces.allSatisfy { LinkProtocol.encode(MacMessage.picture($0)).count < LinkFrames.limit / 2 })
        var got: [LinkPicture] = []
        ShowStore(dir: temporaryFolder("none")).pieces(of: "../../../etc/passwd") { got += $0 }
        #expect(got.count == 1 && got[0].done && got[0].error != nil && got[0].chunk == nil)
    }

    // MARK: - The whole way

    private func inbox(_ ports: [String: [Int]] = [:]) -> ShowInbox {
        let s = ShowStore(dir: temporaryFolder("inbox"))
        s.onChange = {}
        let i = ShowInbox(store: s)
        // The main queue is shared with the whole suite, and WebKit answers there.
        i.patience = 90
        i.sessions = { [] }
        i.ports = { _, done in done(ports) }
        i.start()
        return i
    }

    private func drop(_ i: ShowInbox, _ n: Int, _ more: [String: Any], bytes: Data? = nil) async throws -> [String: Any] {
        let id = "\(n)-1", f = { (e: String) in i.dir.appendingPathComponent(id + "." + e) }
        if let bytes { try bytes.write(to: f("img")) }
        var o: [String: Any] = ["id": id, "ts": Int(Date().timeIntervalSince1970), "pid": 0, "cwd": "/w/shop", "kind": "picture"]
        o.merge(more) { _, b in b }
        try JSONSerialization.data(withJSONObject: o).write(to: f("json"), options: .atomic)
        #expect(await eventually(120) { FileManager.default.fileExists(atPath: f("out").path) })
        // Nothing of the request stays.
        #expect(await eventually { !["json", "now", "img"].contains { FileManager.default.fileExists(atPath: f($0).path) } })
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f("out"))) as? [String: Any])
    }

    @Test func aPictureGoesTheWholeWay() async throws {
        let i = inbox(), png = try encoded(image(20, 10))
        defer { i.stop() }
        let ok = try await drop(i, 1, ["title": "Result"], bytes: png)
        #expect(ok["ok"] as? Bool == true && ok["id"] as? String == i.store.shows.first?.id)
        #expect(i.store.shows.first?.title == "Result" && i.store.shows.first?.project == "shop" && i.store.shows.first?.port == nil)
        #expect(try await drop(i, 2, [:], bytes: Data("no".utf8))["ok"] as? Bool == false)
        #expect(try await drop(i, 3, [:])["ok"] as? Bool == false)
        // A link in place of the bytes.
        try FileManager.default.createSymbolicLink(atPath: i.dir.appendingPathComponent("4-1.img").path, withDestinationPath: "/etc/passwd")
        #expect(try await drop(i, 4, [:])["ok"] as? Bool == false)
        #expect(try await drop(i, 5, ["ts": 1])["ok"] as? Bool == false)
        #expect(i.store.shows.count == 1)
    }

    /// The real command and the real inbox, so the two agree on the folder and the fields.
    @Test(.enabled(if: ShowTests.node != nil)) func theCommandAndTheAppAgree() async throws {
        let home = temporaryFolder("cli"), i = ShowInbox(store: ShowStore(dir: home.appendingPathComponent("shows"))), file = home.appendingPathComponent("shot.png")
        i.store.onChange = {}
        i.patience = 90
        i.sessions = { [] }
        i.start()
        defer { i.stop() }
        try encoded(image(20, 10)).write(to: file)
        let cli = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../Scripts/cli/agentbar").standardizedFileURL.path
        func run(_ args: [String]) async throws -> Int32 {
            let p = Process()
            p.executableURL = ShowTests.node
            p.arguments = [cli, "show"] + args
            p.environment = ["HOME": home.path, "AGENTBAR_HOME": home.path, "PATH": "/usr/bin:/bin", "AGENTBAR_SHOW_CLAIM_MS": "30000"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run()
            #expect(await eventually(120) { !p.isRunning })
            return p.terminationStatus
        }
        #expect(try await run([file.path, "--title", "Cart", "--note", "Dark"]) == 0)
        #expect(i.store.shows.map(\.title) == ["Cart"] && i.store.shows.first?.note == "Dark" && i.store.shows.first?.width == 20)
        let page = try await LocalPage { _ in LocalPage.html("<title>Home</title>") }
        i.ports = { _, done in done(["s": [page.port]]) }
        #expect(try await run([String(page.port), "--size", "phone"]) == 0)
        #expect(i.store.shows.first?.title == "Home")
        i.ports = { _, done in done([:]) }
        #expect(try await run([String(page.port)]) == 1)
    }
    private static let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }

    private func pixel(_ i: ShowInbox, _ x: Int, _ y: Int) throws -> [Int] {
        let id = try #require(i.store.shows.first?.id), file = try #require(i.store.file(id)), rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: file)))
        let c = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    @Test func aPageIsDrawnAfterItsEntrance() async throws {
        // It fades in by animation frames and by CSS; hidden, it would stay white.
        let page = try await LocalPage { _ in LocalPage.html("""
        <!doctype html><title>Checkout</title><body style="margin:0;background:#fff">
        <div id=a style="height:200px;background:#00f;opacity:0"></div><div style="height:200px;background:#0a0;animation:f 9s both"></div><div style="height:1200px"></div>
        <style>@keyframes f{from{opacity:0}to{opacity:1}}</style><script>requestAnimationFrame(()=>{a.style.opacity=1})</script>
        """) }
        let i = inbox(["s": [page.port]])
        defer { i.stop() }
        let r = try await drop(i, 1, ["kind": "page", "port": page.port, "path": "/x?y=1", "width": 400, "height": 500, "full": true])
        #expect(r["ok"] as? Bool == true, "\(r)")
        let s = try #require(i.store.shows.first)
        #expect(s.title == "Checkout" && s.port == page.port && s.height == s.width * 4)
        let unit = s.width / 400
        let blue = try pixel(i, 50 * unit, 100 * unit), green = try pixel(i, 50 * unit, 300 * unit)
        #expect(blue[2] > 240 && blue[0] < 20, "\(blue)")
        #expect(green[1] > 150 && green[0] < 20, "\(green)")
        #expect(page.asked.first?.hasPrefix("GET /x?y=1 ") == true)
    }

    @Test func aPageThatLeavesIsRefusedAndNothingIsFetched() async throws {
        let other = try await LocalPage { _ in LocalPage.html("elsewhere") }
        let to = "http://localhost:\(other.port)/"
        let page = try await LocalPage { head in
            if head.hasPrefix("GET /away ") { return LocalPage.html("", status: "302 Found", extra: "Location: \(to)\r\n") }
            if head.hasPrefix("GET /script ") { return LocalPage.html("<script>location.href='\(to)'</script>") }
            if head.hasPrefix("GET /near ") { return LocalPage.html("", status: "302 Found", extra: "Location: /\r\n") }
            if head.hasPrefix("GET /frame ") { return LocalPage.html("<iframe src='\(to)'></iframe>") }
            if head.hasPrefix("GET /missing ") { return LocalPage.html("no", status: "404 Not Found") }
            return LocalPage.html("home")
        }
        let i = inbox(["s": [page.port]])
        defer { i.stop() }
        func go(_ n: Int, _ path: String, port: Int? = nil) async throws -> (Bool, String) {
            let r = try await drop(i, n, ["kind": "page", "port": port ?? page.port, "path": path, "width": 300, "height": 300])
            return (r["ok"] as? Bool ?? false, r["text"] as? String ?? "")
        }
        #expect(try await go(1, "/away") == (false, "The page leads to localhost:\(other.port). Only localhost:\(page.port) can be shown"))
        #expect(try await go(2, "/script").0 == false)
        #expect(try await go(3, "/near").0)
        #expect(try await go(4, "/frame").0)
        #expect(try await go(5, "/missing") == (false, "The page answered 404, so it was not shown"))
        #expect(try await go(6, "/", port: other.port) == (false, "No agent on this Mac serves localhost:\(other.port)"))
        #expect(other.asked.isEmpty)
        #expect(i.store.shows.count == 2)
    }

    @Test func aPageThatNeverAnswersIsGivenUp() async throws {
        let page = try await LocalPage { _ in Thread.sleep(forTimeInterval: 3); return "" }
        let p = ShowPage(port: page.port, path: "/", width: 300, height: 300, full: false)
        p.loadLimit = 0.6
        var out: Result<ShowPage.Shot, ShowRequest.Refusal>?
        p.take { out = $0 }
        #expect(await eventually(30) { out != nil })
        #expect(out.map(refused) == true)
    }

    @Test func aLoopIsSlowedDown() async throws {
        let i = inbox()
        defer { i.stop() }
        i.stop()
        for n in 1...30 {
            try JSONSerialization.data(withJSONObject: ["id": "\(n)-1", "ts": Int(Date().timeIntervalSince1970), "kind": "picture"]).write(to: i.dir.appendingPathComponent("\(n)-1.json"))
        }
        i.sweep()
        #expect(await eventually { (try? FileManager.default.contentsOfDirectory(atPath: i.dir.path).filter { $0.hasSuffix(".out") }.count) == 30 })
        #expect(i.store.shows.isEmpty)
    }

    @Test func theRowOffersTheLastPicture() async throws {
        let store = ShowStore(dir: temporaryFolder("menu"))
        store.onChange = {}
        let s = try session("s1")
        #expect(ShowMenu.item(for: s, store: store) == nil)
        store.add(show(session: "s1"), .init(data: Data([1]), ext: "png", width: 1, height: 1)) { _ in }
        #expect(await eventually { ShowMenu.item(for: s, store: store) != nil })
        #expect(ShowMenu.item(for: s, store: store)?.title == "Open Last Picture")
    }
}
