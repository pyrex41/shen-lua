#!/bin/sh
# Run only against the disposable host checkout created by the workflow.
set -eu
host=${1:?expected an isolated candidate checkout}
case "$(git -C "$host" rev-parse HEAD)" in
  169d9fab81473d16dd20a2096cb8ac9f6524bc12|cfe2bf810d512c5b962c611951af4d14e41f261c) ;;
  *) echo "Unexpected candidate revision" >&2; exit 1 ;;
esac
test -z "$(git -C "$host" status --porcelain)"
test -e "$host/klambda/43.9/load.kl"
cp -R vendor "$host/"
cp port/*.lua "$host/port/"
# Preserve M1 direct calls. Both compiler changes insert code immediately
# before ordinary arithmetic specialization, so a whole-file copy loses M1.
python3 - "$host/compiler.lua" <<'PYTHON'
from pathlib import Path
import sys
target = Path(sys.argv[1])
host, client = target.read_text(), Path("compiler.lua").read_text()
marker = "        -- Track 1.1/1.2: inline"
start = "        -- Opt-in library source"
if host.count(marker) != 1 or client.count(marker) != 1 or client.count(start) != 1:
    raise SystemExit("compiler dispatch point changed")
block = client[client.index(start):client.index(marker)]
if not block or "C.library_numbers" not in block:
    raise SystemExit("missing numeric dispatch")
target.write_text(host.replace(marker, block + marker))
PYTHON
cp shen_jit_*.lua library_loader.lua type_locations.lua "$host/"
cp scripts/compare-library-abi.py scripts/check-library-* scripts/check-type-locations.lua scripts/check-upstream.lua "$host/scripts/"
cp test/fixtures/type-error-location.shen "$host/test/fixtures/"
