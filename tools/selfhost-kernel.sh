#!/bin/sh
# Rebuild a Shen source tree's kernel and compare the resulting KLambda.
#
# Usage: tools/selfhost-kernel.sh SOURCE-TREE EXPECTED-KL
# SOURCE-TREE is an unpacked ShenOSKernel release containing make.shen and
# make-stlib.shen. EXPECTED-KL is the checked-in klambda directory.

set -eu

if [ "$#" -ne 2 ]; then
    echo "usage: $0 SOURCE-TREE EXPECTED-KL" >&2
    exit 2
fi

source_tree=$1
expected=$(CDPATH= cd -- "$2" && pwd)

if [ ! -f "$source_tree/make.shen" ] || [ ! -f "$source_tree/make-stlib.shen" ]; then
    echo "selfhost: SOURCE-TREE must contain make.shen and make-stlib.shen" >&2
    exit 2
fi
if [ ! -d "$expected" ]; then
    echo "selfhost: expected KLambda directory does not exist: $expected" >&2
    exit 2
fi

repo_root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/shen-lua-selfhost.XXXXXX")
trap 'rm -rf "$stage"' EXIT HUP INT TERM

cp -R "$source_tree/." "$stage/"
rm -rf "$stage/klambda"
mkdir "$stage/klambda"

cp "$repo_root/tools/host-43.9.shen" "$stage/"
for target in make make-stlib; do
    (cd "$stage" && LUA_PATH="$repo_root/?.lua;;" SHEN_KERNEL=43.9 \
        SHEN_PURE_KL=1 SHEN_FASL=off SHEN_KERNEL_CACHE=off \
        SHEN_PROLOG_NATIVE=off SHEN_TYPECHECK_NATIVE=off \
        luajit "$repo_root/tools/selfhost.lua" "$target") >"$stage/$target.log" || {
        tail -n 20 "$stage/$target.log" >&2
        exit 1
    }
done

tmp_manifest="$stage/manifest"
(cd "$expected" && find . -type f -print) | LC_ALL=C sort > "$tmp_manifest.expected"
(cd "$stage/klambda" && find . -type f -print) | LC_ALL=C sort > "$tmp_manifest.actual"
if ! diff -u "$tmp_manifest.expected" "$tmp_manifest.actual"; then
    echo "selfhost: generated file set differs" >&2
    exit 1
fi

status=0
while IFS= read -r name; do
    if ! cmp -s "$expected/$name" "$stage/klambda/$name"; then
        echo "selfhost: content differs: $name" >&2
        if [ "${SELFHOST_VERBOSE:-0}" = 1 ]; then
            diff -u "$expected/$name" "$stage/klambda/$name" | sed -n '1,80p' || true
        fi
        status=1
    fi
done < "$tmp_manifest.expected"

if [ "$status" -ne 0 ]; then
    exit "$status"
fi
echo "selfhost: byte-identical KLambda ($(wc -l < "$tmp_manifest.expected" | tr -d ' ') files)"
