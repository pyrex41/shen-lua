#!/bin/sh
# Pass the Bifrost source checkout, candidate root and shen-jit v0.20 binary.
set -eu
bf=$(cd "$1" && pwd)
port=$(cd "$2" && pwd)
export BIFROST_SHEN_LUA="$port/bin/shen" BIFROST_SHEN_JIT_439="$3"
export SHEN_KERNEL=43.9
cd "$bf"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for tree in "$bf" "$port"; do
  git -C "$tree" rev-parse HEAD
  if [ -n "$(git -C "$tree" status --porcelain --untracked-files=normal)" ]; then
    echo "dirty checkout: $tree" >&2
    exit 1
  fi
done
shasum -a 256 "$BIFROST_SHEN_JIT_439"
go build -o "$tmp/bifrost" .
export BIFROST_ADAPTERS="$tmp/adapters.json"
only=$(python3 - <<'PY'
import glob, os, json
a=json.load(open('adapters.json'))
a['shen-lua']['kernels'].setdefault('43.9',{})
json.dump(a,open(os.environ['BIFROST_ADAPTERS'],'w'))
# Shared non-heavy profile. Neither launcher includes extension-namespaces.
print(','.join(c['name'] for f in sorted(glob.glob('cases/*.json'))
    for c in json.load(open(f))['cases'] if not c.get('heavy')
    and '43.9' in c.get('kernels',['43.9'])
    and c['name']!='namespace-externals-expression'))
PY
)
for launcher in lua jit; do
  if [ "$launcher" = lua ]; then
    version=$("$BIFROST_SHEN_LUA" -e '(version)')
  else
    version=$("$BIFROST_SHEN_JIT_439" eval -e '(version)')
  fi
  echo "$launcher kernel $version"
  test "$version" = 43.9
done
"$tmp/bifrost" --qualify --impls shen-jit,shen-lua --only "$only"
