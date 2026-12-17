#!/bin/sh
set -eu
# The upstream executable is the semantic oracle. Its typed suite exercises
# wrapping arithmetic, shifts, signed/unsigned comparisons and word storage.
ORACLE=${SHEN_JIT_ORACLE:-/tmp/sl-campaign-build/shen-jit/shen-jit-0.20-macos-arm64/shen-jit}
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
cd "$ROOT/../shen-jit"
"$ORACLE" eval -q -l tests/typed.shen | tail -1 | grep -F 'failed' | grep -F '0 failed'
cd "$ROOT"
"${LUA:-luajit}" test/shen_jit_word_spec.lua
