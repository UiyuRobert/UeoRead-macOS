// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "UeoReadMac",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "UeoRead", targets: ["UeoRead"]),
        .executable(name: "UeoReadPDF", targets: ["UeoReadPDF"]),
    ],
    targets: [
        .executableTarget(name: "UeoReadPDF"),
        .testTarget(name: "UeoReadPDFTests", dependencies: ["UeoReadPDF"]),
        .target(name: "ReaderKit"),
        .executableTarget(name: "UeoRead", dependencies: ["ReaderKit"]),
        .testTarget(name: "ReaderKitTests", dependencies: ["ReaderKit"]),
    ]
)
