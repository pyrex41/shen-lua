-- kernels.lua — the ShenOSKernel versions this port carries: one directory each
-- under klambda/ and tests/. SHEN_KERNEL=<version> selects one; adding a kernel
-- is described in README.md.
local M = {
  default = "43.7",
  -- tests: how many tests that kernel's kerneltests.shen runs (make certify)
  -- sigf: signatures in shen.*sigf* after boot (test/boot_cache_spec.lua)
  list = {
    { version = "43.7", tests = 157, sigf = 467 },
    -- Test and signature counts are filled from the first strict certification run.
    { version = "43.8", tests = 0, sigf = 0 },
    { version = "43.9", tests = 0, sigf = 0 },
    { version = "43.4", tests = 154, sigf = 465 },
  },
}

function M.find(version)
  for _, k in ipairs(M.list) do
    if k.version == version then return k end
  end
  return nil
end

function M.names()
  local t = {}
  for i, k in ipairs(M.list) do t[i] = k.version end
  return table.concat(t, ", ")
end

-- the version `requested` (default: $SHEN_KERNEL) selects; unknown is an error
function M.select(requested)
  local v = requested or os.getenv("SHEN_KERNEL")
  if v == nil or v == "" then return M.default end
  if not M.find(v) then
    error("shen-lua: unknown kernel SHEN_KERNEL=" .. v .. " (supported: " .. M.names() .. ")", 0)
  end
  return v
end

return M
