.PHONY: build test integration clean native native-run native-xcode native-test native-benchmark dmg
build:
	swift build -c release

test:
	swift test

integration: build
	python3 scripts/integration.py

native:
	./scripts/build-native.sh

native-run: native
	open artifacts/native-build/Build/Products/Release/Pixora.app

# Open the Xcode project, never Native/Package.swift: a SwiftPM binary has no
# bundle and records `sdk 14.0`, so macOS 26+ draws it in the pre-26 compatibility
# appearance. What it shows is not what the app ships.
native-xcode:
	@command -v xcodegen >/dev/null 2>&1 && xcodegen generate --spec Native/project.yml || true
	open Native/XpixNative.xcodeproj

native-test:
	swift test --package-path Native

native-benchmark:
	swift run --package-path Native -c release pixora-benchmark

# 打包 artifacts/Pixora-<version>.dmg。设置 XPIX_SIGN_IDENTITY /
# XPIX_NOTARY_PROFILE 走 Developer ID 签名与公证，否则为 ad-hoc。
dmg:
	./scripts/package-dmg.sh

clean:
	swift package clean
