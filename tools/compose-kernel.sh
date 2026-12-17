#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
kernel=${SHEN_KERNEL_SOURCES:-}
compose=${SHEN_COMPOSE:-shen-compose}
bootstrap=${SHEN_JIT:-shen-jit}
tokl=${SHEN_TOKL:-}

test -n "$kernel" || { echo "set SHEN_KERNEL_SOURCES to a ShenOSKernel sources directory" >&2; exit 2; }
test -d "$kernel" || { echo "kernel sources not found: $kernel" >&2; exit 2; }
command -v "$compose" >/dev/null 2>&1 || { echo "shen-compose 0.4.0 is required" >&2; exit 2; }
command -v "$bootstrap" >/dev/null 2>&1 || { echo "shen-jit 0.20 is required to lower composed Shen" >&2; exit 2; }

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) expected=$(awk -F= '/^darwin-arm64-executable-sha256[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2}' "$root/tools/shen-compose.version") ;;
  *) expected= ;;
esac
if test -n "$expected" && test -f "$compose"; then
  actual=$(shasum -a 256 "$compose" | awk '{print $1}')
  test "$actual" = "$expected" || { echo "shen-compose executable hash mismatch" >&2; exit 2; }
fi

if test -z "$tokl"; then
  tokl=${SHEN_TOKL_SOURCE:-}
fi
test -n "$tokl" && test -f "$tokl" || {
  echo "set SHEN_TOKL_SOURCE to shen-jit's pinned src/lowerer/tokl.shen" >&2
  exit 2
}
namespaces=${SHEN_NAMESPACES:-}
test -n "$namespaces" && test -f "$namespaces" || {
  echo "set SHEN_NAMESPACES to the pinned build/tools/namespaces.shen" >&2
  exit 2
}

work=$(mktemp -d "${TMPDIR:-/tmp}/shen-compose.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
mkdir -p "$work/output" "$work/build/tools" "$root/klambda-port"
cp "$namespaces" "$work/build/tools/namespaces.shen"

# Register port primitives in the lowering host before it reads the composed
# source. `systemf` makes lua.* calls direct calls in the generated KL.
awk '
  /^\(shen-jit\.tokl\.main \(value \*argv\*\)\)$/ {
    print "(map (fn systemf) [lua.with-source])"
    print "(put lua.with-source arity 2)"
  }
  { print }
' "$tokl" > "$work/tokl-compose.shen"

"$compose" --source "$kernel" --file load.shen --layer "$root/port/kernel" \
  --output "$work/output" --only-changed --reindent
test -f "$work/output/load.shen" || { echo "compose did not emit load.shen" >&2; exit 1; }

(cd "$work" && "$bootstrap" script "$work/tokl-compose.shen" "$root/klambda-port/overrides.kl" "$work/output/load.shen")
export LC_ALL=C
shasum -a 256 "$root/klambda-port/overrides.kl" | sed 's#  .*#  overrides.kl#' > "$root/klambda-port/generated.sha256"
