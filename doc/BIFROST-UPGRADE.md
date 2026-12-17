# Native kernel upgrades

Run the Bifrost 0.12 CLI from a clean, committed shen-lua checkout.
Provide shen-compose 0.4.0, Python 3, Git, make and LuaJIT on PATH. The
adapter runs inside Bifrost's disposable clone. No tool is added to the
ordinary install or runtime. The CLI checks the previous release archive
against the digest in bifrost-upgrade.json and reviews the definitions
anchored by port/bifrost. A changed anchor requires manual review.

Supply the reviewed upstream commit, release archive digest and independent
expected assertion counts. The commit is operator-supplied provenance.
Bifrost authenticates the archive by SHA-256. The Lua adapter checks the
extracted inputs against that archive. It accepts new version numbers when
the module inventory, StLib, signature count, native fingerprints and suite
contracts remain compatible. The supplied counts refer to the kernel with
StLib, the extension suite and the kernel without StLib, respectively.

```sh
export SHEN_RELEASE_COMMIT=27b73d288dfc82e198173b6d7b6689a1cfcb0011
export SHEN_SUITE_COUNTS="159 244" SHEN_BARE_COUNT=156
out="$(mktemp -d)/candidate"
bifrost kernel upgrade 43.9 --execute --out "$out" \
  --sha256 c1f15da146c3b32e901925eacfba957dc7a2ba9908e1a4cc258a4d9e7374f63d .
git -C "$out/ports/$(basename "$PWD")" diff --cached --stat
```

The pinned 43.9 baseline reports CURRENT after all checks with an empty staged diff.
For a new version, the candidate adds pristine release files under klambda and tests, and a
selectable entry in kernels.lua. It preserves the existing default. Bifrost also stages the new baseline and SHA-256 in
bifrost-upgrade.json after the native checks pass. The bundle, its checksum and the certification
receipt stay in the ignored _build/bifrost directory. The normal and bare
suites use make certify with replay disabled. Native typechecking must run
and fallback is fatal. An installed diagnostic hook explicitly routes its
query through KL. The extension suite and composed probe run from the
new LuaJIT bundle. The probe prints the running version after exercising
append, map and hash. Bifrost rechecks the composed bytes and exact marker.

Repeat in a fresh output directory. Compare git write-tree in the two
candidate clones to check staged contents, including file modes. The
platform-dependent LuaJIT cache is outside the staged diff. Verify the
previous default with SHEN_KERNEL=43.7 SHEN_TYPECHECK_NATIVE=require make certify in the
original checkout. Promotion and release remain separate decisions.
