#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
manifest="$root/port/kernel/manifest.shen"
layer="$root/port/kernel/locations.shen"
dict_dir="$root/port/kernel/dictionaries"
reader_dir="$root/port/kernel/reader"
lambda_dir="$root/port/kernel/lambda-entry"

grep -Eq '^\(features .*"locations"' "$manifest" || { echo "manifest missing locations feature" >&2; exit 1; }
grep -Eq '^\(target "load\.shen"\)' "$layer" || { echo "locations layer target changed" >&2; exit 1; }
grep -Eq '^\(override load\)' "$layer" || { echo "locations layer does not override load" >&2; exit 1; }
grep -Eq '\(lua\.with-source File' "$layer" || { echo "locations layer lost direct Lua hook" >&2; exit 1; }
test -f "$dict_dir/manifest.shen" || { echo "dictionary layer manifest missing" >&2; exit 1; }
test -f "$lambda_dir/manifest.shen" || { echo "lambda-entry layer manifest missing" >&2; exit 1; }
grep -Eq '^\(target "declarations\.shen"\)' "$lambda_dir/declarations.shen" || { echo "lambda-entry target changed" >&2; exit 1; }
grep -Eq '^\(override lambda-entry\)' "$lambda_dir/declarations.shen" || { echo "lambda-entry layer missing override" >&2; exit 1; }
grep -Eq '\(lua\.lambda-entry Name' "$lambda_dir/declarations.shen" || { echo "lambda-entry layer lost direct Lua hook" >&2; exit 1; }
grep -Eq '^\(target "sys\.shen"\)' "$dict_dir/sys.shen" || { echo "dictionary sys target changed" >&2; exit 1; }
grep -Eq '^\(target "declarations\.shen"\)' "$dict_dir/declarations.shen" || { echo "dictionary declarations target changed" >&2; exit 1; }
for fn in get put unput; do
  grep -Eq "^\(override $fn\)" "$dict_dir/sys.shen" || { echo "dictionary layer missing $fn" >&2; exit 1; }
done
grep -Eq '^\(override arity\)' "$dict_dir/declarations.shen" || { echo "dictionary layer missing arity" >&2; exit 1; }
test -f "$root/klambda-port/dictionaries.kl" || { echo "missing generated dictionary KL" >&2; exit 1; }
test -f "$reader_dir/manifest.shen" || { echo "reader layer manifest missing" >&2; exit 1; }
grep -Eq '^\(target "reader\.shen"\)' "$reader_dir/reader.shen" || { echo "reader target changed" >&2; exit 1; }
for fn in read-from-string read-from-string-unprocessed '<s-exprs>' '<strcontents>' '<alphanums>' '<whitespaces>' cons-form; do
  grep -Fq "(override $fn)" "$reader_dir/reader.shen" || { echo "reader layer missing $fn" >&2; exit 1; }
done
test -f "$root/klambda-port/reader.kl" || { echo "missing generated reader KL" >&2; exit 1; }
test -f "$root/klambda-port/lambda-entry.kl" || { echo "missing generated lambda-entry KL" >&2; exit 1; }
(cd "$root/klambda-port" && shasum -a 256 -c generated.sha256 >/dev/null) || {
  echo "generated compose hash mismatch" >&2; exit 1;
}

echo "compose layer sources are structurally valid"
