// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "rex-extensions",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "RexExtensions", type: .dynamic, targets: ["Boot", "RexExtensions"]),
        .library(name: "CafeSaver", type: .dynamic, targets: ["CafeSaver"]),
        .executable(name: "insert-dylib", targets: ["insert-dylib"]),
    ],
    targets: [
        .target(name: "Boot"),
        .target(
            name: "RexExtensions",
            dependencies: ["Cafe", "ClaudeUsage", "PendingPRs", "Toast"]),
        .target(name: "RexKit"),
        .target(name: "CafeTree"),
        .target(name: "CafeSaver", dependencies: ["CafeTree"], exclude: ["Info.plist"]),
        .target(name: "Cafe", dependencies: ["CafeTree", "RexKit"]),
        .target(name: "ClaudeUsage", dependencies: ["RexKit"]),
        .target(name: "PendingPRs", dependencies: ["RexKit"]),
        .target(name: "Toast", dependencies: ["RexKit"]),
        .executableTarget(name: "insert-dylib"),
        .testTarget(name: "RexKitTests", dependencies: ["RexKit"]),
        .testTarget(name: "ClaudeUsageTests", dependencies: ["ClaudeUsage"]),
    ]
)
