#!/bin/sh
set -eu
ORACLE=${SHEN_JIT_ORACLE:-/tmp/sl-campaign-build/shen-jit/shen-jit-0.20-macos-arm64/shen-jit}
LUA=${LUA:-luajit}
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
ORACLE_ROOT=${SHEN_JIT_ROOT:-$ROOT/../shen-jit}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/shen-word-vectors.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

cd "$ORACLE_ROOT"
"$ORACLE" eval -l tests/typed.shen -e '(output "VECTOR ~S~%" [(word.hex (word.of -1)) (word.hex (word.+ (word.of 1) (word.of -2))) (word.hex (word.* (word.of 4294967296) (word.of 4294967296))) (word.hex (word.bit-and (word.of 240) (word.of 15))) (word.hex (word.bit-or (word.of 240) (word.of 15))) (word.hex (word.bit-xor (word.of 255) (word.of 15))) (word.hex (word.shl (word.of 1) 63)) (word.hex (word.shr (word.shl (word.of 1) 63) 63)) (word.hex (word.sar (word.shl (word.of 1) 63) 1)) (word.hex (word.rotl (word.of 1) 63))])' 2>&1 | sed -n 's/^VECTOR //p' > "$TMP/oracle"
cd "$ROOT"
"$LUA" -e 'local W=require("shen_jit_word"); local v={W.hex(W.of(-1)),W.hex(W.add(W.of(1),W.of(-2))),W.hex(W.mul(W.of(4294967296),W.of(4294967296))),W.hex(W.band(W.of(240),W.of(15))),W.hex(W.bor(W.of(240),W.of(15))),W.hex(W.bxor(W.of(255),W.of(15))),W.hex(W.shl(W.of(1),63)),W.hex(W.shr(W.shl(W.of(1),63),63)),W.hex(W.sar(W.shl(W.of(1),63),1)),W.hex(W.rotl(W.of(1),63))}; io.write("[\""); io.write(table.concat(v,"\" \"")); io.write("\"]\n")' > "$TMP/local"
sort -u "$TMP/oracle" > "$TMP/oracle.unique"
diff -u "$TMP/oracle.unique" "$TMP/local"
echo "shen-jit word vectors: identical"
