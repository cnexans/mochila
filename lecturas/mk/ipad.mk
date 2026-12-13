# iPad app (LecturasPad; App/project.yml, docs/APP_NOTES.md «iPad»). Simulator only: nothing is ever installed on a
# physical device.
#
#   make ipad            generate the Xcode project and build LecturasPad for the simulator 'iPad Pro 11-inch (M5)'
#                        (IPAD_SIM="<name>" to override)
#   make e2e-ipad        iPad logic tests (LecturasPadTests: touch routing and palm rejection, Pencil sample replay,
#                        double tap / squeeze, Space, the open-in launcher, CA8/CA10/CA14/CA17 logic and the shared
#                        library/reader/notes model tests on iPadOS), the CA10 round trip with the Mac CLI, then the
#                        XCUITests (LecturasPadUITests: CA3, CA4, CA5, CA7, Focus swipe) inside the shared GUI lock.
#                        CA10: 1. the Mac CLI exports mac.lecturas (App/LecturasPadTests/Scripts/ca10-fixture.sh make)
#                              2. the iPad logic tests import it, add a bookmark and export pad.lecturas
#                              3. the Mac CLI imports pad.lecturas and finds everything (ca10-fixture.sh check)
#                        Every xcodebuild run has deadlines (App/Scripts/xcodebuild-watchdog.sh); when no UI test
#                        started, the simulator is rebooted and the UI phase retried once; the lock is always
#                        released; a skipped UI test fails the target. Screenshots: e2e-artifacts/ipad-shots/.
#                        The UI phase includes the layout suite (PadLayoutUITests: every screen in portrait and
#                        landscape, controls inside the window, nothing overlapping; a 400 pt narrow window).
#   make e2e-ipad-air    the same on IPAD_SIM_EXTRA = 'iPad Air 11-inch (M3)' (820 × 1180 pt, the size of the user's
#                        iPad), screenshots in e2e-artifacts/ipad-air-shots/
#   make e2e-ipad-all    e2e-ipad, then e2e-ipad-air (part of `make e2e`)
#   make perf-ipad       Perf build in the simulator: Focus with 500 books, library opening, first page of a 1000-page
#                        PDF, budgets enforced (GUI lock; PadPerformanceUITests, which e2e-ipad skips)
#   make seed-wst-ipad   development data (D48): a stratified IPAD_SEED_COUNT-book subset of ~/wst-mirror/library
#                        (read-only; scripts/seed-wst.sh clones the books into a temporary LECTURAS_HOME through the
#                        CLI) copied into the simulator app's own library, then the app is launched and a screenshot
#                        saved to e2e-artifacts/ipad-seed/library.png
#
# Every test library is a throwaway directory under /private/tmp (shared by the simulator and the host); the user's
# library is never opened.

IPAD_SIM         ?= iPad Pro 11-inch (M5)
IPAD_SIM_EXTRA   ?= iPad Air 11-inch (M3)
IPAD_DERIVED     := App/.build-pad
IPAD_SCHEME      := LecturasPad
IPAD_BUNDLE      := dev.lecturas.Lecturas
IPAD_DESTINATION  = platform=iOS Simulator,name=$(IPAD_SIM)
IPAD_UI_LOCK     := /private/tmp/lienzo-ui.lock
IPAD_FIXTURE     := $(ROOT)/App/LecturasPadTests/Scripts/ca10-fixture.sh
IPAD_WATCHDOG    := $(ROOT)/App/Scripts/xcodebuild-watchdog.sh
IPAD_SIMCTL      := $(ROOT)/App/Scripts/ipad-simulator.sh
IPAD_SHOTS       ?= $(ARTIFACTS)/ipad-shots
IPAD_SEED_COUNT  ?= 60

IPAD_XCODEBUILD = $(XCODEBUILD) -project $(APP_PROJECT) -scheme $(IPAD_SCHEME) -configuration $(CONFIGURATION) \
                  -derivedDataPath $(IPAD_DERIVED) -destination '$(IPAD_DESTINATION)' -parallel-testing-enabled NO

# A UI test fails after its allowance (PadUITestCase: 150 s) instead of hanging.
IPAD_UI_TIMEOUTS := -test-timeouts-enabled YES -default-test-execution-time-allowance 150 \
                    -maximum-test-execution-time-allowance 300
