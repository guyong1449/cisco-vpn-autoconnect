// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CSOConnect",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "CSOConnect", targets: ["CSOConnect"])],
    targets: [
        .target(name: "CSOConnectCore"),
        .executableTarget(name: "CSOConnect", dependencies: ["CSOConnectCore"]),
        .testTarget(name: "CSOConnectCoreTests", dependencies: ["CSOConnectCore"])
    ]
)
