# Personal-device sync adapter (docs/2026/12-15-sincronizacion-local; LienzoSync and android/sync).
#
#   make sync-test      LienzoSync (Swift) and :sync (Kotlin) adapter tests against the shared fixtures in
#                       conformance/sync (both languages must produce the same logical records)
#   make sync-interop   Swift CLI <-> Kotlin cross-checks: the Kotlin :sync tests drive the freshly built Swift
#                       CLI (LIENZO_CLI: lienzo sync export-doc / apply-doc) on libraries written by either side;
#                       a missing CLI fails instead of skipping. Also run by `make conformance`.
#
# No sockets and no devices: the TLS session runs in the engine's own interop (make -C ../sync interop).

.PHONY: sync-test sync-interop

# Like `test`: a throwaway LIENZO_HOME (the tests make their own libraries).
sync-test:
	@home="$$(mktemp -d -t lienzo-sync-test)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIENZO_HOME="$$home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 $(SWIFT) test --filter 'LienzoSyncTests|SyncCapture|SyncTypesTests'
	cd "$(ANDROID_DIR)" && LIENZO_NO_NETWORK=1 $(GRADLEW) :sync:test --rerun

sync-interop:
	$(SWIFT) build --product lienzo
	cd "$(ANDROID_DIR)" && LIENZO_CLI="$(CLI_DEBUG)" LIENZO_SYNC_REQUIRE_CLI=1 LIENZO_NO_NETWORK=1 $(GRADLEW) :sync:test --rerun
	@echo "sync-interop: OK (Swift CLI <-> Kotlin :sync cross-checks)"

# The conformance round also runs the adapter cross-checks.
conformance: sync-interop
