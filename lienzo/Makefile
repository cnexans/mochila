# Lienzo — build, test and end-to-end targets (docs/SPEC.md "Test suites").
#
#   make build        CLI + core (swift build)
#   make test         core + CLI + MCP tests (swift test)
#   make app          generate the Xcode project and build the macOS app
#   make app-test     app logic tests (LienzoTests: no UI, never launches the app)
#   make ui-build     build the app and the XCUITest bundle (build-for-testing; runs nothing)
#   make e2e-durability  kill -9 during CLI writes loses no committed data (scripts/durability.sh)
#   make e2e-perf     500-card board: CLI read budgets + core measure tests (scripts/perf.sh)
#   make e2e-noui     test + durability + perf (safe to run while you work)
#   make e2e-ui       XCUITest suite: TAKES CONTROL OF THE MOUSE AND KEYBOARD
#                     (UI_TESTS=LienzoUITests/<Class>[/<test>] runs a subset). CA6 is only a
#                     regression guard here (500-card board renders, 3 pan/zoom sequences, p95 < 45 ms);
#                     the CA6 budget (p95 at most 33 ms) is judged only by make perf-ui, run by hand.
#                     A test that runs longer than its allowance fails (2 minutes, at most 5). The CA6
#                     measurement class is refused here: use make perf-ui
#   make perf-ui      CA6 measurement, also TAKES CONTROL OF THE MOUSE AND KEYBOARD: launch time and
#                     pan/zoom step latency (event to committed frame) on a 500-card board in a Release
#                     build (PERF_CONFIGURATION=Debug measures Debug), printed as median / p95 / worst
#                     and the share of steps over one 60 Hz frame (16.7 ms), judged against the CA6
#                     budget p95 of at most 33 ms (two 60 Hz frames, not 60 fps) and compared with
#                     docs/perf-baseline.txt (a REGRESSION vs baseline line when worse); test timeouts
#                     are on (a hung run stops after 5 minutes); informative, never fails the build
#   make e2e          everything except e2e-ui and perf-ui: make-check, e2e-noui, app-test, e2e-ipad (iPad
#                     simulator), e2e-android (JDK, Android SDK, lienzo_e2e AVD) and conformance (Swift + Kotlin)
#   make make-check   self-check of these rules without building or running anything: help prints cleanly,
#                     and every UI test run (e2e-ui, perf-ui, e2e-ipad) has test timeouts on
#   make install      lienzo → ~/.local/bin, Lienzo.app → ~/Applications
#
# Every test target runs against temporary libraries (LIENZO_HOME = mktemp -d); the user's library in
# ~/Library/Application Support/Lienzo is never opened. UI test failures leave screenshots and a copy
# of the database in e2e-artifacts/.

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := build

ROOT          := $(abspath .)
SWIFT         ?= swift
XCODEBUILD    ?= xcodebuild
XCODEGEN      ?= xcodegen
CONFIGURATION ?= Debug
PROJECT       := App/Lienzo.xcodeproj
SCHEME        := Lienzo
DERIVED       := App/.build
DESTINATION   := platform=macOS
CLI_DEBUG     := $(ROOT)/.build/debug/lienzo
ARTIFACTS     := $(ROOT)/e2e-artifacts
# The sandboxed UI test runner can only write under /private/tmp (LienzoUITests.entitlements); its
# failure artifacts are staged there and copied into $(ARTIFACTS) after the run.
UI_STAGING    := /private/tmp/lienzo-e2e-artifacts
# The same sandbox only lets the runner read (and so execute) files under /private/tmp: the CLI that
# plays the agent (AgentSimulator) is copied there before the run.
UI_CLI_DIR    := /private/tmp/lienzo-e2e-cli
# `make e2e-ui UI_TESTS=LienzoUITests/NavigationUITests/test_CA9_…` reruns single tests (space-separated).
UI_TESTS      ?= LienzoUITests
# CA6 measurement class: run by `make perf-ui` only, never by `make e2e-ui`.
PERF_UI_TESTS := LienzoUITests/PerformanceMeasurementUITests
# The sandboxed runner writes the measurement summary under /private/tmp; `make perf-ui` prints it.
PERF_DIR      := /private/tmp/lienzo-perf-ui
# CA6 is measured on a Release build (what users run); the blocking suites stay on CONFIGURATION.
PERF_CONFIGURATION ?= Release
# Checked-in reference numbers `make perf-ui` compares with (key=value lines, see the file).
PERF_BASELINE := $(ROOT)/docs/perf-baseline.txt
# UI tests fail after their execution time allowance instead of hanging (LienzoUITestCase sets 2 minutes,
# the CA6 guard 4, the perf-ui measurement 5); no allowance can exceed the maximum. Every xcodebuild run
# of UI tests passes them (e2e-ui, perf-ui; mk/ipad.mk has IPAD_UI_TIMEOUTS): `make make-check` verifies it.
UI_TIMEOUTS   := -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
                 -maximum-test-execution-time-allowance 300
