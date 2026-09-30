// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "xpix", platforms: [.macOS(.v12)],
    products: [.executable(name: "xpix", targets: ["XpixCLI"]), .library(name: "XpixCore", targets: ["XpixCore"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.5.1"),
        .package(url: "https://github.com/LebJe/TOMLKit.git", exact: "0.6.0"),
        // ImageIO reads WebP but cannot write it; Google's encoder does.
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.3.2")
    ],
    targets: [
        .target(name: "XpixConfig", dependencies: [.product(name: "TOMLKit", package: "TOMLKit")]),
        .target(name: "XpixCore", dependencies: ["XpixConfig", .product(name: "libwebp", package: "libwebp-Xcode")]),
        .executableTarget(name: "XpixCLI", dependencies: ["XpixCore", "XpixConfig", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
        .testTarget(name: "XpixCoreTests", dependencies: ["XpixCore", "XpixConfig"])
    ])
