// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CiderProtocol",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CiderProtocol", path: "Remote/Core"),
        .testTarget(name: "ProtocolTests", dependencies: ["CiderProtocol"], path: "Tests",
                    resources: [.copy("snapshot.json")])
    ]
)
