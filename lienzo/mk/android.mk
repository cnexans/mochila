# Android + cross-platform conformance (docs/SPEC-MOBILE.md, docs/MOBILE_NOTES.md "Android").
#
#   make android         build the debug APK (:app, with :core) and run the app's JVM unit tests
#   make android-fixture regenerate the CA16 fixture (app/src/androidTest/assets/fixtures/mac-export.lienzo)
#                        with the macOS CLI, in a throwaway library
#   make android-fixture-check
#                        fail when that fixture is no longer what the current CLI exports (regenerated into a
#                        temp file and compared ids and timestamps aside: app/scripts/compare-archives.py)
#   make conformance     shared corpus (conformance/) on Swift (ConformanceTests) and Kotlin (:core:test,
#                        including the .lienzo cross-checks against the Swift CLI)
#   make e2e-android     android-fixture-check (on a difference, run `make android-fixture`), then
#                        :core + :app unit tests (:core streams a .lienzo larger than its heap), then
#                        instrumented tests (connectedCheck: canvas, S Pen, share target, CA19 link previews
#                        replayed from the recorded HTTP of conformance/http/ (no network), the network
#                        transport against a server inside the emulator (DNS-rebinding guard), .lienzo
#                        import/export) on the headless `lienzo_e2e` emulator, which is booted for the run and
#                        shut down afterwards; finally the archive exported on the emulator and the Mac fixture
#                        are imported with the Swift CLI (temp library) and must round-trip unchanged
#                        (app/scripts/check-android-export.py), and the Mac fixture as Android sends it back
#                        (imported, then exported on the emulator) must equal the fixture, agent authorship of
#                        boards, cards and connections included (app/scripts/compare-archives.py)
#
# Only emulators are used: connectedCheck runs with ANDROID_SERIAL pinned to the emulator this target starts,
# so a physical device that happens to be plugged in is never touched.

# Gradle runs one at a time per checkout (sync/android is an included build of every Android build here):
# scripts/gradle-lock.sh, a mkdir lock like the GUI lock. Override with GRADLE_LOCK= to run unlocked.
GRADLE_LOCK ?= $(abspath $(CURDIR)/../scripts/gradle-lock.sh)

ANDROID_DIR       := $(ROOT)/android
ANDROID_SDK       ?= $(HOME)/Library/Android/sdk
ANDROID_JAVA_HOME ?= /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_AVD       ?= lienzo_e2e
ANDROID_EMU_PORT  ?= 5580
ANDROID_SERIAL_E2E := emulator-$(ANDROID_EMU_PORT)
ADB               := $(ANDROID_SDK)/platform-tools/adb
EMULATOR          := $(ANDROID_SDK)/emulator/emulator
GRADLEW           := JAVA_HOME="$(ANDROID_JAVA_HOME)" ANDROID_HOME="$(ANDROID_SDK)" $(GRADLE_LOCK) ./gradlew --console=plain

.PHONY: android android-fixture android-fixture-check conformance e2e-android

ANDROID_TEST_OUTPUT := $(ANDROID_DIR)/app/build/outputs/connected_android_test_additional_output
ANDROID_CHECK       := python3 -B "$(ANDROID_DIR)/app/scripts/check-android-export.py"
ANDROID_FIXTURE     := $(ANDROID_DIR)/app/src/androidTest/assets/fixtures/mac-export.lienzo

android:
	cd "$(ANDROID_DIR)" && $(GRADLEW) :app:assembleDebug :app:testDebugUnitTest
	@echo "APK: $(ANDROID_DIR)/app/build/outputs/apk/debug/app-debug.apk"

android-fixture:
	$(SWIFT) build --product lienzo
	LIENZO_CLI="$(CLI_DEBUG)" "$(ANDROID_DIR)/app/scripts/make-mac-fixture.sh"

# CA16, Mac -> Android: MacFixtureImportTest imports the committed fixture on the device, so it must still be
# what this CLI exports: regenerated into a temp file (throwaway library) and compared, ids and timestamps aside.
android-fixture-check:
	$(SWIFT) build --product lienzo
	@fresh="$$(mktemp -t lienzo-fixture)"; \
	trap 'rm -f "$$fresh"' EXIT; \
	LIENZO_CLI="$(CLI_DEBUG)" "$(ANDROID_DIR)/app/scripts/make-mac-fixture.sh" "$$fresh" >/dev/null && \
	python3 -B "$(ANDROID_DIR)/app/scripts/compare-archives.py" "$(ANDROID_FIXTURE)" "$$fresh" || \
		{ echo "The CA16 fixture is stale (the macOS CLI exports something else now): run 'make android-fixture'."; exit 1; }

