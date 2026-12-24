import Darwin
import Foundation
import Testing
@testable import AgentBar

/// Which session started which dev server. The process tree here exists only in
/// the test: `parent` is a table, not the kernel.
@Suite struct AgentPortsTests {
    private typealias L = AgentPorts.Listener
    private typealias O = AgentPorts.Owner

    /// claude(100) ▸ zsh(110) ▸ node(120, :5173); codex(200) ▸ vite(210, :3000)
    private let tree: [Int32: Int32] = [100: 50, 110: 100, 120: 110, 200: 50, 210: 200, 50: 1]
    private var parent: (Int32) -> Int32? { { tree[$0] } }

    @Test func aServerBelongsToTheAgentAboveIt() {
        let got = AgentPorts.match(
            listeners: [L(pid: 120, port: 5173, cwd: "/w/shop"), L(pid: 210, port: 3000, cwd: "/w/api")],
            owners: [O(id: "a", pid: 100, cwd: "/w/shop", ts: 1), O(id: "b", pid: 200, cwd: "/w/api", ts: 1)],
            parent: parent)
        #expect(got == ["a": [5173], "b": [3000]])
    }

    /// Running in a project is enough to show a server, not to change things through it.
    @Test func startedByIsMoreThanRunningIn() {
        let both = [L(pid: 120, port: 5173, cwd: "/w/shop"), L(pid: 900, port: 8888, cwd: "/w/shop"), L(pid: 120, port: 9222, cwd: "/w/shop")]
        let owners = [O(id: "a", pid: 100, cwd: "/w/shop", ts: 1)]
        #expect(AgentPorts.match(listeners: both, owners: owners, parent: parent) == ["a": [5173, 8888]])
        #expect(AgentPorts.match(listeners: both, owners: owners, parent: parent, byFolder: false) == ["a": [5173]])
    }

    /// Ancestry beats a directory: a server under one agent, in another's project,
    /// is the first agent's.
    @Test func ancestryWinsOverDirectory() {
        let got = AgentPorts.match(
            listeners: [L(pid: 120, port: 5173, cwd: "/w/api")],
            owners: [O(id: "a", pid: 100, cwd: "/w/shop", ts: 1), O(id: "b", pid: 200, cwd: "/w/api", ts: 9)],
            parent: parent)
        #expect(got == ["a": [5173]])
    }

    /// A detached server (reparented to launchd) is matched by where it runs, and
    /// the deepest project wins.
    @Test func aDetachedServerIsMatchedByItsDirectory() {
        let got = AgentPorts.match(
            listeners: [L(pid: 900, port: 8080, cwd: "/w/mono/web/app")],
            owners: [O(id: "outer", pid: 100, cwd: "/w/mono", ts: 9), O(id: "inner", pid: 200, cwd: "/w/mono/web", ts: 1)],
            parent: { _ in 1 })
        #expect(got == ["inner": [8080]])
    }

    @Test func aDirectoryTieGoesToTheNewestSession() {
        let got = AgentPorts.match(
            listeners: [L(pid: 900, port: 8080, cwd: "/w/shop")],
            owners: [O(id: "old", pid: 100, cwd: "/w/shop", ts: 1), O(id: "new", pid: 200, cwd: "/w/shop/", ts: 5)],
            parent: { _ in 1 })
        #expect(got == ["new": [8080]])
    }

    /// A sibling folder that shares a prefix is not inside the project.
    @Test func aPrefixIsNotAFolder() {
        let got = AgentPorts.match(listeners: [L(pid: 900, port: 8080, cwd: "/w/shop-admin")],
                                   owners: [O(id: "a", pid: 0, cwd: "/w/shop", ts: 1)], parent: { _ in 1 })
        #expect(got.isEmpty)
    }

    /// A session opened in the home folder (or /) holds everything, so claims nothing.
    @Test func homeAndRootClaimNothing() {
        let got = AgentPorts.match(listeners: [L(pid: 900, port: 8080, cwd: NSHomeDirectory() + "/x"),
                                               L(pid: 901, port: 8081, cwd: "/tmp")],
                                   owners: [O(id: "h", pid: 0, cwd: NSHomeDirectory(), ts: 1),
                                            O(id: "r", pid: 0, cwd: "/", ts: 1)],
                                   parent: { _ in 1 })
        #expect(got.isEmpty)
    }

    /// The agent's own socket, privileged ports, the ephemeral range and excluded
    /// pids (AgentBar) are not dev servers.
    @Test func whatIsNotADevServer() {
        let got = AgentPorts.match(
            listeners: [L(pid: 100, port: 4096, cwd: nil), L(pid: 120, port: 80, cwd: nil),
                        L(pid: 120, port: 52_311, cwd: nil), L(pid: 110, port: 6006, cwd: nil)],
            owners: [O(id: "a", pid: 100, cwd: "/w/shop", ts: 1)],
            parent: parent, exclude: [110])
        #expect(got.isEmpty)
    }

    @Test func portsAreSortedAndUnique() {
        let got = AgentPorts.match(
            listeners: [L(pid: 120, port: 5173, cwd: nil), L(pid: 110, port: 3000, cwd: nil), L(pid: 120, port: 5173, cwd: nil)],
            owners: [O(id: "a", pid: 100, cwd: "", ts: 1)], parent: parent)
        #expect(got == ["a": [3000, 5173]])
    }

    /// A corrupt parent relation (a loop) ends the walk instead of hanging it.
    @Test func aLoopInTheTreeEnds() {
        let got = AgentPorts.match(listeners: [L(pid: 7, port: 5000, cwd: nil)],
                                   owners: [O(id: "a", pid: 100, cwd: "", ts: 1)],
                                   parent: { $0 == 7 ? 8 : 7 })
        #expect(got.isEmpty)
    }

    @Test func labelShowsOnePortAndCountsTheRest() {
        #expect(AgentPorts.label([]) == nil)
        #expect(AgentPorts.label([5173]) == "localhost:5173")
        #expect(AgentPorts.label([3000, 5173, 8080]) == "localhost:3000 +2")
    }

    @Test func urlIsLoopbackOnly() {
        #expect(AgentPorts.url(5173)?.absoluteString == "http://localhost:5173")
        #expect(AgentPorts.url(22) == nil)
        #expect(AgentPorts.url(60_000) == nil)
    }

    /// The live table: a socket this test opens is found, with this process as its
    /// owner and a working directory.
    @Test func theKernelTableFindsAListenerOpenedHere() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var port = 0
        for candidate in 30_000..<30_200 {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(candidate).bigEndian)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bound == 0 { port = candidate; break }
        }
        try #require(port > 0)
        try #require(listen(fd, 1) == 0)
        let found = ListeningSockets.scan().first { $0.pid == getpid() && $0.port == port }
        #expect(found != nil)
        #expect(found?.cwd?.isEmpty == false)
        #expect(ListeningSockets.parentTable()[getpid()] == getppid())
    }
}
