#!/usr/bin/env bash
# Development data (docs/SPEC.md «seed-wst», D48): builds a Lecturas library from the user's wst mirror, READ-ONLY.
#
#   scripts/seed-wst.sh [WST_LIBRARY=~/wst-mirror/library] [SEED_HOME=<dir>] [SEED_COUNT=<n>] [LECTURAS_BIN=<cli>]
#
# Builds the CLI (release) unless LECTURAS_BIN is given, then runs scripts/seed-wst.py, which only reads WST_LIBRARY
# (wst.db opened with mode=ro&immutable=1; every book goes through `lecturas add`, which clones it with
# copyfile(COPYFILE_CLONE)) and fails loudly if anything under WST_LIBRARY changed. Prints the LECTURAS_HOME it built.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -z "${LECTURAS_BIN:-}" ]; then
    (cd "$ROOT" && swift build -c release --product lecturas >/dev/null)
    LECTURAS_BIN="$(cd "$ROOT" && swift build -c release --show-bin-path)/lecturas"
fi
export LECTURAS_BIN
exec python3 -I "$ROOT/scripts/seed-wst.py" "$@"
