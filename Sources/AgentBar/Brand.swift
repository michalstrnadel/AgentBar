import Foundation

/// Every name a rename would touch, in one place per runtime: this file for the app,
/// `Scripts/hooks/brand.js` for the hooks, the block at the top of
/// `Scripts/cli/agentbar` for the CLI. The three must agree.
///
/// What is **not** here, on purpose: the bundle id. People never see it, and it is
/// what macOS keys the Keychain item holding the ledger's seal key, every TCC grant
/// (Accessibility, Automation) and the login item to. A new name keeps it.
enum Brand {
    /// The product's name as people read it.
    static let name = "AgentBar"
    /// The command people type.
    static let cliName = "agentbar"
    /// The state root's folder name under the home directory.
    static let dataDirName = ".agentbar"
    /// The variable that moves the state root (`AgentBarHome`).
    static let homeVariable = "AGENTBAR_HOME"
    /// `<scheme>://…` links (`URLCommands`).
    static let urlScheme = "agentbar"
    /// The repository, without a scheme, as it is printed.
    static let repoPath = "github.com/michalstrnadel/AgentBar"
    static let repoURL = URL(string: "https://" + repoPath)!
    static let releasesURL = repoURL.appendingPathComponent("releases")
}
