.PHONY: build test lint lint-selftest format format-check format-portability no-direct-launch nightly-check xcodeproj plist-check uitest gate regressions unit-regressions \
	uitest-regressions coverage-check gate-checks uitest-prepare uitest-build uitest-run ui-full framework-check \
	extension-check archive-check archive-run press-style-check layout-idiom built-plist-check uitest-ipad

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
UITEST_RESULT ?= .build/ui-gate.xcresult
UI_TEST_MODE ?= focused
XCODE_TEST_FLAGS = -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination '$(DESTINATION)' \
	-derivedDataPath '$(DERIVED_DATA)'
XCODE_PACKAGE_FLAGS = -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates
# The SwiftPM library products of Package.swift. An earlier xcodebuild in DERIVED_DATA (another destination or an
# earlier graph) can leave a static copy of one at the products root (<name>.swiftmodule / <name>.o). The compiler's
# -I search of that root wins over the fresh PackageFrameworks/<name>.framework, so a target importing it compiles
# against the stale interface: MSGR-8.5-IOS's gate failed on CallStyle's MSGR-11.42-IOS metrics "missing" from a
# MsgrDesign.swiftmodule built hours before they landed. `uitest` removes them first; the build re-emits whichever
# this configuration really produces there.
PACKAGE_MODULES := MsgrCore MsgrDesign MsgrAPI MsgrSecurity MsgrRegistration MsgrStorage MsgrProtocol \
	MsgrChatsFeature MsgrStoriesFeature MsgrConversationFeature MsgrSettingsFeature MsgrCallFeature MsgrCameraFeature \
	MsgrNotificationService \
	MsgrShareExtension MsgrAppShell
SIM_PRODUCTS = $(DERIVED_DATA)/Build/Products/Debug-iphonesimulator
# Extra `xcodebuild test-without-building` arguments for `make uitest-run`, e.g. an -only-testing selection
# (scripts/call-history-evidence.sh). Empty for the gate: every test runs. The result bundle is UITEST_RESULT
# (already passed as -resultBundlePath): override that, never add a second -resultBundlePath here.
UITEST_ARGS ?=
# Extra scripts/ci/ui-tests.py options (before its `--`), e.g. another --policy / --receipt (`make uitest-ipad`).
# Empty for the iPhone pass.
UI_RUNNER_ARGS ?=
# MSGR-32.1-IOS: the iPad UI pass (`make uitest-ipad`) runs IPadShellUITests on this iPad simulator, passed through
# the same SIMULATOR / IOS_VERSION / DESTINATION variables as the iPhone pass, from the products `uitest-build` built.
# iPad Pro 11-inch (M4) on iOS 26.0: installed on the lane's Macs, and the iOS 26.0 runtime is the Xcode 26 line the
# hosted macos-26 image ships (CI runs no UI suite, .github/testflight/test_ci_unit_only.py; override per machine).
IPAD_SIMULATOR ?= iPad Pro 11-inch (M4)
IPAD_IOS_VERSION ?= 26.0
IPAD_UITEST_RESULT ?= .build/ui-gate-ipad.xcresult

build:
	swift build

test:
	swift test --enable-code-coverage
	@$(MAKE) --no-print-directory coverage-check

coverage-check:
	python3 scripts/ci/coverage.py --report "$$(swift test --show-codecov-path)"
	python3 scripts/ci/coverage.py --self-test

lint:
	swiftlint lint --strict

# Proves the lint leg can fail: plants a force_cast, expects swiftlint --strict to reject it.
lint-selftest:
	bash scripts/lint-selftest.sh

# Pinned SwiftFormat (scripts/ci/install-swiftformat.sh): the same checksum-verified binary locally and on CI.
setup-swiftformat:
	bash scripts/ci/install-swiftformat.sh

format: setup-swiftformat
	"$(CURDIR)/.build/tools/swiftformat" .

format-check: setup-swiftformat
	"$(CURDIR)/.build/tools/swiftformat" --lint .

# MSGR-17.1-IOS: SwiftFormat versions (CI's image 0.63.1 vs a newer local one) indent a member chain wrapped inside a
# guard/if/while condition differently, so `swiftformat --lint .` can pass locally and fail the nightly. This leg needs
# no SwiftFormat: it refuses that shape on every machine, and its self-test proves it flags the pre-fix code.
format-portability:
	python3 scripts/ci/format-portability.py --self-test
	python3 scripts/ci/format-portability.py

