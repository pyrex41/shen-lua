"""Replay identical Shen expressions against a pinned independent v0.20 CLI."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) == 1:
    # The pinned 43.9 candidate verifies the platform tarball before use.
    jit = Path("tools/run-compose.sh").resolve()
    command = [jit, "shen-jit"]
    digest = "pinned v0.20 via tools/host-archives.sha256"
elif len(sys.argv) == 3:
    jit = Path(sys.argv[1]).resolve()
    command = [jit]
    digest = hashlib.sha256(jit.read_bytes()).hexdigest()
    if digest != sys.argv[2]:
        raise SystemExit("oracle binary SHA256 mismatch")
else:
    raise SystemExit("usage: compare-library-abi.py [v0.20-binary sha256]")
cases = [
    "(= 9007199254740992 9007199254740993)",
    "(< 9007199254740992 9007199254740993)",
    "(+ 2305843009213693951 1)",
    "(- -2305843009213693952 1)",
    "(- (- (- 0 2305843009213693951) 1) 1)",
    "(shen-jit.fixnum? -2305843009213693952)",
    "(shen-jit.fixnum? 2305843009213693952)",
    "(shen-jit.fixnum? (- (- 0 2305843009213693951) 1))",
    "(shen-jit.quotient -7 3)", "(shen-jit.remainder -7 3)",
    "(shen-jit.fixnum? (shen-jit.float 2))",
    "(* -1 (shen-jit.float 0))",
    "(shen-jit.bytes->string (shen-jit.string->bytes \"abcd\") 1 2)",
    "(shen-jit.bytes->string (shen-jit.string->bytes \"abcd\") 3 2)",
    '(let B (shen-jit.string->bytes "abc") _ (shen-jit.u8! B 1 88) (shen-jit.bytes->string B 0 3))',
    '(let B (shen-jit.string->bytes "abcde") _ (shen-jit.copy-bytes B 1 B 0 4) (shen-jit.bytes->string B 0 5))',
    '(= (shen-jit.string->bytes "abc") (shen-jit.string->bytes "abc"))',
    '(shen-jit.same? (shen-jit.string->bytes "abc") (shen-jit.string->bytes "abc"))',
]
word = "(shen-jit.word-op wof -1 0)"
for op in ("w<","wu<"):
    cases.append(f"(shen-jit.word-op {op} {word} (shen-jit.word-op wof 1 0))")
for op in ("wshr","wsar","wshl"):
    for shift in (-1, 1, 63, 64, 65):
        cases.append(f"(shen-jit.word-op wfixnum (shen-jit.word-op {op} {word} {shift}) 0)")
for i in range(8):
    cases.append(f'(shen-jit.u8 (shen-jit.xxh64 (shen-jit.bytes 8) "abcdef" 1 4 1) {i})')
src = "".join(f'(output "ABI{i} ~A~%" (trap-error (str {case}) (/. E "raised")))\n'
              for i,case in enumerate(cases))
lua = """require("shen_jit_libraries")({"word","bytes"})
require("shen").eval("(tc -)")
require("port.library_reader").eval_file(os.getenv("ABI_FILE"))
"""
def run(cmd, path):
    proc = subprocess.run(cmd, env=dict(os.environ, ABI_FILE=str(path), SHEN_FASL="off"),
                          capture_output=True, text=True, timeout=90, check=True)
    rows = [s for s in proc.stdout.splitlines() if s.startswith("ABI")]
    if len(rows) != len(cases):
        raise RuntimeError((cmd[0],proc.stdout[-400:],proc.stderr[-400:]))
    return rows
with tempfile.TemporaryDirectory() as d:
    path = Path(d)/"abi.shen"
    path.write_text(src)
    expected = run([*command, "eval", "-l", str(path)],path)
    actual = run(["luajit","-e",lua],path)
errors = 0
for case,x,y in zip(cases,expected,actual):
    if x != y:
        print(case,x,y)
        errors += 1
print(digest, len(cases), "comparisons,", errors, "differences")
sys.exit(bool(errors))
