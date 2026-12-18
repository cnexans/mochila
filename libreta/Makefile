# Libreta — build, test and end-to-end targets (docs/SPEC.md "Tests and Make targets").
#
#   make build           core + CLI (swift build)
#   make test            core + CLI + conformance tests (swift test) against a temporary library
#   make conformance     the shared corpus in conformance/: Swift runner, then the Kotlin runner
#   make e2e-durability  kill -9 while the CLI writes strokes loses nothing committed (scripts/durability.sh)
#   make e2e-perf        300-page notebook and 2000-stroke page: CLI budgets + core timings (scripts/perf.sh)
#   make e2e-noui        test + conformance + durability + perf (safe to run while you work)
#   make e2e             everything except the GUI-taking targets (e2e-ui, perf-ui)
#   make make-check      self-check of these rules and their scripts (help, targets, script self-tests; builds nothing)
#   make install         libreta CLI to ~/.local/bin and Libreta.app (Release) to ~/Applications
#   make clean           remove build products and e2e artifacts
#
# Every test target runs against temporary libraries (LIBRETA_HOME = mktemp -d); the user's library in
# ~/Library/Application Support/Libreta is never opened. Platform targets live in mk/apple.mk (macOS app),
# mk/ipad.mk (iPad) and mk/android.mk (Android, Kotlin conformance).

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := build

ROOT       := $(abspath .)
SWIFT      ?= swift
ARTIFACTS  := $(ROOT)/e2e-artifacts
PREFIX     ?= $(HOME)/.local

.PHONY: build test conformance conformance-swift e2e-durability e2e-perf e2e-noui e2e install install-cli clean help make-check

# The "#   make …" lines of this file and of mk/*.mk, printed verbatim (so they must not contain make variables).
help:
	@text="$$(grep -h '^#   make ' Makefile $(wildcard mk/*.mk) | sed 's/^#//')"; \
	if grep -n '\$$[({]' <<<"$$text" >&2; then \
		echo "make help: the lines above contain a make variable, which help prints verbatim" >&2; exit 1; \
	fi; \
	printf '%s\n' "$$text"

build:
	$(SWIFT) build

# Tests create their own temporary libraries; LIBRETA_HOME also points at a throwaway directory so nothing can
# fall back to the real library.
test:
	@home="$$(mktemp -d -t libreta-test)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIBRETA_HOME="$$home" $(SWIFT) test

conformance-swift:
	@home="$$(mktemp -d -t libreta-conformance)"; \
	trap 'rm -rf "$$home"' EXIT; \
	LIBRETA_HOME="$$home" $(SWIFT) test --filter 'LibretaCoreTests.ConformanceTests'

e2e-durability:
	ARTIFACTS="$(ARTIFACTS)/durability" scripts/durability.sh

e2e-perf:
	scripts/perf.sh

# Platform fragments add their parts: CONFORMANCE_EXTRA (Kotlin runner), E2E_EXTRA (e2e-ipad, e2e-android, …),
# INSTALL_EXTRA (the macOS app). Included before the rules that use them (prerequisites expand when read).
CONFORMANCE_EXTRA ?=
E2E_EXTRA ?=
INSTALL_EXTRA ?=
-include $(wildcard mk/*.mk)

conformance: conformance-swift $(CONFORMANCE_EXTRA)
	@echo "conformance: OK ($(strip conformance-swift $(CONFORMANCE_EXTRA)))"

e2e-noui: test conformance e2e-durability e2e-perf
	@echo "e2e-noui: OK (core + CLI tests, conformance, durability, perf)"

e2e: make-check e2e-noui $(E2E_EXTRA)
	@echo "e2e: OK ($(strip make-check e2e-noui $(E2E_EXTRA)); run 'make e2e-ui' separately)"

make-check:
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) help > /dev/null
	@for t in build test conformance e2e-noui install clean app app-test ui-build e2e-ui perf-ui ipad e2e-ipad android e2e-android sync-test sync-interop sync-perf sync-layers; do \
		$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n "$$t" > /dev/null 2>&1 || \
			{ echo "make-check: target '$$t' is missing or broken" >&2; exit 1; }; \
	done
	@out="$$($(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n conformance 2>&1)"; \
		case "$$out" in *SyncInteropTest*SyncTrackingTests*) ;; \
		*) echo "make-check: 'conformance' must run sync-interop before sync-conformance" >&2; exit 1 ;; esac
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n sync-interop 2>&1 | grep -q 'cp "$$report" .*/sync-interop/' \
		|| { echo "make-check: sync-interop must keep its checked report out of build/test-results (sync-conformance clears it)" >&2; exit 1; }
	@grep -q 'excludeTestsMatching("dev.libreta.sync.SyncInteropTest")' android/sync/build.gradle.kts \
		|| { echo "make-check: CLI-less :sync:test runs must leave SyncInteropTest out (android/sync/build.gradle.kts)" >&2; exit 1; }
	@for s in scripts/durability.sh scripts/perf.sh scripts/sync-perf.sh App/Scripts/*.sh App/Scripts/tests/*.sh; do \
		[ -x "$$s" ] || { echo "make-check: $$s is not executable" >&2; exit 1; }; \
		bash -n "$$s" || { echo "make-check: $$s has a syntax error" >&2; exit 1; }; \
	done
	@for t in App/Scripts/tests/*-test.sh; do \
		"$$t" > /dev/null || { echo "make-check: $$t failed" >&2; exit 1; }; \
	done
	@echo "make-check: OK (help, targets, scripts, script self-tests)"

install-cli:
	$(SWIFT) build -c release --product libreta
	mkdir -p "$(PREFIX)/bin"
	install -m 0755 "$$($(SWIFT) build -c release --show-bin-path)/libreta" "$(PREFIX)/bin/libreta"
	mkdir -p "$(PREFIX)/share/libreta"
	install -m 0644 shared/mathjax/mathjax-tex-svg.js "$(PREFIX)/share/libreta/mathjax-tex-svg.js"
	@echo "Installed $(PREFIX)/bin/libreta (+ MathJax in $(PREFIX)/share/libreta)"

install: install-cli $(INSTALL_EXTRA)

clean:
	$(SWIFT) package clean
	rm -rf "$(ARTIFACTS)"
