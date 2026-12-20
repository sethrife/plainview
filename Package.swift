// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    dependencies: [
        // The JSON grammar refers to the wrapper by this address. Using another one gives two copies.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.10.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "JSONBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        ]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .executableTarget(name: "FoldingPrototype", dependencies: ["PlainviewEditor"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "JSONBundleTests", dependencies: ["JSONBundle", "PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
