# Personal-device sync adapter (docs/2026/12-15-sincronizacion-local): LibretaSync and dev.libreta:sync.
#
#   make sync-conformance  change tracking, export and apply suites on the shared conformance/sync corpus, Swift then Kotlin

.PHONY: sync-conformance

# LIBRETA_HOME points at a fresh temporary directory (left to the system's temp cleanup) so nothing can fall back to
# the real library.
sync-conformance:
	LIBRETA_HOME="$$(mktemp -d -t libreta-sync-conformance)" $(SWIFT) test \
		--filter 'LibretaCoreTests\.(SyncTrackingTests|SyncTypesTests|LibretaSyncExportTests|LibretaSyncApplyTests|LibretaSyncSQLTests|LibretaSyncReviewTests)'
	cd android && LIBRETA_HOME="$$(mktemp -d -t libreta-sync-kotlin)" $(ANDROID_ENV) ./gradlew --console=plain -q :sync:test --rerun
	@echo "sync-conformance: OK (Swift and Kotlin sync suites)"

CONFORMANCE_EXTRA += sync-conformance
