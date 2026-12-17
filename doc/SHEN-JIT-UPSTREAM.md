# shen-jit library source

The compatibility campaign is based on shen-jit `v0.20`, resolved to commit
`312aa6694ef5bcfcbb0661c5c1c00743495bbe39`. The project is BSD-3-Clause. Each
vendored module must retain its upstream license, source revision and a note
of any Shen or Lua semantic deviation. The generated dependency and primitive
closure is in [shen-jit-library-inventory.md](shen-jit-library-inventory.md).

No runtime or install-time dependency on the shen-jit checkout is permitted.
The inventory script reads the pinned revision with `git show`, which keeps the
source checkout untouched and makes missing working-tree files visible during
review.
