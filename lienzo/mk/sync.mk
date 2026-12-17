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

# Same-network simulator harness (sync/e2e/README.md): real Debug builds on this Mac, the iPad simulators and the
# Android emulators, throwaway libraries, both directions per pair. Manual (it takes the GUI and emulator locks).
#
#   make sync-e2e       pair, sync and verify Lienzo on mac-ipad, ipad-ipad, mac-android, ipad-android and
#                       android-android (make -C ../sync e2e APP=lienzo; PAIRS=… and E2E_FLAGS=… pass through)

.PHONY: sync-e2e
sync-e2e:
	$(MAKE) -C "$(abspath ../sync)" e2e APP=lienzo $(if $(PAIRS),PAIRS="$(PAIRS)") E2E_FLAGS="$(E2E_FLAGS)"
