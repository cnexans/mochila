# Android (android/, Gradle; AVD lecturas_e2e on port 5586 inside /private/tmp/lecturas-android.lock). Gradle runs with
# Android Studio's JDK and the user's SDK (override JAVA_HOME / ANDROID_HOME); every test library is temporary
# (LECTURAS_HOME and LIBRETA_HOME are fresh mktemp -d directories, and the instrumented tests make their own on the
# device). The emulator is only ever started by app/scripts/with-emulator.sh: headless, cold, under the lock, killed after.
#
#   make android            debug APK + JVM tests (:core and :app) + the emulator-lock self-test
#   make e2e-android        unit + instrumented tests on the headless AVD lecturas_e2e (port 5586), .lecturas round trip with the Swift CLI
#   make android-core       the Kotlin core (JVM) build and unit tests (Swift CLI cross-checks skipped)
#   make conformance-kotlin Kotlin conformance runner + cross-checks with the Swift CLI (none may be skipped)
#   make e2e-android-only   some instrumented tests without the rest (ANDROID_TEST_CLASS=dev.lecturas.app.ManoTest)
#   make perf-android       Android performance run on lecturas_e2e (informational: timings printed, no budgets)
#   make seed-wst-android   a wst subset (read-only source) loaded into the app on the emulator, screenshots in e2e-artifacts/android-seed

# Gradle runs one at a time per checkout (sync/android is an included build of every Android build here):
# scripts/gradle-lock.sh, a mkdir lock like the GUI lock. Override with GRADLE_LOCK= to run unlocked.
GRADLE_LOCK ?= $(abspath $(CURDIR)/../scripts/gradle-lock.sh)

.PHONY: android e2e-android android-core conformance-kotlin e2e-android-only perf-android seed-wst-android

ANDROID_DIR    := android
JAVA_HOME_AS   := /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_SDK    := $(HOME)/Library/Android/sdk
EMULATOR_PORT  := 5586
ANDROID_EMULATOR := $(ANDROID_SDK)/emulator/emulator
ANDROID_ADB      := $(ANDROID_SDK)/platform-tools/adb
ANDROID_AVD      := lecturas_e2e
ANDROID_FIXTURE  := $(ANDROID_DIR)/app/build/cli-fixture/fixtures/cli.lecturas
ANDROID_TEST_OUTPUT := $(ANDROID_DIR)/app/build/outputs/connected_android_test_additional_output
# Boot (headless, cold), prepare, run the command after `--`, keep the evidence, shut down: app/scripts/with-emulator.sh.
ANDROID_WITH_EMULATOR = "$(ROOT)/$(ANDROID_DIR)/app/scripts/with-emulator.sh" "$(ANDROID_EMULATOR)" "$(ANDROID_ADB)" \
	"$(ANDROID_AVD)" $(EMULATOR_PORT) "$(ROOT)/$(ANDROID_DIR)" "$(ARTIFACTS)"
ANDROID_ENV     = JAVA_HOME="$${JAVA_HOME:-$(JAVA_HOME_AS)}" ANDROID_HOME="$${ANDROID_HOME:-$(ANDROID_SDK)}"
# Throwaway homes for one recipe; scripts/with-temp-homes.sh removes them on exit.
TEMP_HOMES      = scripts/with-temp-homes.sh

android:
	@$(TEMP_HOMES) sh -c 'cd $(ANDROID_DIR) && LECTURAS_CLI= $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q \
		:core:build :core:test :app:assembleDebug :app:testDebugUnitTest'
	@android/app/scripts/test-emulator-lock.sh > /dev/null || android/app/scripts/test-emulator-lock.sh
	@echo "android: OK (:core + :app unit tests; APK: android/app/build/outputs/apk/debug/app-debug.apk)"

android-core:
	@$(TEMP_HOMES) sh -c 'cd $(ANDROID_DIR) && LECTURAS_CLI= $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :core:build :core:test --rerun'
	@echo "android-core: OK (:core compiled and tested)"

