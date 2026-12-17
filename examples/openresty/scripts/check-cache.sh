#!/usr/bin/env bash
# Run the real worker twice. Optionally export only the verified application FASLs.
set -euo pipefail
[[ $# -le 1 && ! -e ${1:-} ]] || { echo "usage: $0 [NEW_CACHE_DIR]" >&2; exit 2; }
app=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d /tmp/shen-resty.XXXXXXXX)
pid=
cleanup() {
    if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; fi
    rm -rf "$work"
}
trap cleanup EXIT
export SHEN_FASL_DIR="$work/fasl" SHEN_FASL_DEBUG=1 SHEN_FASL=on
export SHEN_KERNEL_CACHE="$work/kernel.bin"
mkdir "$work/fasl"
sed -e "s|listen 8080;|listen unix:$work/http.sock;|" \
    -e "s|logs/|$work/|g" "$app/nginx.conf" > "$work/nginx.conf"
for phase in miss hit; do
    openresty -p "$app/" -c "$work/nginx.conf" >"$work/$phase" 2>&1 &
    pid=$!
    for ((i=0; i<150; i++)); do
        [[ -S $work/http.sock ]] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    post() {
        printf '{"name":"ada","message":"%b"}' "$1" |
            curl --max-time 5 --unix-socket "$work/http.sock" -sS -o "$work/body" \
                -w '%{http_code}' --data-binary @- http://localhost/api/messages
    }
    for bad in '\377' '\355\240\200' '\300\200' '\360\220\200'; do
        [[ $(post "$bad") == 400 ]] && grep -Fq 'invalid UTF-8' "$work/body" ||
            { cat "$work/$phase" "$work/error.log" >&2; exit 1; }
    done
    [[ $(post 'café 😀') == 201 ]]
    kill "$pid"
    wait "$pid"
    pid=
    for file in rules app; do
        grep -F "[fasl] $phase" "$work/$phase" | grep -F "/$file.shen "
    done
    if [[ $phase == hit ]] && grep -Eq '\[fasl\] (uncacheable|miss)' "$work/hit"; then
        exit 1
    fi
done
if [[ $# == 1 ]]; then
    mkdir "$1"
    cp "$work"/fasl/* "$1/"
fi
