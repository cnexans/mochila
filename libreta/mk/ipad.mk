# iPad app (LibretaPad; App/project.yml, docs/APP_NOTES.md "iPad").
#
#   make ipad            generate the Xcode project and build LibretaPad for the iPad simulator
#   make e2e-ipad        iPad logic tests (LibretaPadTests: Pencil sample replay, palm rejection, shortcuts,
#                        «Escritura a texto» with Vision, CA10 with the Mac CLI) and XCUITests (LibretaPadUITests:
#                        CA1 CA2 CA4 CA5 CA6 CA7 CA8 CA10 CA11, CA12 budgets, Dynamic Type chrome, portrait library
#                        header, Papelera confirmations, in finger-drawing mode; about 8 minutes) on the simulator
#                        'iPad Pro 11-inch (M5)' (IPAD_SIM="<name>" to override). CA10 round trip:
#                        1. the Mac CLI builds a notebook and exports mac.libreta (LibretaPadTests/Scripts/ca10-fixture.sh)
#                        2. the iPad logic tests import it like the app, compare it id-independently, export pad.libreta
#                        3. the CLI imports pad.libreta into a fresh library and exports pad-cli.libreta
#                        4. a second logic-test phase compares pad-cli.libreta with pad.libreta and mac.libreta
#                        5. the UI tests import mac.libreta through the library and export it from the editor
#                        A skipped UI test fails the target; the UI phase waits for and holds the shared GUI lock.
#                        Every xcodebuild run has deadlines (App/Scripts/xcodebuild-watchdog.sh): a test runner
#                        that never starts is stopped and diagnosed, the UI phase is retried once on a rebooted
#                        simulator, and the lock is always released. A simulator that ignores rotation (portrait
#                        tests fail with SIMULATOR-ORIENTATION-STUCK) is rebooted and, when every failure of the run
#                        carries that marker, all the failed tests run again on it
#                        (App/Scripts/orientation-stuck-tests.sh picks them from the xcresult).
#
# Everything runs in throwaway libraries under /private/tmp (shared with the simulator); the user's library is never
# opened. Simulator only: nothing is installed on physical devices. The UI tests run inside the simulator (they do not
# move the Mac's mouse) but still take the shared GUI lock /private/tmp/lienzo-ui.lock, like every UI suite here.

IPAD_SIM         ?= iPad Pro 11-inch (M5)
IPAD_DERIVED     := App/.build-pad
IPAD_SCHEME      := LibretaPad
IPAD_DESTINATION  = platform=iOS Simulator,name=$(IPAD_SIM)
IPAD_UI_LOCK     := /private/tmp/lienzo-ui.lock
IPAD_FIXTURE     := $(ROOT)/App/LibretaPadTests/Scripts/ca10-fixture.sh
IPAD_ICON        := $(ROOT)/App/LibretaPad/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png

IPAD_XCODEBUILD = $(XCODEBUILD) -project $(APP_PROJECT) -scheme $(IPAD_SCHEME) -configuration $(CONFIGURATION) \
                  -derivedDataPath $(IPAD_DERIVED) -destination '$(IPAD_DESTINATION)' -parallel-testing-enabled NO

# A UI test fails after its allowance (PadUITestCase: 150 s) instead of hanging.
IPAD_UI_TIMEOUTS := -test-timeouts-enabled YES -default-test-execution-time-allowance 150 \
                    -maximum-test-execution-time-allowance 300
# Deadlines of whole xcodebuild runs, in seconds: the first test must start within *_START and the run must end
# within *_DEADLINE (App/Scripts/xcodebuild-watchdog.sh), so a runner that never starts cannot hold the GUI lock.
IPAD_WATCHDOG       := $(ROOT)/App/Scripts/xcodebuild-watchdog.sh
IPAD_SIMCTL         := $(ROOT)/App/Scripts/ipad-simulator.sh
IPAD_STUCK          := $(ROOT)/App/Scripts/orientation-stuck-tests.sh
IPAD_LOGIC_START    ?= 600
IPAD_LOGIC_DEADLINE ?= 1500
IPAD_UI_START       ?= 300
IPAD_UI_DEADLINE    ?= 2400
IPAD_PERF_SUMMARY   := $(ARTIFACTS)/ipad-perf.txt

