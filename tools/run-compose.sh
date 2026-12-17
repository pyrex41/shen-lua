#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
manifest="$root/tools/shen-compose.version"
binary=${SHEN_COMPOSE:-shen-compose}

version=$(awk -F= '/^version[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2}' "$manifest")
test "$version" = 0.4.0 || { echo "unsupported shen-compose version: $version" >&2; exit 2; }
command -v "$binary" >/dev/null 2>&1 || {
  echo "shen-compose 0.4.0 is required; install it or set SHEN_COMPOSE" >&2
  exit 2
}

exec "$binary" "$@"
