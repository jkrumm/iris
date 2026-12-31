# --- Apple (apple/project.yml, apple/Packages/*); toolchain recipes: .claude/skills/apple-dev ---
# The pinned simulator: snapshots only match on the runtime that recorded them (TDD §9). Change both together and re-record.
# A host that lists the pinned runtime as Unavailable (a `simctl list devices` line) gets it back with `xcodebuild -downloadPlatform iOS -buildVersion 27.0 -exportPath <empty dir> -architectureVariant arm64` (8 GB); then delete that export dir.
SIM_NAME   ?= iPhone 17
SIM_OS     ?= 27.0
SIM_DEST   := platform=iOS Simulator,name=$(SIM_NAME),OS=$(SIM_OS)
export SIM_NAME SIM_OS
APPLE_DIR  := apple
PACKAGES   := IrisCore IrisCapture IrisUI IrisTelemetry
SWIFT_DIRS := $(APPLE_DIR)/Iris $(APPLE_DIR)/IrisWidgets $(APPLE_DIR)/IrisNotifications $(APPLE_DIR)/IrisShare $(APPLE_DIR)/IrisMac $(APPLE_DIR)/Tests \
              $(foreach p,$(PACKAGES),$(APPLE_DIR)/Packages/$(p)/Sources $(APPLE_DIR)/Packages/$(p)/Tests)
# Build jobs cap: one number for every xcodebuild and swift run here, the release scripts (testflight.sh, mac-release.sh read SWIFT_JOBS, default 2) and apple-proof.
SWIFT_JOBS ?= 2
export SWIFT_JOBS
# Load caps for runs on a shared machine (the mini), the same as scripts/apple-proof.sh: low priority and 2 concurrent compile tasks. CI (CI set) has a runner of its own.
# Locally every xcodebuild and swift run also has a stall watch: 10 silent minutes stop it and give the Apple slot back (scripts/xcb-retry).
XCB_WATCH  := $(if $(CI),,$(CURDIR)/scripts/xcb-retry --watch)
XCB_NICE   := $(if $(CI),,$(XCB_WATCH) nice -n 10)
XCB_CAP    := $(if $(CI),,IDEBuildOperationMaxNumberOfConcurrentCompileTasks=$(SWIFT_JOBS))
DD         := $(CURDIR)/$(APPLE_DIR)/.dd.noindex
# Every package here is public: netrc, so package resolution never waits on a Keychain prompt nobody answers (headless, holding the Apple slot).
XCB_AUTH   := -packageAuthorizationProvider netrc
# Unsigned, except `uitest`: AppIntentsTesting (IntentsUITests) refuses a test runner Xcode did not sign again (error 803, "Customer build").
# Ad-hoc needs no certificate and no team, so a hosted runner can do it. XCB stays recursive: `uitest` sets XCB_SIGN for itself.
XCB_SIGN   := CODE_SIGNING_ALLOWED=NO
XCB         = $(XCB_NICE) xcodebuild -project $(APPLE_DIR)/Iris.xcodeproj -derivedDataPath $(DD) $(XCB_SIGN) -jobs $(SWIFT_JOBS) $(XCB_CAP) $(XCB_AUTH)
# Machine budget (reset row 7b): every heavy Apple job runs through scripts/apple-slot (the factory's apple class slot on the mini,
# bare in CI); `APPLE_SIM` also shuts every simulator down when the job ends. Test runners are capped: one worker, one destination, 2 build jobs.
# The slot is named after the step (the target, or the APPLE_STEP it sets), so these stay recursive: `$@` is known only in a recipe.
APPLE_STEP = $@
APPLE      = IRIS_APPLE_STEP=$(APPLE_STEP) scripts/apple-slot
APPLE_SIM  = $(APPLE) --sim
# On the mini a red run collects no sysdiagnose: `simctl diagnose` holds the Apple slot and two cores for up to 10 minutes after the
# last test, and RECORD=1 is always red. CI keeps Xcode's default.
XCB_TEST   := -parallel-testing-enabled NO -maximum-parallel-testing-workers 1 $(if $(CI),,-collect-test-diagnostics never)
# UI tests in CI: a UI test (XCTest; IrisTests is Swift Testing, which the flags do not reach) that has not finished in 4 minutes is stopped and named (the healthy ones take 20 to 130 s on a runner), instead of holding
# the job until its limit. xcb-retry runs a run whose only failures are such timeouts once more.
XCB_UITEST := $(XCB_TEST) $(if $(CI),-test-timeouts-enabled YES -default-test-execution-time-allowance 240 -maximum-test-execution-time-allowance 240)
# In CI only: an xcodebuild test run that died of the hosted runner (no simulator found, the UI-test runner never bootstrapped) runs once more;
# a run with a failed test of its own never does (scripts/xcb-retry, Issue 1650).
XCB_RETRY  := $(if $(CI),$(CURDIR)/scripts/xcb-retry)

