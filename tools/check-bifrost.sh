#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bf=${BIFROST:-bifrost}
export SHEN_KERNEL_CACHE="$tmp"
for version in 43.8 43.9; do
  SHEN_KERNEL=$version sh tools/kernel-deps.sh
  tar -xzf "$tmp/ShenOSKernel-$version.tar.gz" -C "$tmp"
done
cat >"$tmp/compose" <<'SH'
#!/bin/sh
exec ./tools/run-compose.sh shen-compose "$@"
SH
chmod +x "$tmp/compose"
export COMPOSE="$tmp/compose"
kernel="$tmp/ShenOSKernel-43.9"
"$bf" kernel review --previous "$tmp/ShenOSKernel-43.8" --kernel "$kernel" .
"$bf" kernel compose --kernel "$kernel" --out "$tmp/out" .
./tools/run-compose.sh shen-compose --source "$kernel/sources" --file load.shen \
  --layer port/kernel --only-changed --reindent --output "$tmp/out/shen-lua" --check
export SHEN_KERNEL=43.9 SHEN_KL_DIR="$PWD/klambda/43.9" SHEN_FASL=off
"$bf" kernel check --kernel "$kernel" --out "$tmp/out" \
  --runner luajit --runner-arg tools/bifrost-probe.lua .
