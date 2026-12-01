// swift-tools-version:6.2
import PackageDescription
let package = Package(
    name: "MCPHaishinKit",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16), .macCatalyst(.v16), .visionOS("1.3")],
    products: [.library(name: "MCPHaishinKit", targets: ["MCPHaishinKit"])],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-docc-plugin", from: "1.4.5"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.0"),
        .package(url: "https://github.com/HaishinKit/HaishinKit.swift.git", from: "2.3.3")
    ],
    targets: [
        .target(name: "MCPHaishinKit", dependencies: [.product(name: "MCP", package: "swift-sdk"), .product(name: "HaishinKit", package: "HaishinKit.swift")]),
        .testTarget(name: "MCPHaishinKitTests", dependencies: ["MCPHaishinKit", .product(name: "RTMPHaishinKit", package: "HaishinKit.swift")])
    ]
)
