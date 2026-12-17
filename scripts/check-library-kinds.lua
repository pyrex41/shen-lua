require("shen_jit_libraries")({"prop"})
local reader = require("port.library_reader")
local compiler = require("compiler")
local run = reader.eval
local before = compiler.library_numbers
assert(not pcall(run, '(simple-error "restore")'))
assert(compiler.library_numbers == before)
assert(run("(= 2 (shen-jit.float 2))"))
assert(run("(number? (shen-jit.float 2))"))
assert(not run("(shen-jit.fixnum? (shen-jit.float 2))"))
assert(run('(str (* -1 (shen-jit.float 0)))') == "-0.0")
assert(run('(str (* -1 (* -1 (shen-jit.float 0))))') == "0.0")
local max = '(shen-jit.parse-integer "2305843009213693951")'
assert(run("(= (word.to-fixnum (word.of "..max..")) "..max..")"))
local n = run("(prop.rng-nat (prop.rng-new 1) "..max..")")
assert(require("port.exact_fixnum").is_box(n))
assert(not pcall(setmetatable,n,{}))
assert(compiler.library_numbers == before)
print("library kinds passed")
