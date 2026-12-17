#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
mode=${1:-build}
case "$mode" in build|check) ;; *) echo "usage: $0 [build|check]" >&2; exit 2 ;; esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
host="$root/tools/run-compose.sh"
mkdir "$tmp/out" "$tmp/layers"
cp port/kernel/list-strings/*.shen "$tmp/layers/"
SHEN_KERNEL=43.9 SHEN_KERNEL_CACHE="$tmp" sh tools/kernel-deps.sh
tar -xzf "$tmp/ShenOSKernel-43.9.tar.gz" -C "$tmp"
src="$tmp/ShenOSKernel-43.9/sources"
compose() {
  "$host" shen-compose --source "$src" --file sys.shen --file writer.shen \
    --file reader.shen --layer "$tmp/layers" --output "$tmp/out" \
    --only-changed --reindent "$@"
}
compose
compose --check
cat "$tmp/out/sys.shen" "$tmp/out/writer.shen" "$tmp/out/reader.shen" > "$tmp/overrides.shen"
(cd "$tmp" && SHEN_KERNEL=43.9 SHEN_KL_DIR="$root/klambda/43.9" \
  SHEN_FASL=off SHEN_PROLOG_NATIVE=off "$root/bin/shen" "$root/tools/lower.shen")
cp "$tmp/overrides.kl" "$tmp/lua.kl"
(cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
cmp "$tmp/lua.kl" "$tmp/overrides.kl"
if [ "$mode" = check ]; then
  cmp "$tmp/lua.kl" klambda-port/list-strings.kl
  (cd klambda-port && shasum -a 256 -c list-strings.sha256)
else
  cp "$tmp/lua.kl" klambda-port/list-strings.kl
  (cd klambda-port && shasum -a 256 list-strings.kl > list-strings.sha256)
fi
echo "M4 list/string lowering passed on shen-lua and shen-jit"
