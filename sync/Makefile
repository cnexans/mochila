# MochilaSync — the shared personal-device sync engine (docs/2026/12-15-sincronizacion-local).
#
#   make test            Swift package tests, then the Kotlin tests (shared corpus in conformance/)
#   make swift-test      swift test only
#   make kotlin-test     Gradle :core and :net tests and the :peer build, with Android Studio's JDK
#   make conformance     only the corpus-driven suites, in both languages
#   make interop         Swift peer and Kotlin peer over 127.0.0.1 TLS 1.3, both directions, with pairing (transport,
#                        pinning, pairing and codecs; not the session engine: README «What each interop layer proves»)
#   make android-build   build the sync-android library and run its JVM unit tests (needs the Android SDK)
#   make e2e APP=libreta PAIRS=mac-ipad,ipad-ipad,mac-android,ipad-android,android-android
#                        same-network simulator harness: real Debug builds on the Mac, iPad simulators and emulators
#   make e2e-low-space APP=libreta PAIRS=…
#                        the PRD «Temporary storage» reduce-and-retry path: --free-mb 60 with a 50 MB PDF (peak about
#                        100 MB), so the PDF's offer is blocked, unticked, and approval comes back
#   make e2e-list        the pairs and the earlier e2e runs (e2e-artifacts/)
#   make e2e-local-network  the Local Network decision of the Debug macOS apps (OPEN=1 opens System Settings)
#   make e2e-clean       remove the e2e artifacts (KEEP=n keeps the newest n runs)
#   make e2e-selftest    the harness's own tests against its fake devices (no simulators, no emulators)
#   make make-check      self-check of these rules (help, targets, wrapper); builds nothing
#   make clean           remove build products
#
# Override the JDK with JAVA_HOME and the toolchain with SWIFT.

# Gradle runs one at a time per checkout (sync/android is an included build of every Android build here):
# scripts/gradle-lock.sh, a mkdir lock like the GUI lock. Override with GRADLE_LOCK= to run unlocked.
GRADLE_LOCK ?= $(abspath $(CURDIR)/../scripts/gradle-lock.sh)

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := test

ROOT              := $(abspath .)
SWIFT             ?= swift
ANDROID_JAVA_HOME ?= /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_SDK       ?= $(HOME)/Library/Android/sdk
GRADLE             = cd "$(ROOT)/android" && JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" $(GRADLE_LOCK) ./gradlew --console=plain

.PHONY: test swift-test kotlin-test conformance conformance-swift conformance-kotlin make-check clean help interop

# The "#   make …" lines of this file, printed verbatim (so they must not contain make variables).
help:
	@text="$$(grep -h '^#   make ' Makefile | sed 's/^#//')"; \
	if grep -n '\$$[({]' <<<"$$text" >&2; then \
		echo "make help: the lines above contain a make variable, which help prints verbatim" >&2; exit 1; \
	fi; \
	printf '%s\n' "$$text"

test: swift-test kotlin-test
	@echo "test: OK (swift-test kotlin-test)"

# Every swift test run has a deadline (scripts/deadline.sh): a hung suite, or one whose swift test was killed, used to
# leave xctest children sleeping for hours with parent PID 1. The script ends the whole process group.
SWIFT_TEST_DEADLINE ?= 1800
DEADLINE             = "$(ROOT)/scripts/deadline.sh" $(SWIFT_TEST_DEADLINE)

swift-test:
	cd "$(ROOT)" && $(DEADLINE) $(SWIFT) test

kotlin-test:
	$(GRADLE) :core:test --rerun :net:test --rerun :peer:assemble

.PHONY: android-build
android-build:
	cd "$(ROOT)/android" && ANDROID_HOME="$${ANDROID_HOME:-$(ANDROID_SDK)}" \
		JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" $(GRADLE_LOCK) ./gradlew --console=plain :android:assembleDebug :android:testDebugUnitTest

conformance-swift:
	cd "$(ROOT)" && $(DEADLINE) $(SWIFT) test --filter 'MochilaSyncCoreTests\.(StrictJSON|Frame|Message|Canonical|Manifest|Admission|RevisionGraph|Store|SessionTranscript|Capacity|Reconcile)|MochilaSyncNetTests\.(Certificate|Pairing)Tests'

conformance-kotlin:
	$(GRADLE) :core:test --rerun --tests 'dev.mochila.sync.*'
	$(GRADLE) :net:test --rerun --tests 'dev.mochila.sync.net.CertificateTest' --tests 'dev.mochila.sync.net.PairingTest'

conformance: conformance-swift conformance-kotlin
	@echo "conformance: OK (conformance-swift conformance-kotlin)"

