# THORN PR28 compatibility experiment

This directory contains an opt-in probe for the optional THORN specialization
from shen-jit PR 28. It deliberately does not install shen-jit primitives into
the default runtime. The probe loads the pinned upstream sources and reports
the first missing capability, or runs the specialized query when the host
provides the complete capability set.

Run from the repository root with a clean copy of the PR sources.

```sh
SHEN_THORN_ROOT=/path/to/shen-jit-pr28 \
  luajit bench/thorn/pr28_probe.lua \
  "$SHEN_THORN_ROOT/.deps/kernel/lib/thorn/Problems/schubert.shen"
```

Set `SHEN_PROLOG_NATIVE=off` to compare the portable fallback. The probe
requires the specialized host operations used by PR 28, including
`shen-jit.function`, `shen-jit.same?`, `shen-jit.dict-find`, `shen-jit.deref=`
and `shen-jit.reserve-pvars`. Missing operations are reported as an explicit
deferred result. A partial adapter is never substituted for them.
