# shen-lua Makefile — two clearly-separated test tiers, mirroring shen-go.
#
#   make test       PORT unit tests (fast): every test/*_spec.lua, aggregated.
#   make certify    CANONICAL Shen kernel certification (run-kernel-tests.lua).
#   make test-all   both tiers (test then certify).
#   make coverage   luacov over the port specs (skips gracefully if absent).
#
# LUA selects the interpreter (default: luajit, the project's primary host).
LUA ?= luajit

.PHONY: all test certify golden test-all coverage verify-kernel help

all: test

help:
	@echo "make test      - run the port-authored spec suite (fast)"
	@echo "make certify   - run the canonical Shen kernel certification suite"
	@echo "make golden    - typechecker and Prolog results against the golden corpus (LuaJIT)"
	@echo "make test-all  - run both tiers"
	@echo "make coverage  - run luacov over the port specs (best-effort)"
	@echo "make verify-kernel - verify vendored kernel and tests against its release archive"

verify-kernel:
	@sh tools/kernel-deps.sh

# test: PORT-AUTHORED specs only. Fast, deterministic, no canonical kernel run.
# The unified runner aggregates pass/fail and exits nonzero on any failure.
test:
	$(LUA) scripts/run-tests.lua

# certify: the CANONICAL Shen kernel certification suite. This is the external
# bar ("Certified"), distinct from our own specs above. It loads the full
# kernel and runs the vendored ShenOSKernel acceptance tests under tests/<version>/
# (SHEN_KERNEL selects the kernel, default 43.7).
certify:
	SHEN_FASL=off $(LUA) run-kernel-tests.lua

.PHONY: compose check-generated review-kernel check-compose

compose: check-compose
	@tools/run-compose.sh --only-changed --reindent \
		--source klambda/43.7 --layers port/kernel \
		--output klambda-port/overrides.kl

check-compose:
	@tools/check-compose.sh

check-generated: check-compose
	@test -f klambda-port/overrides.kl || { echo "missing generated klambda-port/overrides.kl; run make compose" >&2; exit 1; }
	@sha256sum -c klambda-port/generated.sha256

review-kernel:
	@test -n "$(OLD)" -a -n "$(NEW)" || { echo "usage: make review-kernel OLD=... NEW=..." >&2; exit 2; }
	@tools/run-compose.sh --review-against "$(OLD)" "$(NEW)"

# golden: 27 typecheck and Prolog results, and the y-combinator's inference count.
golden:
	$(LUA) bench/golden_typecheck.lua compare

# test-all: both tiers — our specs plus the canonical certification.
test-all: test certify

# coverage: instrumented run of the port specs via luacov. Skips with a clear
# message (exit 0) if luacov is not installed, so it never breaks a plain build.
coverage:
	@sh scripts/coverage.sh
