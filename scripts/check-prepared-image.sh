#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
export SHEN_FASL=off
echo '(tc +)' > "$d/check.shen"
echo '(define ultra-square {number --> number} X -> (* X X))' > "$d/a.shen"
echo '(define ultra-next {number --> number} X -> (ultra-square X))' > "$d/b.shen"
build() { luajit build/make-bundle.lua "$d/image.lua" --image "$@"; }
echo "(load \"$d/a.shen\")" > "$d/nested.shen"
if build "$d/nested.shen" >"$d/log" 2>&1; then exit 1; fi
grep 'nested load' "$d/log"
echo '(define ultra-bad {number --> number} X -> "bad")' > "$d/bad.shen"
if build "$d/check.shen" "$d/a.shen" "$d/bad.shen" >"$d/log" 2>&1; then exit 1; fi
grep -i 'type' "$d/log"
build "$d/check.shen" "$d/a.shen" "$d/b.shen"
rm "$d"/*.shen
cd "$d"
export LUA_PATH='./?.lua'
for flag in -jon -joff; do
  luajit "$flag" -e 'local s=require("image")
    assert(s.call("ultra-next", 7)==49)
    assert(not pcall(s.prims.replay_application,"bad","broken"))
    assert(s.call("ultra-next", 8)==64)'
done
if SHEN_KL_DIR=. luajit -e 'require("image")' >log 2>&1; then exit 1; fi
grep 'custom kernel' log
