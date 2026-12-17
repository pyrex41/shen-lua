# ShenOSKernel 43.5 and 43.6 audit

This audit keeps the production selectors unchanged. The intermediate release
archives are extracted to temporary directories and supplied through
`SHEN_KL_DIR` and `SHEN_TESTS_DIR`.

Archive pins

| release | archive SHA-256 |
|---|---|
| 43.5 | `c5213785e4d9aea4f7155c415a31fc4d888b151120611544ffa843c6c34e3059` |
| 43.6 | `61d1795755a57da252ba8108cdfccc680f95a04bfd395a54f533ab6724647ef5` |

Command

```sh
tools/audit-intermediate-kernels.sh
```

The script verifies each archive checksum, independently discovers the number
of reports with `SHEN_EXPECTED_TESTS=0`, then reruns with that discovered count.
Both runs use `SHEN_TYPECHECK_NATIVE=require` and `SHEN_FASL=off`.

Recorded result on 2026-12-17

```text
43.5: passed=154 failed=0 exit=0
43.6: passed=154 failed=0 exit=0
```

The detailed discovery and certification output is retained in
`artifacts/intermediate-certification/`.

An independent Bifrost run against the current 43.9 release-candidate
checkout (`../sl-rc`, without modifying it) also passed all seven cases:

```sh
BIFROST_SHEN_LUA="$PWD/../sl-rc/bin/shen" \
BIFROST_ADAPTERS="$PWD/../bifrost/adapters.json" \
go run "$PWD/../bifrost" --suite \
  "$PWD/../sl-rc/bifrost/bifrost.suite.json" \
  --impls shen-lua --json
```

```text
SUMMARY: 7 pass, 0 diverge (known), 0 FAIL across 1 impls
```
