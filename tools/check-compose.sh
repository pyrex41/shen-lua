#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
manifest="$root/port/kernel/manifest.shen"
layer="$root/port/kernel/locations.shen"

grep -Eq '^\(features "locations"\)' "$manifest" || { echo "manifest missing locations feature" >&2; exit 1; }
grep -Eq '^\(target "loading\.shen"\)' "$layer" || { echo "locations layer target changed" >&2; exit 1; }
grep -Eq '^\(override load\)' "$layer" || { echo "locations layer does not override load" >&2; exit 1; }
grep -Eq '\(lua\.with-source File' "$layer" || { echo "locations layer lost direct Lua hook" >&2; exit 1; }

echo "compose layer sources are structurally valid"
