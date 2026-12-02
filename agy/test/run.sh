#!/bin/sh
# Every test of the agy bundle: the converter, then `setup` and the hook worker, each run as
# funes and agy run them, against fakes.
#
#   sh agy/test/run.sh
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sh "$HERE/../agy-plugin/test/run.sh"
sh "$HERE/setup.sh"
sh "$HERE/hooks.sh"
