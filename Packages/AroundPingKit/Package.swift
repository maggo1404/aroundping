// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AroundPingKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "AroundPingCore", targets: ["AroundPingCore"]),
        .library(name: "AroundPingNet", targets: ["AroundPingNet"]),
    ],
    targets: [
        // Pure logic and contracts. No sockets, no Apple-only frameworks.
        .target(name: "AroundPingCore", resources: [.process("Resources")]),
        // Sockets, Bonjour, HTTP. Builds on Darwin and Linux; Network.framework parts are #if canImport(Network).
        .target(name: "AroundPingNet", dependencies: ["AroundPingCore"]),
        .testTarget(name: "AroundPingCoreTests", dependencies: ["AroundPingCore"]),
        .testTarget(name: "AroundPingNetTests", dependencies: ["AroundPingNet", "AroundPingCore"]),
    ]
)
