"""Run with SHEN_THORN_ROOT pointing at the PR 28 checkout and its 43.9 kernel."""
import hashlib
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile

here = Path(__file__).resolve().parent
upstream = Path(os.environ["SHEN_THORN_ROOT"]).resolve()
thorn = upstream / ".deps/kernel/lib/thorn"
revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=upstream, text=True)
if revision.strip() != "13c5eca21ee29ffe6ce2c75edf09e4a0cf5ba6ae":
    raise ValueError("unexpected PR 28 revision")
env = dict(os.environ, SHEN_THORN_ROOT=str(upstream), SHEN_FASL="off",
           SHEN_KERNEL="43.9", LUA_PATH=str(here.parents[1] / "?.lua") + ";;")
for path, checksum in (
    (upstream / "tools/thorn-memo.shen", "ac6dd752c1a4f9c89af7c952867b8e5e1ee6012228ed8448852f9fcc365acebc"),
    (upstream / "tests/thorn-setup.shen", "4e215c14b2829328cc7c8cd07481f18fe146321fe5752afcf40561a7e0e778e5"),
    (thorn / "THORN20.shen", "ddc357841491be70ecea12739d96b4156c4573881ae4955616653e83663f9e3a"),
    (thorn / "datatypes.shen", "f4e4b5edc1cd67af5f0a90c11b64c81de558108151af521ba5945c7ed272aab0"),
    (thorn / "Problems/schubert.shen", "7531f15b7088aae57776e64d7d8092b03779669f1b08cc856a5bd62ef1f9ec4d"),
):
    if hashlib.sha256(path.read_bytes()).hexdigest() != checksum:
        raise ValueError(f"unexpected input {path}")
expected = "006db1b603d7564035902bf60d24870578bf28cb519a17153fa6597e68afb402"


def digest(path):
    first = {}

    def normalize(match):
        return match[1] + str(first.setdefault(match[0], len(first)))

    proof = re.sub(r"\b([cfx])(\d+)\b", normalize, path.read_text())
    return hashlib.sha256(proof.encode()).hexdigest()


def compare(work):
    for name in ("datatypes.shen", "THORN20.shen"):
        (work / name).write_bytes((thorn / name).read_bytes())
    source = (work / "THORN20.shen").read_text()
    package = next(line for line in source.splitlines() if line.startswith("(package thorn "))
    wrapper = source[source.index("(define <-kb\n"):source.index("(defprolog <-kb-h")]
    (work / "rebind.shen").write_text(package + "\n" + wrapper + ")\n")
    problem = (thorn / "Problems/schubert.shen").read_text().rstrip()
    assert problem.endswith("(<-kb (steamroller))")
    (work / "database.shen").write_text(problem.rsplit("(<-kb", 1)[0])
    (work / "query.lua").write_text("""
local S=require("shen")
S.boot{quiet=true,hush_load=true}
S.call("load",os.getenv("SHEN_THORN_ROOT").."/tests/thorn-setup.shen")
S.call("load","database.shen")
if arg[1]=="rebind" then S.call("load","rebind.shen") end
assert(S.eval("(<-kb (steamroller))")==true)
""")
    modes = ["stock", "spec", "cache", "fixed", "rebind"]
    timings = {mode: [] for mode in modes}
    proof = work / "prf.txt"
    for i in range(len(modes)):
        for mode in modes[i:] + modes[:i]:
            proof.unlink(missing_ok=True)
            args = [here / "pr28_probe.lua", "database.shen"] if mode in ("spec", "cache") else ["query.lua"]
            output = subprocess.check_output(["luajit", *args, mode], cwd=work, text=True,
                env=dict(env, SHEN_FIXED_THAW=str(int(mode == "fixed"))), timeout=90)
            if "5088693 inferences" not in output or digest(proof) != expected:
                raise RuntimeError((mode, output))
            elapsed = float(re.findall(r"run time: ([0-9.]+) secs", output)[-1])
            timings[mode].append(elapsed)
            print(i, mode, elapsed, flush=True)
    for mode, values in timings.items():
        print(mode, "median", statistics.median(values))


with tempfile.TemporaryDirectory() as directory:
    compare(Path(directory))
