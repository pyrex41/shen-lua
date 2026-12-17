#!/bin/sh
set -eu

# Audit upstream intermediate releases without adding them to kernels.lua.
# This deliberately uses SHEN_KL_DIR and SHEN_TESTS_DIR, so production kernel
# selectors and the shipped 43.4/43.7 directories remain unchanged.
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cache=${SHEN_KERNEL_CACHE_DIR:-${TMPDIR:-/tmp}/shen-lua-intermediate-kernels}
artifact_dir=${SHEN_INTERMEDIATE_ARTIFACT_DIR:-$cache/reports}
cd "$root"
mkdir -p "$cache" "$artifact_dir"

checksum() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else shasum -a 256 "$1" | awk '{print $1}'
  fi
}

archive_for() {
  case "$1" in
    43.5) echo c5213785e4d9aea4f7155c415a31fc4d888b151120611544ffa843c6c34e3059 ;;
    43.6) echo 61d1795755a57da252ba8108cdfccc680f95a04bfd395a54f533ab6724647ef5 ;;
    *) return 1 ;;
  esac
}

for version in 43.5 43.6; do
  sha=$(archive_for "$version")
  url="https://github.com/Shen-Language/shen-sources/releases/download/shen-$version/ShenOSKernel-$version.tar.gz"
  archive="$cache/ShenOSKernel-$version.tar.gz"
  if [ ! -f "$archive" ] || [ "$(checksum "$archive")" != "$sha" ]; then
    tmp="$archive.tmp.$$"
    trap 'rm -f "$tmp"' EXIT HUP INT TERM
    curl --fail --location --silent --show-error --retry 3 --connect-timeout 10 --max-time 180 --output "$tmp" "$url"
    [ "$(checksum "$tmp")" = "$sha" ] || { echo "checksum mismatch for $version" >&2; exit 1; }
    mv "$tmp" "$archive"
    trap - EXIT HUP INT TERM
  fi
  [ "$(checksum "$archive")" = "$sha" ] || { echo "cached checksum mismatch for $version" >&2; exit 1; }

  stage=$(mktemp -d "${TMPDIR:-/tmp}/shen-intermediate.XXXXXX")
  trap 'rm -rf "$stage"' EXIT HUP INT TERM
  tar -xzf "$archive" -C "$stage"
  source="$stage/ShenOSKernel-$version"
  # Counts are fixed per release. Deriving an expected count from the
  # current test run would accept a silently truncated suite.
  passed=154
  result="$artifact_dir/$version.certification.log"
  set +e
  SHEN_KL_DIR="$source/klambda" SHEN_TESTS_DIR="$source/tests" \
    SHEN_TYPECHECK_NATIVE=require SHEN_FASL=off SHEN_EXPECTED_TESTS="$passed" \
    luajit "$root/run-kernel-tests.lua" >"$result" 2>&1
  code=$?
  set -e
  test "$code" -eq 0 || { tail -20 "$result" >&2; exit "$code"; }
  grep -Fq "$version" "$result"
  grep -q 'kerneltests result:[[:space:]]*ok' "$result"
  grep -q "Counters: passed=$passed failed=0 expected=$passed" "$result"
  echo "$version: passed=$passed failed=0 exit=0"
  rm -rf "$stage"
  trap - EXIT HUP INT TERM
done
