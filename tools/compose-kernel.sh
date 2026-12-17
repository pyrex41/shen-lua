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
cp "$root/port/kernel/reader.shen" "$tmp/layers/"
compose() {
  "$host" shen-compose --source "$src" --file load.shen --file reader.shen \
    --layer "$tmp/layers" --output "$tmp/out" --only-changed --reindent "$@"
}
if [ "$1" = review ]; then
  src=$3
  compose --review-against "$2"
  "$host" shen-compose --source "$src" --file sys.shen --file declarations.shen \
    --layer "$root/port/kernel/dictionaries" --only-changed --reindent --review-against "$2"
  "$host" shen-compose --source "$src" --file declarations.shen \
    --layer "$root/port/kernel/lambda-entry" --only-changed --reindent --review-against "$2"
  exit
fi
SHEN_KERNEL=43.9 SHEN_KERNEL_CACHE="$tmp" sh tools/kernel-deps.sh
tar -xzf "$tmp/ShenOSKernel-43.9.tar.gz" -C "$tmp"
src="$tmp/ShenOSKernel-43.9/sources"
compose
compose --check
cat "$tmp/out/load.shen" "$tmp/out/reader.shen" > "$tmp/overrides.shen"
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
mv "$tmp/overrides.kl" "$tmp/prolog.kl"
if [ "$1" = check ]; then
  cmp "$tmp/prolog.kl" klambda-port/prolog.kl
  (cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
  cmp "$tmp/prolog.kl" "$tmp/overrides.kl"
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
fi

# Compose and lower the reader family separately. Keeping its artifact apart
# makes opt-in loading and source-bound cross-checks independent of dictionaries.
rlayer="$tmp/reader-layer"
rout="$tmp/reader-out"
mkdir "$rlayer" "$rout"
cp "$root/port/kernel/reader/manifest.shen" "$rlayer/manifest.shen"
cp "$root/port/kernel/reader/reader.shen" "$rlayer/reader.shen"
"$host" shen-compose --source "$src" --file reader.shen \
  --layer "$rlayer" --output "$rout" --only-changed --reindent
test -f "$rout/reader.shen"
cp "$rout/reader.shen" "$tmp/reader-overrides.shen"
cp "$tmp/reader-overrides.shen" "$tmp/overrides.shen"
(cd "$tmp" && SHEN_KERNEL=43.9 SHEN_KL_DIR="$root/klambda/43.9" \
 SHEN_FASL=off SHEN_PROLOG_NATIVE=off "$root/bin/shen" "$root/tools/lower.shen")
mv "$tmp/overrides.kl" "$tmp/reader.kl"
if [ "$1" = check ]; then
  (cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
  cmp "$tmp/reader.kl" "$tmp/overrides.kl"
  cmp "$tmp/reader.kl" klambda-port/reader.kl
else
  mkdir -p klambda-port
  cp "$tmp/reader.kl" klambda-port/reader.kl
fi

if [ "$1" = check ]; then
  (cd klambda-port && shasum -a 256 -c generated.sha256)
else
  mkdir -p klambda-port
  cp "$tmp/lua.kl" klambda-port/overrides.kl
  cp "$tmp/dictionaries.kl" klambda-port/dictionaries.kl
  (cd klambda-port && shasum -a 256 overrides.kl dictionaries.kl reader.kl prolog.kl > generated.sha256)
fi

mkdir "$tmp/lambda-out"
compose_lambda() {
  "$host" shen-compose --source "$src" --file declarations.shen \
    --layer "$root/port/kernel/lambda-entry" --only-changed --reindent "$@"
}
compose_lambda --output "$tmp/lambda-out"
compose_lambda --output "$tmp/lambda-out" --check
cp "$tmp/lambda-out/declarations.shen" "$tmp/lambda.shen"
cp "$tmp/lambda.shen" "$tmp/overrides.shen"
(cd "$tmp" && SHEN_KERNEL=43.9 SHEN_KL_DIR="$root/klambda/43.9" \
 SHEN_FASL=off SHEN_PROLOG_NATIVE=off "$root/bin/shen" "$root/tools/lower.shen")
mv "$tmp/overrides.kl" "$tmp/lambda-entry.kl"
if [ "$1" = check ]; then
  cmp "$tmp/lambda-entry.kl" klambda-port/lambda-entry.kl
  (cd "$tmp" && "$host" shen-jit script "$root/tools/lower.shen")
  cmp "$tmp/lambda-entry.kl" "$tmp/overrides.kl"
else
  cp "$tmp/lambda-entry.kl" klambda-port/lambda-entry.kl
fi

if [ "$1" = check ]; then
  (cd klambda-port && shasum -a 256 -c generated.sha256)
else
  (cd klambda-port && shasum -a 256 overrides.kl dictionaries.kl reader.kl prolog.kl lambda-entry.kl > generated.sha256)
fi