.PHONY: generate
generate: ## xcodegen: apple/project.yml -> apple/Iris.xcodeproj (gitignored)
	cd $(APPLE_DIR) && xcodegen generate --spec project.yml

.PHONY: theme
theme: ## Regenerate IrisUI/Theme from the pinned basalt-ui tokens
	cd $(APPLE_DIR)/tools && bun install --frozen-lockfile && bun gen-theme.ts

.PHONY: check-theme
check-theme: ## Theme drift: BasaltTokens.generated.swift equals basalt-ui's tokens (bun only; in make check, so check.yml runs it on Linux)
	cd $(APPLE_DIR)/tools && bun install --frozen-lockfile && bun gen-theme.ts --check

.PHONY: icons
icons: ## Render the iOS and Mac app icons from apple/branding/logo.svg
	cd $(APPLE_DIR)/tools && bun install --frozen-lockfile && bun gen-app-icons.ts

.PHONY: lint-apple
lint-apple: ## swift format lint --strict over every Swift source
	swift format lint --strict -r $(SWIFT_DIRS)

# The Prose benchmark holds the main actor for minutes, and every real-WebPage test of its process waits behind it (a slow hosted
# runner passed the island tests' ceiling, Issue 4628). So it runs in a `swift test` of its own; it runs only with IRIS_BENCH=1.
BENCH_TEST := ProseBenchmarkTests/benchmark

.PHONY: test-packages
test-packages: ## swift test per package, then the Prose benchmark on its own (macOS host; iOS-only snapshot tests run in `snapshots`)
	@$(APPLE) sh -c 'for p in $(PACKAGES); do echo "== $$p"; (cd $(APPLE_DIR)/Packages/$$p && $(XCB_WATCH) swift test --disable-keychain --jobs $(SWIFT_JOBS) --skip $(BENCH_TEST)) || exit 1; done; \
	  if [ "$$IRIS_BENCH" = 1 ]; then echo "== IrisUI benchmark"; cd $(APPLE_DIR)/Packages/IrisUI && $(XCB_WATCH) swift test --disable-keychain --jobs $(SWIFT_JOBS) --filter $(BENCH_TEST); fi'

.PHONY: build-package
build-package: APPLE_STEP = $@-$(PKG)
build-package: ## swift build of one package and its tests (PKG=IrisUI), 2 jobs in the Apple slot: the compile check, never a bare swift build
	$(if $(filter $(PKG),$(PACKAGES)),,$(error usage: make build-package PKG=<one of: $(PACKAGES)>))
	@$(APPLE) sh -c 'cd $(APPLE_DIR)/Packages/$(PKG) && $(XCB_WATCH) swift build --disable-keychain --build-tests --jobs $(SWIFT_JOBS)'

.PHONY: build-apple
build-apple: generate ## xcodebuild build of every app scheme (Iris incl. both extensions on the simulator, IrisMac)
	@$(APPLE) $(MAKE) --no-print-directory _build-apple

# build-apple compiles for any iOS Simulator: it needs no runtime, so a host without the pinned OS (SIM_OS) still checks.
.PHONY: _build-apple
_build-apple: _build-ios _build-mac

.PHONY: _build-ios
_build-ios:
	$(XCB) -scheme Iris -destination 'generic/platform=iOS Simulator' build

.PHONY: _build-mac
_build-mac:
	$(XCB) -scheme IrisMac -destination 'platform=macOS' build

.PHONY: check-apple
check-apple: ## String catalogs, swift format lint, swift test per package, build of IrisMac and Iris (not Iris when IOS_IN_UITEST=true), IrisMacTests
	@$(APPLE_SIM) $(MAKE) --no-print-directory _check-apple

.PHONY: _check-apple
_check-apple:
	$(MAKE) check-strings
	$(MAKE) lint-apple
	$(MAKE) test-packages
	# apple.yml's uitest job builds the Iris scheme for its tests when it runs (IOS_IN_UITEST=true): only without it does this build the app.
	$(MAKE) generate
	$(if $(filter true,$(IOS_IN_UITEST)),,$(MAKE) _build-ios)
	$(MAKE) _build-mac
	$(XCB_RETRY) $(XCB) -scheme IrisMac -destination 'platform=macOS' $(XCB_TEST) test
	$(if $(CI),bun scripts/mac-shot-check.ts $(DD)/Build/Products/Debug/IrisMac.app)

# The references are English renders (a hosted runner's language); `String(localized:)` and `.formatted` follow the process language, so pin it: a mini whose simulator inherits a German host rendered the share sheet in German.
SNAPSHOT_LOCALE := -testLanguage en -testRegion US

