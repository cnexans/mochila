# Android (android/: :core Kotlin port of LibretaCore + :app Compose).
#
#   make android         build the Android app (debug APK) and run its JVM unit tests
#   make e2e-android     unit + instrumented tests on the headless AVD libreta_e2e (port 5584), .libreta round trip
#   make android-core    the Kotlin core alone: compile + JVM tests (corpus, cross-checks skipped without the CLI)
#   make conformance-kotlin  the conformance corpus through the Kotlin core, cross-checked with the Swift CLI
#
# Gradle runs with Android Studio's JDK and the user's SDK (override JAVA_HOME / ANDROID_HOME); every test library
# is temporary (LIBRETA_HOME = mktemp -d, and the tests make their own).

.PHONY: android e2e-android android-core conformance-kotlin

E2E_EXTRA += e2e-android
CONFORMANCE_EXTRA += conformance-kotlin

ANDROID_JAVA_HOME ?= /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_SDK       ?= $(HOME)/Library/Android/sdk
ANDROID_ENV        = JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" ANDROID_HOME="$${ANDROID_HOME:-$(ANDROID_SDK)}"

android-core:
	@home="$$(mktemp -d -t libreta-android-core)"; \
	trap 'rm -rf "$$home"' EXIT; \
	cd android && LIBRETA_HOME="$$home" LIBRETA_CLI= $(ANDROID_ENV) ./gradlew --console=plain -q :core:build :core:test --rerun && \
	echo "android-core: OK (:core compiled and tested)"

# The Swift CLI (debug build) is what the Kotlin cross-checks talk to; LIBRETA_CLI hands it to :core:test.
conformance-kotlin:
	$(SWIFT) build --product libreta
	@home="$$(mktemp -d -t libreta-conformance-kotlin)"; \
	trap 'rm -rf "$$home"' EXIT; \
	cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	test -x "$$cli" && cd android && LIBRETA_HOME="$$home" LIBRETA_CLI="$$cli" $(ANDROID_ENV) ./gradlew --console=plain -q :core:test --rerun && \
	echo "conformance-kotlin: OK (Kotlin runner + Swift CLI cross-checks)"

# e2e-android, step by step:
#   1. the Swift CLI writes a notebook (every pen, Markdown + math, an image, two papers) to a throwaway library and
#      exports it into android/app/build/cli-fixture (packaged as an androidTest asset: CA10, Mac -> Android);
#   2. :core and :app JVM tests, debug + androidTest APKs;
#   3. the AVD libreta_e2e boots headless as emulator-5584 (refused if that port is already taken), animations off;
#      connectedCheck runs with ANDROID_SERIAL pinned to it, so no other device or emulator is ever touched; the
#      emulator is shut down on exit (trap), success or not;
#   4. what the tests left in the additional test output is checked with the CLI (app/scripts/check-libreta-roundtrip.py):
#      the notebook made on the emulator and the CLI fixture sent back both import with the CLI (temp library) and
#      re-export unchanged, and the fixture sent back equals the original (CA10, Android -> Mac).
# The tests run against throwaway libraries (LibraryConfig.overrideRoot). The app holds INTERNET only for the consented
# handwriting model download (HandwritingTest may download it once: the allowed network exception for tests).

ANDROID_DIR        := $(ROOT)/android
ANDROID_AVD        ?= libreta_e2e
ANDROID_EMU_PORT   ?= 5584
ANDROID_SERIAL_E2E := emulator-$(ANDROID_EMU_PORT)
ANDROID_ADB         = "$${ANDROID_HOME:-$(ANDROID_SDK)}/platform-tools/adb"
ANDROID_EMULATOR    = "$${ANDROID_HOME:-$(ANDROID_SDK)}/emulator/emulator"
ANDROID_TEST_OUTPUT := $(ANDROID_DIR)/app/build/outputs/connected_android_test_additional_output
ANDROID_FIXTURE     := $(ANDROID_DIR)/app/build/cli-fixture/fixtures/cli-export.libreta
ANDROID_ROUNDTRIP   := python3 -B "$(ANDROID_DIR)/app/scripts/check-libreta-roundtrip.py"

android:
	cd android && $(ANDROID_ENV) ./gradlew --console=plain :app:assembleDebug :app:testDebugUnitTest
	@echo "android: OK (APK: android/app/build/outputs/apk/debug/app-debug.apk)"

