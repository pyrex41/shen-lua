#!/bin/sh
set -eu

# Verify vendored kernel bytes against the upstream release archive. The
# archive is never unpacked into the checkout, and is checked before reading.
repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
checksum() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else shasum -a 256 "$1" | awk '{print $1}'
  fi
}
kernel=${SHEN_KERNEL:-$(LUA_PATH="$repo_dir/?.lua" luajit -e 'io.write(require("kernels").default)')}
case "$kernel" in
  43.4) sha=15e7972e6bf0cd65d37c2eba85750b8839d2dbadda41027eae0c88e5017a2756 ;;
  43.7) sha=55911dd95b719aa0eaeff8fbd926fcbbb9cfafab04dc01f6e283750b9461e487 ;;
  43.8) sha=a5eded71af283896ed9ab7eccc39468a156185c22fc10c386829898225ffe912 ;;
  43.9) sha=c1f15da146c3b32e901925eacfba957dc7a2ba9908e1a4cc258a4d9e7374f63d ;;
  *) echo "kernel-deps: unsupported SHEN_KERNEL=$kernel" >&2; exit 2 ;;
esac
url="https://github.com/Shen-Language/shen-sources/releases/download/shen-$kernel/ShenOSKernel-$kernel.tar.gz"
cache=${SHEN_KERNEL_CACHE:-${TMPDIR:-/tmp}/shen-lua-kernels}
mkdir -p "$cache"
archive="$cache/ShenOSKernel-$kernel.tar.gz"
if [ ! -f "$archive" ] || [ "$(checksum "$archive")" != "$sha" ]; then
  tmp="$archive.tmp.$$"
  trap 'rm -f "$tmp"' EXIT HUP INT TERM
  curl --fail --location --silent --show-error --retry 3 --connect-timeout 10 --max-time 180 --output "$tmp" "$url"
  actual=$(checksum "$tmp")
  [ "$actual" = "$sha" ] || { echo "kernel-deps: checksum mismatch for $kernel: $actual" >&2; exit 1; }
  mv "$tmp" "$archive"
  trap - EXIT HUP INT TERM
fi
actual=$(checksum "$archive")
[ "$actual" = "$sha" ] || { echo "kernel-deps: cached archive checksum mismatch" >&2; exit 1; }
stage=$(mktemp -d "${TMPDIR:-/tmp}/shen-kernel.XXXXXX")
trap 'rm -rf "$stage"' EXIT HUP INT TERM
tar -xzf "$archive" -C "$stage"
upstream="$stage/ShenOSKernel-$kernel"
vendored="$repo_dir/klambda/$kernel"
vendored_tests="$repo_dir/tests/$kernel"
[ -d "$vendored" ] || { echo "kernel-deps: missing $vendored (import $kernel before verifying)" >&2; exit 1; }
[ -d "$vendored_tests" ] || { echo "kernel-deps: missing $vendored_tests (import $kernel before verifying)" >&2; exit 1; }
compare_tree() {
  left=$1 right=$2 label=$3
  left_list="$stage/$label.left"; right_list="$stage/$label.right"
  (cd "$left" && find . -type f -print | LC_ALL=C sort) > "$left_list"
  (cd "$right" && find . -type f -print | LC_ALL=C sort) > "$right_list"
  cmp "$left_list" "$right_list" || { echo "kernel-deps: file list differs in $label" >&2; exit 1; }
  while IFS= read -r rel; do
    cmp "$left/$rel" "$right/$rel" || { echo "kernel-deps: content differs in $label/$rel" >&2; exit 1; }
  done < "$left_list"
}
compare_tree "$vendored" "$upstream/klambda" klambda
compare_tree "$vendored_tests" "$upstream/tests" tests
echo "kernel-deps: $kernel matches $url ($sha)"