.PHONY: snapshots
snapshots: ## IrisUI snapshot tests on the pinned simulator, in the app build's derived data so Textual compiles once (RECORD=1 re-records the references)
	@$(APPLE_SIM) sh -c 'cd $(APPLE_DIR)/Packages/IrisUI && TEST_RUNNER_RECORD=$(RECORD) $(XCB_RETRY) $(XCB_NICE) xcodebuild test -scheme IrisUI -destination "$(SIM_DEST)" -derivedDataPath $(DD) -jobs $(SWIFT_JOBS) $(XCB_CAP) $(XCB_AUTH) $(XCB_TEST) $(SNAPSHOT_LOCALE)'

.PHONY: uitest
uitest: XCB_SIGN := CODE_SIGN_IDENTITY=-
uitest: generate ## XCUITest flows on the pinned simulator (-IrisFakeCapture); ONLY="<Class>[/<test>] ..." runs those (UNIT=1 adds IrisTests); the full suite is CI's: refused locally
	@if [ -z "$(ONLY)" ] && [ -z "$$CI" ] && [ -z "$$IRIS_FULL_UITEST" ]; then \
		echo "  make uitest without ONLY=<Class>[/<test>] is CI's job (.github/workflows/apple.yml runs the full suite); locally run one class."; \
		echo "  Explicit owner request only: IRIS_FULL_UITEST=1 make uitest"; exit 1; fi
	@$(APPLE_SIM) $(XCB_RETRY) $(XCB) -scheme Iris -destination '$(SIM_DEST)' $(XCB_UITEST) $(foreach c,$(ONLY),-only-testing:IrisUITests/$(c)) $(if $(and $(ONLY),$(UNIT)),-only-testing:IrisTests) test

# --- Agent verification (TDD §9/§10, D17): boot the pinned simulator, run the app, look at it. Output lands in .artifacts/ (gitignored). ---
# The pinned device's UDID, resolved lazily from SIM_NAME/SIM_OS; empty when that device does not exist.
SIM_RUNTIME = com.apple.CoreSimulator.SimRuntime.iOS-$(subst .,-,$(SIM_OS))
SIM_UDID    = $(shell xcrun simctl list devices available -j | jq -r --arg rt '$(SIM_RUNTIME)' --arg n '$(SIM_NAME)' '.devices[$$rt] // [] | map(select(.name == $$n)) | first | .udid // empty')
APP_BUNDLE  := com.jkrumm.iris
ARTIFACTS   := .artifacts
# `snapshot-ui` right after a launch times out ("remote automation session"); give the app time to settle first.
UI_SETTLE   ?= 8

.PHONY: sim
sim: ## Boot the pinned simulator and block until it is ready (bootstatus -b); it stays booted until `make sim-down`
	@$(APPLE) $(MAKE) --no-print-directory _sim

.PHONY: sim-down
sim-down: ## Shut every simulator down
	@xcrun simctl shutdown all

.PHONY: sim-slim
sim-slim: ## (Re)apply scripts/sim-slim to the pinned simulator (disables posters, News, Spotlight, widgets, Siri ... : ~11 GiB -> a fraction); SIM_MEASURE=1 also cold-boots it and prints the RSS
	@FORCE=1 $(APPLE) scripts/sim-slim
	@$(if $(SIM_MEASURE),$(APPLE_SIM) scripts/sim-slim --measure)

.PHONY: _sim
_sim:
	@$(if $(CI),,scripts/sim-slim || echo "  sim-slim failed, the simulator boots stock")
	@u="$(SIM_UDID)"; [ -n "$$u" ] || { echo "  no simulator '$(SIM_NAME)' on iOS $(SIM_OS) (xcrun simctl list devices available)"; exit 1; }; \
	xcrun simctl boot "$$u" 2>/dev/null || true; \
	xcrun simctl bootstatus "$$u" -b >/dev/null; \
	echo "  simulator $(SIM_NAME) iOS $(SIM_OS) ready ($$u)"

.PHONY: run-sim
run-sim: generate ## Build Iris for the pinned simulator, install, launch (-IrisFakeCapture), print the pid; the simulator is shut down after (KEEP_SIM=1 keeps it)
	@$(APPLE_SIM) $(MAKE) --no-print-directory _run-sim

.PHONY: _run-sim
_run-sim: _sim
	$(XCB) -scheme Iris -destination 'platform=iOS Simulator,id=$(SIM_UDID)' build
	xcrun simctl install $(SIM_UDID) "$(APPLE_DIR)/.dd.noindex/Build/Products/Debug-iphonesimulator/Iris.app"
	xcrun simctl terminate $(SIM_UDID) $(APP_BUNDLE) 2>/dev/null || true
	xcrun simctl launch $(SIM_UDID) $(APP_BUNDLE) -IrisFakeCapture

