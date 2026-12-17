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
expected=$2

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

run_shen() {
    # Disable native KL emission while making the host compiler's output
    # portable. This is the mode used by the self-host parity gate.
    (cd "$stage" && SHEN_NATIVE_OVERRIDES=off SHEN_PROLOG_NATIVE=off SHEN_TYPECHECK_NATIVE=off \
        "$repo_root/bin/shen" --hush-load -e "$1")
}

run_shen '(do (load "make.shen") (make))' >/dev/null
run_shen '(do (load "make-stlib.shen") (make-stlib))' >/dev/null

tmp_manifest="$stage/manifest"
find "$expected" -type f -print | sed "s#^$expected/##" | LC_ALL=C sort > "$tmp_manifest.expected"
find "$stage/klambda" -type f -print | sed "s#^$stage/klambda/##" | LC_ALL=C sort > "$tmp_manifest.actual"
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
