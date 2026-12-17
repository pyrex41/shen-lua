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

# Compose and lower the dictionary family independently for each source root.
# Shen-compose rejects a layer that targets a file outside the selected root,
# so sys.shen and declarations.shen are composed in separate invocations and
# concatenated only after both outputs are checked.
dict_source="$tmp/dictionary-overrides.shen"
: > "$dict_source"
for target in sys.shen declarations.shen; do
  dlayer="$tmp/dict-layer-$target"
  dout="$tmp/dict-out-$target"
  mkdir "$dlayer" "$dout"
  cp "$root/port/kernel/dictionaries/manifest.shen" "$dlayer/manifest.shen"
  cp "$root/port/kernel/dictionaries/$target" "$dlayer/dictionaries.shen"
  "$host" shen-compose --source "$src" --file "$target" \
    --layer "$dlayer" --output "$dout" --only-changed --reindent
  test -f "$dout/$target"
  cat "$dout/$target" >> "$dict_source"
done
cp "$dict_source" "$tmp/overrides.shen"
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
  (cd klambda-port && shasum -a 256 overrides.kl dictionaries.kl > generated.sha256)
fi
