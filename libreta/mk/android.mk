# Android (android/: :core Kotlin port of LibretaCore + :app Compose).
#
#   make android         build the Android app (debug APK) and run its JVM unit tests
#   make e2e-android     unit + instrumented tests on the headless AVD libreta_e2e (port 5584), .libreta round trip
#   make e2e-android-only ANDROID_TEST_CLASS=dev.libreta.app.TextTest[#method]
#                        some instrumented tests alone on the same AVD (no CLI fixture, no round trip)
#   make android-real-pdf REAL_PDF=/path/book.pdf REAL_PDF_WORDS="Cauchy-Riemann,analítica"
#                        a real PDF imported by the app on the AVD and searched (opt-in; the file is removed after)
#   make perf-android    CA12 on the emulator (host GPU), informative: pan/zoom frame times (2000 strokes), wet ink, 300-page open
#   make android-core    the Kotlin core alone: compile + JVM tests (corpus, cross-checks skipped without the CLI)
#   make conformance-kotlin  the conformance corpus through the Kotlin core, cross-checked with the Swift CLI
#
# Gradle runs with Android Studio's JDK and the user's SDK (override JAVA_HOME / ANDROID_HOME); every test library
# is temporary (LIBRETA_HOME = mktemp -d, and the tests make their own).

# Gradle runs one at a time per checkout (sync/android is an included build of every Android build here):
# scripts/gradle-lock.sh, a mkdir lock like the GUI lock. Override with GRADLE_LOCK= to run unlocked.
GRADLE_LOCK ?= $(abspath $(CURDIR)/../scripts/gradle-lock.sh)

.PHONY: android e2e-android e2e-android-only android-real-pdf perf-android android-core conformance-kotlin

E2E_EXTRA += e2e-android
CONFORMANCE_EXTRA += conformance-kotlin

ANDROID_JAVA_HOME ?= /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_SDK       ?= $(HOME)/Library/Android/sdk
ANDROID_ENV        = JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" ANDROID_HOME="$${ANDROID_HOME:-$(ANDROID_SDK)}"

android-core:
	@home="$$(mktemp -d -t libreta-android-core)"; \
	trap 'rm -rf "$$home"' EXIT; \
	cd android && LIBRETA_HOME="$$home" LIBRETA_CLI= $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :core:build :core:test --rerun && \
	echo "android-core: OK (:core compiled and tested)"

# The Swift CLI (debug build) is what the Kotlin cross-checks talk to; LIBRETA_CLI hands it to :core:test.
conformance-kotlin:
	$(SWIFT) build --product libreta
	@home="$$(mktemp -d -t libreta-conformance-kotlin)"; \
	trap 'rm -rf "$$home"' EXIT; \
	cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	test -x "$$cli" && cd android && LIBRETA_HOME="$$home" LIBRETA_CLI="$$cli" $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :core:test --rerun && \
	echo "conformance-kotlin: OK (Kotlin runner + Swift CLI cross-checks)"

# e2e-android, step by step:
#   1. the Swift CLI writes a notebook (every pen, Markdown + math, an image, two papers) to a throwaway library and
#      exports it into android/app/build/cli-fixture (packaged as an androidTest asset: CA10, Mac -> Android);
#   2. :core and :app JVM tests, debug + androidTest APKs;
#   3. the AVD libreta_e2e boots headless as emulator-5584 once no other run holds the emulator lock
#      (/private/tmp/libreta-android.lock, app/scripts/emulator-lock.sh; refused if the port is taken anyway) and is prepared
#      (app/scripts/prepare-emulator.sh: animations and system dialogs off, portrait, awake, then waits until the cold
#      boot has settled); connectedCheck runs with ANDROID_SERIAL pinned to it, so no other device or emulator is ever
#      touched; the results, the tests' additional output (diagnostics of failed tests) and the device log are kept in
#      e2e-artifacts/android/<time>/ (app/scripts/save-test-artifacts.sh); the emulator is shut down on exit (trap),
#      success or not;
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
# Boot (headless, cold), prepare, run the command after `--`, keep the evidence, shut down: app/scripts/with-emulator.sh.
ANDROID_WITH_EMULATOR = "$(ANDROID_DIR)/app/scripts/with-emulator.sh" $(ANDROID_EMULATOR) $(ANDROID_ADB) \
	"$(ANDROID_AVD)" $(ANDROID_EMU_PORT) "$(ANDROID_DIR)" "$(ARTIFACTS)"

