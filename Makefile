.PHONY: build test lint lint-selftest format format-check xcodeproj plist-check uitest gate

# Where `make uitest` runs: an iOS 17 simulator by default, the app's deployment floor and the runtime the shell's
# acceptance criterion names. Install it once with `xcodebuild -downloadPlatform iOS -buildVersion 17.5`, or
# override, e.g. `make uitest SIMULATOR="iPhone 16" IOS_VERSION=18.5` or a full `DESTINATION=...`.
SIMULATOR ?= iPhone 15
IOS_VERSION ?= 17.5
DESTINATION ?= platform=iOS Simulator,name=$(SIMULATOR),OS=$(IOS_VERSION)
# xcodebuild's products live inside this checkout (gitignored .build/), never the shared ~/Library DerivedData: a
# product left there by an earlier build (e.g. a target once linked statically, now a framework) sits on the -I path
# ahead of the fresh framework and shadows it, so a clean source tree fails to compile.
DERIVED_DATA ?= .build/DerivedData
# The SwiftPM library products of Package.swift. An earlier xcodebuild in DERIVED_DATA (another destination or an
# earlier graph) can leave a static copy of one at the products root (<name>.swiftmodule / <name>.o). The compiler's
# -I search of that root wins over the fresh PackageFrameworks/<name>.framework, so a target importing it compiles
# against the stale interface: MSGR-8.5-IOS's gate failed on CallStyle's MSGR-11.42-IOS metrics "missing" from a
# MsgrDesign.swiftmodule built hours before they landed. `uitest` removes them first; the build re-emits whichever
# this configuration really produces there.
PACKAGE_MODULES := MsgrCore MsgrDesign MsgrAPI MsgrSecurity MsgrRegistration MsgrStorage MsgrProtocol \
	MsgrChatsFeature MsgrConversationFeature MsgrSettingsFeature MsgrCallFeature MsgrAppShell
SIM_PRODUCTS = $(DERIVED_DATA)/Build/Products/Debug-iphonesimulator
# Extra `xcodebuild test` arguments for `make uitest`, e.g. a -resultBundlePath and -only-testing selection
# (scripts/call-history-evidence.sh). Empty for the gate: every test runs.
UITEST_ARGS ?=

build:
	swift build

test:
	swift test --enable-code-coverage
	python3 scripts/ci/coverage.py --report "$$(swift test --show-codecov-path)"
	python3 scripts/ci/coverage.py --self-test

lint:
	swiftlint lint --strict

# Proves the lint leg can fail: plants a force_cast, expects swiftlint --strict to reject it.
lint-selftest:
	bash scripts/lint-selftest.sh

format:
	swiftformat .

format-check:
	swiftformat --lint .

# The app shell; the generated project is gitignored on purpose.
xcodeproj:
	xcodegen generate

# Regenerates App/Info.plist and asserts ATS stays strict, MSGR_BASE_URL is https://, and the orientation list and
# build-number key the TestFlight upload needs, and the Face ID usage string App lock needs, are there (skipped
# without xcodegen).
plist-check:
	@if command -v xcodegen >/dev/null; then \
		xcodegen generate --quiet && sh scripts/check_info_plist.sh App/Info.plist; \
	else echo "skip: xcodegen not installed"; fi

# App-hosted font tests + UI tests on a simulator — the gate's last leg: the shell/screen criteria live here and
# `swift test` cannot reach them (no app bundle, no fonts registered, no launched app).
# The embed phase only adds to Msgr.app/Frameworks, never prunes it: a framework an earlier build embedded under
# another name (e.g. MsgrProtocol_<hash>_PackageProduct.framework, before MsgrProtocol became MsgrProtocol.framework)
# stays beside the fresh one with the SAME bundle id, and the simulator refuses to install the app. Start each run
# from a fresh app bundle; the compiled modules in DerivedData stay incremental.
uitest: xcodeproj
	rm -rf '$(SIM_PRODUCTS)/Msgr.app'
	rm -rf $(foreach module,$(PACKAGE_MODULES),'$(SIM_PRODUCTS)/$(module).swiftmodule' '$(SIM_PRODUCTS)/$(module).o')
	xcodebuild test -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination '$(DESTINATION)' -derivedDataPath '$(DERIVED_DATA)' $(UITEST_ARGS)
	python3 .github/testflight/check_call_frameworks.py '$(DERIVED_DATA)/Build/Products/Debug-iphonesimulator/Msgr.app'

# THE gate. CI runs the same legs with the tools installed; locally an absent tool is skipped, never failed —
# but a present tool's failure always fails the gate. `lint-selftest` proves the swiftlint leg can go red.
# `uitest` is never skipped: a Mac without the simulator
# runtime is a red gate, not a green one.
gate: build test
	@if command -v swiftlint >/dev/null; then swiftlint lint --strict; else echo "skip: swiftlint not installed"; fi
	@bash scripts/lint-selftest.sh
	@if command -v swiftformat >/dev/null; then swiftformat --lint .; else echo "skip: swiftformat not installed"; fi
	@$(MAKE) --no-print-directory plist-check
	@$(MAKE) --no-print-directory uitest
