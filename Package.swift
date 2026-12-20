// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "UeoReadMac",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "UeoRead", targets: ["UeoRead"])],
    targets: [
        .target(name: "ReaderKit"),
        .executableTarget(name: "UeoRead", dependencies: ["ReaderKit"]),
        .testTarget(name: "ReaderKitTests", dependencies: ["ReaderKit"]),
    ]
)
