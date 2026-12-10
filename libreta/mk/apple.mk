# macOS app (App/project.yml, XcodeGen; docs/APP_NOTES.md).
#
#   make app             generate the Xcode project and build the macOS app (Debug)
#   make app-test        app logic tests (LibretaTests: no UI, never launches the app)
#   make ui-build        build the app and its XCUITest bundle (build-for-testing; runs nothing)
#   make e2e-ui          macOS XCUITest suite: TAKES CONTROL OF THE MOUSE AND KEYBOARD (hold the GUI lock)
#   make perf-ui         Release build: pan/zoom frame times, 300-page open, wet ink latency (informative; GUI too)
#
# Every run uses temporary libraries (LIBRETA_HOME = mktemp -d, or /private/tmp/libreta-e2e-* for the UI tests);
# UI test runs always pass the test timeouts (UI_TIMEOUTS) so a stuck app cannot hold the mouse forever, and run
# under deadlines (App/Scripts/xcodebuild-watchdog.sh: the first test must start within UI_START seconds, the run
# end within UI_DEADLINE) so a runner that never starts cannot hold the GUI lock. Both refuse to start when
# developer tools access is disabled (a password dialog would block them).

.PHONY: app app-test ui-build e2e-ui perf-ui project install-app e2e-ui-check devtools-check

XCODEBUILD    ?= xcodebuild
XCODEGEN      ?= xcodegen
CONFIGURATION ?= Debug
APP_PROJECT   := App/Libreta.xcodeproj
APP_SCHEME    := Libreta
APP_DERIVED   := App/.build
APP_DEST      := platform=macOS
CLI_DEBUG      = $(ROOT)/.build/debug/libreta
# The sandboxed UI test runner can only read, write and execute under /private/tmp (LibretaUITests.entitlements):
# failure artifacts are staged there, and the CLI (the second process of CA2) is copied there.
UI_STAGING    := /private/tmp/libreta-e2e-artifacts
UI_CLI_DIR    := /private/tmp/libreta-e2e-cli
# `make e2e-ui UI_TESTS=LibretaUITests/EditorUITests/test_CA1_…` reruns single tests (space-separated).
UI_TESTS      ?= LibretaUITests
PERF_UI_TESTS := LibretaUITests/PerformanceUITests
PERF_DIR      := /private/tmp/libreta-perf-ui
PERF_CONFIGURATION ?= Release
UI_TIMEOUTS   := -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
                 -maximum-test-execution-time-allowance 420
APPS_DIR      ?= $(HOME)/Applications
UI_WATCHDOG   := $(ROOT)/App/Scripts/xcodebuild-watchdog.sh
UI_START      ?= 300
UI_DEADLINE   ?= 2700
PERF_DEADLINE ?= 1200

# Recursive (=) so that perf-ui's target-specific CONFIGURATION reaches its ui-build prerequisite.
APP_FLAGS = -project $(APP_PROJECT) -scheme $(APP_SCHEME) -configuration $(CONFIGURATION) \
            -derivedDataPath $(APP_DERIVED) -destination '$(APP_DEST)'

INSTALL_EXTRA += install-app
# `make e2e` runs the app logic tests too (no GUI); e2e-ui and perf-ui stay manual.
E2E_EXTRA += app-test

project:
	cd App && $(XCODEGEN) generate --quiet

app: project
	$(XCODEBUILD) $(APP_FLAGS) build

app-test: project
	@home="$$(mktemp -d -t libreta-app-test)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIBRETA_HOME="$$home" TEST_RUNNER_LIBRETA_HOME="$$home" $(XCODEBUILD) $(APP_FLAGS) -parallel-testing-enabled NO \
		-only-testing:LibretaTests test

ui-build: project
	$(XCODEBUILD) $(APP_FLAGS) build-for-testing

e2e-ui: devtools-check e2e-ui-check ui-build
	@echo ""
	@echo "  WARNING: the XCUITest suite takes control of the mouse and keyboard."
	@echo "  Do not touch the computer until it finishes. Press Ctrl-C within 5 s to cancel."
	@echo ""
	@sleep 5
	$(SWIFT) build --product libreta
	@rm -rf "$(UI_STAGING)" "$(UI_CLI_DIR)" "$(ARTIFACTS)/ui"; mkdir -p "$(ARTIFACTS)" "$(UI_CLI_DIR)"
	@install -m 0755 "$(CLI_DEBUG)" "$(UI_CLI_DIR)/libreta"
	@install -m 0644 shared/mathjax/mathjax-tex-svg.js "$(UI_CLI_DIR)/mathjax-tex-svg.js"
	@status=0; \
	result="$(ARTIFACTS)/LibretaUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	TEST_RUNNER_LIBRETA_CLI="$(UI_CLI_DIR)/libreta" TEST_RUNNER_LIBRETA_E2E_ARTIFACTS="$(UI_STAGING)" \
		"$(UI_WATCHDOG)" --start $(UI_START) --total $(UI_DEADLINE) --runner LibretaUITests-Runner \
		--log "$(ARTIFACTS)/LibretaUITests.log" -- \
		$(XCODEBUILD) $(APP_FLAGS) -resultBundlePath "$$result" \
		$(UI_TIMEOUTS) $(addprefix -only-testing:,$(UI_TESTS)) -skip-testing:$(PERF_UI_TESTS) \
		test-without-building || status=$$?; \
	if [ -d "$(UI_STAGING)" ]; then mkdir -p "$(ARTIFACTS)/ui"; cp -R "$(UI_STAGING)/." "$(ARTIFACTS)/ui/"; fi; \
	echo "UI test results: $$result"; \
	if [ $$status -ne 0 ]; then echo "UI tests failed: screenshots and library copies in $(ARTIFACTS)/ui"; fi; \
	exit $$status

