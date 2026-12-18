# Personal-device sync adapter (docs/2026/12-15-sincronizacion-local): LibretaSync and dev.libreta:sync.
#
#   make sync-conformance  change tracking, export and apply suites on the shared conformance/sync corpus, Swift then Kotlin
#   make sync-test         sync adapter, service and CLI suites (Swift), then the Kotlin sync suites
#   make sync-interop      the Swift CLI (libreta sync pair, serve, connect) against the Kotlin service over 127.0.0.1 TLS
#   make sync-perf         opt-in: a 200 MB generated PDF (SYNC_PERF_BYTES), wire bytes, peak RSS and elapsed time

# Gradle runs one at a time per checkout (sync/android is an included build of every Android build here):
# scripts/gradle-lock.sh, a mkdir lock like the GUI lock. Override with GRADLE_LOCK= to run unlocked.
GRADLE_LOCK ?= $(abspath $(CURDIR)/../scripts/gradle-lock.sh)

.PHONY: sync-conformance sync-test sync-interop sync-perf sync-layers

SYNC_PERF_BYTES ?= 200000000

# LIBRETA_HOME points at a fresh temporary directory (left to the system's temp cleanup) so nothing can fall back to
# the real library.
sync-conformance:
	LIBRETA_HOME="$$(mktemp -d -t libreta-sync-conformance)" $(SWIFT) test \
		--filter 'LibretaCoreTests\.(SyncTrackingTests|SyncTypesTests|LibretaSyncExportTests|LibretaSyncApplyTests|LibretaSyncSQLTests|LibretaSyncReviewTests)'
	cd android && LIBRETA_HOME="$$(mktemp -d -t libreta-sync-kotlin)" $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :sync:test --rerun
	@echo "sync-conformance: OK (Swift and Kotlin sync suites)"

# The service suites over the memory transport plus SyncCLITests (two CLI libraries over 127.0.0.1 TLS). The Kotlin
# interop suite is left out here (no LIBRETA_CLI); sync-interop runs it.
sync-test:
	$(SWIFT) build --product libreta
	LIBRETA_HOME="$$(mktemp -d -t libreta-sync-test)" $(SWIFT) test \
		--filter 'LibretaCoreTests\.(SyncTrackingTests|SyncTypesTests|LibretaSync[A-Za-z]*Tests)|LibretaCLITests\.SyncCLITests'
	cd android && LIBRETA_HOME="$$(mktemp -d -t libreta-sync-kotlin)" LIBRETA_CLI= $(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :sync:test --rerun
	@echo "sync-test: OK (Swift and Kotlin sync suites)"

# The interop suite skips without the CLI, so its report is checked: every test ran and none was skipped. The next
# :sync:test run (sync-conformance right after, in sync-layers) clears build/test-results, so the checked report is kept
# in $(SYNC_INTEROP_REPORT_DIR); CLI-less runs leave SyncInteropTest out (android/sync/build.gradle.kts) instead of
# reporting it as skipped.
SYNC_INTEROP_REPORT_DIR = android/sync/build/sync-interop

sync-interop:
	$(SWIFT) build --product libreta
	@cli="$$($(SWIFT) build --show-bin-path)/libreta"; \
	test -x "$$cli"; \
	cd android && LIBRETA_HOME="$$(mktemp -d -t libreta-sync-interop)" LIBRETA_CLI="$$cli" $(ANDROID_ENV) \
		$(GRADLE_LOCK) ./gradlew --console=plain -q :sync:test --tests 'dev.libreta.sync.SyncInteropTest' --rerun; \
	report=sync/build/test-results/test/TEST-dev.libreta.sync.SyncInteropTest.xml; \
	grep -q 'skipped="0" failures="0" errors="0"' "$$report" || { echo "sync-interop: tests skipped or failed ($$report)" >&2; exit 1; }; \
	mkdir -p "$(abspath $(SYNC_INTEROP_REPORT_DIR))" && cp "$$report" "$(abspath $(SYNC_INTEROP_REPORT_DIR))/"; \
	echo "sync-interop: OK ($$(grep -o 'tests="[0-9]*"' "$$report" | head -1), Swift CLI and Kotlin over 127.0.0.1 TLS; report in $(SYNC_INTEROP_REPORT_DIR))"

# Swift CLI to Swift CLI (scripts/sync-perf.sh: wire bytes, peak RSS of both processes, elapsed time), then the Kotlin
# receiver at the same size (SyncInteropTest.penStrokeOnLargePdf prints its wire bytes, time and JVM heap in use).
sync-perf:
	$(SWIFT) build -c release --product libreta
	SYNC_PERF_BYTES=$(SYNC_PERF_BYTES) scripts/sync-perf.sh "$$($(SWIFT) build -c release --show-bin-path)/libreta"
	@cli="$$($(SWIFT) build -c release --show-bin-path)/libreta"; \
	cd android && LIBRETA_SYNC_PDF_BYTES=$(SYNC_PERF_BYTES) LIBRETA_HOME="$$(mktemp -d -t libreta-sync-perf)" LIBRETA_CLI="$$cli" \
		$(ANDROID_ENV) $(GRADLE_LOCK) ./gradlew --console=plain -q :sync:test --tests 'dev.libreta.sync.SyncInteropTest.penStrokeOnLargePdf' --rerun; \
	grep -ho 'sync-perf[^<]*' sync/build/test-results/test/TEST-dev.libreta.sync.SyncInteropTest.xml
	@echo "sync-perf: OK"

# Both sync layers always report: a Kotlin :sync:test failure in sync-conformance must not hide the Swift CLI <-> Kotlin
# TLS interop (or the reverse), so `conformance` runs them through one recipe that runs both, interop first, and fails
# if either failed.
sync-layers:
	@rc=0; \
	$(MAKE) --no-print-directory sync-interop || { echo "sync-layers: sync-interop FAILED" >&2; rc=1; }; \
	$(MAKE) --no-print-directory sync-conformance || { echo "sync-layers: sync-conformance FAILED" >&2; rc=1; }; \
	exit $$rc

CONFORMANCE_EXTRA += sync-layers

# Same-network simulator harness (sync/e2e/README.md): real Debug builds on this Mac, the iPad simulators and the
# Android emulators, throwaway libraries, both directions per pair. Manual (it takes the GUI and emulator locks).
#
#   make sync-e2e       pair, sync and verify Libreta on mac-ipad, ipad-ipad, mac-android, ipad-android and
#                       android-android (make -C ../sync e2e APP=libreta; PAIRS=… and E2E_FLAGS=… pass through)

.PHONY: sync-e2e
sync-e2e:
	$(MAKE) -C "$(abspath ../sync)" e2e APP=libreta $(if $(PAIRS),PAIRS="$(PAIRS)") E2E_FLAGS="$(E2E_FLAGS)"
