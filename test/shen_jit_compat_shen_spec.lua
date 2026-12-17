-- Smoke test against real Shen dictionary objects.  Kept separate from the
-- fast unit spec because booting the kernel is intentionally slower.
local shen = require("shen")
shen.boot { quiet = true }
local C = require("port.shen_jit_compat")
shen.eval("(set *compat-dict* (shen.dict 8))")
local d = shen.eval("(value *compat-dict*)")
local entry = C.dict_find(d, shen.eval("foo"))
assert(entry == nil)
print("shen_jit_compat_shen_spec: ok")
