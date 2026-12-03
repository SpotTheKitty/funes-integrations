#!/bin/sh
# The badge's acceptance test: a catalog listing the maintained integrations out of id order, with
# pi's releases out of version order, and the badge it must draw. The catalog holds only what the
# badge reads, and the labels are the manifests' own.
#
#   sh .github/bucket/test/run.sh
#
# After a change to the drawing, redraw `expected.svg` with:
# python3 .github/bucket/badge.py .github/bucket/test/catalog.json . > .github/bucket/test/expected.svg
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/../../.." && pwd)

if ! python3 "$HERE/../badge.py" "$HERE/catalog.json" "$ROOT" | diff -u "$HERE/expected.svg" -; then
    echo "badge: drawing changed, see the diff above" >&2
    exit 1
fi
echo "badge: ok"