# MSGR-32.1-IOS: layout follows the horizontal size class, never the device idiom; the self-test proves the check
# flags an idiom-based layout (scripts/ci/fixtures/layout-idiom) and spares the allow-listed account-mode file.
layout-idiom:
	python3 scripts/ci/layout_idiom.py --self-test
	python3 scripts/ci/layout_idiom.py

# MSGR-24.2-IOS: the app under test crashed when XCTest's in-process logging tripped the unified-logging quarantine.
# The mitigation is a launch configuration that only UITests/MsgrUITests/MsgrLaunch.swift applies, so no test may build
# or launch the app any other way; the self-test proves the check flags a direct and a self-built launch.
no-direct-launch:
	python3 scripts/ci/no-direct-launch.py --self-test
	python3 scripts/ci/no-direct-launch.py

# Unit-only CI (owner, 2026-11-27; replaced MSGR-17.1-IOS's scheduled full UI nightly): no workflow runs a UI or
# simulator suite on any trigger, and the gate's aggregate job requires every gate job
# (.github/testflight/test_ci_unit_only.py; each assertion is proven able to go red).
nightly-check:
	python3 -m unittest discover -s .github/testflight -p test_ci_unit_only.py

# The app shell; the generated project is gitignored on purpose.
xcodeproj:
	xcodegen generate

# Regenerates App/Info.plist and asserts ATS stays strict, MSGR_BASE_URL is https://, and the orientation list and
# build-number key the TestFlight upload needs, and the Face ID usage string App lock needs, are there (skipped
# without xcodegen). MSGR-32.1-IOS: iPhone portrait only, all four iPad orientations, no UIRequiresFullScreen; and,
# on the BUILT Msgr.app when one exists, UIDeviceFamily [1, 2] (a build setting only the built product carries) —
# `built-plist-check`, the gate-plan phase after `uitest-build`, asserts it on every build and fails without one.
plist-check:
	@if command -v xcodegen >/dev/null; then \
		xcodegen generate --quiet && sh scripts/check_info_plist.sh App/Info.plist && \
		sh scripts/check_extension_plist.sh; \
	else echo "skip: xcodegen not installed"; fi
	@if [ -f '$(SIM_PRODUCTS)/Msgr.app/Info.plist' ]; then \
		sh scripts/check_built_plist.sh '$(SIM_PRODUCTS)/Msgr.app/Info.plist'; \
	else echo "skip: no built Msgr.app yet (make built-plist-check asserts it after uitest-build)"; fi

built-plist-check:
	sh scripts/check_built_plist.sh '$(SIM_PRODUCTS)/Msgr.app/Info.plist'

# App-hosted font tests + UI tests on a simulator — the gate's last leg: the shell/screen criteria live here and
# `swift test` cannot reach them (no app bundle, no fonts registered, no launched app).
# The embed phase only adds to Msgr.app/Frameworks, never prunes it: a framework an earlier build embedded under
# another name (e.g. MsgrProtocol_<hash>_PackageProduct.framework, before MsgrProtocol became MsgrProtocol.framework)
# stays beside the fresh one with the SAME bundle id, and the simulator refuses to install the app. Start each run
# from a fresh app bundle; the compiled modules in DerivedData stay incremental.
uitest-prepare: xcodeproj
	rm -rf '$(SIM_PRODUCTS)/Msgr.app' '$(SIM_PRODUCTS)/NotificationService.appex' '$(SIM_PRODUCTS)/ShareExtension.appex'
	rm -rf $(foreach module,$(PACKAGE_MODULES),'$(SIM_PRODUCTS)/$(module).swiftmodule' '$(SIM_PRODUCTS)/$(module).o')
	rm -rf '$(UITEST_RESULT)'

# Compilation and execution are separate gate-plan phases. The direct native execution phase
# can reserve a UI slot while another worktree compiles; the opaque preparation stays exclusive.
uitest-build: uitest-prepare
	xcodebuild build-for-testing $(XCODE_TEST_FLAGS) $(XCODE_PACKAGE_FLAGS)

uitest-run:
	python3 scripts/ci/ui-tests.py --mode $(UI_TEST_MODE) $(UI_RUNNER_ARGS) -- xcodebuild test-without-building $(XCODE_TEST_FLAGS) -resultBundlePath '$(UITEST_RESULT)' \
		-parallel-testing-enabled YES -parallel-testing-worker-count 2 -maximum-concurrent-test-simulator-destinations 1 \
		-retry-tests-on-failure -test-iterations 2 $(XCODE_PACKAGE_FLAGS) \
		$(UITEST_ARGS)

