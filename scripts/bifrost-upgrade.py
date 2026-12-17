"""Port-side steps for Bifrost's clean candidate clone."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def files(root):
    return {p.relative_to(root).as_posix(): sha(p)
            for p in root.rglob("*") if p.is_file()}


def run(*args, **env):
    # Never inherit a custom kernel, alternate suite, native disable or Lua startup.
    clean = {k: v for k, v in os.environ.items()
             if not k.startswith(("SHEN_", "LUA_", "LUAJIT_"))}
    clean.update(SHEN_KERNEL=version, SHEN_TYPECHECK_NATIVE="require",
                 SHEN_FASL="off", SHEN_KERNEL_CACHE="off")
    clean.update(env)
    subprocess.run(args, env=clean, check=True, timeout=600, stdin=subprocess.DEVNULL)


step = sys.argv[1]
version = os.environ["SHEN_KERNEL"]
tree = Path(os.environ["BIFROST_KERNEL"]).resolve()
archive = Path(os.environ["BIFROST_ARCHIVE"])
digest = os.environ["BIFROST_SHA256"]
probe = Path(os.environ["BIFROST_COMPOSED"]).resolve() / "sys.shen"
commit = os.environ["SHEN_RELEASE_COMMIT"]
counts = os.environ["SHEN_SUITE_COUNTS"].split()
bare = os.environ["SHEN_BARE_COUNT"]
require(re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", version)
        and (tree / "VERSION").read_text().strip() == version, "candidate VERSION mismatch")
require(re.fullmatch("[0-9a-f]{40}", commit), "expected release commit")
require(len(counts) == 2 and all(re.fullmatch("[1-9][0-9]*", x) for x in counts + [bare]),
        "expected reviewed kernel, extension and bare counts")
require(sha(archive) == digest, "archive checksum mismatch")
require(probe.stat().st_size > 0, "empty composition")
require(shutil.which("luajit"), "LuaJIT required")
source = tree / "klambda"
dest = Path("klambda") / version
tests = Path("tests") / version
registry = Path("kernels.lua")
work = Path("_build/bifrost")
bundle = work / "shen.lua"
stamp = work / "built"
certified = work / "certified"
# Compare all consumed bytes to the verified tarball, even on later steps.
expected = {}
with tarfile.open(archive, "r:gz") as tar:
    for item in tar:
        if not item.isfile():
            continue
        name = item.name.split("/", 1)[-1]
        if name.startswith(("klambda/", "tests/", "extensions/")) or name == "VERSION":
            expected[name] = hashlib.sha256(tar.extractfile(item).read()).hexdigest()
actual = {"VERSION": sha(tree / "VERSION")}
for directory in ("klambda", "tests", "extensions"):
    actual.update({directory + "/" + k: v for k, v in files(tree / directory).items()})
require(expected == actual, "verified release tree changed")
profile = json.loads(Path("bifrost-upgrade.json").read_text())
base = Path("klambda") / profile["baseline"]
required = set(files(base))
require(required <= set(files(source)) <= required | {"extension-source-positions.kl"},
        "kernel module inventory changed, review boot order")
require(sha(source / "stlib.kl") == sha(base / "stlib.kl"), "StLib changed, review bootstrap")
# Match boot.lua's sorted, NUL-delimited custom-source drift guard.
fingerprint = 2166136261
for module in sorted(source.glob("*.kl")):
    for byte in module.stem.encode() + b"\0" + module.read_bytes() + b"\0":
        fingerprint = (fingerprint * 65599 + byte) & 0xffffffff
entry = (f'    {{ version = "{version}", tests = {counts[0]}, sigf = 467, '
         f'extensions = {counts[1]}, bare = {bare}, fingerprint = "{fingerprint:08x}" }},')
pin = f"    -- shen-sources {commit}, archive SHA256 {digest}\n" + entry + "\n"
if step == "stage":
    text = registry.read_text()
    anchor = "  list = {\n"
    require(not work.exists(), "stale staging output")
    if version == profile["baseline"]:
        require(digest == profile["digest"] and pin in text
                and files(dest) == files(source) and files(tests) == files(tree / "tests"),
                "current release differs from verified baseline")
    else:
        require(text.count(anchor) == 1 and f'version = "{version}"' not in text
                and not dest.exists() and not tests.exists(), "existing or ambiguous release")
        shutil.copytree(source, dest)
        shutil.copytree(tree / "tests", tests)
        registry.write_text(text.replace(anchor, anchor + pin))
    work.mkdir(parents=True)
    (work / "probe.sha256").write_text(sha(probe))
    print("Staged", version, digest)
    sys.exit(0)

require(pin in registry.read_text() and files(dest) == files(source)
        and files(tests) == files(tree / "tests"), "staged kernel or suite drift")
require(sha(probe) == (work / "probe.sha256").read_text(), "stale composition")
runtime = ("luajit", "scripts/bifrost-runtime.lua", bundle)
if step == "build":
    require(not bundle.exists() and not stamp.exists(), "stale bundle")
    run("luajit", "build/make-bundle.lua", bundle)
    run(*runtime, "boot")
    stamp.write_text(sha(bundle))
elif step == "certify":
    require(stamp.read_text() == sha(bundle) and not certified.exists(), "stale certification")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        shutil.copytree(tree / "extensions", root / "extensions")
        shutil.copytree(tests, root / "tests")
        run("make", "certify", "LUA=luajit", SHEN_TESTS_DIR=str(root / "tests"))
        shutil.copytree(tests, root / "bare")
        run("make", "certify", "LUA=luajit", SHEN_TESTS_DIR=str(root / "bare"),
            SHEN_NO_STDLIB="1")
        shutil.rmtree(root / "tests")
        shutil.copytree(tests, root / "tests")
        run(*runtime, "extensions", root, counts[1])
    certified.write_text(sha(bundle))
elif step == "probe":
    require(Path(sys.argv[2]).resolve() == probe and
            certified.read_text() == stamp.read_text() == sha(bundle), "uncertified probe")
    run(*runtime, "probe", probe)
else:
    raise SystemExit("unknown upgrade step")
