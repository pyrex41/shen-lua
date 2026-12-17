# shen-lua 0.15.0

**ShenOSKernel 43.9 is now the default.** Select 43.8, 43.7 or 43.4 with
`SHEN_KERNEL` in a source checkout or installed rock. The standalone
LuaJIT bundle carries 43.9.

- The native Bifrost adapter builds and tests compatible kernel releases
  in an isolated clone. It checks kernel, bare and extension counts and
  runs the composed probe with the newly built LuaJIT bundle.
- Native typechecking preserves the kernel’s diagnostic hook. Strict
  certification disables cached replay and rejects unexpected fallback.
- The port verifies custom kernel sources before enabling native overrides.
  The 43.9 source-location layer ships precompiled to KLambda.

See the [upgrade guide](https://github.com/pyrex41/shen-lua/blob/v0.15.0/doc/BIFROST-UPGRADE.md)
and [kernel provenance](https://github.com/pyrex41/shen-lua/blob/v0.15.0/klambda/PROVENANCE.md).

## Install

Download `shen-bundle.lua` for standalone use, install the attached
`shen-0.15.0-1.rockspec` with LuaRocks for LuaJIT, or run
`nix run github:pyrex41/shen-lua/v0.15.0 -- -e '(version)'`.
Verify downloads with `shasum -a 256 -c SHA256SUMS`.