make-check:
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) help > /dev/null
	@for t in test swift-test kotlin-test conformance interop clean e2e e2e-low-space e2e-list e2e-clean e2e-selftest e2e-local-network; do \
		$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n "$$t" > /dev/null 2>&1 || \
			{ echo "make-check: target '$$t' is missing or broken" >&2; exit 1; }; \
	done
	@[ -x android/gradlew ] || { echo "make-check: android/gradlew is not executable" >&2; exit 1; }
	@grep -q 'gradle-8.11.1-bin.zip' android/gradle/wrapper/gradle-wrapper.properties || \
		{ echo "make-check: the Gradle wrapper is not 8.11.1" >&2; exit 1; }
	@grep -q '^kotlin = "2.1.0"' android/gradle/libs.versions.toml || \
		{ echo "make-check: Kotlin is not pinned to 2.1.0" >&2; exit 1; }
	@[ -f CONTRACTS.md ] || { echo "make-check: CONTRACTS.md is missing" >&2; exit 1; }
	@for f in conformance/json/strict.json conformance/frames.json conformance/messages/expected.json \
		conformance/canonical/vectors.json conformance/manifests/expected.json \
		conformance/admission/cases.json conformance/graph/scenarios.json \
		conformance/schema-sync.sql conformance/schema-sync.golden.txt \
		conformance/sessions/01-first-sync.json conformance/sessions/12-incompatible.json \
		conformance/certs/vectors.json conformance/pairing/uris.json conformance/pairing/messages.json \
		conformance/sas/vectors.json scripts/interop.sh scripts/deadline.sh conformance/capacity/vectors.json \
		conformance/reconcile/decisions.json conformance/reconcile/ids.json \
		e2e/orchestrator.py e2e/README.md e2e/build.sh e2e/macos.sh e2e/ios_sim.sh e2e/android_emu.sh \
		e2e/apple/SyncE2ESession.swift e2e/android/SyncE2EDriver.kt; do \
		[ -f "$$f" ] || { echo "make-check: $$f is missing" >&2; exit 1; }; \
	done
	@out="$$($(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n e2e-low-space)"; \
		case "$$out" in *'--free-mb 60 --big-pdf-mb 50'*) ;; \
		*) echo "make-check: e2e-low-space no longer runs the reduce-and-retry preset" >&2; exit 1 ;; esac
	@out="$$($(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n kotlin-test)"; \
		case "$$out" in *'gradle-lock.sh ./gradlew'*) ;; \
		*) echo "make-check: Gradle recipes no longer take scripts/gradle-lock.sh" >&2; exit 1 ;; esac
	@python3 -I -m unittest discover -s ../scripts -p 'test_gradle_lock.py' 2>/dev/null || \
		{ echo "make-check: scripts/gradle-lock.sh self-tests failed" >&2; exit 1; }
	@echo "make-check: OK (help, targets, wrapper, corpus layout, Gradle lock)"

# Real TLS 1.3 connections on 127.0.0.1 between the Swift and Kotlin peers (a fake exchange, not SyncSession): pins through files, first
# sync then a zero-byte repeat, wrong and changed keys, QR and code pairing, both directions. Outputs stay in
# .build/interop. See scripts/interop.sh.
interop:
	cd "$(ROOT)" && $(SWIFT) build --product mochila-sync-peer
	$(GRADLE) -q :peer:installDist
	cd "$(ROOT)" && JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" scripts/interop.sh \
		"$$($(SWIFT) build --show-bin-path)/mochila-sync-peer" android/peer/build/install/peer/bin/peer

clean:
	cd "$(ROOT)" && $(SWIFT) package clean
	rm -rf "$(ROOT)/android/build" "$(ROOT)/android/core/build" "$(ROOT)/android/net/build" "$(ROOT)/android/peer/build"

# Same-network simulator harness (e2e/README.md, M18/M24). APP=libreta|lienzo; PAIRS is a comma-separated subset of
# mac-ipad, ipad-ipad, mac-android, ipad-android, android-android (both directions each). E2E_FLAGS passes more options
# (--inject wrong-pin, --skip-build, --directions ab, --free-mb N, --strict). Holds the GUI lock and the app's emulator
# lock; never touches emulator-5554. Artifacts: e2e-artifacts/<time>/<app>/<pair>/<direction>/.
APP   ?= libreta
PAIRS ?= mac-ipad,ipad-ipad,mac-android,ipad-android,android-android
KEEP  ?= 0
E2E_PY = python3 -I -B "$(ROOT)/e2e/orchestrator.py" --artifacts "$(ROOT)/e2e-artifacts"

.PHONY: e2e e2e-low-space e2e-list e2e-clean e2e-selftest e2e-local-network
e2e:
	ANDROID_HOME="$${ANDROID_HOME:-$(ANDROID_SDK)}" JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" \
		$(E2E_PY) run --app "$(APP)" --pairs "$(PAIRS)" $(E2E_FLAGS)

# The shared notebook (about 2 MB) fits in 60 MB; the 50 MB PDF needs about 100 MB (download plus temporary copy).
LOW_SPACE_FLAGS = --free-mb 60 --big-pdf-mb 50

e2e-low-space:
	$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) e2e APP="$(or $(APP),libreta)" PAIRS="$(PAIRS)" \
		E2E_FLAGS="$(LOW_SPACE_FLAGS) $(E2E_FLAGS)"

e2e-list:
	@$(E2E_PY) list

# The one-time Local Network grant the mac-* pairs need (e2e/README.md «One-time setup on the Mac»). OPEN=1 opens
# System Settings at Privacy & Security → Local Network.
e2e-local-network:
	@$(E2E_PY) local-network $(if $(filter 1,$(OPEN)),--open)

e2e-clean:
	$(E2E_PY) clean --keep $(KEEP)

e2e-selftest:
	cd "$(ROOT)/e2e" && python3 -I -B -m unittest discover -s tests