# A UI test runner is attached to a debugger: without developer tools access macOS shows a password dialog that
# blocks the run (and covers the window under test). Refuse to start instead.
devtools-check:
	@DevToolsSecurity -status 2>&1 | grep -q enabled || { \
		echo "BLOCKED: developer tools access is disabled (DevToolsSecurity -status), so UI tests would wait on a" >&2; \
		echo "  password dialog. Run 'sudo DevToolsSecurity -enable' once, then retry." >&2; exit 3; }

# e2e-ui never runs the measurement class (it would only slow the suite down).
e2e-ui-check:
	@for t in $(UI_TESTS); do \
		case "$$t" in $(PERF_UI_TESTS)|$(PERF_UI_TESTS)/*) \
			echo "e2e-ui: $$t is the perf measurement, which e2e-ui never runs; use 'make perf-ui'" >&2; exit 2;; \
		esac; \
	done

# Informative: prints the numbers (docs/APP_NOTES.md "Performance") and exits 0 whatever they are; only a build
# error fails it. Like e2e-ui it does not take the GUI lock itself.
perf-ui: CONFIGURATION = $(PERF_CONFIGURATION)
perf-ui: devtools-check ui-build
	@echo ""
	@echo "  WARNING: the measurement takes control of the mouse and keyboard (about 2 minutes)."
	@echo ""
	@sleep 3
	$(SWIFT) build --product libreta
	@mkdir -p "$(ARTIFACTS)" "$(UI_CLI_DIR)" "$(PERF_DIR)"
	@install -m 0755 "$(CLI_DEBUG)" "$(UI_CLI_DIR)/libreta"
	@install -m 0644 shared/mathjax/mathjax-tex-svg.js "$(UI_CLI_DIR)/mathjax-tex-svg.js"
	@rm -f "$(PERF_DIR)/summary.txt" "$(PERF_DIR)/xcodebuild.log"
	@status=0; \
	result="$(ARTIFACTS)/LibretaPerfUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	TEST_RUNNER_LIBRETA_CLI="$(UI_CLI_DIR)/libreta" TEST_RUNNER_LIBRETA_E2E_ARTIFACTS="$(UI_STAGING)" \
	TEST_RUNNER_LIBRETA_PERF_SUMMARY="$(PERF_DIR)/summary.txt" \
		"$(UI_WATCHDOG)" --start $(UI_START) --total $(PERF_DEADLINE) --runner LibretaUITests-Runner \
		--log "$(PERF_DIR)/xcodebuild.log" -- \
		$(XCODEBUILD) $(APP_FLAGS) -resultBundlePath "$$result" $(UI_TIMEOUTS) \
		-only-testing:$(PERF_UI_TESTS) test-without-building > /dev/null || status=$$?; \
	echo ""; \
	echo "== perf-ui ($(CONFIGURATION) build; budgets: pan/zoom p95 frame <= 33 ms, 300-page open <= 1000 ms)"; \
	if [ -s "$(PERF_DIR)/summary.txt" ]; then sed 's/^/   /' "$(PERF_DIR)/summary.txt"; else echo "   no measurement was recorded"; fi; \
	echo "   result bundle: $$result"; \
	if [ $$status -ne 0 ]; then \
		echo "   NOTE: the measurement run did not finish cleanly (xcodebuild exit $$status, log $(PERF_DIR)/xcodebuild.log):"; \
		grep -E "error:|Test Case .*(failed|passed)" "$(PERF_DIR)/xcodebuild.log" | tail -15 | sed 's/^/     /' || true; \
	fi; \
	echo "perf-ui is informative: it never fails the build."

# Release build of the app copied to ~/Applications (part of `make install`).
install-app: CONFIGURATION = Release
install-app: project
	$(XCODEBUILD) $(APP_FLAGS) build
	mkdir -p "$(APPS_DIR)"
	rm -rf "$(APPS_DIR)/Libreta.app"
	cp -R "$(APP_DERIVED)/Build/Products/Release/Libreta.app" "$(APPS_DIR)/Libreta.app"
	@echo "Installed $(APPS_DIR)/Libreta.app"