# Deadlines of whole xcodebuild runs (seconds): the first test must start within *_START, the run end within
# *_DEADLINE, so a runner that never starts cannot hold the GUI lock.
IPAD_LOGIC_START    ?= 600
IPAD_LOGIC_DEADLINE ?= 1500
IPAD_UI_START       ?= 300
IPAD_UI_DEADLINE    ?= 4200

.PHONY: ipad e2e-ipad e2e-ipad-air e2e-ipad-all perf-ipad seed-wst-ipad

E2E_EXTRA += e2e-ipad-all

ipad: project
	$(IPAD_XCODEBUILD) build

# GUI test runs need developer tools access (the runner is attached to a debugger): without it a macOS «Developer
# Tools Access» password dialog blocks them forever, so it is checked first.
e2e-ipad: project
	@DevToolsSecurity -status 2>&1 | grep -q enabled || { \
		echo "e2e-ipad: BLOCKED: developer tools access is disabled (DevToolsSecurity -status), so the UI tests" >&2; \
		echo "  would wait on a password dialog. Run 'sudo DevToolsSecurity -enable' once, then retry." >&2; exit 3; }
	$(SWIFT) build --product lecturas
	$(IPAD_XCODEBUILD) build-for-testing
	@dir="$$(mktemp -d /private/tmp/lecturas-ipad-e2e.XXXXXX)"; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "== CA10 fixture: Mac CLI -> $$dir/mac.lecturas"; \
	"$(IPAD_FIXTURE)" make "$(CLI_DEBUG)" "$$dir" 2> /dev/null; \
	echo "== iPad logic tests (LecturasPadTests)"; \
	"$(IPAD_SIMCTL)" prepare "$(IPAD_SIM)"; \
	mkdir -p "$$dir/unused-home" "$$dir/unused-libreta"; \
	TEST_RUNNER_LECTURAS_HOME="$$dir/unused-home" TEST_RUNNER_LIBRETA_HOME="$$dir/unused-libreta" \
	TEST_RUNNER_LECTURAS_CA10_DIR="$$dir" \
		"$(IPAD_WATCHDOG)" --start $(IPAD_LOGIC_START) --total $(IPAD_LOGIC_DEADLINE) --log "$$dir/logic.log" -- \
		$(IPAD_XCODEBUILD) -only-testing:LecturasPadTests test-without-building > /dev/null \
		|| { grep -E "error:|failed|Executed" "$$dir/logic.log" | tail -40; exit 1; }; \
	grep -E "Executed [0-9]+ tests" "$$dir/logic.log" | tail -1; \
	grep -q "test_CA10_macCLIArchiveImportsOnIPad\]' passed" "$$dir/logic.log" \
		|| { echo "e2e-ipad: the CA10 import on iPad did not run" >&2; exit 1; }; \
	echo "== CA10: the Mac CLI imports the iPad export"; \
	"$(IPAD_FIXTURE)" check "$(CLI_DEBUG)" "$$dir" 2> /dev/null; \
	echo "== iPad UI tests (LecturasPadUITests), waiting for the GUI lock $(IPAD_UI_LOCK)"; \
	until mkdir "$(IPAD_UI_LOCK)" 2>/dev/null; do sleep 15; done; \
	trap 'rmdir "$(IPAD_UI_LOCK)" 2>/dev/null; rm -rf "$${dir:?}"' EXIT; \
	mkdir -p "$(ARTIFACTS)"; rm -rf "$(IPAD_SHOTS)"; \
	status=0; result=""; log=""; \
	"$(IPAD_SIMCTL)" prepare "$(IPAD_SIM)" || status=$$?; \
	for attempt in 1 2; do \
		[ $$status -eq 0 ] || break; \
		result="$(ARTIFACTS)/LecturasPadUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
		log="$(ARTIFACTS)/LecturasPadUITests-attempt$$attempt.log"; \
		TEST_RUNNER_LECTURAS_SCREENSHOT_DIR="$(IPAD_SHOTS)" \
			"$(IPAD_WATCHDOG)" --start $(IPAD_UI_START) --total $(IPAD_UI_DEADLINE) \
			--runner LecturasPadUITests-Runner --log "$$log" -- \
			$(IPAD_XCODEBUILD) -resultBundlePath "$$result" $(IPAD_UI_TIMEOUTS) \
			-only-testing:LecturasPadUITests -skip-testing:LecturasPadUITests/PadPerformanceUITests \
			test-without-building > /dev/null || status=$$?; \
		if [ $$status -eq 124 ] && [ $$attempt -eq 1 ] && ! grep -q "Test [Cc]ase .* started" "$$log"; then \
			echo "== no UI test started: rebooting the simulator and retrying once"; \
			status=0; \
			"$(IPAD_SIMCTL)" reboot "$(IPAD_SIM)" || status=$$?; \
			continue; \
		fi; \
		break; \
	done; \
	if [ $$status -ne 0 ] && [ $$status -ne 124 ] && [ -n "$$log" ] && grep -q "SIMULATOR-ORIENTATION-STUCK" "$$log"; then \
		failed="$$(sed -n "s/^Test Case '-\[LecturasPadUITests\.\([A-Za-z]*\) \([A-Za-z0-9_]*\)\]' failed.*/\1\/\2/p" "$$log" | sort -u)"; \
		stuck="$$(sed -n "s/.*error: -\[LecturasPadUITests\.\([A-Za-z]*\) \([A-Za-z0-9_]*\)\] : .*SIMULATOR-ORIENTATION-STUCK.*/\1\/\2/p" "$$log" | sort -u)"; \
		if [ -n "$$failed" ] && [ "$$failed" = "$$stuck" ]; then \
			echo "== the simulator ignored a rotation in every failed test: rebooting it and running them again"; \
			only=""; for t in $$failed; do only="$$only -only-testing:LecturasPadUITests/$$t"; done; \
			rerun="$(ARTIFACTS)/LecturasPadUITests-rotation-$$(date +%Y%m%d-%H%M%S).xcresult"; \
			"$(IPAD_SIMCTL)" reboot "$(IPAD_SIM)" && \
			TEST_RUNNER_LECTURAS_SCREENSHOT_DIR="$(IPAD_SHOTS)" \
				"$(IPAD_WATCHDOG)" --start $(IPAD_UI_START) --total 900 --runner LecturasPadUITests-Runner \
				--log "$(ARTIFACTS)/LecturasPadUITests-rotation.log" -- \
				$(IPAD_XCODEBUILD) -resultBundlePath "$$rerun" $(IPAD_UI_TIMEOUTS) $$only test-without-building > /dev/null \
				&& { status=0; echo "   passed on the rebooted simulator"; }; \
		fi; \
	fi; \
	xcrun simctl terminate "$$("$(IPAD_SIMCTL)" udid "$(IPAD_SIM)")" dev.lecturas.LecturasPadUITests.xctrunner > /dev/null 2>&1 || true; \
	rmdir "$(IPAD_UI_LOCK)" 2>/dev/null || true; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	[ -z "$$log" ] || grep -E "error:|' (passed|failed)|Executed [0-9]+ tests" "$$log" | sed 's/^/   /' | tail -40; \
	echo "iPad UI test results: $$result"; \
	if [ $$status -eq 0 ]; then \
		skipped="$$(xcrun xcresulttool get test-results summary --path "$$result" \
			| sed -n 's/^  "skippedTests" : \([0-9]*\).*/\1/p')"; \
		if [ -z "$$skipped" ]; then \
			echo "e2e-ipad: cannot read the skipped-test count from $$result" >&2; status=2; \
		elif [ "$$skipped" -ne 0 ]; then \
			echo "e2e-ipad: $$skipped UI test(s) skipped in $$result; every CA test must run" >&2; status=2; \
		fi; \
	fi; \
	exit $$status
	@echo "e2e-ipad: OK (screenshots in $(IPAD_SHOTS))"

