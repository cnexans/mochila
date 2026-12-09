# iPad app (LibretaPad; App/project.yml, docs/APP_NOTES.md "iPad").
#
#   make ipad            generate the Xcode project and build LibretaPad for the iPad simulator
#   make e2e-ipad        iPad logic tests (LibretaPadTests: Pencil sample replay, palm rejection, shortcuts,
#                        «Escritura a texto» with Vision, CA10 with the Mac CLI) and XCUITests (LibretaPadUITests:
#                        CA1 CA2 CA4 CA5 CA7 CA8 CA10 CA11, Dynamic Type chrome, Papelera confirmations, in
#                        finger-drawing mode; about 6 minutes) on the simulator
#                        'iPad Pro 11-inch (M5)' (IPAD_SIM="<name>" to override). CA10 round trip:
#                        1. the Mac CLI builds a notebook and exports mac.libreta (LibretaPadTests/Scripts/ca10-fixture.sh)
#                        2. the iPad logic tests import it like the app, compare it id-independently, export pad.libreta
#                        3. the CLI imports pad.libreta into a fresh library and exports pad-cli.libreta
#                        4. a second logic-test phase compares pad-cli.libreta with pad.libreta and mac.libreta
#                        5. the UI tests import mac.libreta through the library and export it from the editor
#                        A skipped UI test fails the target; the UI phase waits for and holds the shared GUI lock.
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

.PHONY: ipad e2e-ipad

E2E_EXTRA += e2e-ipad

ipad: project
	$(IPAD_XCODEBUILD) build

e2e-ipad: project
	$(SWIFT) build --product libreta
	$(IPAD_XCODEBUILD) build-for-testing
	@dir="$$(mktemp -d /private/tmp/libreta-ipad-e2e.XXXXXX)"; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "== CA10 fixture: Mac CLI -> $$dir/mac.libreta"; \
	sips -z 90 120 "$(IPAD_ICON)" --out "$$dir/foto.png" > /dev/null; \
	"$(IPAD_FIXTURE)" "$(CLI_DEBUG)" "$$dir" "$$dir/foto.png"; \
	echo "== iPad logic tests (LibretaPadTests)"; \
	TEST_RUNNER_LIBRETA_HOME="$$dir/unused-home" TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" \
		$(IPAD_XCODEBUILD) -only-testing:LibretaPadTests test-without-building; \
	echo "== CA10: the Mac CLI imports the iPad export"; \
	test -s "$$dir/pad.libreta"; \
	mkdir -p "$$dir/cli-home"; \
	"$(CLI_DEBUG)" import "$$dir/pad.libreta" --home "$$dir/cli-home" > /dev/null; \
	"$(CLI_DEBUG)" export "CA10 Mac" --format libreta -o "$$dir/pad-cli.libreta" --home "$$dir/cli-home" > /dev/null; \
	TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" TEST_RUNNER_LIBRETA_CA10_PHASE=2 \
		$(IPAD_XCODEBUILD) -only-testing:LibretaPadTests/ArchiveExchangeTests/testPadExportImportsIdenticallyWithCLI \
		test-without-building; \
	echo "== iPad UI tests (LibretaPadUITests), waiting for the GUI lock $(IPAD_UI_LOCK)"; \
	until mkdir "$(IPAD_UI_LOCK)" 2>/dev/null; do sleep 15; done; \
	trap 'rmdir "$(IPAD_UI_LOCK)" 2>/dev/null; rm -rf "$${dir:?}"' EXIT; \
	mkdir -p "$(ARTIFACTS)"; \
	result="$(ARTIFACTS)/LibretaPadUITests-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	status=0; \
	TEST_RUNNER_LIBRETA_CA10_DIR="$$dir" \
		$(IPAD_XCODEBUILD) -resultBundlePath "$$result" $(IPAD_UI_TIMEOUTS) \
		-only-testing:LibretaPadUITests test-without-building || status=$$?; \
	rmdir "$(IPAD_UI_LOCK)" 2>/dev/null || true; \
	trap 'rm -rf "$${dir:?}"' EXIT; \
	echo "iPad UI test results: $$result"; \
	if [ $$status -eq 0 ]; then \
		skipped="$$(xcrun xcresulttool get test-results summary --path "$$result" \
			| sed -n 's/^  "skippedTests" : \([0-9]*\).*/\1/p')"; \
		if [ -z "$$skipped" ]; then \
			echo "e2e-ipad: cannot read the skipped-test count from $$result" >&2; status=2; \
		elif [ "$$skipped" -ne 0 ]; then \
			echo "e2e-ipad: $$skipped UI test(s) skipped; every CA test must run" >&2; status=2; \
		fi; \
	fi; \
	exit $$status
	@echo "e2e-ipad: OK"
