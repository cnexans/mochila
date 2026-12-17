# iPad app (docs/SPEC-MOBILE.md, docs/MOBILE_NOTES.md "iPad").
#
#   make ipad       generate the Xcode project and build LienzoPad (+ the "Guardar en Lienzo" Share
#                   Extension) for the iPad simulator
#   make ipad-device IPAD_TEAM=<team id>   build for a physical iPad (the user's own; automation
#                   never runs it): automatic signing with that Apple Developer team, see
#                   docs/MOBILE_NOTES.md "Installing on your iPad"
#   make e2e-ipad   iPad logic tests (LienzoPadTests) and XCUITests (LienzoPadUITests: CA13 canvas with
#                   touch and with a hardware keyboard (one short test per shortcut), CA14 share
#                   extension, CA16 .lienzo exchange, CA19 link previews (LinkPreviewUITests), the
#                   app going idle (AppIdleUITests); about 4.5 minutes) on the
#                   iPad Pro 11-inch (M5) simulator (IPAD_SIM="<name>" to override), plus the CA16
#                   round trip with the Mac CLI:
#                   1. the CLI builds a board and exports mac.lienzo (LienzoPadTests/Scripts/ca16-fixture.sh)
#                   2. the iPad tests import it, compare it id-independently and export pad.lienzo
#                   3. the CLI imports pad.lienzo into a fresh library and exports it again (pad-cli.lienzo)
#                   4. a second iPad test run compares pad-cli.lienzo with pad.lienzo and mac.lienzo
#                   A skipped UI test fails the target (LIENZO_ALLOW_SHARE_SKIP=1 allows skips), and
#                   a UI test that runs longer than its allowance fails (test timeouts are on: 2 minutes,
#                   1 for the keyboard tests). TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir under /private/tmp>
#                   makes the app log its run loop wake-ups and running animations, one file per test.
#
# Everything runs in throwaway libraries under /private/tmp (shared with the simulator); the user's
# library is never opened. Simulator only: nothing is installed on physical devices. The UI tests run
# inside the simulator (they do not move the Mac's mouse) but still take the shared GUI lock
# /private/tmp/lienzo-ui.lock, like every UI suite of this repository.

IPAD_SIM          ?= iPad Pro 11-inch (M5)
IPAD_DERIVED      := App/.build-pad
IPAD_SCHEME       := LienzoPad
IPAD_DESTINATION  := platform=iOS Simulator,name=$(IPAD_SIM)
IPAD_UI_LOCK      := /private/tmp/lienzo-ui.lock
IPAD_FIXTURE      := $(ROOT)/App/LienzoPadTests/Scripts/ca16-fixture.sh
IPAD_ICON         := $(ROOT)/App/LienzoPad/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png

IPAD_XCODEBUILD := $(XCODEBUILD) -project $(PROJECT) -scheme $(IPAD_SCHEME) -configuration $(CONFIGURATION) \
                   -derivedDataPath $(IPAD_DERIVED) -destination '$(IPAD_DESTINATION)' -parallel-testing-enabled NO

# Physical iPad: the project signs "to run locally" (simulator only). IPAD_TEAM switches the build to
# automatic signing with your team, which also provisions the app group group.dev.lienzo that the
# Share Extension needs. -allowProvisioningUpdates lets xcodebuild register the ids and the device.
IPAD_TEAM            ?=
IPAD_DEVICE_PRODUCTS := $(IPAD_DERIVED)/Build/Products/$(CONFIGURATION)-iphoneos

# UI tests fail after their execution time allowance (PadUITestCase.executionAllowance, 2 min;
# keyboardExecutionAllowance, 1 min) instead of hanging: if the app never reports idle, XCUITest waits
# 60 s before every action.
IPAD_UI_TIMEOUTS := -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
                    -maximum-test-execution-time-allowance 300

# Every UI test must run: a skipped test fails e2e-ipad (CA14's Safari share-sheet test fails instead
# of skipping). LIENZO_ALLOW_SHARE_SKIP=1 allows skips, for a simulator without that share sheet.
LIENZO_ALLOW_SHARE_SKIP ?=

.PHONY: ipad ipad-device e2e-ipad

ipad: project
	$(IPAD_XCODEBUILD) build

