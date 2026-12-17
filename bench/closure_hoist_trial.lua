-- Inspect the P2 closure-hoisting experiment without executing generated code.
-- Compare the output with SHEN_HOIST_LAMBDA=off in a separate process.
package.path = "./?.lua;" .. package.path
local R = require("runtime")
local C = require("compiler")
require("prims")

local source = [[
(defun closure-hoist-probe (X)
  (let F (lambda Y (+ Y 1))
    (F X)))
]]
local form = assert(R.read_all(source)[1])
local lua = C.compile_top(form)
local function count(needle)
  local n = 0
  for _ in lua:gmatch(needle) do n = n + 1 end
  return n
end
print(string.format("SHEN_HOIST_LAMBDA=%s bytes=%d KC=%d MKFUN=%d",
  os.getenv("SHEN_HOIST_LAMBDA") or "on", #lua,
  count("KC%["), count("MKFUN")))
