.PHONY: build test integration clean legacy-build native native-run native-xcode native-test
build:
	swift build -c release

test:
	swift test

integration: build
	python3 scripts/integration.py

native:
	./scripts/build-native.sh

native-run: native
	open artifacts/native-build/Build/Products/Release/Xpix.app

# Open the Xcode project, never Native/Package.swift: a SwiftPM binary has no
# bundle and records `sdk 14.0`, so macOS 26+ draws it in the pre-26 compatibility
# appearance. What it shows is not what the app ships.
native-xcode:
	@command -v xcodegen >/dev/null 2>&1 && xcodegen generate --spec Native/project.yml || true
	open Native/XpixNative.xcodeproj

native-test:
	swift test --package-path Native

clean:
	swift package clean

legacy-build:
	go build -o /tmp/xpix-go-baseline .
