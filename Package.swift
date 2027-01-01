// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RedmiBuds",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "RedmiBuds", targets: ["RedmiBuds"])],
    targets: [
        .target(name: "BudsCore"),
        .executableTarget(name: "RedmiBuds", dependencies: ["BudsCore"]),
        .testTarget(name: "DiscoveryTests", dependencies: ["RedmiBuds", "BudsCore"]),
        .testTarget(name: "BudsCoreTests", dependencies: ["BudsCore"]),
    ]
)
