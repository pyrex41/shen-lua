-- Descriptor subset used by the pinned v0.20 library closure.
local R = require("runtime")
local M = {}

local function array(value)
  local items = {}
  while R.is_cons(value) do
    items[#items+1] = value[1]
    value = value[2]
  end
  assert(value == R.NIL, "expected a proper list")
  return items
end

local function identifier(s)
  assert(type(s) == "string" and s:match("^[%w_/%-]+$") and not s:match("^/")
    and not s:match("/$") and not s:find("//", 1, true), "invalid module identifier")
  return s
end

local function symbol(x)
  assert(getmetatable(x) == R.Symbol, "expected module symbol")
  return identifier(x.name)
end

function M.parse(text)
  local forms = R.read_all(text)
  assert(#forms == 1, "expected one descriptor")
  local form = array(forms[1])
  assert(form[1] == R.intern("shen.module"), "expected shen.module")
  local d = { requires = {}, sources = {}, typed = false }
  local seen = {}
  for i = 2, #form do
    local f = array(form[i])
    local name = symbol(f[1])
    assert(not seen[name], "duplicate field " .. name)
    seen[name] = true
    if name == "version" then
      assert(#f == 2 and f[2] == 1, "unsupported descriptor version")
      d.version = 1
    elseif name == "name" then
      assert(#f == 2, "invalid name")
      d.name = symbol(f[2])
    elseif name == "typed" then
      assert(#f == 1, "invalid typed field")
      d.typed = true
    elseif name == "requires" then
      for j = 2, #f do d.requires[#d.requires+1] = symbol(f[j]) end
    elseif name == "sources" then
      local mode
      for j = 2, #f do
        local item = f[j]
        if item == R.intern("tc+") or item == R.intern("tc-") then
          mode = item.name == "tc+" and "typed" or "untyped"
          assert(type(f[j+1]) == "string", "mode without source")
        else
          assert(mode and type(item) == "string" and item:match("^[%w_/-]+%.shen$")
            and item:sub(1,1) ~= "/", "invalid module source")
          d.sources[#d.sources+1] = { path = item, mode = mode }
        end
      end
    else
      error("unsupported descriptor field " .. name)
    end
  end
  assert(d.version and d.name and #d.sources > 0, "incomplete descriptor")
  return d
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  assert(f, err)
  local text = f:read("*a")
  f:close()
  return text
end

function M.read(root, name)
  local path = root .. "/" .. identifier(name) .. ".shenmod"
  local d = M.parse(read_file(path))
  assert(d.name == name, "mismatched module name")
  d.root, d.path = assert(path:match("^(.*)/[^/]+$")), path
  return d
end

-- Return descriptors in dependency order. A cycle is an error because Shen
-- module loading has no well-defined initialization order for one.
function M.resolve(root, names)
  local result, state = {}, {}
  local function visit(name)
    if state[name] == 1 then error("cycle in Shen modules at " .. name) end
    if state[name] == 2 then return end
    state[name] = 1
    local d = M.read(root, name)
    for _, dep in ipairs(d.requires) do visit(dep) end
    state[name] = 2
    result[#result + 1] = d
  end
  for _, name in ipairs(names) do visit(name) end
  return result
end

-- Evaluate all selected source files. `evaluate(path, descriptor, source)` is
-- deliberately injected so the loader works with shen.lua, a test double or
-- a host-specific FASL compiler without adding a runtime dependency.
function M.load(root, names, evaluate, typed)
  assert(type(evaluate) == "function", "evaluate callback is required")
  local loaded = {}
  for _, d in ipairs(M.resolve(root, names)) do
    local count = 0
    for _, source in ipairs(d.sources) do
      -- tc+ and tc- switch checking. Both contain required definitions.
      local check = typed ~= false and source.mode == "typed"
      evaluate(d.root .. "/" .. source.path, d, read_file(d.root .. "/" .. source.path), check)
      count = count + 1
    end
    loaded[#loaded + 1] = {name = d.name, sources = count}
  end
  return loaded
end

-- Evaluate source forms individually, allowing a host to replace a known
-- source-form family with a portable implementation. `skip(form)` receives
-- the parsed Shen form and must return true only for forms intentionally
-- handled by an adapter. This keeps the module descriptor loader reusable for
-- shen.lua, tests and a future FASL compiler.
function M.eval_source(text, evaluate, skip, rewrite)
  assert(type(evaluate) == "function", "evaluate callback is required")
  local forms = R.read_all(text)
  for _, original in ipairs(forms) do
    local form = rewrite and rewrite(original) or original
    if not (skip and skip(form)) then evaluate(form) end
  end
end

return M
