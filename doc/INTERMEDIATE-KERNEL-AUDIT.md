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

The script pins the count of 154 reports observed for each archive and runs
with SHEN_TYPECHECK_NATIVE=require and SHEN_FASL=off. It rejects missing,
failing or additional tests. Set SHEN_INTERMEDIATE_ARTIFACT_DIR to choose
where logs are written.

Recorded result on 2026-12-17

```text
43.5: passed=154 failed=0 exit=0
43.6: passed=154 failed=0 exit=0
```