android:
	cd android && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain :app:assembleDebug :app:testDebugUnitTest
	@"$(ANDROID_DIR)/app/scripts/test-emulator-lock.sh" >/dev/null || "$(ANDROID_DIR)/app/scripts/test-emulator-lock.sh"
	@echo "android: OK (APK: android/app/build/outputs/apk/debug/app-debug.apk)"

e2e-android:
	@test -x $(ANDROID_EMULATOR) || { echo "Android emulator not found (ANDROID_HOME / $(ANDROID_SDK))"; exit 1; }
	$(SWIFT) build --product libreta
	@cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	LIBRETA_CLI="$$cli" "$(ANDROID_DIR)/app/scripts/make-cli-fixture.sh" "$(ANDROID_FIXTURE)" >/dev/null && \
	echo "CLI fixture: $(ANDROID_FIXTURE)"
	@home="$$(mktemp -d -t libreta-android)"; \
	trap 'rm -rf "$$home"' EXIT; \
	cd android && LIBRETA_HOME="$$home" LIBRETA_CLI= $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain \
		:core:test :app:testDebugUnitTest :app:assembleDebug :app:assembleDebugAndroidTest
	@# A stale export from an earlier run must not pass the round-trip checks below.
	@if [ -d "$(ANDROID_TEST_OUTPUT)" ]; then find "$(ANDROID_TEST_OUTPUT)" -name 'android-*' -type f -delete; fi
	@cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- $(GRADLE_LOCK) ./gradlew --console=plain :app:connectedCheck
	@cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	export="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-export.libreta -type f | head -1)"; \
	roundtrip="$$(find "$(ANDROID_TEST_OUTPUT)" -name android-roundtrip.libreta -type f | head -1)"; \
	[ -n "$$export" ] || { echo "CrossPlatformTest left no android-export.libreta under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	[ -n "$$roundtrip" ] || { echo "CrossPlatformTest left no android-roundtrip.libreta under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	$(ANDROID_ROUNDTRIP) "$$export" "$$cli" && \
	$(ANDROID_ROUNDTRIP) "$$roundtrip" "$$cli" && \
	$(ANDROID_ROUNDTRIP) --same "$(ANDROID_FIXTURE)" "$$roundtrip"
	@echo "e2e-android: OK (unit + instrumented tests on $(ANDROID_AVD), .libreta round trip with the Swift CLI)"

# Some instrumented tests alone (while fixing one): same AVD, same lock, same evidence; ANDROID_TEST_CLASS is passed to
# the runner's `class` argument (a class, Class#method, or a comma-separated list). CrossPlatformTest needs the CLI
# fixture that e2e-android makes first.
ANDROID_TEST_CLASS ?=

e2e-android-only:
	@test -x $(ANDROID_EMULATOR) || { echo "Android emulator not found (ANDROID_HOME / $(ANDROID_SDK))"; exit 1; }
	@test -n "$(ANDROID_TEST_CLASS)" || { echo "usage: make e2e-android-only ANDROID_TEST_CLASS=dev.libreta.app.TextTest"; exit 2; }
	cd android && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :app:assembleDebug :app:assembleDebugAndroidTest
	@cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- $(GRADLE_LOCK) ./gradlew --console=plain :app:connectedDebugAndroidTest \
		-Pandroid.testInstrumentationRunnerArguments.class="$(ANDROID_TEST_CLASS)"

# A real PDF (never in the repository) imported through the app on the same AVD (RealPdfOnDeviceTest): pushed to
# /data/local/tmp, imported, its words searched, the import timed (REAL_PDF_BUDGET seconds), then removed from the device.
REAL_PDF ?=
REAL_PDF_WORDS ?=
REAL_PDF_BUDGET ?= 60

android-real-pdf:
	@test -x $(ANDROID_EMULATOR) || { echo "Android emulator not found (ANDROID_HOME / $(ANDROID_SDK))"; exit 1; }
	@test -f "$(REAL_PDF)" || { echo "usage: make android-real-pdf REAL_PDF=/path/book.pdf REAL_PDF_WORDS=\"palabra,otra\""; exit 2; }
	cd android && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :app:assembleDebug :app:assembleDebugAndroidTest
	@cd "$(ANDROID_DIR)" && $(ANDROID_ENV) $(ANDROID_WITH_EMULATOR) -- sh -c '\
		$(ANDROID_ADB) -s "$$ANDROID_SERIAL" push "$$1" /data/local/tmp/libreta-real.pdf >/dev/null || exit 1; \
		$(GRADLE_LOCK) ./gradlew --console=plain :app:connectedDebugAndroidTest \
			-Pandroid.testInstrumentationRunnerArguments.class=dev.libreta.app.RealPdfOnDeviceTest \
			-Pandroid.testInstrumentationRunnerArguments.libreta.realPdf=/data/local/tmp/libreta-real.pdf \
			"-Pandroid.testInstrumentationRunnerArguments.libreta.realPdfWords=$$2" \
			-Pandroid.testInstrumentationRunnerArguments.libreta.realPdfBudget="$$3"; \
		status=$$?; $(ANDROID_ADB) -s "$$ANDROID_SERIAL" shell rm -f /data/local/tmp/libreta-real.pdf; \
		$(ANDROID_ADB) -s "$$ANDROID_SERIAL" logcat -d -s LibretaRealPdf:I | grep LibretaRealPdf; exit $$status' \
		_ "$(REAL_PDF)" "$(REAL_PDF_WORDS)" "$(REAL_PDF_BUDGET)"

# CA12 on Android (informational, never fails on a budget): PerfTest alone on the same headless AVD, with the
# instrumentation argument libreta.perf=1 (e2e-android skips it). Results: logcat tag LibretaPerf and
# perf-android.json in the additional test output (also kept in e2e-artifacts/android/<time>/). The emulator renders
# with the Mac's GPU (-gpu host), as a phone does; ANDROID_PERF_GPU=swiftshader_indirect measures the software
# renderer that e2e-android uses (several times slower: it says little about a device).
ANDROID_PERF_GPU ?= host

perf-android:
	@test -x $(ANDROID_EMULATOR) || { echo "Android emulator not found (ANDROID_HOME / $(ANDROID_SDK))"; exit 1; }
	cd android && $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :app:assembleDebug :app:assembleDebugAndroidTest
	@if [ -d "$(ANDROID_TEST_OUTPUT)" ]; then find "$(ANDROID_TEST_OUTPUT)" -name 'perf-android.json' -type f -delete; fi
	@cd "$(ANDROID_DIR)" && $(ANDROID_ENV) ANDROID_EMU_GPU="$(ANDROID_PERF_GPU)" $(ANDROID_WITH_EMULATOR) -- $(GRADLE_LOCK) ./gradlew --console=plain :app:connectedDebugAndroidTest \
		-Pandroid.testInstrumentationRunnerArguments.class=dev.libreta.app.PerfTest \
		-Pandroid.testInstrumentationRunnerArguments.libreta.perf=1 \
		-Pandroid.testInstrumentationRunnerArguments.libreta.gpu="$(ANDROID_PERF_GPU)"
	@result="$$(find "$(ANDROID_TEST_OUTPUT)" -name perf-android.json -type f | head -1)"; \
	[ -n "$$result" ] || { echo "PerfTest left no perf-android.json under $(ANDROID_TEST_OUTPUT)"; exit 1; }; \
	echo "== perf-android (emulator, gpu $(ANDROID_PERF_GPU); budgets: pan/zoom p95 <= 33 ms, 300-page open < 1000 ms)"; \
	python3 -B -c 'import json, sys; [print(f"  {k}: {v}") for k, v in json.load(open(sys.argv[1])).items()]' "$$result"; \
	echo "perf-android is informative: it never fails on a budget."