PREFIX       ?= $(HOME)/.local
APPS_DIR      ?= $(HOME)/Applications

# Recursive (=) so that perf-ui's target-specific CONFIGURATION reaches its ui-build prerequisite.
XCODEBUILD_FLAGS = -project $(PROJECT) -scheme $(SCHEME) -configuration $(CONFIGURATION) \
                   -derivedDataPath $(DERIVED) -destination '$(DESTINATION)'

.PHONY: build test project app app-test ui-build e2e-durability e2e-perf e2e-noui e2e-ui perf-ui e2e install clean help make-check

# The "#   make …" lines (and their continuations) of this file and of mk/*.mk. They are printed verbatim,
# so a make variable written in them would show up unexpanded: the target refuses such a line.
help:
	@text="$$(grep -h '^#   ' Makefile $(wildcard mk/*.mk) | sed 's/^#//')"; \
	if grep -n '\$$[({]' <<<"$$text" >&2; then \
		echo "make help: the lines above contain a make variable, which help prints verbatim" >&2; exit 1; \
	fi; \
	printf '%s\n' "$$text"

build:
	$(SWIFT) build

# Core + CLI + MCP suites. Tests create their own temporary libraries; LIENZO_HOME is also pointed at
# a throwaway directory so nothing can fall back to the real library.
test:
	@home="$$(mktemp -d -t lienzo-test)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIENZO_HOME="$$home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 $(SWIFT) test

project:
	cd App && $(XCODEGEN) generate --quiet

app: project
	$(XCODEBUILD) $(XCODEBUILD_FLAGS) build

app-test: project
	@home="$$(mktemp -d -t lienzo-app-test)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIENZO_HOME="$$home" $(XCODEBUILD) $(XCODEBUILD_FLAGS) -parallel-testing-enabled NO \
		-only-testing:LienzoTests test

ui-build: project
	$(XCODEBUILD) $(XCODEBUILD_FLAGS) build-for-testing

e2e-durability:
	ARTIFACTS="$(ARTIFACTS)/durability" scripts/durability.sh

e2e-perf:
	scripts/perf.sh

e2e-noui: test e2e-durability e2e-perf
	@echo "e2e-noui: OK (core + CLI + MCP tests, durability, perf)"

e2e-ui: e2e-ui-check ui-build
	@echo ""
	@echo "  ⚠️  WARNING: the XCUITest suite takes control of the mouse and keyboard."
	@echo "     Do not touch the computer until it finishes. Press Ctrl-C within 5 s to cancel."
	@echo ""
	@# XCUITest needs macOS Automation Mode. When it requires authentication, macOS shows a password
	@# prompt; nobody answering it makes the runner fail with "Timed out while enabling automation mode".
	@if command -v automationmodetool >/dev/null 2>&1 && \
	    { automationmodetool 2>&1 || true; } | grep -q "requires user authentication"; then \
		echo "  NOTE: macOS will ask for an administrator password to enable Automation Mode (answer it within 60 s)."; \
		echo "        To run UI tests unattended: sudo automationmodetool enable-automationmode-without-authentication"; \
		echo ""; \
	fi
	@sleep 5
	$(SWIFT) build --product lienzo
	@# Failure artifacts describe the latest run only (the .xcresult bundles keep the history).
	@rm -rf "$(UI_STAGING)" "$(UI_CLI_DIR)" "$(ARTIFACTS)/ui"; mkdir -p "$(ARTIFACTS)" "$(UI_CLI_DIR)"
	@install -m 0755 "$(CLI_DEBUG)" "$(UI_CLI_DIR)/lienzo"
	@status=0; \
	result="$(ARTIFACTS)/LienzoUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	TEST_RUNNER_LIENZO_CLI="$(UI_CLI_DIR)/lienzo" TEST_RUNNER_LIENZO_E2E_ARTIFACTS="$(UI_STAGING)" \
		$(XCODEBUILD) $(XCODEBUILD_FLAGS) -resultBundlePath "$$result" \
		$(UI_TIMEOUTS) $(addprefix -only-testing:,$(UI_TESTS)) -skip-testing:$(PERF_UI_TESTS) \
		test-without-building || status=$$?; \
	if [ -d "$(UI_STAGING)" ]; then mkdir -p "$(ARTIFACTS)/ui"; cp -R "$(UI_STAGING)/." "$(ARTIFACTS)/ui/"; fi; \
	echo "UI test results: $$result"; \
	if [ $$status -ne 0 ]; then echo "UI tests failed: screenshots and database copies in $(ARTIFACTS)/ui"; fi; \
	exit $$status

