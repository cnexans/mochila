# MochilaSync — the shared personal-device sync engine (docs/2026/12-15-sincronizacion-local).
#
#   make test            Swift package tests, then the Kotlin tests (shared corpus in conformance/)
#   make swift-test      swift test only
#   make kotlin-test     Gradle :core and :net tests and the :peer build, with Android Studio's JDK
#   make conformance     only the corpus-driven suites, in both languages
#   make android-build   build the sync-android library and run its JVM unit tests (needs the Android SDK)
#   make make-check      self-check of these rules (help, targets, wrapper); builds nothing
#   make clean           remove build products
#
# Override the JDK with JAVA_HOME and the toolchain with SWIFT.

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := test

ROOT              := $(abspath .)
SWIFT             ?= swift
ANDROID_JAVA_HOME ?= /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_SDK       ?= $(HOME)/Library/Android/sdk
GRADLE             = cd "$(ROOT)/android" && JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" ./gradlew --console=plain

.PHONY: test swift-test kotlin-test conformance conformance-swift conformance-kotlin make-check clean help

# The "#   make …" lines of this file, printed verbatim (so they must not contain make variables).
help:
	@text="$$(grep -h '^#   make ' Makefile | sed 's/^#//')"; \
	if grep -n '\$$[({]' <<<"$$text" >&2; then \
		echo "make help: the lines above contain a make variable, which help prints verbatim" >&2; exit 1; \
	fi; \
	printf '%s\n' "$$text"

test: swift-test kotlin-test
	@echo "test: OK (swift-test kotlin-test)"

swift-test:
	cd "$(ROOT)" && $(SWIFT) test

kotlin-test:
	$(GRADLE) :core:test --rerun :net:test --rerun :peer:assemble

.PHONY: android-build
android-build:
	cd "$(ROOT)/android" && ANDROID_HOME="$${ANDROID_HOME:-$(ANDROID_SDK)}" \
		JAVA_HOME="$${JAVA_HOME:-$(ANDROID_JAVA_HOME)}" ./gradlew --console=plain :android:assembleDebug :android:testDebugUnitTest

conformance-swift:
	cd "$(ROOT)" && $(SWIFT) test --filter 'MochilaSyncCoreTests\.(StrictJSON|Frame|Message|Canonical|Manifest|Admission|RevisionGraph|Capacity)'

conformance-kotlin:
	$(GRADLE) :core:test --rerun --tests 'dev.mochila.sync.*'

conformance: conformance-swift conformance-kotlin
	@echo "conformance: OK (conformance-swift conformance-kotlin)"

make-check:
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) help > /dev/null
	@for t in test swift-test kotlin-test conformance clean; do \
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
		conformance/capacity/vectors.json; do \
		[ -f "$$f" ] || { echo "make-check: $$f is missing" >&2; exit 1; }; \
	done
	@echo "make-check: OK (help, targets, wrapper, corpus layout)"

clean:
	cd "$(ROOT)" && $(SWIFT) package clean
	rm -rf "$(ROOT)/android/build" "$(ROOT)/android/core/build" "$(ROOT)/android/net/build" "$(ROOT)/android/peer/build"