# The Swift CLI (debug build) is what the Kotlin cross-checks talk to; LECTURAS_CLI hands it to :core:test, and no test
# may be skipped (the cross-checks skip themselves without a CLI).
conformance-kotlin:
	$(SWIFT) build --product lecturas
	@cli="$$($(SWIFT) build --show-bin-path)/lecturas"; \
	test -x "$$cli" || { echo "conformance-kotlin: no Swift CLI at $$cli" >&2; exit 1; }; \
	LECTURAS_CLI="$$cli" $(TEMP_HOMES) sh -c 'cd $(ANDROID_DIR) && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :core:test --rerun'
	@if grep -l 'skipped="[1-9]' $(ANDROID_DIR)/core/build/test-results/test/*.xml >/dev/null 2>&1; then \
		echo "conformance-kotlin: some tests were skipped:" >&2; \
		grep -l 'skipped="[1-9]' $(ANDROID_DIR)/core/build/test-results/test/*.xml >&2; exit 1; \
	fi
	@echo "conformance-kotlin: OK (Kotlin runner + Swift CLI cross-checks; pending ports in docs/ANDROID_NOTES.md)"

# CA8 Mac -> Android -> Mac: the Swift CLI makes a .lecturas (make-cli-fixture.sh), CrossPlatformTest imports it on the
# emulator and exports it back byte-identical (android-export.lecturas in the test output), and the CLI imports that
# export into a fresh library and exports it again: same bytes as the fixture.
e2e-android:
	@test -x "$(ANDROID_EMULATOR)" || { echo "Android emulator not found (ANDROID_HOME / $(ANDROID_SDK))"; exit 1; }
	@"$(ANDROID_DIR)/app/scripts/create-avd.sh"
	$(SWIFT) build --product lecturas
	@cli="$$($(SWIFT) build --show-bin-path)/lecturas"; \
	LECTURAS_CLI="$$cli" "$(ANDROID_DIR)/app/scripts/make-cli-fixture.sh" "$(ANDROID_FIXTURE)" >/dev/null && \
	echo "CLI fixture: $(ANDROID_FIXTURE)"
	@$(TEMP_HOMES) sh -c 'cd $(ANDROID_DIR) && LECTURAS_CLI= $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q \
		:core:test :app:testDebugUnitTest :app:assembleDebug :app:assembleDebugAndroidTest'
	@# A stale export from an earlier run must not pass the round-trip check below.
	@if [ -d "$(ANDROID_TEST_OUTPUT)" ]; then find "$(ANDROID_TEST_OUTPUT)" -name 'android-*' -type f -delete; fi
	@# CA9: a canary listener on the host (the emulator's 10.0.2.2) that the hostile EPUB points at; any hit fails the run.
	@# Its port and hits live in the build directory (gradle clean takes them away).
	@canary="$(ROOT)/$(ANDROID_DIR)/app/build/canary"; mkdir -p "$$canary"; : > "$$canary/hits"; \
	python3 -I "$(ANDROID_DIR)/app/scripts/canary-listener.py" "$$canary" & pid=$$!; \
	trap 'kill $$pid 2>/dev/null' EXIT; \
	for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$$canary/port" ] && break; sleep 0.2; done; \
	port="$$(cat "$$canary/port")"; \
	(cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- $(GRADLE_LOCK) ./gradlew --console=plain :app:connectedDebugAndroidTest \
		-Pandroid.testInstrumentationRunnerArguments.lecturasCanaryPort=$$port) || exit 1; \
	if [ -s "$$canary/hits" ]; then echo "CA9: the canary listener got connections:"; cat "$$canary/hits"; exit 1; fi; \
	echo "CA9: canary on 10.0.2.2:$$port got no connection"
	@cli="$$($(SWIFT) build --show-bin-path)/lecturas"; \
	export="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-export.lecturas -type f | head -1)"; \
	[ -n "$$export" ] || { echo "CrossPlatformTest left no android-export.lecturas under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	cmp "$(ANDROID_FIXTURE)" "$$export" || { echo "the Android export differs from the CLI's .lecturas"; exit 1; }; \
	home="$$(mktemp -d -t lecturas-roundtrip)"; trap 'rm -rf "$$home"' EXIT; \
	LECTURAS_HOME="$$home" "$$cli" import "$$export" >/dev/null; \
	id="$$(LECTURAS_HOME="$$home" "$$cli" list --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); b=d["books"] if isinstance(d,dict) else d; print(b[0]["id"])')"; \
	LECTURAS_HOME="$$home" "$$cli" export "$$id" -o "$$home/back.lecturas" >/dev/null; \
	cmp "$(ANDROID_FIXTURE)" "$$home/back.lecturas" || { echo "the CLI re-export of the Android archive differs"; exit 1; }
	@echo "e2e-android: OK (unit + instrumented tests on $(ANDROID_AVD), .lecturas round trip with the Swift CLI)"

# Some instrumented tests alone (while fixing one): same AVD, same lock, same evidence. ANDROID_TEST_CLASS goes to the
# runner's `class` argument (a class, Class#method, or a comma-separated list).
ANDROID_TEST_CLASS ?=

e2e-android-only:
	@test -n "$(ANDROID_TEST_CLASS)" || { echo "usage: make e2e-android-only ANDROID_TEST_CLASS=dev.lecturas.app.ManoTest"; exit 2; }
	@"$(ANDROID_DIR)/app/scripts/create-avd.sh"
	cd $(ANDROID_DIR) && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :app:assembleDebug :app:assembleDebugAndroidTest
	@cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- $(GRADLE_LOCK) ./gradlew --console=plain :app:connectedDebugAndroidTest \
		-Pandroid.testInstrumentationRunnerArguments.class="$(ANDROID_TEST_CLASS)"

# Informational (no budgets: an emulator is not a device): PerfTest imports the `make corpus` library (50 PDFs, 10
# EPUBs) and times launch → Focus, opening the Focus book and its page turns; the numbers land in android-perf.json.
perf-android:
	@"$(ANDROID_DIR)/app/scripts/create-avd.sh"
	cd $(ANDROID_DIR) && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :app:assembleDebug :app:assembleDebugAndroidTest
	@cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- $(GRADLE_LOCK) ./gradlew --console=plain :app:connectedDebugAndroidTest \
		-Pandroid.testInstrumentationRunnerArguments.class=dev.lecturas.app.PerfTest -Pandroid.testInstrumentationRunnerArguments.lecturasPerf=1
	@f="$$(ls -t $$(find "$(ANDROID_TEST_OUTPUT)" -name android-perf.json -type f) 2>/dev/null | head -1)"; \
	[ -n "$$f" ] || { echo "perf-android: PerfTest left no android-perf.json"; exit 1; }; \
	echo "perf-android (informational, $(ANDROID_AVD)):"; cat "$$f"

# Development data on the emulator (D48): scripts/seed-wst.sh builds a stratified subset of ~/wst-mirror/library into a
# temporary LECTURAS_HOME (wst only read), which is pushed into the app's files/lecturas on lecturas_e2e; the library and
# a book are captured to e2e-artifacts/android-seed/. The emulator's data partition is temporary: the seed lasts one boot.
SEED_COUNT ?= 40

seed-wst-android:
	@"$(ANDROID_DIR)/app/scripts/create-avd.sh"
	cd $(ANDROID_DIR) && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :app:assembleDebug
	@seed="$$(mktemp -d /private/tmp/lecturas-seed-android.XXXXXX)"; trap 'rm -rf "$$seed"' EXIT; \
	SEED_HOME="$$seed/home" SEED_COUNT=$(SEED_COUNT) scripts/seed-wst.sh >/dev/null; \
	mkdir -p "$(ARTIFACTS)/android-seed"; \
	cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- \
		"$(ROOT)/$(ANDROID_DIR)/app/scripts/seed-emulator.sh" "$(ANDROID_ADB)" "$$seed/home" "$(ARTIFACTS)/android-seed"

CONFORMANCE_EXTRA += conformance-kotlin
E2E_EXTRA += e2e-android