# e2e-ui always skips the CA6 measurement class, so naming it in UI_TESTS would run nothing and pass.
.PHONY: e2e-ui-check
e2e-ui-check:
	@for t in $(UI_TESTS); do \
		case "$$t" in $(PERF_UI_TESTS)|$(PERF_UI_TESTS)/*) \
			echo "e2e-ui: $$t is the CA6 measurement, which e2e-ui never runs; use 'make perf-ui'" >&2; exit 2;; \
		esac; \
	done

# CA6 frame-rate measurement (docs/APP_NOTES.md, CA6). Informative: it prints the numbers and exits 0
# whatever they are, also when the measurement run fails; only a build error fails the target. Like
# e2e-ui it does not take the GUI lock (/private/tmp/lienzo-ui.lock) itself: when other UI runs share
# the Mac, wrap the make call in it.
# Compares metrics.txt (key=value, written by PerformanceMeasurementUITests) with the baseline: one line per
# metric, and "REGRESSION vs baseline" when a value exceeds baseline × tolerance. Never fails.
define PERF_COMPARE_AWK
FNR == NR { if ($$0 !~ /^#/ && NF == 2) base[$$1] = $$2; next }
NF == 2 { now[$$1] = $$2 }
END {
	tol = ("tolerance" in base) ? base["tolerance"] : 1.25
	if (("configuration" in base) && base["configuration"] != cfg)
		printf "NOTE: baseline measured on a %s build, this run is %s\n", base["configuration"], cfg
	n = split("pan_zoom_median_ms pan_zoom_p95_ms pan_zoom_over_frame_pct launch_median_ms first_render_ms", keys, " ")
	for (i = 1; i <= n; i++) {
		k = keys[i]
		if (!(k in now) || !(k in base)) continue
		flag = (now[k] > base[k] * tol) ? "REGRESSION vs baseline: " : "vs baseline: "
		printf "%s%s %.1f (baseline %.1f, tolerance x%.2f)\n", flag, k, now[k], base[k], tol
	}
}
endef
export PERF_COMPARE_AWK

perf-ui: CONFIGURATION = $(PERF_CONFIGURATION)
perf-ui: ui-build
	@echo ""
	@echo "  ⚠️  WARNING: the CA6 measurement takes control of the mouse and keyboard (about 2 minutes)."
	@echo "     Do not touch the computer until it finishes. Press Ctrl-C within 5 s to cancel."
	@echo ""
	@sleep 5
	$(SWIFT) build --product lienzo
	@mkdir -p "$(ARTIFACTS)" "$(UI_CLI_DIR)" "$(PERF_DIR)"
	@install -m 0755 "$(CLI_DEBUG)" "$(UI_CLI_DIR)/lienzo"
	@rm -f "$(PERF_DIR)/summary.txt" "$(PERF_DIR)/metrics.txt" "$(PERF_DIR)/xcodebuild.log"
	@status=0; \
	result="$(ARTIFACTS)/LienzoPerfUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	TEST_RUNNER_LIENZO_CLI="$(UI_CLI_DIR)/lienzo" TEST_RUNNER_LIENZO_E2E_ARTIFACTS="$(UI_STAGING)" \
	TEST_RUNNER_LIENZO_PERF_SUMMARY="$(PERF_DIR)/summary.txt" TEST_RUNNER_LIENZO_PERF_METRICS="$(PERF_DIR)/metrics.txt" \
		$(XCODEBUILD) $(XCODEBUILD_FLAGS) -resultBundlePath "$$result" $(UI_TIMEOUTS) \
		-only-testing:$(PERF_UI_TESTS) test-without-building > "$(PERF_DIR)/xcodebuild.log" 2>&1 || status=$$?; \
	echo ""; \
	echo "== perf-ui: CA6 on a 500-card board ($(CONFIGURATION) build; budget: p95 step of at most 33 ms = 2 frames at 60 Hz)"; \
	if [ -s "$(PERF_DIR)/summary.txt" ]; then sed 's/^/   /' "$(PERF_DIR)/summary.txt"; else echo "   no measurement was recorded"; fi; \
	if [ -s "$(PERF_DIR)/metrics.txt" ] && [ -f "$(PERF_BASELINE)" ]; then \
		LC_ALL=C awk -F= -v cfg="$(CONFIGURATION)" "$$PERF_COMPARE_AWK" "$(PERF_BASELINE)" "$(PERF_DIR)/metrics.txt" | sed 's/^/   /' || true; \
	fi; \
	echo "   result bundle: $$result"; \
	if [ $$status -ne 0 ]; then \
		echo "   NOTE: the measurement run did not finish cleanly (xcodebuild exit $$status, log $(PERF_DIR)/xcodebuild.log):"; \
		grep -E "error:|Test Case .*(failed|passed)" "$(PERF_DIR)/xcodebuild.log" | tail -15 | sed 's/^/     /' || true; \
	fi; \
	echo "perf-ui is informative: it never fails the build."

# Platform fragments: mk/ipad.mk (ipad, e2e-ipad) and mk/android.mk (android, e2e-android, conformance).
# Each fragment appends its end-to-end targets to E2E_EXTRA (e.g. `E2E_EXTRA += e2e-ipad`); they are
# included here, before the `e2e` rule, because prerequisites are expanded when the rule is read.
E2E_EXTRA ?=
-include $(wildcard mk/*.mk)

# Self-check of the rules (prints nothing but the verdict; builds and runs nothing). A UI test run without
# test timeouts never applies the allowances the test classes set: if the app stops reporting idle, XCUITest
# waits 60 s before every action and the run holds the mouse and keyboard (and the GUI lock) with no limit.
# Each target's recipe is printed with `make -n`, continuation lines joined and split into commands; every
# command that runs a UI test bundle (-only-testing:...UITests) must pass -test-timeouts-enabled YES.
MAKE_CHECK_UI_TARGETS := e2e-ui perf-ui $(if $(filter e2e-ipad,$(E2E_EXTRA)),e2e-ipad)
make-check:
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) help > /dev/null
	@for t in $(MAKE_CHECK_UI_TARGETS); do \
		cmds="$$($(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n "$$t" 2>/dev/null \
			| awk '{ if (sub(/\\$$/, "")) { buf = buf $$0 } else { print buf $$0; buf = "" } }' \
			| tr ';' '\n' | grep -E -- '-only-testing:[^ ]*UITests' || true)"; \
		if [ -z "$$cmds" ]; then echo "make-check: '$$t' runs no UI test bundle (did its recipe change?)" >&2; exit 1; fi; \
		bad="$$(grep -v -- '-test-timeouts-enabled YES' <<<"$$cmds" || true)"; \
		if [ -n "$$bad" ]; then \
			echo "make-check: '$$t' runs UI tests without test timeouts (add the UI timeouts flags):" >&2; \
			echo "$$bad" | sed 's/^[[:space:]]*/   /' >&2; exit 1; \
		fi; \
	done
	@echo "make-check: OK (help, test timeouts on in $(MAKE_CHECK_UI_TARGETS))"

