# Repository Guidelines

## Project Structure & Module Organization

- `Sources/XpixCLI/` implements command parsing; `XpixCore/` contains image processing and export; `XpixConfig/` handles TOML configuration.
- `Tests/XpixCoreTests/` covers the CLI's core libraries.
- `Native/` is a separate Swift package and Xcode app: `Sources/PhotoLibrary/` handles indexing, SQLite, file operations, and previews; `Sources/XpixApp/` contains SwiftUI/AppKit UI. Tests live in `Native/Tests/PhotoLibraryTests/`; icons and design references live in `Native/Resources/` and `Native/Design/`.
- `scripts/` contains build, integration, and visual-review tools. Consult `README.md` and `Native/README.md` for current behavior; older migration proposals in `docs/` are historical context, and the Go implementation they refer to lives only in git history.

## Build, Test, and Development Commands

Use Swift 5.9+ and the macOS SDK. The CLI targets macOS 12+; the native app requires macOS 14+ and Xcode.

- `make build`: build the release CLI at `.build/release/xpix`.
- `swift run xpix --help`: build and run CLI help locally.
- `make test`: run root Swift unit tests.
- `make integration`: build the release CLI and run Python-generated image integration checks.
- `swift test --package-path Native` (or `make native-test`): run native photo-library tests.
- `make native-run`: build and launch the app. `make native-xcode`: regenerate and open the Xcode project — the only sanctioned way to run the app from Xcode. Never run the app by opening `Native/Package.swift`: that package holds only the `PhotoLibrary` library and its tests, and a SwiftPM binary is bundle-less and records `sdk 14.0`, so macOS 26+ renders it in the pre-26 compatibility appearance rather than the shipping UI.
- `./scripts/build-native.sh`: build `artifacts/native-build/Build/Products/Release/Pixora.app`; regenerates the Xcode project when XcodeGen is available.
- `open artifacts/native-build/Build/Products/Release/Pixora.app`: launch the app.

## Coding Style & Naming Conventions

Follow surrounding Swift style: root libraries generally use two-space indentation; native code uses four spaces. Use `UpperCamelCase` for types and `lowerCamelCase` for methods and properties. No repository-wide formatter or linter is configured; avoid unrelated reformatting.

Keep SQL inside `PhotoRepository`, keep `PhotoLibrary` independent of SwiftUI, and preserve actor isolation. Database schema changes require migrations that preserve asset identities and user markings.

## Testing Guidelines

Both suites use XCTest, with descriptive `testBehavior...` methods in `*Tests.swift`. Add regression coverage for changed behavior; no numeric coverage threshold is configured. Run affected suites and CLI integration checks as appropriate. CI also builds the native Xcode app.

Use generated fixtures and temporary directories. Set `XPIX_RAW_DIR=/absolute/path/to/RAW` for optional private RAW checks. Keep private photos and generated `artifacts/` out of commits; visually review rendering changes.

## Commit & Pull Request Guidelines

Follow existing short, imperative messages with prefixes such as `feat:` and `chore:`. Keep changes focused. PRs should explain the behavior change, link relevant issues, list validation commands and results, and include screenshots for UI changes or before/after images for rendering changes. Explicitly identify skipped RAW checks and remaining limitations.
