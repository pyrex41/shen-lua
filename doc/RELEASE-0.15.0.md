# shen-lua 0.15.0

This release carries ShenOSKernel 43.9, 43.8, 43.7 and 43.4. The default is
43.9. Select another bundled kernel with `SHEN_KERNEL=43.8`, `43.7` or `43.4`.

The release archive checksums and upstream lineage are recorded in
[`klambda/PROVENANCE.md`](../klambda/PROVENANCE.md) and
[`tools/kernel-sources.sha256`](../tools/kernel-sources.sha256). The CI matrix
certifies all four selectors.

Install with LuaRocks:

```sh
luarocks --lua-version=5.1 install shen-0.15.0-1.rockspec
```

The runtime remains LuaJIT-primary. Existing bytecode and FASL caches are
invalidated by the kernel and release fingerprints when upgrading.
