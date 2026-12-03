#!/bin/sh
# The badge's acceptance test: a catalog listing the maintained integrations out of id order, with
# pi's releases out of version order, and the light and dark badges it must draw. The catalog holds
# only what the badge reads, and the labels are the manifests' own.
#
#   sh .github/bucket/test/run.sh
#
# After a change to the drawing, redraw `expected/` with:
# python3 .github/bucket/badge.py .github/bucket/test/catalog.json . .github/bucket/test/expected
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/../../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT INT TERM

python3 "$HERE/../badge.py" "$HERE/catalog.json" "$ROOT" "$out"
if ! diff -ru "$HERE/expected" "$out"; then
    echo "badge: drawing changed, see the diff above" >&2
    exit 1
fi
echo "badge: ok"