.PHONY: screenshot
screenshot: ## Full-resolution PNG of the pinned simulator -> .artifacts/screenshot-<time>.png (NAME=<label> to rename; KEEP_SIM=1 keeps it booted)
	@$(APPLE_SIM) $(MAKE) --no-print-directory _screenshot

.PHONY: _screenshot
_screenshot: _sim
	@mkdir -p $(ARTIFACTS)
	@f="$(ARTIFACTS)/$(or $(NAME),screenshot-$$(date +%H%M%S)).png"; xcrun simctl io $(SIM_UDID) screenshot "$$f" 2>/dev/null && echo "  $$f"

.PHONY: ui-snapshot
ui-snapshot: ## Semantic UI element tree of the foreground app -> .artifacts/ui-snapshot.txt (refs e1, e2 ... for scripts/mbm tap; KEEP_SIM=1 keeps it booted)
	@$(APPLE_SIM) $(MAKE) --no-print-directory _ui-snapshot

.PHONY: _ui-snapshot
_ui-snapshot: _sim
	@mkdir -p $(ARTIFACTS)
	@sleep $(UI_SETTLE)
	@scripts/mbm ui-automation snapshot-ui --simulator-id $(SIM_UDID) > $(ARTIFACTS)/ui-snapshot.txt
	@cat $(ARTIFACTS)/ui-snapshot.txt

.PHONY: proof-apple
proof-apple: generate ## A verifier's proof of an Apple change in one slot: iOS simulator screenshot + UI tree, Mac window PNGs -> .artifacts/proof/<time>/ (PROOF_IOS=0 / PROOF_MAC=0 skip a half)
	@$(APPLE_SIM) scripts/apple-proof.sh

# --- Device (the paired iPhone; TDD §13, skill `device`). Every xcodebuild/devicectl job goes through scripts/apple-slot (the targets do it themselves). ---
# DEVICE_SIGNING=paid (default: the paid team, headless with the ASC Team key from op://mini/apple-developer, entitlements as tracked) | personal
# (the free Personal Team Xcode knows, no Push/App Groups); TEAM=<id> overrides the team; IRIS_DEVICE_ID overrides the phone. Nothing here is
# tracked: team, key and device resolve at runtime (scripts/device-lib.sh).
# --- TestFlight (Wave 22 P2, skill `apple-dev`). Through scripts/apple-slot like every xcodebuild job (the poller's release hook wraps its whole make call the same way). ---
# UPLOAD=0 (default until the App Store Connect app record exists): a signed .ipa in .artifacts/testflight/export; UPLOAD=1: export and upload.
# Team id and the ASC Team key come from op://mini/apple-developer via secrets-run (scripts/apple-signing-key.sh); CFBundleVersion = <commit count>.<UTC epoch hours> (a same-sha rebuild still gets a new number);
# the marketing version is `bun scripts/version.ts` (the Mac release of the same sha gets the same one). DRY_RUN=1 prints version and build only.
UPLOAD ?= 0
.PHONY: testflight
testflight: ## Archive Iris (Release), export a signed .ipa (UPLOAD=0, default) or upload to TestFlight (UPLOAD=1)
	@UPLOAD=$(UPLOAD) $(APPLE) scripts/testflight.sh

.PHONY: device-build
device-build: generate ## Signed Debug build of Iris + extensions for the paired iPhone (first run registers the device)
	@$(APPLE) scripts/device-build.sh

.PHONY: device-run
device-run: ## Install the last device build on the iPhone, launch it (ARGS="-flag ..." go to the app), screenshot -> .artifacts/device-<time>.png
	@$(APPLE) scripts/device-run.sh $(ARGS)

.PHONY: device-screenshot
device-screenshot: ## Full-resolution PNG of the iPhone -> .artifacts/device-<time>.png (NAME=<label> to rename)
	scripts/device-screenshot.sh $(NAME)

.PHONY: device
device: ## Build, sign, install, launch and screenshot Iris on the paired iPhone (in sequence, also under make -j)
	@$(APPLE) $(MAKE) --no-print-directory _device

.PHONY: _device
_device:
	$(MAKE) device-build
	$(MAKE) device-run

# --- Mac release (TDD §5 "Updates", skill `apple-dev`). Through scripts/apple-slot like every xcodebuild job. ---
# IDENTITY=development (Apple Development, no notarization, draft only) | developer-id (notarized + stapled; needs the certificate in the keychain);
# PUBLISH=draft (never served as releases/latest) | release. SIGNING_ONLY=1 stops after the signature check. DRY_RUN=1 prints the version, the tag
# and the release notes only. The tag is mac-v<version>-<build>; the notes (the changie fragments added since the previous release) go in the appcast and the release body.
.PHONY: mac-release
mac-release: ## Sign, zip and publish a Sparkle release of IrisMac: IDENTITY=development|developer-id [PUBLISH=draft|release]
	@$(APPLE) scripts/mac-release.sh
