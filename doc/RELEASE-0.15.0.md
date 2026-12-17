# shen-lua 0.15.0

This release carries ShenOSKernel 43.9, 43.8, 43.7 and 43.4. The default is
43.9. Select another bundled kernel with `SHEN_KERNEL=43.8`, `43.7` or `43.4`.

The release archive checksums and upstream lineage are recorded in
[`klambda/PROVENANCE.md`](../klambda/PROVENANCE.md) and
[`tools/kernel-deps.sh`](../tools/kernel-deps.sh). The CI matrix
certifies all four selectors.

Build from this checkout with LuaRocks before publication.

```sh
luarocks --lua-version=5.1 make shen-0.15.0-1.rockspec
```

The runtime remains LuaJIT-primary. Existing bytecode and FASL caches are
keyed by kernel content.
