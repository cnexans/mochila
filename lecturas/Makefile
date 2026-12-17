# Lecturas — build, test and end-to-end targets (docs/SPEC.md «Tests and Make targets»).
#
#   make build           core + CLI (swift build; builds LibretaCore from ../libreta)
#   make test            core + CLI + Swift conformance tests (swift test) against temporary libraries
#   make conformance     the shared corpus in conformance/: Swift runner, then the Kotlin runner
#   make corpus          synthetic test corpus (50 PDFs, 10 EPUBs, the 1000-page PDF, hostile files) into .build/corpus
#   make e2e-durability  kill -9 during add and writes loses nothing acknowledged (scripts/durability.sh)
#   make e2e-perf        500-book synthetic library (SPEC CA16): import, indexing, search and list budgets (scripts/perf.sh)
#   make e2e-libreta     Lecturas notes and page packages received by the Libreta CLI: one notebook per book that grows
#   make e2e-noui        test + conformance + durability + perf + libreta + network guard (safe while you work)
#   make e2e             make-check + e2e-noui + app-test + e2e-ipad-all (Pro 11 + Air 11) + e2e-android (not the GUI-taking targets)
#   make make-check      self-check of these rules and their scripts (help, targets, script self-tests; builds nothing)
#   make install         lecturas CLI to ~/.local/bin (and Lecturas.app to ~/Applications once it exists)
#   make seed-wst        development library from ~/wst-mirror/library (read-only), printed LECTURAS_HOME
#   make clean           remove build products and e2e artifacts
#
# Every test target runs against temporary libraries (LECTURAS_HOME and LIBRETA_HOME = mktemp -d); the user's
# libraries are never opened. Platform targets live in mk/apple.mk (macOS app), mk/ipad.mk (iPad) and mk/android.mk
# (Android, Kotlin conformance).

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := build

ROOT       := $(abspath .)
SWIFT      ?= swift
ARTIFACTS  := $(ROOT)/e2e-artifacts
PREFIX     ?= $(HOME)/.local

.PHONY: build test conformance conformance-swift corpus e2e-durability e2e-perf e2e-libreta e2e-netguard e2e-noui e2e \
	install install-cli clean help make-check seed-wst

# The "#   make …" lines of this file and of mk/*.mk, printed verbatim (so they must not contain make variables).
help:
	@text="$$(grep -h '^#   make ' Makefile $(wildcard mk/*.mk) | sed 's/^#//')"; \
	if grep -n '\$$[({]' <<<"$$text" >&2; then \
		echo "make help: the lines above contain a make variable, which help prints verbatim" >&2; exit 1; \
	fi; \
	printf '%s\n' "$$text"

build:
	$(SWIFT) build

test:
	@home="$$(mktemp -d -t lecturas-test)"; libreta="$$(mktemp -d -t libreta-test)"; \
	trap 'rm -rf "$$home" "$$libreta"' EXIT; \
	LECTURAS_HOME="$$home" LIBRETA_HOME="$$libreta" $(SWIFT) test

conformance-swift:
	@home="$$(mktemp -d -t lecturas-conformance)"; libreta="$$(mktemp -d -t libreta-conformance)"; \
	trap 'rm -rf "$$home" "$$libreta"' EXIT; \
	LECTURAS_HOME="$$home" LIBRETA_HOME="$$libreta" $(SWIFT) test --filter 'LecturasCoreTests\.(Conformance|ReaderConformance|NotesConformance|LibraryScenario)Tests'

corpus:
	python3 -I scripts/corpus/make-corpus.py --out .build/corpus --pdfs 50 --epubs 10 --big --hostile
	@echo "corpus: .build/corpus"

e2e-durability:
	ARTIFACTS="$(ARTIFACTS)/durability" scripts/durability.sh

e2e-perf:
	scripts/perf.sh

# Builds both CLIs (../libreta's too) and runs the send sequence of scripts/e2e-libreta.sh on temporary libraries.
e2e-libreta:
	scripts/e2e-libreta.sh

e2e-netguard:
	scripts/netguard.sh cli

