rockspec_format = "3.0"
package = "shen"
version = "0.15.4-1"

source = {
   url = "git+https://github.com/pyrex41/shen-lua.git",
   tag = "v0.15.4",
}

description = {
   summary = "A speed-focused LuaJIT port of the Shen language (kernels 43.9, 43.8, 43.7 and 43.4)",
   detailed = [[
shen-lua runs Shen by compiling KLambda to Lua source. It bundles the
ShenOSKernel 43.9, 43.8, 43.7 and 43.4 sources, extensions and precompiled
standard libraries. SHEN_KERNEL selects a kernel and defaults to 43.9.
Kernel bytes and release hashes are recorded in klambda/PROVENANCE.md and
tools/kernel-deps.sh. The generated 43.9 compose override is shipped in
klambda-port/overrides.kl and loaded automatically for the bundled 43.9 tree.
]],
   homepage = "https://github.com/pyrex41/shen-lua",
   license = "BSD-3-Clause (Shen kernel: BSD)",
   labels = { "shen", "language", "compiler", "luajit" },
}

dependencies = {
   "lua == 5.1",
}

build = {
   type = "builtin",
   modules = {
      shen = "shen.lua", kernels = "kernels.lua", boot = "boot.lua",
      prims = "prims.lua", runtime = "runtime.lua", compiler = "compiler.lua",
      prolog_engine = "prolog_engine.lua", prolog_compile = "prolog_compile.lua",
      typecheck_native = "typecheck_native.lua", lua_interop = "lua_interop.lua",
      checked_integer = "checked_integer.lua", repl = "repl.lua",
   },
   install = { bin = { shen = "bin/shen" } },
   copy_directories = { "klambda", "klambda-port" },
}
