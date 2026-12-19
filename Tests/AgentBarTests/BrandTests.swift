import XCTest
@testable import AgentBar

/// The app, the hooks and the CLI each carry the brand names; a rename that misses
/// one of them would split the state root in two. This keeps the three in step.
final class BrandTests: XCTestCase {
    private func read(_ path: String) throws -> String {
        try String(contentsOfFile: path, encoding: .utf8)
    }

    func testHooksAndCLIAgreeWithTheApp() throws {
        let hooks = try read("Scripts/hooks/brand.js")
        let cli = try read("Scripts/cli/agentbar")
        for (key, value) in [("dataDir", Brand.dataDirName), ("homeVariable", Brand.homeVariable),
                             ("urlScheme", Brand.urlScheme)] {
            XCTAssertTrue(hooks.contains("\(key): \"\(value)\""), "brand.js \(key) ≠ \(value)")
            XCTAssertTrue(cli.contains("\(key): \"\(value)\""), "CLI BRAND.\(key) ≠ \(value)")
        }
        XCTAssertTrue(cli.contains("cli: \"\(Brand.cliName)\""))
        XCTAssertTrue(hooks.contains("cli: \"\(Brand.cliName)\""))
    }

    func testStateRootUsesTheBrandFolder() {
        let home = URL(fileURLWithPath: "/tmp/brand-test-home", isDirectory: true)
        XCTAssertEqual(AgentBarHome.root(home: home).lastPathComponent, Brand.dataDirName)
        XCTAssertEqual(URLCommands.scheme, Brand.urlScheme)
    }
}
