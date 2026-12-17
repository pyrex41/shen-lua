-- Report the complete host-override surface.  This is intentionally based on
-- the registration table in prims.lua, so a newly added install() cannot be
-- missed by review.  The manifest is stable across runs and suitable for CI.
local P = require("boot")
P.load_kernel(false)
P.initialise()

local names = {}
for name, e in pairs(P.NATIVE_OVERRIDES or {}) do
  names[#names + 1] = name .. "\t" .. tostring(e.arity) .. "\t"
    .. (e.original and "kernel" or "new")
end
table.sort(names)
local h = 2166136261
for _, line in ipairs(names) do
  for i = 1, #line do
    h = (h * 16777619 + line:byte(i)) % 4294967296
  end
end
print(string.format("overrides=%d fingerprint=%08x", #names, h))
for _, line in ipairs(names) do print(line) end
