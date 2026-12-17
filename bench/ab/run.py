#!/usr/bin/env python3
"""Interleaved A/B runner for two shen-lua checkouts. Appends raw rows to
$OUT/results.jsonl; bench/ab/agg.py turns them into tables.

  BASE=/path/to/main-checkout NEW=/path/to/branch-checkout \
  TLA_DIR=/path/to/shencheck/lib/tla URDR_DIR=/path/to/urdr OUT=/tmp/ab \
  python3 bench/ab/run.py SUITE ROUNDS

SUITE: deep micro bench.lua boot coldboot kernel tla urdr. Each side gets its
own kernel cache and fasl dir under $OUT, so every round after the first is
warm. bench.lua expects the official tests at ../cl-source/ShenOSKernel-42/tests
relative to each checkout (a symlink to the vendored tests/ works).
"""
import subprocess, json, os, re, sys, time, hashlib, platform, shutil
ROOTS = {"base": os.environ["BASE"], "new": os.environ["NEW"]}
HERE = os.path.dirname(os.path.abspath(__file__))
B = os.environ.get("OUT", "/tmp/shen-lua-ab")
os.makedirs(B, exist_ok=True)
TLA_DIR = os.environ.get("TLA_DIR", "")
URDR_DIR = os.environ.get("URDR_DIR", "")
RUN_ROWS = []
TRACE_STATS = {"base": {"traces": 0, "aborts": 0, "flushes": 0},
               "new": {"traces": 0, "aborts": 0, "flushes": 0}}

def trace_argv(argv):
    if os.environ.get("PERF_TRACE") != "1":
        return argv
    if not argv:
        return argv
    if os.path.basename(argv[0]) == "luajit":
        return [argv[0], "-jv"] + argv[1:]
    if os.path.basename(argv[0]) == "shen":
        return ["luajit", "-jv"] + argv
    return argv

def record_trace(impl, output):
    stats = TRACE_STATS[impl]
    stats["traces"] += len(re.findall(r"^\[TRACE\s+\d+\s+", output, re.M))
    # LuaJIT -jv reports aborted attempts as `[TRACE --- ... -- NYI: ...]`
    # or `blacklisted`, rather than using the word "abort".
    stats["aborts"] += len(re.findall(
        r"^\[TRACE --- ", output, re.M | re.I))
    stats["flushes"] += len(re.findall(r"^\[TRACE flush\]", output, re.M))

def run_checked(argv, **kwargs):
    timeout = float(os.environ.get("PERF_TIMEOUT", "300"))
    try:
        p = subprocess.run(argv, timeout=timeout, **kwargs)
    except subprocess.TimeoutExpired as e:
        detail = (e.stderr or b"")[-2000:] if isinstance(e.stderr, bytes) else (e.stderr or "")[-2000:]
        raise RuntimeError(f"benchmark command timed out after {timeout}s: {argv}\n{detail}")
    except OSError as e:
        raise RuntimeError(f"benchmark command could not start: {argv}: {e}")
    if p.returncode != 0:
        raise RuntimeError(f"benchmark command failed ({p.returncode}): {argv}\n"
                           f"stderr:\n{(p.stderr or '')[-4000:]}")
    return p

def repo_meta(root, impl=None):
    """Return stable provenance for one side of an A/B run."""
    def git(*args):
        try:
            return subprocess.check_output(["git", "-C", root, *args], text=True).strip()
        except (OSError, subprocess.CalledProcessError):
            return None
    try:
        lua_version = subprocess.check_output(["luajit", "-v"], text=True,
                                              stderr=subprocess.STDOUT).strip()
    except (OSError, subprocess.CalledProcessError):
        lua_version = None
    side_tuning = os.environ.get("PERF_%s_JIT_TUNING" % (impl.upper())) if impl else None
    effective_tuning = side_tuning or os.environ.get("SHEN_JIT_TUNING", "default")
    side_trap = os.environ.get("PERF_%s_TRAP_FACTORY" % (impl.upper())) if impl else None
    return {
        "commit": git("rev-parse", "HEAD"),
        "lua": lua_version,
        "kernel": os.environ.get("SHEN_KERNEL", "default"),
        "jit_opt": os.environ.get("SHEN_JIT_OPT", "default"),
        "jit_tuning": effective_tuning,
        "trap_factory": side_trap or os.environ.get("SHEN_TRAP_FACTORY", "off"),
        "jit_options_effective": (["sizemcode=2048", "maxmcode=131072",
                                    "maxtrace=8000", "maxside=400"] +
                                   (["hotloop=500", "hotexit=100"]
                                    if effective_tuning == "hot" else [])),
    }

