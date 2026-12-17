#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
layer="$root/port/kernel/list-strings"
for file in manifest.shen sys.shen writer.shen reader.shen; do
  test -f "$layer/$file" || { echo "M4 layer missing $file" >&2; exit 1; }
done
grep -Eq '^\(target "sys\.shen"\)' "$layer/sys.shen"
grep -Eq '^\(target "writer\.shen"\)' "$layer/writer.shen"
grep -Eq '^\(target "reader\.shen"\)' "$layer/reader.shen"
for fn in append map hash; do grep -Eq "^\(override $fn\)" "$layer/sys.shen"; done
grep -Eq '^\(override proc-nl\)' "$layer/writer.shen"
grep -Eq '^\(override str->bytes\)' "$layer/reader.shen"
test -f "$root/klambda-port/list-strings.kl"
(cd "$root/klambda-port" && shasum -a 256 -c list-strings.sha256 >/dev/null)
echo "M4 list/string layer is structurally valid"
