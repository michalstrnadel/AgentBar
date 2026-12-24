import Foundation
import Testing
@testable import AgentBar

/// A real public link through the real `cloudflared`, to one made-up page
/// (`Scripts/share-test.sh`). Off in an ordinary run, and only in a state folder of its own.
/// Nothing is ever sent to an address: a limited page is only looked at from outside.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_SHARE_TEST"] == "1" && AgentBarHome.isSandbox))
struct PageShareLiveTests {
    private static let env = ProcessInfo.processInfo.environment
    private static let words = "A made-up page, shared for a moment"

    /// The link, asked for the way a browser opens a page. Nil when nothing answered.
    private func visit(_ url: String, page: Bool = true) async -> (status: Int, text: String)? {
        var r = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        if page { r.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest") }
        guard let (d, a) = try? await URLSession(configuration: .ephemeral).data(for: r) else { return nil }
        return ((a as! HTTPURLResponse).statusCode, String(decoding: d, as: UTF8.self))
    }
    /// Until the page is there; how long that took after the Mac said the link works.
    private func comes(_ url: String) async -> Double? {
        let t = Date()
        while Date().timeIntervalSince(t) < 45 {
            if let r = await visit(url, page: false), r.status == 200, r.text.contains(Self.words) { return Date().timeIntervalSince(t) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
    private func note(_ s: String) { print("LIVE  " + s) }
    private func running(_ folder: URL) -> Bool {
        let r = WorkDiff.run("/usr/bin/pgrep", ["-f", folder.path], in: "/tmp", timeout: 5) ?? ""
        return !r.isEmpty
    }

    @MainActor private func bench(_ tool: String?) async throws -> (PageShare, LocalPage, URL, () -> [[String: Any]]) {
        let page = try await LocalPage { _ in LocalPage.html("<!doctype html><title>Shared</title><h1>\(Self.words)</h1>") }
        let folder = temporaryFolder("share-live"), s = PageShare(folder: folder)
        final class Rows { var all: [[String: Any]] = [] }
        let rows = Rows()
        s.isAllowed = { true }; s.isPaused = { false }; s.onChange = {}
        s.owner = { $0 == page.port ? .init(session: "live", project: "made-up", cwd: "/tmp") : nil }
        s.record = { r, _ in rows.all.append(r) }
        if let tool { s.tool.places = [tool] }
        return (s, page, folder, { rows.all })
    }

    @Test @MainActor func anyoneWithTheLinkUntilItIsStopped() async throws {
        let (s, page, folder, rows) = try await bench(nil)
        defer { s.endAll("the test ended"); page.stop() }
        let t = Date()
        let r: (Bool, String) = await withCheckedContinuation { k in s.share(port: page.port, minutes: 5, mails: [], via: "phone") { k.resume(returning: ($0, $1)) } }
        note("opening: \(r) after \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
        #expect(r.0)
        let url = try #require(s.shares.first?.url)
        #expect(url.hasSuffix(".trycloudflare.com") && s.shares.first?.people == nil)
        let took = await comes(url)
        note("the page is there from outside after \(took.map { String(format: "%.1f s more", $0) } ?? "never")")
        #expect(took != nil)
        // Looked at by something that is no browser: not counted. By a browser: once each.
        #expect(s.shares.first?.opened == 0)
        #expect(await visit(url)?.status == 200)
        #expect(await visit(url)?.status == 200)
        #expect(await eventually { s.shares.first?.opened == 2 && s.shares.first?.lastOpened != nil })
        #expect(await visit(url + "/__open-in-editor?file=x")?.status == 403)
        #expect(page.asked.allSatisfy { $0.contains("Host: localhost:\(page.port)") && !$0.lowercased().contains("cf-connecting-ip") && !$0.lowercased().contains("x-forwarded-for") })
        #expect(s.unshare(port: page.port, via: "phone") && s.shares.isEmpty)
        let asked = page.asked.count, after = await visit(url)
        note("right after Stop: \(after.map { "\($0.status)" } ?? "no answer")")
        #expect(after?.text.contains(Self.words) != true)
        #expect(await eventually(6) { !running(folder) })
        let later = await visit(url)
        note("later: \(later.map { "\($0.status)" } ?? "no answer")")
        #expect(later?.status != 200 && page.asked.count == asked)
        #expect(rows().map { $0["change"] as? String } == ["started", "ended"] && rows().last?["why"] as? String == "you stopped it")
        #expect(!rows().description.contains("trycloudflare"))
    }

    /// The shortest there is, waited for: five minutes.
    @Test(.enabled(if: env["AGENTBAR_SHARE_WAIT"] == "1")) @MainActor func itsTimeRunsOut() async throws {
        let (s, page, folder, rows) = try await bench(nil)
        defer { s.endAll("the test ended"); page.stop() }
        let r: (Bool, String) = await withCheckedContinuation { k in s.share(port: page.port, minutes: 5, mails: [], via: "phone") { k.resume(returning: ($0, $1)) } }
        note("opening for its whole time: \(r)")
        #expect(r.0)
        let l = try #require(s.shares.first)
        #expect(await comes(l.url) != nil)
        // Left alone for longer each time: a link nobody looked at for a while still works.
        for left in [285.0, 240, 150, 12] {
            try await Task.sleep(for: .seconds(max(0, l.until - Date().timeIntervalSince1970 - left)))
            let r = await visit(l.url)
            note("\(Int(left)) s before its end: \(r.map { "\($0.status)" } ?? "no answer")\(r?.text.contains(Self.words) == true ? "" : ", " + (r?.text.prefix(300) ?? ""))")
            #expect(r?.status == 200)
        }
        #expect(await eventually(20) { s.shares.isEmpty })
        note("ended \(String(format: "%.1f", Date().timeIntervalSince1970 - l.until)) s after its time")
        #expect(await visit(l.url)?.text.contains(Self.words) != true)
        #expect(await eventually(6) { !running(folder) })
        #expect(rows().last?["why"] as? String == "its time was up")
    }

    /// With one that can limit a page: nobody who has not proved an address gets to it.
    @Test(.enabled(if: env["AGENTBAR_SHARE_TOOL"] != nil)) @MainActor func onlyWhoWasNamed() async throws {
        let (s, page, folder, rows) = try await bench(Self.env["AGENTBAR_SHARE_TOOL"])
        defer { s.endAll("the test ended"); page.stop() }
        let r: (Bool, String) = await withCheckedContinuation { k in
            s.share(port: page.port, minutes: 5, mails: ["nobody@example.com"], via: "phone") { k.resume(returning: ($0, $1)) } }
        note("limited: \(r)")
        #expect(r.0)
        let l = try #require(s.shares.first)
        #expect(l.people == 1)
        var seen: (status: Int, text: String)?
        for _ in 0..<40 { seen = await visit(l.url); if let seen, seen.status < 500 { break }; try await Task.sleep(for: .seconds(1)) }
        let title = seen?.text.range(of: "<title>[^<]*", options: .regularExpression).map { String(seen!.text[$0].dropFirst(7)) } ?? ""
        note("a stranger gets \(seen?.status ?? 0), \"\(title)\"")
        #expect(seen != nil && seen?.text.contains(Self.words) == false)
        #expect(page.asked.isEmpty && s.shares.first?.opened == 0)
        #expect(s.unshare(port: page.port, via: "phone"))
        #expect(await eventually(6) { !running(folder) })
        #expect(rows().first?["limited"] as? Bool == true && !rows().description.contains("example.com"))
    }
}