# docs/SPEC-MOBILE.md: `e2e` runs everything except `e2e-ui` (the macOS UI tests take over the mouse;
# run `make e2e-ui` on purpose).
e2e: make-check e2e-noui app-test $(E2E_EXTRA)
	@echo "e2e: OK ($(strip make-check e2e-noui app-test $(E2E_EXTRA)); run 'make e2e-ui' separately)"

install:
	$(SWIFT) build -c release --product lienzo
	mkdir -p "$(PREFIX)/bin"
	install -m 0755 "$$($(SWIFT) build -c release --show-bin-path)/lienzo" "$(PREFIX)/bin/lienzo"
	cd App && $(XCODEGEN) generate --quiet
	$(XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -configuration Release -derivedDataPath $(DERIVED) \
		-destination '$(DESTINATION)' build
	mkdir -p "$(APPS_DIR)"
	rm -rf "$(APPS_DIR)/Lienzo.app"
	cp -R "$(DERIVED)/Build/Products/Release/Lienzo.app" "$(APPS_DIR)/Lienzo.app"
	@echo "Installed $(PREFIX)/bin/lienzo and $(APPS_DIR)/Lienzo.app"

clean:
	$(SWIFT) package clean
	rm -rf "$(DERIVED)" "$(ARTIFACTS)"