e2e-android:
	@test -x $(ANDROID_EMULATOR) || { echo "Android emulator not found (ANDROID_HOME / $(ANDROID_SDK))"; exit 1; }
	@if $(ANDROID_ADB) devices | grep -q "^$(ANDROID_SERIAL_E2E)[[:space:]]"; then \
		echo "$(ANDROID_SERIAL_E2E) is already running: stop it first ($(ANDROID_ADB) -s $(ANDROID_SERIAL_E2E) emu kill)"; exit 1; \
	fi
	$(SWIFT) build --product libreta
	@cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	LIBRETA_CLI="$$cli" "$(ANDROID_DIR)/app/scripts/make-cli-fixture.sh" "$(ANDROID_FIXTURE)" >/dev/null && \
	echo "CLI fixture: $(ANDROID_FIXTURE)"
	@home="$$(mktemp -d -t libreta-android)"; \
	trap 'rm -rf "$$home"' EXIT; \
	cd android && LIBRETA_HOME="$$home" LIBRETA_CLI= $(ANDROID_ENV) ./gradlew --console=plain \
		:core:test :app:testDebugUnitTest :app:assembleDebug :app:assembleDebugAndroidTest
	@# A stale export from an earlier run must not pass the round-trip checks below.
	@if [ -d "$(ANDROID_TEST_OUTPUT)" ]; then find "$(ANDROID_TEST_OUTPUT)" -name 'android-*' -type f -delete; fi
	@log="$$(mktemp -t libreta-emulator)"; \
	$(ANDROID_EMULATOR) -avd "$(ANDROID_AVD)" -port $(ANDROID_EMU_PORT) -no-window -no-audio -no-snapshot \
		-no-boot-anim -gpu swiftshader_indirect >"$$log" 2>&1 & \
	emu=$$!; \
	cleanup() { \
		$(ANDROID_ADB) -s $(ANDROID_SERIAL_E2E) emu kill >/dev/null 2>&1 || true; \
		for _ in $$(seq 1 30); do kill -0 $$emu 2>/dev/null || break; sleep 1; done; \
		kill $$emu 2>/dev/null || true; \
		rm -f "$$log"; \
	}; \
	trap cleanup EXIT; \
	echo "Booting $(ANDROID_AVD) as $(ANDROID_SERIAL_E2E) (headless)…"; \
	booted=""; \
	for _ in $$(seq 1 180); do \
		if [ "$$($(ANDROID_ADB) -s $(ANDROID_SERIAL_E2E) shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then booted=1; break; fi; \
		kill -0 $$emu 2>/dev/null || { cat "$$log"; echo "emulator exited"; exit 1; }; \
		sleep 2; \
	done; \
	[ -n "$$booted" ] || { tail -50 "$$log"; echo "emulator did not boot"; exit 1; }; \
	for s in window_animation_scale transition_animation_scale animator_duration_scale; do \
		$(ANDROID_ADB) -s $(ANDROID_SERIAL_E2E) shell settings put global $$s 0; \
	done; \
	$(ANDROID_ADB) -s $(ANDROID_SERIAL_E2E) shell input keyevent 82 >/dev/null 2>&1 || true; \
	cd "$(ANDROID_DIR)" && ANDROID_SERIAL=$(ANDROID_SERIAL_E2E) $(ANDROID_ENV) ./gradlew --console=plain :app:connectedCheck
	@cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	export="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-export.libreta -type f | head -1)"; \
	roundtrip="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-roundtrip.libreta -type f | head -1)"; \
	[ -n "$$export" ] || { echo "CrossPlatformTest left no android-export.libreta under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	[ -n "$$roundtrip" ] || { echo "CrossPlatformTest left no android-roundtrip.libreta under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	$(ANDROID_ROUNDTRIP) "$$export" "$$cli" && \
	$(ANDROID_ROUNDTRIP) "$$roundtrip" "$$cli" && \
	$(ANDROID_ROUNDTRIP) --same "$(ANDROID_FIXTURE)" "$$roundtrip"
	@echo "e2e-android: OK (unit + instrumented tests on $(ANDROID_AVD), .libreta round trip with the Swift CLI)"
