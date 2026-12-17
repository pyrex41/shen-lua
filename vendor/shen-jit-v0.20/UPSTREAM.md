# shen-jit library snapshot

This directory contains the L1–L4 library sources and selected upstream tests
from the `v0.20` tag. The tag resolves to commit
`312aa6694ef5bcfcbb0661c5c1c00743495bbe39`. The tag name and resolved commit
are recorded separately because a tag can move. The upstream project is
BSD-3-Clause, with the Shen kernel license retained in
`LICENSE-shen-kernel.txt`.

`SHA256SUMS` covers every snapshot file except itself. Tests are retained under
`tests/` as source-bound qualification fixtures. C-binding modules, datalog,
parallel isolates and other deferred modules are intentionally absent.
