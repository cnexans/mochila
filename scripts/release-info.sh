#!/usr/bin/env bash
# Reads a release tag `<app>-v<version>` (README «Las versiones se publican…») and checks it against the repository:
# the app exists and its Android and Apple projects carry that version. Prints `key=value` lines (app, name, version)
# for the release workflow; with GITHUB_OUTPUT set, appends them there too.
#
#   scripts/release-info.sh lecturas-v0.1.0
set -euo pipefail

tag="${1:?usage: release-info.sh <app>-v<version>}"
root="$(cd "$(dirname "$0")/.." && pwd)"

if [[ ! "$tag" =~ ^(lecturas|libreta|lienzo)-v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "error: '$tag' is not <lecturas|libreta|lienzo>-v<major>.<minor>.<patch>" >&2
  exit 1
fi
app="${BASH_REMATCH[1]}"
version="${BASH_REMATCH[2]}"
name="$(tr '[:lower:]' '[:upper:]' <<<"${app:0:1}")${app:1}"

android="$(sed -n 's/^ *versionName *= *"\(.*\)".*/\1/p' "$root/$app/android/app/build.gradle.kts" | head -1)"
# The Mac and iPad apps take their version from MARKETING_VERSION, or carry it in each Info.plist.
apple="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)".*/\1/p' "$root/$app/App/project.yml" | sort -u)"
if [[ -z "$apple" ]]; then
  apple="$(sed -n 's/^ *CFBundleShortVersionString: *"\([0-9][^"]*\)".*/\1/p' "$root/$app/App/project.yml" | sort -u)"
fi

status=0
if [[ "$android" != "$version" ]]; then
  echo "error: $tag, but $app/android/app/build.gradle.kts has versionName \"$android\"" >&2
  status=1
fi
if [[ "$apple" != "$version" ]]; then
  echo "error: $tag, but $app/App/project.yml has version \"$(tr '\n' ' ' <<<"$apple")\"" >&2
  status=1
fi
[[ $status -eq 0 ]] || exit $status

out="app=$app"$'\n'"name=$name"$'\n'"version=$version"
echo "$out"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then echo "$out" >> "$GITHUB_OUTPUT"; fi
