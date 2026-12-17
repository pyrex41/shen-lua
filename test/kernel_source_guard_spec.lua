-- Runtime source guard checks for custom SHEN_KL_DIR kernels.
local here = arg[0]:gsub("test/[^/]*$", "")
if here == "" then here = "./" end
package.path = here .. "?.lua;" .. package.path
local P = require("boot")
local K = require("kernels").select()
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function mkdir(path) os.execute("mkdir -p " .. q(path)) end
local function copy(src, dst)
  os.execute("cp -R " .. q(src) .. "/. " .. q(dst))
end
local function run(dir, extra)
  local root = here:sub(1, 1) == "/" and here or ((os.getenv("PWD") or ".") .. "/" .. here)
  local cmd = (extra or "") .. " SHEN_FASL=off SHEN_KERNEL=" .. K .. " SHEN_KL_DIR=" .. q(dir)
    .. " luajit " .. q(root .. "test/kernel_source_guard_child.lua")
  local h = assert(io.popen(cmd .. " 2>&1", "r")); local out = h:read("*a") or ""; h:close()
  return out
end
local base = os.tmpname(); os.remove(base); mkdir(base)
local exact = base .. "/exact"; mkdir(exact); copy(P.KLDIR:sub(1, -2), exact)
local modified = base .. "/modified"; mkdir(modified); copy(P.KLDIR:sub(1, -2), modified)
local f = assert(io.open(modified .. "/dict.kl", "rb")); local s = f:read("*a"); f:close()
f = assert(io.open(modified .. "/dict.kl", "wb")); f:write(s, "\n;; guard-negative\n"); f:close()
local npass, nfail = 0, 0
local function check(ok, msg)
  if ok then npass = npass + 1 else nfail = nfail + 1; print("FAIL: " .. msg) end
end
local e = run(exact)
check(e:find("trusted=true", 1, true) ~= nil, "exact custom kernel is trusted")
check(e:find("overrides=", 1, true) ~= nil and not e:find("overrides=0", 1, true),
  "exact custom kernel keeps native overrides")
local m = run(modified)
check(m:find("trusted=false", 1, true) ~= nil, "modified custom kernel is untrusted")
check(m:find("overrides=0", 1, true) ~= nil, "modified custom kernel disables overrides")
if K == "43.9" then
  local flags = {"SHEN_COMPOSE_PROLOG=on"}
  for _, suffix in ipairs({"DICTIONARIES", "READER", "LIST_STRINGS", "LAMBDA_ENTRY"}) do
    flags[#flags+1] = "SHEN_COMPOSE_" .. suffix .. "=1"
    flags[#flags+1] = "SHEN_COMPOSED_" .. suffix .. "=" .. q(base .. "/missing.kl")
  end
  local guarded = run(modified, table.concat(flags, " "))
  check(guarded:find("overrides=0", 1, true) and guarded:find("trusted=false", 1, true),
        "explicit composed paths cannot bypass the modified-source guard")
end
if K == "43.8" or K == "43.9" then
  local ext = assert(io.open(exact .. "/extension-source-positions.kl", "ab"))
  ext:write("\n"); ext:close()
  check(run(exact):find("trusted=false", 1, true), "source positions drift detected")
end
os.execute("rm -rf " .. q(base))
print(string.format("kernel_source_guard_spec: %d pass, %d fail", npass, nfail))
os.exit(nfail == 0 and 0 or 1)
