#!/usr/bin/env bash
# Rebuilds shared/mathjax/mathjax-tex-svg.js (the vendored MathJax bundle run by both cores) from npm.
#
#   shared/mathjax/build.sh
#
# Pinned versions (change them here, rebuild, re-record conformance/math, review the diff, update VERSION):
#   mathjax-full 3.2.2  (Apache-2.0, https://github.com/mathjax/MathJax-src)
#   esbuild      0.28.2 (bundler only; nothing of it ships)
# Works in a temporary directory: the repository never gets a node_modules folder. Needs node + npm (network at
# build time only; the apps never touch the network).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MATHJAX_VERSION="3.2.2"
ESBUILD_VERSION="0.28.2"
WORK="$(mktemp -d -t libreta-mathjax)"
trap 'rm -rf "$WORK"' EXIT

cd "$WORK"
npm init -y >/dev/null
npm install --ignore-scripts --no-audit --no-fund --save-exact \
    "mathjax-full@$MATHJAX_VERSION" "esbuild@$ESBUILD_VERSION" >/dev/null
cp "$HERE/entry.js" "$WORK/entry.js"
# esbuild ships its native binary as an optional dependency; --ignore-scripts skips only its postinstall check.
npx --no-install esbuild entry.js --bundle --format=iife --platform=neutral --target=es2017 --minify \
    --main-fields=module,main --legal-comments=none --charset=utf8 --outfile="$WORK/bundle.js"

{
    printf '/*! Libreta MathJax bundle: mathjax-full %s (Apache-2.0, (c) The MathJax Consortium; see LICENSE in this\n' "$MATHJAX_VERSION"
    printf '    folder). Built by shared/mathjax/build.sh from shared/mathjax/entry.js with esbuild %s. Do not edit. */\n' "$ESBUILD_VERSION"
    cat "$WORK/bundle.js"
} > "$HERE/mathjax-tex-svg.js"
cp "$WORK/node_modules/mathjax-full/LICENSE" "$HERE/LICENSE"
{
    echo "mathjax-full $MATHJAX_VERSION"
    echo "esbuild $ESBUILD_VERSION"
    echo "sha256 $(shasum -a 256 "$HERE/mathjax-tex-svg.js" | cut -d' ' -f1)  mathjax-tex-svg.js"
} > "$HERE/VERSION"
echo "Built $HERE/mathjax-tex-svg.js ($(wc -c < "$HERE/mathjax-tex-svg.js" | tr -d ' ') bytes)"
