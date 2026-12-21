// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "devclean",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DevcleanCore"),
        .executableTarget(name: "devclean", dependencies: ["DevcleanCore"]),
        .testTarget(name: "DevcleanCoreTests", dependencies: ["DevcleanCore"]),
    ],
    swiftLanguageModes: [.v5]
)
