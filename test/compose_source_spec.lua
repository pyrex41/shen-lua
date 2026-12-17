-- The compose source-location bridge must scope *checking-file* across the
-- complete thunk and restore it on both success and failure.
local P = require("boot")
local shen = require("shen")
shen.boot{ quiet = true }

local pass, fail = 0, 0
local function check(ok, label)
  if ok then pass = pass + 1 else fail = fail + 1; print("FAIL: " .. label) end
end

local previous = P.GLOBALS["*checking-file*"]
local seen
local value = P.F["lua.with-source"]("compose-fixture.shen", function(_)
  seen = P.GLOBALS["*checking-file*"]
  return 17
end)
check(value == 17, "source bridge returns thunk value")
check(seen == "compose-fixture.shen", "source bridge exposes checking file")
check(P.GLOBALS["*checking-file*"] == previous, "source bridge restores outer file")

local ok = pcall(P.F["lua.with-source"], "compose-error.shen", function(_)
  error("compose failure")
end)
check(not ok, "source bridge propagates errors")
check(P.GLOBALS["*checking-file*"] == previous, "source bridge restores after error")

if P.KERNEL_VERSION == "43.9" then
  local positioned = shen.eval(
    "(shen.x.source-positions.read-with-positions [40 43 32 49 32 50 41])")
  local rendered = require("runtime").to_str(positioned)
  check(rendered:find("40 43", 1, true) ~= nil,
        "43.9 source-positions retains byte offsets")
  local observed = "test/fixtures/compose-source-observed.shen"
  local failed = "test/fixtures/compose-source-error.shen"
  P.F["load"](observed)
  check(P.GLOBALS["*compose-observed-file*"] == observed,
        "composed load retains checking file")
  local load_ok = pcall(P.F["load"], failed)
  check(not load_ok, "composed load reports deliberate error")
  check(P.GLOBALS["*checking-file*"] == previous,
        "composed load restores checking file after error")
end

if fail > 0 then os.exit(1) end
print(string.format("compose source bridge: %d/%d", pass, pass + fail))
