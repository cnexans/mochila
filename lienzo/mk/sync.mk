# Personal-device sync (docs/2026/12-15-sincronizacion-local; LienzoSync, android/sync and `lienzo sync …`).
#
#   make sync-test      LienzoSync (Swift: adapter, real-engine sessions over the memory transport), the
#                       `lienzo sync serve|connect` TLS sessions between two libraries, and :sync (Kotlin) adapter
#                       and session tests, against the shared fixtures in conformance/sync
#   make sync-interop   Swift CLI <-> Kotlin over 127.0.0.1 TLS 1.3 (LIENZO_CLI): record cross-checks
#                       (export-doc / apply-doc) plus the vertical slice (identity, trust, propose, serve and
#                       connect both ways, repeat at zero bytes, revoke); a missing CLI fails instead of
#                       skipping. Also run by `make conformance`; `make make-check` checks that wiring.
#
# Only 127.0.0.1 and throwaway libraries: no devices, no Bonjour (make -C ../sync interop covers the engine peers).

.PHONY: sync-test sync-interop sync-make-check

# Like `test`: a throwaway LIENZO_HOME (the tests make their own libraries).
sync-test:
	@home="$$(mktemp -d -t lienzo-sync-test)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIENZO_HOME="$$home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 $(SWIFT) test --filter 'LienzoSyncTests|SyncCapture|SyncTypesTests|SyncSessionCLITests'
	cd "$(ANDROID_DIR)" && LIENZO_NO_NETWORK=1 $(GRADLEW) :sync:test --rerun

sync-interop:
	$(SWIFT) build --product lienzo
	cd "$(ANDROID_DIR)" && LIENZO_CLI="$(CLI_DEBUG)" LIENZO_SYNC_REQUIRE_CLI=1 LIENZO_NO_NETWORK=1 $(GRADLEW) :sync:test --rerun
	@echo "sync-interop: OK (Swift CLI <-> Kotlin :sync, records and TLS sessions)"

# The conformance round also runs the adapter cross-checks and the TLS slice.
conformance: sync-interop

# make-check: `conformance` runs sync-interop, which requires the CLI and includes the TLS slice.
make-check: sync-make-check
sync-make-check:
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n conformance 2>/dev/null | grep -q 'LIENZO_SYNC_REQUIRE_CLI=1' \
		|| { echo "make-check: 'conformance' no longer runs sync-interop with LIENZO_SYNC_REQUIRE_CLI=1" >&2; exit 1; }
	@test -f "$(ANDROID_DIR)/sync/src/test/kotlin/dev/lienzo/sync/SyncInteropTest.kt" \
		|| { echo "make-check: the Swift CLI <-> Kotlin TLS slice (SyncInteropTest.kt) is missing" >&2; exit 1; }
