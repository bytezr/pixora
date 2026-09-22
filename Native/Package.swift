// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "XpixNative", platforms: [.macOS(.v14)], products: [.library(name: "PhotoLibrary", targets: ["PhotoLibrary"]), .executable(name: "XpixApp", targets: ["XpixApp"])], targets: [.target(name: "PhotoLibrary", linkerSettings: [.linkedLibrary("sqlite3")]), .executableTarget(name: "XpixApp", dependencies: ["PhotoLibrary"]), .testTarget(name: "PhotoLibraryTests", dependencies: ["PhotoLibrary"])])