# The user's iPad size. A separate make run, so the simulator name and the screenshot folder change for the whole
# recipe (the build products are the same: both are arm64 iOS simulators).
e2e-ipad-air:
	$(MAKE) e2e-ipad IPAD_SIM="$(IPAD_SIM_EXTRA)" IPAD_SHOTS="$(ARTIFACTS)/ipad-air-shots"

e2e-ipad-all: e2e-ipad e2e-ipad-air

# Perf configuration (Release optimization) in the simulator: PadPerformanceUITests with the Mac's budgets (Focus with
# 500 books p95 <= 16.7 ms and <= 1 % of frames > 33 ms, library -> first Focus frame < 700 ms, first page of a
# 1000-page PDF < 1 s). Simulator numbers depend on the host Mac.
IPAD_PERF_DIR := /private/tmp/lecturas-perf-ipad
perf-ipad: CONFIGURATION = $(PERF_CONFIGURATION)
perf-ipad: project
	@DevToolsSecurity -status 2>&1 | grep -q enabled || { echo "perf-ipad: BLOCKED: developer tools access is disabled" >&2; exit 3; }
	$(IPAD_XCODEBUILD) build-for-testing
	@until mkdir "$(IPAD_UI_LOCK)" 2>/dev/null; do echo "perf-ipad: waiting for the GUI lock $(IPAD_UI_LOCK)…"; sleep 15; done; \
	trap 'rmdir "$(IPAD_UI_LOCK)" 2>/dev/null || true' EXIT INT TERM; \
	mkdir -p "$(ARTIFACTS)" "$(IPAD_PERF_DIR)"; : > "$(IPAD_PERF_DIR)/summary.txt"; status=0; \
	"$(IPAD_SIMCTL)" prepare "$(IPAD_SIM)" || status=$$?; \
	result="$(ARTIFACTS)/LecturasPadPerfUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	[ $$status -ne 0 ] || TEST_RUNNER_LECTURAS_PERF_DIR="$(IPAD_PERF_DIR)" \
		"$(IPAD_WATCHDOG)" --start $(IPAD_UI_START) --total $(IPAD_UI_DEADLINE) --runner LecturasPadUITests-Runner \
		--log "$(IPAD_PERF_DIR)/xcodebuild.log" -- \
		$(IPAD_XCODEBUILD) -resultBundlePath "$$result" -test-timeouts-enabled YES \
		-default-test-execution-time-allowance 600 -maximum-test-execution-time-allowance 900 \
		-only-testing:LecturasPadUITests/PadPerformanceUITests test-without-building > /dev/null || status=$$?; \
	xcrun simctl terminate "$$("$(IPAD_SIMCTL)" udid "$(IPAD_SIM)")" dev.lecturas.LecturasPadUITests.xctrunner > /dev/null 2>&1 || true; \
	echo "== perf-ipad ($(CONFIGURATION), $(IPAD_SIM))"; \
	if [ -s "$(IPAD_PERF_DIR)/summary.txt" ]; then sed 's/^/   /' "$(IPAD_PERF_DIR)/summary.txt"; else echo "   no measurement was recorded"; fi; \
	echo "   result bundle: $$result"; \
	[ $$status -eq 0 ] || grep -E "error:|Test Case .*(failed|passed)" "$(IPAD_PERF_DIR)/xcodebuild.log" | tail -15 | sed 's/^/     /' || true; \
	exit $$status