ipad-device: project
	@if [ -z "$(IPAD_TEAM)" ]; then \
		echo "ipad-device: set IPAD_TEAM=<your Apple Developer team id> (Xcode > Settings > Accounts; docs/MOBILE_NOTES.md)" >&2; \
		exit 2; \
	fi
	$(XCODEBUILD) -project $(PROJECT) -scheme $(IPAD_SCHEME) -configuration $(CONFIGURATION) \
		-derivedDataPath $(IPAD_DERIVED) -destination 'generic/platform=iOS' -allowProvisioningUpdates \
		DEVELOPMENT_TEAM=$(IPAD_TEAM) CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" build
	@echo "Built $(IPAD_DEVICE_PRODUCTS)/LienzoPad.app"
	@echo "Install it from Xcode (Window > Devices and Simulators) or with:"
	@echo "  xcrun devicectl device install app --device <your iPad> \"$(IPAD_DEVICE_PRODUCTS)/LienzoPad.app\""

e2e-ipad: project
	$(SWIFT) build --product lienzo
	@dir="$$(mktemp -d /private/tmp/lienzo-ipad-e2e.XXXXXX)"; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "== CA16 fixture: Mac CLI -> $$dir/mac.lienzo"; \
	sips -z 90 120 "$(IPAD_ICON)" --out "$$dir/foto.png" > /dev/null; \
	"$(IPAD_FIXTURE)" "$(CLI_DEBUG)" "$$dir" "$$dir/foto.png" > /dev/null; \
	echo "== iPad logic tests (LienzoPadTests)"; \
	TEST_RUNNER_LIENZO_CA16_DIR="$$dir" TEST_RUNNER_LIENZO_NO_NETWORK=1 TEST_RUNNER_LIENZO_NO_OPEN=1 \
		$(IPAD_XCODEBUILD) -only-testing:LienzoPadTests test; \
	echo "== CA16: the Mac CLI imports the iPad export"; \
	test -s "$$dir/pad.lienzo"; \
	LIENZO_HOME="$$dir/cli-home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 LIENZO_ACTOR=user \
		"$(CLI_DEBUG)" --format json import "$$dir/pad.lienzo" > /dev/null; \
	LIENZO_HOME="$$dir/cli-home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 LIENZO_ACTOR=user \
		"$(CLI_DEBUG)" export "/CA16 Mac" --format lienzo --with-children -o "$$dir/pad-cli.lienzo" > /dev/null; \
	TEST_RUNNER_LIENZO_CA16_DIR="$$dir" TEST_RUNNER_LIENZO_CA16_PHASE=2 \
		$(IPAD_XCODEBUILD) -only-testing:LienzoPadTests/CA16ArchiveTests/test_CA16_padExportImportsIdenticallyWithCLI \
		test-without-building; \
	echo "== iPad UI tests (LienzoPadUITests), waiting for the GUI lock $(IPAD_UI_LOCK)"; \
	until mkdir "$(IPAD_UI_LOCK)" 2>/dev/null; do sleep 15; done; \
	trap 'rmdir "$(IPAD_UI_LOCK)" 2>/dev/null; rm -rf "$${dir:?}"' EXIT; \
	mkdir -p "$(ARTIFACTS)"; \
	result="$(ARTIFACTS)/LienzoPadUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	status=0; \
	TEST_RUNNER_LIENZO_CA16_DIR="$$dir" TEST_RUNNER_LIENZO_ALLOW_SHARE_SKIP="$(LIENZO_ALLOW_SHARE_SKIP)" TEST_RUNNER_LIENZO_SYNC_SHOTS="$(ARTIFACTS)/sync-ipad" \
		$(IPAD_XCODEBUILD) -resultBundlePath "$$result" $(IPAD_UI_TIMEOUTS) \
		-only-testing:LienzoPadUITests test-without-building || status=$$?; \
	rmdir "$(IPAD_UI_LOCK)" 2>/dev/null || true; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "iPad UI test results: $$result"; \
	if [ $$status -eq 0 ] && [ "$(LIENZO_ALLOW_SHARE_SKIP)" != "1" ]; then \
		skipped="$$(xcrun xcresulttool get test-results summary --path "$$result" \
			| sed -n 's/^  "skippedTests" : \([0-9]*\).*/\1/p')"; \
		if [ -z "$$skipped" ]; then \
			echo "e2e-ipad: cannot read the skipped-test count from $$result" >&2; status=2; \
		elif [ "$$skipped" -ne 0 ]; then \
			echo "e2e-ipad: $$skipped UI test(s) skipped; every CA test must run (LIENZO_ALLOW_SHARE_SKIP=1 allows skips)" >&2; \
			xcrun xcresulttool get test-results tests --path "$$result" | grep -B3 '"result" : "Skipped"' >&2 || true; \
			status=2; \
		fi; \
	fi; \
	exit $$status
	@echo "e2e-ipad: OK"

E2E_EXTRA += e2e-ipad