def env(impl, extra=None):
    e = dict(os.environ, SHEN_KERNEL_CACHE=f"{B}/kc.{impl}.bin", SHEN_FASL_DIR=f"{B}/fasl.{impl}")
    tuning = os.environ.get("PERF_%s_JIT_TUNING" % impl.upper())
    if tuning:
        e["SHEN_JIT_TUNING"] = "" if tuning == "default" else tuning
    trap = os.environ.get("PERF_%s_TRAP_FACTORY" % impl.upper())
    if trap:
        e["SHEN_TRAP_FACTORY"] = trap
    e.update(extra or {}); return e
def rec(suite, impl, key, val, **kw):
    row = dict(suite=suite, impl=impl, key=key, val=val, **kw)
    RUN_ROWS.append(row)
    with open(f"{B}/results.jsonl", "a") as f:
        f.write(json.dumps(row) + "\n")

def write_history(series):
    """Persist a self-contained result per commit for later comparison.

    The raw A/B file remains the compatibility output. These per-side files
    make a result auditable after the temporary OUT directory is gone.
    """
    machine = os.environ.get("PERF_MACHINE") or platform.node() or platform.machine()
    machine = re.sub(r"[^A-Za-z0-9_.-]+", "_", machine)
    series = re.sub(r"[^A-Za-z0-9_.-]+", "_", series)
    for impl, root in ROOTS.items():
        meta = repo_meta(root, impl)
        commit = meta["commit"] or "unknown"
        variant = re.sub(r"[^A-Za-z0-9_.-]+", "_", meta["jit_tuning"])
        out = os.path.join(root, "perf-history", "runs", machine, series,
                           f"{commit}-{impl}-{variant}-{meta['trap_factory']}.json")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        payload = {
            "schema": 1,
            "recorded_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "machine": machine,
            "series": series,
            "implementation": impl,
            "provenance": meta,
            "samples": [r for r in RUN_ROWS if r["impl"] == impl],
            "trace_stats": TRACE_STATS[impl] if os.environ.get("PERF_TRACE") == "1" else None,
            "trace_stats_note": "Counts come from luajit -jv output when PERF_TRACE=1; raw output is retained in OUT.",
        }
        with open(out, "w") as f:
            json.dump(payload, f, indent=2, sort_keys=True)
            f.write("\n")
def shen_file(suite, impl, path, cwd, extra=None, digest=False):
    t0 = time.time(); r0 = os.times()
    argv = trace_argv([f"{ROOTS[impl]}/bin/shen", "--hush-load", path])
    p = run_checked(argv, cwd=cwd, env=env(impl, extra),
                    capture_output=True, text=True)
    r1 = os.times(); wall = time.time() - t0
    cpu = (r1.children_user - r0.children_user) + (r1.children_system - r0.children_system)
    for line in p.stdout.splitlines():
        m = re.match(r"^([^:|]+): ([0-9.eE-]+)", line)
        if m: rec(suite, impl, m.group(1).strip(), float(m.group(2)))
    record_trace(impl, p.stdout + p.stderr)
    if os.environ.get("PERF_TRACE_ONLY") != "1":
        rec(suite, impl, "process CPU (user+sys)", cpu)
    if digest:
        if "ALL PASS" not in p.stdout:
            raise RuntimeError(f"{suite} did not report ALL PASS on {impl}")
        value = hashlib.sha256(p.stdout.encode()).hexdigest()
        if any(row["suite"] == suite and row["key"] == "stdout sha256" and
               row["val"] != value for row in RUN_ROWS):
            raise RuntimeError(f"{suite} output mismatch on {impl}")
        rec(suite, impl, "stdout sha256", value, text=True, allpass=True)
