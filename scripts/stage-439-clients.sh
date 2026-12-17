#!/bin/sh
# Run only against the disposable host checkout created by the workflow.
set -eu
host=${1:?expected an isolated candidate checkout}
test "$(git -C "$host" rev-parse HEAD)" = 169d9fab81473d16dd20a2096cb8ac9f6524bc12
test -z "$(git -C "$host" status --porcelain)"
test -e "$host/klambda/43.9/load.kl"
cp -R vendor "$host/"
cp port/*.lua "$host/port/"
cp compiler.lua shen_jit_*.lua library_loader.lua type_locations.lua "$host/"
cp scripts/compare-library-abi.py scripts/check-library-* scripts/check-type-locations.lua scripts/check-upstream.lua "$host/scripts/"
cp test/fixtures/type-error-location.shen "$host/test/fixtures/"
