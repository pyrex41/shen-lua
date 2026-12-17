-- Bifrost supplies the freshly recomposed file after the inventory check.
-- Boot pristine KL so an installed layer cannot mask an empty candidate.
local shen = require("shen")
shen.boot { quiet = true }
local P = shen.prims
assert(os.getenv("SHEN_KL_DIR") and not P.COMPOSED_SOURCE)
local old = P.F.load
local source = assert(io.open(assert(arg[1]), "rb"))
local text = assert(source:read("*a"))
source:close()
shen.eval("(map (fn systemf) [lua.with-source]) (put lua.with-source arity 2)")
-- Ordinary eval disallows redefining kernel functions. Lower the package
-- exactly as tools/lower.shen does, without using the installed override.
local R = shen.runtime
local forms = P.F["read-from-string"](text)
assert(R.is_cons(forms) and forms[2] == R.NIL)
local def = forms[1]
assert(def[1] == R.intern("define") and def[2][1] == R.intern("load"))
P.eval(P.F["shen.shendef->kldef"](def[2][1], def[2][2]))
assert(P.F.load ~= old, "candidate did not install load")
local before = P.GLOBALS["*checking-file*"]
local path = "test/fixtures/compose-source-observed.shen"
P.F.load(path)
assert(P.GLOBALS["*compose-observed-file*"] == path)
assert(P.GLOBALS["*checking-file*"] == before)
assert(not pcall(P.F.load, "test/fixtures/compose-source-error.shen"))
assert(P.GLOBALS["*checking-file*"] == before)
print("BIFROST-PASS shen-lua " .. shen.eval("(version)"))
