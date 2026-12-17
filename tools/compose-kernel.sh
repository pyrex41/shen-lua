#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
host="$root/tools/run-compose.sh"
mkdir "$tmp/out"
mkdir "$tmp/layers"
# Compose the source-location layer here. Dictionary wrappers have their own
# manifest and two compose roots below, so the normal generated output remains
# independent of the opt-in family.
cp "$root/port/kernel/manifest.shen" "$tmp/layers/manifest.shen"
cp "$root/port/kernel/locations.shen" "$tmp/layers/"
compose() {
  "$host" shen-compose --source "$src" --file load.shen \
    --layer "$tmp/layers" --output "$tmp/out" --only-changed --reindent "$@"
}
if [ "$1" = review ]; then
  src=$3
  compose --review-against "$2"
  "$host" shen-compose --source "$src" --file sys.shen --file declarations.shen \
    --layer "$root/port/kernel/dictionaries" --only-changed --reindent --review-against "$2"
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
fi

# Opt-in M2 Prolog layer. The Lua soa32 engine remains the implementation;
# this generated KL only routes the selected kernel entry points through the
# reviewed direct lua.prolog-* bindings.
mkdir "$tmp/prolog-out"
compose_prolog() {
  "$host" shen-compose --source "$src" --file prolog.shen \
    --layer "$root/port/kernel/prolog" --output "$tmp/prolog-out" \
    --only-changed --reindent "$@"
}
compose_prolog
compose_prolog --check
cat "$tmp/prolog-out/prolog.shen" > "$tmp/overrides.shen"
(cd "$tmp" && SHEN_KERNEL=43.9 SHEN_KL_DIR="$root/klambda/43.9" \
 SHEN_FASL=off SHEN_PROLOG_NATIVE=off "$root/bin/shen" "$root/tools/lower.shen")
# shen-compose qualifies an unknown dotted helper inside package `shen`; the
# runtime direct registrations intentionally use the public lua.* namespace.
sed 's/(shen\.lua\.prolog-/(lua.prolog-/g' "$tmp/overrides.kl" > "$tmp/prolog.kl"
if [ "$1" = check ]; then
  cmp "$tmp/prolog.kl" klambda-port/prolog.kl
  (cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
  sed 's/(shen\.lua\.prolog-/(lua.prolog-/g' "$tmp/overrides.kl" > "$tmp/prolog-jit.kl"
  cmp "$tmp/prolog.kl" "$tmp/prolog-jit.kl"
else
  cp "$tmp/prolog.kl" klambda-port/prolog.kl
  (cd klambda-port && shasum -a 256 prolog.kl >> generated.sha256)
fi

mkdir "$tmp/dict-out"
compose_dict() {
  "$host" shen-compose --source "$src" --file sys.shen --file declarations.shen \
    --layer "$root/port/kernel/dictionaries" --output "$tmp/dict-out" --only-changed --reindent "$@"
}
compose_dict
compose_dict --check
cat "$tmp/dict-out/sys.shen" "$tmp/dict-out/declarations.shen" > "$tmp/overrides.shen"
(cd "$tmp" && SHEN_KERNEL=43.9 SHEN_KL_DIR="$root/klambda/43.9" \
 SHEN_FASL=off SHEN_PROLOG_NATIVE=off "$root/bin/shen" "$root/tools/lower.shen")
mv "$tmp/overrides.kl" "$tmp/dictionaries.kl"
if [ "$1" = check ]; then
  cmp "$tmp/lua.kl" klambda-port/overrides.kl
  cmp "$tmp/dictionaries.kl" klambda-port/dictionaries.kl
  (cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
  cmp "$tmp/dictionaries.kl" "$tmp/overrides.kl"
  (cd klambda-port && shasum -a 256 -c generated.sha256)
else
  mkdir -p klambda-port
  cp "$tmp/lua.kl" klambda-port/overrides.kl
  cp "$tmp/dictionaries.kl" klambda-port/dictionaries.kl
  (cd klambda-port && shasum -a 256 overrides.kl dictionaries.kl prolog.kl > generated.sha256)
fi
