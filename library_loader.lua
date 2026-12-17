-- Small, dependency-free loader for shen-jit style .shenmod descriptors.
-- Parsing is kept separate from evaluation so callers can choose typed or
-- untyped sources and provide their own Shen evaluator.
local M = {}

local function words(s)
  local out = {}
  for w in s:gmatch("[^%s()]+") do out[#out + 1] = w end
  return out
end

local function field(text, name)
  local body = text:match("%(" .. name .. "%s+([^\n]*)%)")
  if not body then return nil end
  return body
end

function M.parse(text)
  assert(type(text) == "string", "module descriptor must be text")
  assert(text:match("^%s*%(%s*shen%.module%s"), "not a shen.module descriptor")
  local version = tonumber((field(text, "version") or ""):match("%d+"))
  assert(version == 1, "unsupported shen.module descriptor version")
  local name = (field(text, "name") or ""):match("[%w_%-]+")
  assert(name, "module descriptor has no name")
  local requires = words(field(text, "requires") or "")
  local typed = text:match("%(%s*typed%s*%)") ~= nil
  local sources = {}
  local source_body = text:match("%(%s*sources%s+(.-)%s*%)") or ""
  local mode = "both"
  for token in source_body:gmatch("%S+") do
    if token == "tc-" then mode = "untyped"
    elseif token == "tc+" then mode = "typed"
    elseif token:sub(1, 1) == '"' then
      sources[#sources + 1] = {path = token:sub(2, -2), mode = mode}
    end
  end
  return {version = version, name = name, requires = requires, typed = typed,
          sources = sources}
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  assert(f, err)
  local text = f:read("*a")
  f:close()
  return text
end

function M.read(root, name)
  local path = root .. "/" .. name .. ".shenmod"
  local d = M.parse(read_file(path))
  d.root, d.path = root, path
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
      -- Typed modules include their untyped implementation and then the
      -- typed companion. Untyped consumers only receive the tc- side.
      if source.mode == "both" or source.mode == "untyped" or (typed and source.mode == "typed") then
        evaluate(d.root .. "/" .. source.path, d, read_file(d.root .. "/" .. source.path))
        count = count + 1
      end
    end
    loaded[#loaded + 1] = {name = d.name, sources = count}
  end
  return loaded
end

return M
