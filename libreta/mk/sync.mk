# Personal-device sync adapter (docs/2026/12-15-sincronizacion-local): LibretaSync and dev.libreta:sync.
#
#   make sync-conformance  change tracking, export and apply suites on the shared conformance/sync corpus, Swift then Kotlin

.PHONY: sync-conformance

# LIBRETA_HOME points at a fresh temporary directory (left to the system's temp cleanup) so nothing can fall back to
# the real library.
sync-conformance:
	LIBRETA_HOME="$$(mktemp -d -t libreta-sync-conformance)" $(SWIFT) test \
		--filter 'LibretaCoreTests\.(SyncTrackingTests|SyncTypesTests|LibretaSyncExportTests|LibretaSyncApplyTests|LibretaSyncSQLTests)'
	cd android && LIBRETA_HOME="$$(mktemp -d -t libreta-sync-kotlin)" $(ANDROID_ENV) ./gradlew --console=plain -q :sync:test --rerun
	@echo "sync-conformance: OK (Swift and Kotlin sync suites)"

CONFORMANCE_EXTRA += sync-conformance

# Same-network simulator harness (sync/e2e/README.md): real Debug builds on this Mac, the iPad simulators and the
# Android emulators, throwaway libraries, both directions per pair. Manual (it takes the GUI and emulator locks).
#
#   make sync-e2e       pair, sync and verify Libreta on mac-ipad, ipad-ipad, mac-android, ipad-android and
#                       android-android (make -C ../sync e2e APP=libreta; PAIRS=… and E2E_FLAGS=… pass through)

.PHONY: sync-e2e
sync-e2e:
	$(MAKE) -C "$(abspath ../sync)" e2e APP=libreta $(if $(PAIRS),PAIRS="$(PAIRS)") E2E_FLAGS="$(E2E_FLAGS)"
