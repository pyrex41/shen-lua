-- test/deep_compile_spec.lua — calls nested past Lua's parser limit.
--
--   luajit test/deep_compile_spec.lua
--
-- 43.5 expands a long let / do / + / append in one macro pass, so one form can
-- nest as deeply as it has arguments. prims.lua recompiles a form whose
-- ordinary code failed to load with the inner calls named by `let`
-- (compiler.lua, split_deep), keeping evaluation order.

package.path = (arg[0]:gsub("test/[^/]*$", "")) .. "?.lua;" .. package.path

local shen = require("shen")
shen.boot{ quiet = true }

local npass, nfail = 0, 0
local function check(src, want, name)
  local ok, got = pcall(shen.eval, src)
  if ok and got == want then npass = npass + 1
  else
    nfail = nfail + 1
    got = type(got) == "table" and got.msg or got
    io.write("FAIL: ", name, ": ", tostring(got):sub(1, 200), "\n")
  end
end

shen.eval([[
(define deep.nums I N -> [] where (> I N) I N -> [I | (deep.nums (+ I 1) N)])
(define deep.nest F [X] -> X F [X | Y] -> [F X (deep.nest F Y)])
(define deep.note N -> (do (set deep.*seen* [N | (value deep.*seen*)]) N))
(define deep.sum N -> (/ (* N (+ N 1)) 2))
(define deep.order N -> (= (reverse (value deep.*seen*)) (deep.nums 1 N)))
]])

for _, n in ipairs({ 60, 150, 300, 1000 }) do
  local nums = "(deep.nums 1 " .. n .. ")"
  local sum = "(deep.sum " .. n .. ")"
  check("(= " .. sum .. " (eval (deep.nest + " .. nums .. ")))", true, n .. " nested +")
  check("(= " .. nums .. " (eval (deep.nest append (map (/. X [cons X []]) " .. nums .. "))))",
        true, n .. " nested append")
  -- every operand has an effect: they must run left to right
  local noted = "(map (/. X [deep.note X]) " .. nums .. ")"
  shen.eval("(set deep.*seen* [])")
  check("(= " .. sum .. " (eval (deep.nest + " .. noted .. ")))", true, n .. " effects: value")
  check("(deep.order " .. n .. ")", true, n .. " effects: order")
  -- the same inside a function body
  shen.eval("(set deep.*seen* [])")
  shen.eval("(eval [define deep.f" .. n .. " X -> [+ X (deep.nest + " .. noted .. ")]])")
  check("(= (+ 7 " .. sum .. ") (deep.f" .. n .. " 7))", true, n .. " in a define: value")
  check("(deep.order " .. n .. ")", true, n .. " in a define: order")
  -- a branch not taken is not run
  shen.eval("(set deep.*seen* [])")
  check("(eval [if false (deep.nest + " .. noted .. ") true])", true, n .. " untaken branch")
  check("(= [] (value deep.*seen*))", true, n .. " untaken branch has no effects")
end

print(("deep_compile_spec: %d pass, %d fail"):format(npass, nfail))
os.exit(nfail == 0 and 0 or 1)
