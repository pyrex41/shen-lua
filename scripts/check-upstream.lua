-- Run in a fresh process for each client. Upstream fixtures can print
-- failures without signalling an error, so check both counters explicitly.
local name = assert(arg[1], "expected a fixture name")
local clients = {
  io = {modules={"io"},prefix="io-test",plain=true,total=117},
  ["bytes-portable"] = {modules={"bytes","buffer"},prefix="bytes",total=1640},
  buffer = {modules={"cursor"},prefix="buffer-test",total=100},
  ["buffer-portable"] = {modules={"cursor"},prefix="buffer-test",total=99},
  grammar = {modules={"grammar"}, prefix="grammar-test", total=91, plain=true},
  prop = {modules={"prop/smt"}, prefix="prop-test", total=68},
  regex = {modules={"regex"}, prefix="rx-test", total=111},
  ["regex-portable"] = {modules={"regex"}, prefix="rx-test", total=110},
  egraph = {modules={"egraph/smt"}, prefix="eg-test", total=49},
  smt = {modules={"smt"}, setup="smt-generate", prefix="smt-test", total=1054},
  codec = {total=31, modules={"codec", "io"}, setup="codec_formats", prefix="codec-test"},
  json = {modules={"json"}, prefix="json-test", total=89, plain=true},
}
local client = assert(clients[name], "unknown fixture")
local shen = require("shen")
local P = shen.prims
local function run()
  require("shen_jit_libraries")(client.modules)
  shen.eval("(tc -)")
  local function fixture(file)
    require("port.library_reader").eval_file("vendor/shen-jit-v0.20/tests/" .. file .. ".shen")
  end
  if client.setup then fixture(client.setup) end
  if name == "codec" then
    -- Upstream io/file is an FFI binding. Provide only the test's read
    -- of the supplied real executable through Lua's binary file API.
    local binary = assert(arg[2], "pass the v0.20 image-bearing executable path")
    P.GLOBALS["codec-test.*binary*"] = binary
    P.defprim("io.read-file", 2, function(path, limit)
      assert(path == binary)
      local f = assert(io.open(path, "rb"))
      local bytes = assert(f:read(limit+1))
      f:close()
      assert(#bytes <= limit, "fixture exceeds requested byte limit")
      return shen.call("result.ok.make", shen.call("buffer.from-string", bytes))
    end)
    shen.eval("(put io.read-file arity 2)")
  end
  if name == "buffer-portable" then
    local f = assert(io.open("vendor/shen-jit-v0.20/tests/buffer.shen","rb"))
    local src = f:read("*a")
    f:close()
    local first = assert(src:find("(define buffer-test.tests-arity?",1,true))
    local last = assert(src:find("append-string! appends",first,true))
    print("DEFERRED shen-jit.code bytecode inspection")
    local reader = require("port.library_reader")
    reader.eval(reader.adapt(src:sub(1,first-1)..src:sub(assert(src:sub(1,last):match(".*()\n")))))
  elseif name == "bytes-portable" then
    shen.eval("(tc +)")
    fixture("bytes_typed")
    shen.eval("(tc -)")
    local f = assert(io.open("vendor/shen-jit-v0.20/tests/bytes_checks.shen","rb"))
    local src = f:read("*a")
    f:close()
    local first = assert(src:find("A class written with constants",1,true))
    local last = assert(src:find('(output "~A passed',first,true))
    print("DEFERRED bytes isolate assertion")
    local reader = require("port.library_reader")
    reader.eval(reader.adapt(src:sub(1,first-1).."\n"..src:sub(last)))
  elseif name == "regex-portable" then
    -- Section 9 is the single isolate-only assertion in this pinned file.
    -- Keep the full fixture available separately and verify the exact count.
    local f = assert(io.open("vendor/shen-jit-v0.20/tests/regex.shen", "rb"))
    local src = f:read("*a")
    f:close()
    local first = assert(src:find("9. Compiled regex.t", 1, true))
    local last = assert(src:find("10. Classes, escapes", first, true))
    print("DEFERRED regex section 9 (isolate runtime)")
    shen.eval(src:sub(1, first-1) .. src:sub(last))
  elseif name == "grammar" or name == "io" then
    P.GLOBALS["*home-directory*"] = "vendor/shen-jit-v0.20/"
    fixture(name)
  else
    fixture(name)
  end
  local function count(key)
    if name == "bytes-portable" then return assert(P.GLOBALS["*bytes-"..key.."*"]) end
    return assert(P.GLOBALS[client.prefix .. "." .. (client.plain and key or "*"..key.."*")])
  end
  local passed, failed = count("passed"), count("failed")
  assert(failed == 0 and passed > 0 and (not client.total or passed == client.total),
         string.format("%s: %d passed, %d failed", name, passed, failed))
end
local ok, err = pcall(run)
if not ok then
  io.stderr:write(type(err) == "table" and err.msg or tostring(err), "\n")
  os.exit(1)
end