# Both runs use throwaway libraries; the Kotlin cross-checks drive the freshly built Swift CLI.
conformance:
	$(SWIFT) build --product lienzo
	@home="$$(mktemp -d -t lienzo-conformance)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIENZO_HOME="$$home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 $(SWIFT) test --filter ConformanceTests
	cd "$(ANDROID_DIR)" && LIENZO_CLI="$(CLI_DEBUG)" $(GRADLEW) :core:test
	@echo "conformance: OK (Swift + Kotlin, .lienzo cross-checks with the Swift CLI)"

e2e-android:
	@test -x "$(EMULATOR)" || { echo "Android emulator not found under $(ANDROID_SDK)"; exit 1; }
	@if "$(ADB)" devices | grep -q "^$(ANDROID_SERIAL_E2E)[[:space:]]"; then \
		echo "$(ANDROID_SERIAL_E2E) is already running: stop it first ('$(ADB) -s $(ANDROID_SERIAL_E2E) emu kill')"; exit 1; \
	fi
	$(MAKE) android-fixture-check
	cd "$(ANDROID_DIR)" && $(GRADLEW) :core:test :app:testDebugUnitTest :app:assembleDebug :app:assembleDebugAndroidTest
	@# A stale export from an earlier run must not pass the round-trip check below.
	@if [ -d "$(ANDROID_TEST_OUTPUT)" ]; then find "$(ANDROID_TEST_OUTPUT)" \( -name android-export.lienzo -o -name android-roundtrip.lienzo \) -type f -delete; fi
	@log="$$(mktemp -t lienzo-emulator)"; \
	"$(EMULATOR)" -avd "$(ANDROID_AVD)" -port $(ANDROID_EMU_PORT) -no-window -no-audio -no-snapshot \
		-no-boot-anim -gpu swiftshader_indirect >"$$log" 2>&1 & \
	emu=$$!; \
	cleanup() { \
		"$(ADB)" -s $(ANDROID_SERIAL_E2E) emu kill >/dev/null 2>&1 || true; \
		for _ in $$(seq 1 30); do kill -0 $$emu 2>/dev/null || break; sleep 1; done; \
		kill $$emu 2>/dev/null || true; \
		rm -f "$$log"; \
	}; \
	trap cleanup EXIT; \
	echo "Booting $(ANDROID_AVD) as $(ANDROID_SERIAL_E2E) (headless)…"; \
	booted=""; \
	for _ in $$(seq 1 180); do \
		if [ "$$("$(ADB)" -s $(ANDROID_SERIAL_E2E) shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then booted=1; break; fi; \
		kill -0 $$emu 2>/dev/null || { cat "$$log"; echo "emulator exited"; exit 1; }; \
		sleep 2; \
	done; \
	[ -n "$$booted" ] || { tail -50 "$$log"; echo "emulator did not boot"; exit 1; }; \
	for s in window_animation_scale transition_animation_scale animator_duration_scale; do \
		"$(ADB)" -s $(ANDROID_SERIAL_E2E) shell settings put global $$s 0; \
	done; \
	"$(ADB)" -s $(ANDROID_SERIAL_E2E) shell input keyevent 82 >/dev/null 2>&1 || true; \
	cd "$(ANDROID_DIR)" && ANDROID_SERIAL=$(ANDROID_SERIAL_E2E) $(GRADLEW) :app:connectedCheck
	@# CA16, Android -> Mac: the archive AndroidExportTest exported on the emulator (pulled by Gradle) and the
	@# CLI-made fixture both import with the Swift CLI into a temp library and re-export unchanged.
	@# CA16, Mac -> Android -> Mac: MacFixtureImportTest re-exports the imported fixture as the share sheet sends it.
	@export="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-export.lienzo -type f | head -1)"; \
	[ -n "$$export" ] || { echo "AndroidExportTest left no android-export.lienzo under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	roundtrip="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-roundtrip.lienzo -type f | head -1)"; \
	[ -n "$$roundtrip" ] || { echo "MacFixtureImportTest left no android-roundtrip.lienzo under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	$(ANDROID_CHECK) "$$export" "$(CLI_DEBUG)" && \
	$(ANDROID_CHECK) "$(ANDROID_FIXTURE)" "$(CLI_DEBUG)" && \
	$(ANDROID_CHECK) "$$roundtrip" "$(CLI_DEBUG)" && \
	python3 -B "$(ANDROID_DIR)/app/scripts/compare-archives.py" "$(ANDROID_FIXTURE)" "$$roundtrip"
	@echo "e2e-android: OK (unit + instrumented tests on $(ANDROID_AVD), .lienzo round trip with the Swift CLI)"

E2E_EXTRA += e2e-android conformance
