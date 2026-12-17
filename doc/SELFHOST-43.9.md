# Rebuilding the 43.9 release

Run `make selfhost` with LuaJIT, curl, tar and a SHA256 utility. The target
verifies the release, copies it to a temporary directory, clears the output
directory, and runs make.shen and make-stlib.shen in fresh shen-lua processes.
It compares the complete file list and every byte against klambda/43.9.
There is no normalization or use of generated files as compiler output.

The upstream bootstrap host affects generated names. Instrumenting the 43.9
build showed both hosts at 1245 after declarations. Reading load.shen then
advanced shen-lua to 1263 and the Scheme host to 1261. The Scheme host already
knows the arity of shen.unwind-types. The Lua host built two fresh lambda
parameters. The build-only host profile records these arity differences and
removes the extra export of done so launcher and pattern matching qualify it.

The Scheme compiler also introduces lexical bindings for computed arguments
and vector updates. See order-call-inputs, listify-conses and address-> in
shen-scheme/src/compiler.shen. The private bootstrap driver sequences these
operations with real KL lets when evaluating builder code. It uses the kernel
lambda-entry implementation and a compact, round-tripping scientific notation
for small numbers. These choices are confined to the build process. The driver
targets this release's builder expressions. It is not a general KL optimizer.
