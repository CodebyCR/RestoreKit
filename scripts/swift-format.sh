#!/bin/sh
# Runs the toolchain's swift-format with this repo's `.swift-format`.
#
#   scripts/swift-format.sh format            format every tracked Swift file in place
#   scripts/swift-format.sh lint              report what `format` would change; exit 1 if anything
#   scripts/swift-format.sh format FILE...    only the given files (what the pre-commit hook does)

set -eu

usage() {
    echo "usage: $0 format|lint [FILE...]" >&2
    exit 2
}

[ $# -ge 1 ] || usage
mode=$1
shift
case "$mode" in
    format) options="--in-place" ;;
    lint) options="--strict" ;;
    *) usage ;;
esac

cd "$(git rev-parse --show-toplevel)"

list=$(mktemp)
trap 'rm -f "$list"' EXIT

if [ $# -eq 0 ]; then
    git ls-files -- '*.swift' >"$list"
else
    printf '%s\n' "$@" >"$list"
fi

tr '\n' '\0' <"$list" |
    xargs -0 xcrun swift-format "$mode" $options --parallel --configuration .swift-format
