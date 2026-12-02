// Replay GIF for the README: the made-up turn in `ReplayDemo` played as a 16:9
// looping GIF, every frame from the same `ReplayRenderer` the window draws.
// Offscreen — no window, no app, nothing of this Mac's own sessions in a frame.
//
// Build & run (from repo root):
//   D=$(mktemp -d)
//   swiftc -O -parse-as-library -target arm64-apple-macos12.0 \
//     $(find Sources/AgentBar -name "*.swift" ! -name "main.swift") \
//     Scripts/dev/replay-gif.swift -o "$D/replay-gif"
//   AGENTBAR_HOME="$D/home" "$D/replay-gif" docs/assets/replay.gif
//   AGENTBAR_HOME="$D/home" "$D/replay-gif" "$D/replay-tall.gif" tall   # 9:16
import AppKit

@main
enum ReplayGIF {
    /// What a README image may weigh.
    static let budget = 6_000_000

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "docs/assets/replay.gif")
        let aspect = args.count > 2 ? ReplayExport.Aspect(rawValue: args[2]) ?? .wide : .wide
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        // The demo's project and words are nobody's, so they stay in.
        let replay = ReplayDemo.replay(named: true)
        do {
            let plan = try ReplayExport.writeGIF(replay, to: out, aspect: aspect, budget: budget)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
            let size = plan.pixels(aspect)
            print(String(format: "%@ — %.0f×%.0f, %.1f fps, %.1f s, %.2f MB", out.path, size.width, size.height,
                         plan.fps, replay.duration, Double(bytes) / 1_000_000))
        } catch {
            FileHandle.standardError.write(Data("replay-gif: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