ui-full:
	@$(MAKE) --no-print-directory uitest UI_TEST_MODE=full

# MSGR-32.1-IOS: the iPad UI pass — IPadShellUITests (and MSGR-32.2-IOS's IPadLinkUITests) on IPAD_SIMULATOR /
# IPAD_IOS_VERSION from the products `uitest-build` built, through `uitest-run` (the same runner, flags and DESTINATION
# scheme as the iPhone pass). Its own policy (scripts/ci/ui-policy-ipad.json, narrow mode) only ever selects those
# iPad suites, its own receipt and result
# bundle leave the iPhone pass's alone. The iPhone pass is unchanged.
uitest-ipad:
	rm -rf '$(IPAD_UITEST_RESULT)'
	@$(MAKE) --no-print-directory uitest-run SIMULATOR='$(IPAD_SIMULATOR)' IOS_VERSION='$(IPAD_IOS_VERSION)' \
		UI_TEST_MODE=narrow UITEST_RESULT='$(IPAD_UITEST_RESULT)' \
		UI_RUNNER_ARGS='--policy scripts/ci/ui-policy-ipad.json --receipt .build/ui-selection-ipad.json'

framework-check:
	python3 .github/testflight/check_call_frameworks.py '$(DERIVED_DATA)/Build/Products/Debug-iphonesimulator/Msgr.app'

# MSGR-4.21-IOS: the built app embeds the Notification Service Extension (PlugIns/NotificationService.appex);
# MSGR-28.4-IOS: and the share extension (PlugIns/ShareExtension.appex).
extension-check:
	sh scripts/check_extension_embedded.sh '$(SIM_PRODUCTS)/Msgr.app'

# MSGR-4.21-IOS AC7: the TestFlight workflow's archive, run by the gate. The same `xcodebuild archive` invocation as
# .github/workflows/testflight.yml (workspace, scheme, Release, generic iOS device, package/macro flags) minus the
# App Store Connect credentials — signing off, because the gate holds no key — then the SAME embedding check the
# workflow runs on Products/Applications/Msgr.app. Signing never decides what the archive embeds, so a green run here
# is the archive the nightly signs. Pinned by .github/testflight/test_extension_embedding.py.
# It is its own `make gate` leg, never part of the cheap `gate-checks` slot. The lane's gate plan leaves it out:
# testflight.yml's `archive-check` job runs `archive-run` every night, independent of the regression gate, so a
# Release-only embedding regression OR Release-only compile failure (an `#if DEBUG` seam's Release side, a device-arch
# break) surfaces by the next nightly rather than on the PR; every PR still checks the simulator product its UI tests
# built (`extension-check`). Its Release products go to their own DerivedData, never the simulator build's
# `$(DERIVED_DATA)`; and like every tool-backed leg it is skipped, never failed, on a machine without xcodegen /
# xcodebuild (the nightly job calls archive-run directly, so it fails instead).
ARCHIVE_PATH ?= .build/gate-archive/app.xcarchive
ARCHIVE_DERIVED_DATA ?= .build/ArchiveDerivedData
archive-check:
	@if command -v xcodegen >/dev/null && command -v xcodebuild >/dev/null; then \
		$(MAKE) --no-print-directory archive-run; \
	else echo "skip: xcodegen or xcodebuild not installed"; fi

archive-run: xcodeproj
	rm -rf '$(ARCHIVE_PATH)'
	xcodebuild archive -quiet -workspace xcode/Msgr.xcworkspace -scheme Msgr -configuration Release \
		-destination 'generic/platform=iOS' -archivePath '$(ARCHIVE_PATH)' -derivedDataPath '$(ARCHIVE_DERIVED_DATA)' \
		-skipPackagePluginValidation -skipMacroValidation $(XCODE_PACKAGE_FLAGS) \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=''
	sh scripts/check_extension_embedded.sh '$(ARCHIVE_PATH)/Products/Applications/Msgr.app'

uitest: uitest-build
	@$(MAKE) --no-print-directory uitest-run
	@$(MAKE) --no-print-directory framework-check
	@$(MAKE) --no-print-directory extension-check
	@$(MAKE) --no-print-directory built-plist-check
	@$(MAKE) --no-print-directory uitest-ipad

