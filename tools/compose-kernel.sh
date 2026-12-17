#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
host="$root/tools/run-compose.sh"
mkdir "$tmp/out"
compose() {
  "$host" shen-compose --source "$src" --file load.shen \
    --layer "$root/port/kernel" --output "$tmp/out" --only-changed --reindent "$@"
}
if [ "$1" = review ]; then
  src=$3
  compose --review-against "$2"
  exit
fi
SHEN_KERNEL=43.9 SHEN_KERNEL_CACHE="$tmp" sh tools/kernel-deps.sh
tar -xzf "$tmp/ShenOSKernel-43.9.tar.gz" -C "$tmp"
src="$tmp/ShenOSKernel-43.9/sources"
compose
compose --check
cp "$tmp/out/load.shen" "$tmp/overrides.shen"
# Compile against the pristine host. The checked-in output is never an input.
(cd "$tmp" && SHEN_KERNEL=43.9 SHEN_KL_DIR="$root/klambda/43.9" \
 SHEN_FASL=off SHEN_PROLOG_NATIVE=off "$root/bin/shen" "$root/tools/lower.shen")
mv "$tmp/overrides.kl" "$tmp/lua.kl"
if [ "$1" = check ]; then
  (cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
  cmp "$tmp/lua.kl" "$tmp/overrides.kl"
  cmp "$tmp/lua.kl" klambda-port/overrides.kl
  (cd klambda-port && shasum -a 256 -c generated.sha256)
else
  mkdir -p klambda-port
  cp "$tmp/lua.kl" klambda-port/overrides.kl
  (cd klambda-port && shasum -a 256 overrides.kl > generated.sha256)
fi
