-- Run only the freshly built LuaJIT bundle. No source CLI or reference host.
local shen = dofile(assert(arg[1]))
shen.boot {quiet=true}
local P = shen.prims
assert(P.F.version() == os.getenv("SHEN_KERNEL"), "bundle version mismatch")
assert(P.KERNEL_CACHE_DATA or P.KL_SOURCES, "missing embedded kernel")
local sigs, n = P.GLOBALS["shen.*sigf*"], 0
while shen.runtime.is_cons(sigs) do n, sigs = n + 1, sigs[2] end
assert(n == require("kernels").find(P.F.version()).sigf, "review signature inventory")
local counts = assert(require("typecheck_native").dispatch_counts)
local function run()
  if arg[2] == "extensions" then
    local ffi = require("ffi")
    ffi.cdef("int chdir(const char *);")
    assert(ffi.C.chdir(arg[3]) == 0)
    P.F.load("tests/extensions/runme.shen")
    local passed = P.GLOBALS["extension-tests.*passed*"]
    local failed = P.GLOBALS["extension-tests.*failed*"]
    assert(failed == 0 and passed == tonumber(arg[4]), "extension count mismatch")
    print("Extension counters", passed, failed)
  elseif arg[2] == "probe" then
    P.F.load(arg[3])
  else
    assert(arg[2] == "boot")
    assert(shen.eval("(+ 20 22)") == 42)
    print("LuaJIT bundle", P.F.version())
  end
  assert(counts.fallback == 0, "unexpected typechecker fallback")
end
local ok, e = pcall(run)
if not ok then error(type(e) == "table" and e.msg or e, 0) end