# Platform fragments add their parts: CONFORMANCE_EXTRA (Kotlin runner), E2E_EXTRA (app-test, e2e-ipad, e2e-android),
# INSTALL_EXTRA (the macOS app). Included before the rules that use them (prerequisites expand when read).
CONFORMANCE_EXTRA ?=
E2E_EXTRA ?=
INSTALL_EXTRA ?=
-include $(wildcard mk/*.mk)

conformance: conformance-swift $(CONFORMANCE_EXTRA)
	@echo "conformance: OK ($(strip conformance-swift $(CONFORMANCE_EXTRA)))"

e2e-noui: test conformance e2e-durability e2e-perf e2e-libreta e2e-netguard
	@echo "e2e-noui: OK (core + CLI tests, conformance, durability, perf, libreta, network guard)"

e2e: make-check e2e-noui $(E2E_EXTRA)
	@echo "e2e: OK ($(strip make-check e2e-noui $(E2E_EXTRA)); run 'make e2e-ui' separately)"

SCRIPTS := scripts/durability.sh scripts/perf.sh scripts/netguard.sh scripts/seed-wst.sh scripts/seed-wst.py scripts/e2e-libreta.sh \
	scripts/corpus/make-corpus.py scripts/corpus/make-reader-fixtures.py scripts/font-metrics.py scripts/html-entities.py \
	scripts/epub-allowlist.py scripts/tests/seed-wst-test.sh scripts/review-step.sh scripts/tests/review-step-test.sh \
	scripts/make-icons.sh android/app/scripts/*.sh App/Scripts/*.sh App/LecturasPadTests/Scripts/*.sh

make-check:
	@$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) help > /dev/null
	@for t in build test conformance corpus e2e-durability e2e-perf e2e-libreta e2e-noui install clean app app-test \
		ui-build e2e-ui perf-ui ipad e2e-ipad e2e-ipad-air e2e-ipad-all perf-ipad android e2e-android android-core conformance-kotlin e2e-android-only \
		perf-android seed-wst seed-wst-ipad seed-wst-android; do \
		$(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) -n "$$t" > /dev/null 2>&1 || \
			{ echo "make-check: target '$$t' is missing or broken" >&2; exit 1; }; \
	done
	@for s in $(SCRIPTS); do \
		[ -x "$$s" ] || { echo "make-check: $$s is not executable" >&2; exit 1; }; \
		case "$$s" in *.sh) bash -n "$$s" || { echo "make-check: $$s has a syntax error" >&2; exit 1; };; \
		*.py) python3 -I -m py_compile "$$s" 2>/dev/null || python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$$s" || \
			{ echo "make-check: $$s has a syntax error" >&2; exit 1; };; esac; \
	done
	@python3 -I scripts/font-metrics.py --check > /dev/null || { echo "make-check: font metrics are stale (scripts/font-metrics.py)" >&2; exit 1; }
	@python3 -I scripts/epub-allowlist.py --check > /dev/null || { echo "make-check: EPUB allowlist is stale (scripts/epub-allowlist.py)" >&2; exit 1; }
	@scripts/tests/seed-wst-test.sh > /dev/null || { echo "make-check: seed-wst-test.sh failed" >&2; exit 1; }
	@scripts/tests/review-step-test.sh > /dev/null || { echo "make-check: review-step-test.sh failed" >&2; exit 1; }
	@android/app/scripts/test-emulator-lock.sh > /dev/null || { echo "make-check: test-emulator-lock.sh failed" >&2; exit 1; }
	@scripts/netguard.sh selftest > /dev/null || { echo "make-check: netguard selftest failed" >&2; exit 1; }
	@echo "make-check: OK (help, targets, scripts, script self-tests)"

seed-wst:
	scripts/seed-wst.sh

install-cli:
	$(SWIFT) build -c release --product lecturas
	mkdir -p "$(PREFIX)/bin"
	install -m 0755 "$$($(SWIFT) build -c release --show-bin-path)/lecturas" "$(PREFIX)/bin/lecturas"
	mkdir -p "$(PREFIX)/share/lecturas/fonts"
	install -m 0644 shared/fonts/STIXTwoText-SemiBold.ttf shared/fonts/Inter-Medium.ttf shared/fonts/OFL-Inter.txt \
		shared/fonts/OFL-STIXTwoText.txt "$(PREFIX)/share/lecturas/fonts/"
	@echo "Installed $(PREFIX)/bin/lecturas (cover fonts in $(PREFIX)/share/lecturas/fonts)"

install: install-cli $(INSTALL_EXTRA)

clean:
	$(SWIFT) package clean
	rm -rf "$(ARTIFACTS)" .build/corpus .build/netguard
