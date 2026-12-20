// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "AgentBar",
    platforms: [.macOS(.v12)],
    targets: [
        .executableTarget(name: "AgentBar", path: "Sources/AgentBar"),
        // The widget extension's code, so `swift build` checks it. The bundle that
        // ships (AgentBarWidgets.appex) is built by Scripts/build.sh, which SwiftPM
        // cannot do. `WidgetFeed.swift` here links to the app's copy.
        .executableTarget(name: "AgentBarWidgets", path: "Sources/AgentBarWidgets"),
        .testTarget(name: "AgentBarTests", dependencies: ["AgentBar"])
    ]
)
