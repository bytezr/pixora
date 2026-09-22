// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "xpix", platforms: [.macOS(.v12)],
    products: [.executable(name: "xpix", targets: ["XpixCLI"]), .library(name: "XpixCore", targets: ["XpixCore"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.5.1"),
        .package(url: "https://github.com/LebJe/TOMLKit.git", exact: "0.6.0")
    ],
    targets: [
        .target(name: "XpixConfig", dependencies: [.product(name: "TOMLKit", package: "TOMLKit")]),
        .target(name: "XpixCore", dependencies: ["XpixConfig"]),
        .executableTarget(name: "XpixCLI", dependencies: ["XpixCore", "XpixConfig", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
        .testTarget(name: "XpixCoreTests", dependencies: ["XpixCore", "XpixConfig"])
    ])
