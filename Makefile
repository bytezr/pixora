.PHONY: build test integration clean legacy-build
build:
	swift build -c release

test:
	swift test

integration: build
	python3 scripts/integration.py

clean:
	swift package clean

legacy-build:
	go build -o /tmp/xpix-go-baseline .
