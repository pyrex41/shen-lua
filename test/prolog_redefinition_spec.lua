local S = require("shen")
S.boot{quiet=true}
local function route(name)
  return S.runtime.to_str(S.eval("(macroexpand [prolog? [" .. name .. " good]])"))
    :find("shen.lua-run-query", 1, true)
end
S.eval("(defprolog red-fact good <--;)")
S.eval("(define red-build X -> (red-fact X))")
S.eval("(defprolog red-dyn X <-- (call (red-build X));)")
S.eval("(defprolog red-link X <-- (red-dyn X);)")
assert(not route("red-link"))
if os.getenv("SHEN_PROLOG_NATIVE") ~= "off" then assert(route("red-fact")) end
for _ = 1, 2 do
  S.eval("(define red-wrapper P -> (prolog? (red-link (receive P))))")
  assert(S.eval("(red-wrapper good)") == true)
  assert(S.eval("(red-wrapper bad)") == false)
end
print("prolog_redefinition_spec: passed")