# MSGR-4.13-IOS AC4: the existing expiry, view-once, send/receive and protected-screen regressions, named suite by
# suite, beside the relayout ones. The UI half runs on an iOS 18+ simulator by default: the relayout fix changed the
# drag-release re-pin, which is a real `ScrollPosition` scroll only on iOS 18+ (a no-op proxy scroll on iOS 17).
#   make regressions                      # both halves
#   make uitest-regressions REGRESSION_IOS_VERSION=26.2 REGRESSION_SIMULATOR="iPhone 17"
#   make uitest-regressions REGRESSION_RESULT=.build/regressions.xcresult   # keep the result bundle there
REGRESSION_SIMULATOR ?= iPhone 16
REGRESSION_IOS_VERSION ?= 18.5
REGRESSION_DESTINATION ?= platform=iOS Simulator,name=$(REGRESSION_SIMULATOR),OS=$(REGRESSION_IOS_VERSION)
# relayout + MSGR-4.12 scrolling (send-follow), the seeded conversation (send, timer screen), view-once + voice,
# Privacy (app lock, default timer), and protected screens (the secure container's capture-excluded canvas, the
# app-switcher shield).
REGRESSION_UI_SUITES = \
	MsgrUITests/ConversationRelayoutUITests \
	MsgrUITests/ConversationScrollingUITests \
	MsgrUITests/ConversationNewMessageUITests \
	MsgrUITests/ConversationUITests \
	MsgrUITests/ConversationAttachmentUITests \
	MsgrUITests/PrivacyUITests \
	MsgrAppTests/SecureContainerTests \
	MsgrAppTests/AppSwitcherShieldTests \
	MsgrUITests/RelayoutSettlingTests
# expiry (ExpiryRule, the store's timers, ExpiryJob, attachment expiry), view-once, send/receive (store, envelope
# processing, round trips, the conversation model) and protected screens (sensitive sheets).
REGRESSION_UNIT_FILTER = ExpiryRuleTests|MessageStoreTimerTests|MessageStoreTimerFollowUpTests|MessageStoreAttachmentTimerTests|ExpiryJobTests|AttachmentExpiryTests|AttachmentTimerTests|TimerUpdateTests|TimerPresenterTests|TimerModelTests|TimerStyleTests|LocalConversationAttachmentAccessTests|ConversationModelAttachmentTests|MessageStoreTests|MessageStoreDeliveryTests|EnvelopeProcessorTests|MessageRoundTripTests|ConversationModelTests|ConversationRelayoutModelTests|GroupInfoSheetsSensitiveTests

unit-regressions:
	swift test --filter '$(REGRESSION_UNIT_FILTER)'

uitest-regressions: xcodeproj
	xcodebuild test -workspace xcode/Msgr.xcworkspace -scheme Msgr -destination '$(REGRESSION_DESTINATION)' \
		-derivedDataPath '$(DERIVED_DATA)' $(addprefix -only-testing:,$(REGRESSION_UI_SUITES)) \
		$(if $(REGRESSION_RESULT),-resultBundlePath '$(REGRESSION_RESULT)')

regressions: unit-regressions uitest-regressions

# THE gate. CI runs the same legs with the tools installed; locally an absent tool is skipped, never failed —
# but a present tool's failure always fails the gate. `lint-selftest` proves the swiftlint leg can go red.
# `uitest` is never skipped: a Mac without the simulator
# runtime is a red gate, not a green one.
gate-checks:
	@if command -v swiftlint >/dev/null; then swiftlint lint --strict; else echo "skip: swiftlint not installed"; fi
	@bash scripts/lint-selftest.sh
	@$(MAKE) --no-print-directory format-check
	@$(MAKE) --no-print-directory format-portability
	@$(MAKE) --no-print-directory no-direct-launch
	@$(MAKE) --no-print-directory nightly-check
	@$(MAKE) --no-print-directory plist-check
	@$(MAKE) --no-print-directory press-style-check
	@$(MAKE) --no-print-directory layout-idiom

# MSGR-27.1-IOS: every Button in App + Sources draws MsgrPressStyle (or is a native menu / dialog action);
# the self-test proves the audit goes red on an unstyled or plain button.
press-style-check:
	python3 scripts/press_style_audit.py --self-test
	python3 scripts/press_style_audit.py

gate: build test
	@$(MAKE) --no-print-directory gate-checks
	@$(MAKE) --no-print-directory archive-check
	@$(MAKE) --no-print-directory uitest