.PHONY: ipad e2e-ipad

E2E_EXTRA += e2e-ipad

ipad: project
	$(IPAD_XCODEBUILD) build

# GUI test runs need developer tools access (the runner is attached to a debugger): without it a macOS «Developer
# Tools Access» password dialog blocks them forever, so it is checked first, before anything runs.
e2e-ipad: project
	@DevToolsSecurity -status 2>&1 | grep -q enabled || { \
		echo "e2e-ipad: BLOCKED: developer tools access is disabled (DevToolsSecurity -status), so the UI tests" >&2; \
		echo "  would wait on a password dialog. Run 'sudo DevToolsSecurity -enable' once, then retry." >&2; exit 3; }
	$(SWIFT) build --product libreta
	$(IPAD_XCODEBUILD) build-for-testing
	@dir="$$(mktemp -d /private/tmp/libreta-ipad-e2e.XXXXXX)"; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "== CA10 fixture: Mac CLI -> $$dir/mac.libreta"; \
	sips -z 90 120 "$(IPAD_ICON)" --out "$$dir/foto.png" > /dev/null; \
	"$(IPAD_FIXTURE)" "$(CLI_DEBUG)" "$$dir" "$$dir/foto.png"; \
	echo "== iPad logic tests (LibretaPadTests)"; \
	"$(IPAD_SIMCTL)" prepare "$(IPAD_SIM)"; \
	TEST_RUNNER_LIBRETA_HOME="$$dir/unused-home" TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" \
		"$(IPAD_WATCHDOG)" --start $(IPAD_LOGIC_START) --total $(IPAD_LOGIC_DEADLINE) --log "$$dir/logic.log" -- \
		$(IPAD_XCODEBUILD) -only-testing:LibretaPadTests test-without-building; \
	echo "== CA10: the Mac CLI imports the iPad export"; \
	test -s "$$dir/pad.libreta"; \
	mkdir -p "$$dir/cli-home"; \
	"$(CLI_DEBUG)" import "$$dir/pad.libreta" --home "$$dir/cli-home" > /dev/null; \
	"$(CLI_DEBUG)" export "CA10 Mac" --format libreta -o "$$dir/pad-cli.libreta" --home "$$dir/cli-home" > /dev/null; \
	TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" TEST_RUNNER_LIBRETA_CA10_PHASE=2 \
		"$(IPAD_WATCHDOG)" --start $(IPAD_LOGIC_START) --total $(IPAD_LOGIC_DEADLINE) --log "$$dir/logic2.log" -- \
		$(IPAD_XCODEBUILD) -only-testing:LibretaPadTests/ArchiveExchangeTests/testPadExportImportsIdenticallyWithCLI \
		test-without-building; \
	echo "== iPad UI tests (LibretaPadUITests), waiting for the GUI lock $(IPAD_UI_LOCK)"; \
	until mkdir "$(IPAD_UI_LOCK)" 2>/dev/null; do sleep 15; done; \
	trap 'rmdir "$(IPAD_UI_LOCK)" 2>/dev/null; rm -rf "$${dir:?}"' EXIT; \
	mkdir -p "$(ARTIFACTS)"; \
	rm -f "$(IPAD_PERF_SUMMARY)"; \
	status=0; result=""; \
	"$(IPAD_SIMCTL)" prepare "$(IPAD_SIM)" || status=$$?; \
	for attempt in 1 2; do \
		[ $$status -eq 0 ] || break; \
		result="$(ARTIFACTS)/LibretaPadUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
		log="$(ARTIFACTS)/LibretaPadUITests-attempt$$attempt.log"; \
		TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" TEST_RUNNER_LIBRETA_PERF_SUMMARY="$(IPAD_PERF_SUMMARY)" TEST_RUNNER_LIBRETA_SYNC_SHOTS="$(ARTIFACTS)/sync-ipad" \
			"$(IPAD_WATCHDOG)" --start $(IPAD_UI_START) --total $(IPAD_UI_DEADLINE) \
			--runner LibretaPadUITests-Runner --log "$$log" -- \
			$(IPAD_XCODEBUILD) -resultBundlePath "$$result" $(IPAD_UI_TIMEOUTS) \
			-only-testing:LibretaPadUITests test-without-building || status=$$?; \
		if [ $$status -eq 124 ] && [ $$attempt -eq 1 ] && ! grep -q "Test [Cc]ase .* started" "$$log"; then \
			echo "== no UI test started: rebooting the simulator and retrying once"; \
			status=0; \
			"$(IPAD_SIMCTL)" reboot "$(IPAD_SIM)" || status=$$?; \
			continue; \
		fi; \
		break; \
	done; \
	results="$$result"; \
	if [ $$status -ne 0 ] && [ $$status -ne 124 ] && [ -n "$$result" ] && grep -q "SIMULATOR-ORIENTATION-STUCK" "$$log"; then \
		stuck="$$("$(IPAD_STUCK)" "$$result")" || stuck=""; \
		if [ -n "$$stuck" ]; then \
			count="$$(grep -c . <<<"$$stuck")"; \
			echo "== the simulator ignored a rotation (SIMULATOR-ORIENTATION-STUCK) in every failed test: rebooting it"; \
			echo "   and running the $$count failed test(s) again:"; \
			sed 's/^-only-testing:/   /' <<<"$$stuck"; \
			rerun="$(ARTIFACTS)/LibretaPadUITests-rotation-$$(date +%Y%m%d-%H%M%S).xcresult"; \
			results="$$result $$rerun"; \
			"$(IPAD_SIMCTL)" reboot "$(IPAD_SIM)" && \
			TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" TEST_RUNNER_LIBRETA_PERF_SUMMARY="$(IPAD_PERF_SUMMARY)" TEST_RUNNER_LIBRETA_SYNC_SHOTS="$(ARTIFACTS)/sync-ipad" \
				"$(IPAD_WATCHDOG)" --start $(IPAD_UI_START) --total $$(( $(IPAD_UI_START) + 300 * count )) \
				--runner LibretaPadUITests-Runner --log "$(ARTIFACTS)/LibretaPadUITests-rotation.log" -- \
				$(IPAD_XCODEBUILD) -resultBundlePath "$$rerun" $(IPAD_UI_TIMEOUTS) $$stuck test-without-building \
				&& status=0; \
		else \
			echo "== the simulator ignored a rotation, but not every failure is a stuck rotation: rebooting it, no rerun"; \
			"$(IPAD_SIMCTL)" reboot "$(IPAD_SIM)" || true; \
		fi; \
	fi; \
	xcrun simctl terminate "$$("$(IPAD_SIMCTL)" udid "$(IPAD_SIM)")" dev.libreta.LibretaPadUITests.xctrunner > /dev/null 2>&1 || true; \
	rmdir "$(IPAD_UI_LOCK)" 2>/dev/null || true; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "iPad UI test results: $$results"; \
	if [ -s "$(IPAD_PERF_SUMMARY)" ]; then \
		echo "== CA12 on the iPad simulator ($(CONFIGURATION) build; budgets checked by PerformancePadUITests)"; \
		sed 's/^/   /' "$(IPAD_PERF_SUMMARY)"; \
	fi; \
	if [ $$status -eq 0 ]; then \
		for r in $$results; do \
			skipped="$$(xcrun xcresulttool get test-results summary --path "$$r" \
				| sed -n 's/^  "skippedTests" : \([0-9]*\).*/\1/p')"; \
			if [ -z "$$skipped" ]; then \
				echo "e2e-ipad: cannot read the skipped-test count from $$r" >&2; status=2; \
			elif [ "$$skipped" -ne 0 ]; then \
				echo "e2e-ipad: $$skipped UI test(s) skipped in $$r; every CA test must run" >&2; status=2; \
			fi; \
		done; \
	fi; \
	exit $$status
	@echo "e2e-ipad: OK"
