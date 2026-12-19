// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .executableTarget(name: "FoldingPrototype", dependencies: ["PlainviewEditor"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
