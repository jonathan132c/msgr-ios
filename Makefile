.PHONY: build test lint format format-check xcodeproj gate

build:
	swift build

test:
	swift test

lint:
	swiftlint lint --strict

format:
	swiftformat .

format-check:
	swiftformat --lint .

# The app shell; the generated project is gitignored on purpose.
xcodeproj:
	xcodegen generate

# What CI runs, plus the local-only lint/format legs (absent tools are skipped, never failed).
gate: build test
	@command -v swiftlint >/dev/null && swiftlint lint --strict || echo "skip: swiftlint not installed"
	@command -v swiftformat >/dev/null && swiftformat --lint . || echo "skip: swiftformat not installed"
