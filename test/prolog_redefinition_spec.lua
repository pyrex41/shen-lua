-- A redefined Prolog wrapper must keep a dynamic goal on the portable path.
-- Native dispatch is still used for the concrete predicate below.
local shen = require("shen")
local R = require("runtime")
shen.boot{quiet = true}

local source = [==[
(defprolog red-p
  X <-- (when true);)
(define red-wrapper
  P -> (prolog? (red-p (receive P))))
-- This is the shape produced when an application reloads a Prolog wrapper.
(define red-wrapper
  P -> (prolog? (red-p (receive P))))
]==]
shen.eval(source)
local ok, value = pcall(shen.eval, "(red-wrapper payload)")
assert(ok, R.to_str(value))
print("prolog_redefinition_spec: 1 pass, 0 fail")
