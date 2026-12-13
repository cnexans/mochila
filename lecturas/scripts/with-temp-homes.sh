#!/bin/sh
# Runs a command with LECTURAS_HOME and LIBRETA_HOME pointing at fresh temporary directories (never the user's real
# libraries) and removes them when it exits, whatever the outcome. Used by mk/android.mk.
#
#   scripts/with-temp-homes.sh <command> [args…]
set -eu

lecturas_home="$(mktemp -d "${TMPDIR:-/tmp}/lecturas-home.XXXXXX")"
libreta_home="$(mktemp -d "${TMPDIR:-/tmp}/libreta-home.XXXXXX")"

cleanup() {
    for d in "$lecturas_home" "$libreta_home"; do
        case "$d" in
            "${TMPDIR:-/tmp}"/lecturas-home.* | "${TMPDIR:-/tmp}"/libreta-home.*) rm -rf -- "$d" ;;
        esac
    done
}
trap cleanup EXIT INT TERM

LECTURAS_HOME="$lecturas_home" LIBRETA_HOME="$libreta_home" "$@"