def cmd(suite, impl, key, argv, cwd, extra=None, parse=None):
    t0 = time.time(); r0 = os.times()
    p = run_checked(trace_argv(argv), cwd=cwd, env=env(impl, extra), capture_output=True, text=True)
    r1 = os.times()
    cpu = (r1.children_user - r0.children_user) + (r1.children_system - r0.children_system)
    if os.environ.get("PERF_TRACE_ONLY") != "1":
        rec(suite, impl, key + " wall", time.time() - t0); rec(suite, impl, key + " CPU", cpu)
    if parse: parse(p.stdout + p.stderr)
    record_trace(impl, p.stdout + p.stderr)
    return p
if __name__ == "__main__":
    which = sys.argv[1]; n = int(sys.argv[2])
    if which == "boot":
        for impl in ("base", "new"):
            run_checked([f"{ROOTS[impl]}/bin/shen", "-e", "(+ 1 2)"],
                        cwd=B, env=env(impl), capture_output=True, text=True)
    for i in range(n):
        for impl in (("base", "new") if i % 2 == 0 else ("new", "base")):
            if which == "micro":
                shen_file("micro", impl, f"{HERE}/micro.shen", HERE)
                shen_file("curried", impl, f"{HERE}/curmain.shen", HERE)
            elif which == "bench.lua":
                def parse(out, impl=impl):
                    for line in out.splitlines():
                        m = re.match(r"Cold startup: load=([0-9.]+)s init=([0-9.]+)s total=([0-9.]+)s", line)
                        if m: rec("bench.lua", impl, "startup total (in-process)", float(m.group(3)))
                        m = re.search(r"(fib\(\d+\)) = \d+\s+in ([0-9.]+)s", line)
                        if m: rec("bench.lua", impl, m.group(1), float(m.group(2)))
                        m = re.search(r"einstein best:\s+([0-9.]+)s", line)
                        if m: rec("bench.lua", impl, "Einstein riddle (best solve)", float(m.group(1)))
                    rec("bench.lua", impl, "raw", out[-600:], text=True)
                cmd("bench.lua", impl, "bench.lua process", ["luajit", "bench.lua"], ROOTS[impl], parse=parse)
            elif which == "boot":
                cmd("boot", impl, "warm `bin/shen -e (+ 1 2)`", [f"{ROOTS[impl]}/bin/shen", "-e", "(+ 1 2)"], B)
            elif which == "coldboot":
                for f in (f"{B}/kc.cold{impl}.bin",): 
                    if os.path.exists(f): os.remove(f)
                shutil.rmtree(f"{B}/fasl.cold{impl}", ignore_errors=True)
                cmd("boot", impl, "cold `bin/shen -e (+ 1 2)` (no caches)", [f"{ROOTS[impl]}/bin/shen", "-e", "(+ 1 2)"], B,
                    extra=dict(SHEN_KERNEL_CACHE=f"{B}/kc.cold{impl}.bin", SHEN_FASL_DIR=f"{B}/fasl.cold{impl}"))
            elif which == "kernel":
                def parse(out, impl=impl):
                    m = re.findall(r"passed \.\.\. (\d+)", out); rec("kernel", impl, "passed", int(m[-1]) if m else -1)
                cmd("kernel", impl, "run-kernel-tests.lua", ["luajit", "run-kernel-tests.lua"], ROOTS[impl], parse=parse)
            elif which == "tla":
                for var, pre in (("portable", ""), ("native/lua.shen", '(set *tla-native* "native/lua.shen")'),
                                 ("lua.map", f'(set *tla-native* "{HERE}/lmap.shen")')):
                    if var == "lua.map" and impl == "base": continue
                    src = open(f"{HERE}/tla_bench.shen").read()
                    path = f"{B}/tla_{var.replace('/','_')}.shen"
                    open(path, "w").write(pre + "\n" + src)
                    shen_file("tla " + var, impl, path, TLA_DIR)
            elif which == "urdr":
                for s in ("prng", "search", "world"):
                    shen_file("urdr " + s, impl, f"shen/tests/{s}/run-tests.shen", URDR_DIR, digest=True)
            elif which == "deep":
                shen_file("deep", impl, f"{HERE}/deep.shen", HERE)
            elif which == "sustained":
                cmd("sustained", impl, "list builders", ["luajit", "bench/list_builders_ab.lua", "3"], ROOTS[impl])
    write_history(os.environ.get("PERF_SERIES", "local") + "-" + which)
