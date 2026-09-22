// swift-tools-version: 5.9
import PackageDescription
// The app itself is NOT a SwiftPM executable. A SwiftPM binary records `sdk 14.0`
// in its load commands and has no bundle, so macOS 26+ runs it in the pre-26
// compatibility appearance — the UI it draws is not the UI the app ships. The app
// target lives in `XpixNative.xcodeproj` (generated from `project.yml`); this
// package only provides the `PhotoLibrary` library and its tests.
let package = Package(name: "XpixNative", platforms: [.macOS(.v14)], products: [.library(name: "PhotoLibrary", targets: ["PhotoLibrary"])], targets: [.target(name: "PhotoLibrary", linkerSettings: [.linkedLibrary("sqlite3")]), .testTarget(name: "PhotoLibraryTests", dependencies: ["PhotoLibrary"])])