# The seed is copied into the app's data container while the app is not running; the simulator keeps it until the app
# is deleted. wst is only read (scripts/seed-wst.py checks it did not change).
seed-wst-ipad: project
	$(IPAD_XCODEBUILD) build
	@seed="$$(mktemp -d /private/tmp/lecturas-seed-ipad.XXXXXX)"; trap 'rm -rf "$${seed:?}"' EXIT; \
	SEED_HOME="$$seed/home" SEED_COUNT=$(IPAD_SEED_COUNT) scripts/seed-wst.sh > /dev/null; \
	"$(IPAD_SIMCTL)" prepare "$(IPAD_SIM)"; \
	udid="$$("$(IPAD_SIMCTL)" udid "$(IPAD_SIM)")"; \
	xcrun simctl install "$$udid" "$(IPAD_DERIVED)/Build/Products/$(CONFIGURATION)-iphonesimulator/LecturasPad.app"; \
	xcrun simctl terminate "$$udid" $(IPAD_BUNDLE) > /dev/null 2>&1 || true; \
	data="$$(xcrun simctl get_app_container "$$udid" $(IPAD_BUNDLE) data)"; \
	lib="$$data/Library/Application Support/Lecturas"; \
	case "$$lib" in */Library/Developer/CoreSimulator/Devices/*/data/Containers/Data/Application/*) ;; \
		*) echo "seed-wst-ipad: unexpected app container: $$lib" >&2; exit 1;; esac; \
	rm -rf "$${lib:?}"; mkdir -p "$$(dirname "$$lib")"; \
	cp -Rc "$$seed/home" "$$lib"; \
	echo "seed-wst-ipad: $$(ls "$$lib/books" 2>/dev/null | wc -l | tr -d ' ') books in $$lib"; \
	xcrun simctl launch "$$udid" $(IPAD_BUNDLE) > /dev/null; \
	sleep 6; \
	mkdir -p "$(ARTIFACTS)/ipad-seed"; \
	xcrun simctl io "$$udid" screenshot "$(ARTIFACTS)/ipad-seed/library.png" > /dev/null 2>&1; \
	echo "seed-wst-ipad: screenshot $(ARTIFACTS)/ipad-seed/library.png"
