# shen-lua 0.14.0

This release adds the community **ShenOSKernel 43.7** (`Shen-Language/shen-sources`, tag `shen-43.7`, commit `7b1d130`), now the default, and keeps **43.4**. `SHEN_KERNEL=43.4` selects it.

**Upgrade if you run programs shaken from kernel 43.7.** 0.13.0 and earlier can lose stored dictionary entries in them, with no error: 43.5 changed which bucket a key goes in. 0.14.0 follows the loaded kernel's rule.

Also in this release:

- Each kernel has its own sources (`klambda/<version>/`), suite and bytecode cache. A standalone bundle carries the kernel it was built with.
- A form with calls nested past Lua's parser limit now compiles.
- The Yggdrasil builder is certified for 43.4 and 43.7 and rejects unknown manifest versions.

Full list in the [CHANGELOG](https://github.com/pyrex41/shen-lua/blob/v0.14.0/CHANGELOG.md).

## Install

From a checkout, or with Nix: `nix run github:pyrex41/shen-lua/v0.14.0 -- -e '(version)'`. The attached `shen-0.14.0-1.rockspec` and standalone `shen-bundle.lua` (kernel 43.7) are alternatives. This release is not published on LuaRocks.org.

Validation on macOS arm64: the port specs (2,577 assertions on 43.7, 2,571 on 43.4, 41 specs), both official kernel suites (157/157 and 154/154), 27 golden typechecker and Prolog results on each kernel, and a standalone-bundle smoke test.
