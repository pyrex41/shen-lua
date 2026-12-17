"""Compare fresh-process startup through the first checked Shen call."""
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
env = dict(os.environ, SHEN_FASL="off", SHEN_KERNEL="43.9")
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    source = work / "app.shen"
    source.write_text("(define startup-square X -> (* X X))\n")
    for name in ("bundle", "prepared"):
        args = ["--image", source] if name == "prepared" else []
        subprocess.run(["luajit", "build/make-bundle.lua", work / (name + ".lua"), *args],
                       cwd=root, env=env, check=True, timeout=60)
    commands = {
        "bundle": 'local s=require("bundle");s.boot{quiet=true,hush_load=true};s.call("load","app.shen")',
        "prepared": 'local s=require("prepared")',
    }
    times = {name: [] for name in commands}
    for i in range(20):
        for name in list(commands)[::1 if i % 2 == 0 else -1]:
            code = commands[name] + ';assert(s.call("startup-square",7)==49)'
            start = time.perf_counter()
            subprocess.run(["luajit", "-e", code], cwd=work, check=True, timeout=15,
                           env=dict(env, LUA_PATH="./?.lua"), stdout=subprocess.DEVNULL)
            times[name].append((time.perf_counter() - start) * 1000)
    for name, values in times.items():
        print(name, "ms median", statistics.median(values), "range", min(values), max(values))
