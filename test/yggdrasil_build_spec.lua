-- test/yggdrasil_build_spec.lua — the manifest gates of bin/yggdrasil-build.lua:
-- an unknown manifest-version fails, an uncertified kernel-version only warns.
--   luajit test/yggdrasil_build_spec.lua
local here = (arg[0]:gsub("test/[^/]*$", ""))
if here == "" then here = "./" end
local npass, nfail = 0, 0
local function check(cond, name)
  if cond then npass = npass + 1
  else nfail = nfail + 1; print("FAIL " .. name) end
end
local function sh_quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local LUA = (arg[-1] or "luajit")

local dir = os.tmpname(); os.remove(dir); os.execute("mkdir -p " .. sh_quote(dir))
local function write(name, body)
  local f = assert(io.open(dir .. "/" .. name, "w")); f:write(body); f:close()
end
write("kernel.kl", "(defun shen.initialise () ok)\n")
write("user.kl", "(pr \"built\" (value *stoutput*))\n")
local function build(version, kernel)
  write("yggdrasil.manifest.txt",
        (version and ("manifest-version=" .. version .. "\n") or "")
        .. "kernel-version=" .. kernel
        .. "\nkernel=kernel.kl\ninit=shen.initialise\nuser=user.kl\n")
  os.remove(dir .. "/app.lua")
  local cmd = LUA .. " " .. sh_quote(here .. "bin/yggdrasil-build.lua") .. " "
    .. sh_quote(dir) .. " " .. sh_quote(dir .. "/app.lua")
  local h = io.popen("{ " .. cmd .. " ; } 2>&1; echo \"__EXIT__:$?\"")
  local out = h:read("*a"); h:close()
  local app = io.open(dir .. "/app.lua", "r")
  if app then app:close() end
  return tonumber(out:match("__EXIT__:(%d+)%s*$")), out, app ~= nil
end

for _, v in ipairs({ "1", "2", "3", "4" }) do
  local code, out, built = build(v, "43.7")
  check(code == 0 and built, "manifest-version=" .. v .. " builds\n" .. out)
  check(not out:find("warning: manifest kernel-version", 1, true), "43.7 is certified")
end
for _, v in ipairs({ "5", "99", false }) do
  local code, out, built = build(v, "43.7")
  check(code == 1 and not built, "manifest-version=" .. tostring(v) .. " fails\n" .. out)
  check(out:find("unknown manifest-version", 1, true) ~= nil, "says why")
end
do
  local code, out, built = build("4", "43.4")
  check(code == 0 and built, "43.4 builds\n" .. out)
  check(not out:find("warning: manifest kernel-version", 1, true), "43.4 is certified")
  code, out, built = build("4", "43.2")
  check(code == 0 and built, "another kernel still builds\n" .. out)
  check(out:find("warning: manifest kernel-version=43.2", 1, true) ~= nil, "another kernel warns")
end

-- a defun stage 1 left out is backfilled from the manifest's own kernel:
-- shen.dict-index is in 43.7 and not in 43.4
write("user.kl", "(defun u (X) (shen.dict-index X X))\n")
do
  local _, out = build("4", "43.7")
  check(out:find("UNDER-SHAKE: shen.dict-index", 1, true) ~= nil, "43.7 backfills from 43.7\n" .. out)
  _, out = build("4", "43.4")
  check(out:find("UNDER-SHAKE: shen.dict-index", 1, true) == nil, "43.4 backfills from 43.4\n" .. out)
  check(out:find("shen.dict-index is referenced but provided nowhere", 1, true) ~= nil,
        "43.4 has no shen.dict-index\n" .. out)
end
os.execute("rm -rf " .. sh_quote(dir))

print(("yggdrasil_build_spec: %d pass, %d fail"):format(npass, nfail))
os.exit(nfail == 0 and 0 or 1)
