#!/bin/sh
# Only build-time tools use this wrapper. Verify every archive before extraction.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) target=macos-arm64 ;;
  Linux-x86_64) target=linux-x86_64-static ;;
  Linux-aarch64) target=linux-arm64-static ;;
  *) echo "no pinned build tool for this platform" >&2; exit 2 ;;
esac
case "$1" in
  shen-compose) version=0.4.0 ;;
  shen-jit) version=0.20 ;;
  *) exit 2 ;;
esac
tool=$1
shift
file="$tool-$version-$target.tar.gz"
cache=${SHEN_TOOL_CACHE:-"${XDG_CACHE_HOME:-$HOME/.cache}/shen-lua/tools"}
mkdir -p "$cache"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sha=$(awk -v file="$file" '$2 == file { print $1 }' "$root/tools/host-archives.sha256")
test -n "$sha"
if ! test -f "$cache/$file"; then
  curl --fail --silent --show-error --location --retry 2 --max-time 90 --connect-timeout 10 \
    "https://github.com/tizoc/$tool/releases/download/v$version/$file" -o "$tmp/download"
  echo "$sha  $tmp/download" | shasum -a 256 -c - >/dev/null
  mv "$tmp/download" "$cache/$file"
fi
echo "$sha  $cache/$file" | shasum -a 256 -c - >/dev/null
tar -xzf "$cache/$file" -C "$tmp"
binary=$(find "$tmp" -type f -name "$tool" -print)
test -x "$binary"
"$binary" "$@"
