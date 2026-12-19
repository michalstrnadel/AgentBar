import Foundation
import Testing
@testable import AgentBar

/// The app, the hooks and the CLI each carry the brand names; a rename that misses
/// one of them would split the state root in two. This keeps the three in step.
@Suite struct BrandTests {
    @Test func hooksAndCLIAgreeWithTheApp() throws {
        let hooks = try String(contentsOfFile: "Scripts/hooks/brand.js", encoding: .utf8)
        let cli = try String(contentsOfFile: "Scripts/cli/agentbar", encoding: .utf8)
        for (key, value) in [("dataDir", Brand.dataDirName), ("homeVariable", Brand.homeVariable),
                             ("urlScheme", Brand.urlScheme), ("cli", Brand.cliName)] {
            #expect(hooks.contains("\(key): \"\(value)\""), "brand.js \(key) ≠ \(value)")
            #expect(cli.contains("\(key): \"\(value)\""), "CLI BRAND.\(key) ≠ \(value)")
        }
    }

    @Test func theStateRootAndTheSchemeComeFromTheBrand() {
        let home = URL(fileURLWithPath: "/tmp/brand-test-home", isDirectory: true)
        #expect(AgentBarHome.root(home: home).lastPathComponent == Brand.dataDirName)
        #expect(URLCommands.scheme == Brand.urlScheme)
    }
}
