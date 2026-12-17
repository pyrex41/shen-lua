# A web app in Shen, on OpenResty

A small but complete web app whose **server-side logic is written in Shen** and
runs on [OpenResty](https://openresty.org) (nginx + LuaJIT). It's a guestbook:
a JSON API plus a one-file front end. The point isn't the guestbook — it's the
shape of a real Shen web app and the handful of rules that make it work.

OpenResty is nginx embedding **LuaJIT 2.1**, which is exactly shen-lua's primary
host, so the backend can literally be Shen with a thin Lua glue layer. The front
end runs Shen too: the browser validates with a build of the **same**
`rules.shen`, compiled to JavaScript by
[ShenScript](https://github.com/pyrex41/ShenScript) and tree-shaken by
[Yggdrasil](https://github.com/pyrex41/yggdrasil), so the field rules are
checked client-side AND server-side from one source of truth.

```
examples/openresty/
  rules.shen      the TYPED core — field rules, typechecked at load time;
                  loaded by the server AND shaken into the browser build
  app.shen        the router — dispatch + storage orchestration (untyped shell)
  app.lua         the glue — boots Shen, marshals JSON <-> Shen, the handler
  nginx.conf      OpenResty config: boot before fork, serve rules.shen
  public/         the front end (imports the shaken validator module)
  public/vendor/shen-rules.client.js  the shaken+compiled client validator
                  (~140 KB, generated from rules.shen — see "Front end" below)
  scripts/        build-client.sh + helpers that regenerate that module
  selftest.lua    drives the whole app under plain luajit, no nginx needed
  json_shim.lua   a tiny JSON codec used only off-nginx (OpenResty has cjson)
```

## Try it without nginx

The Shen code and all of its routing/validation logic run under plain LuaJIT:

```sh
luajit examples/openresty/selftest.lua
```

```
== guestbook API (in-memory store) ==
GET empty list               -> 200  {"messages":[]}
POST valid                   -> 201  {"ok":true}
GET list (2 rows)            -> 200  {"messages":[{"name":"ada",...}]}
POST missing name            -> 400  {"errors":["name: is required"]}
POST blank message           -> 400  {"errors":["message: must be 1..280 characters"]}
POST not an object           -> 400  {"errors":["body: must be a JSON object"]}
unknown route -> 404         -> 404  {"error":"not found"}
OK — all cases passed
```

## Run it under OpenResty

The browser validator (`public/vendor/shen-rules.client.js`) is committed, so
there is nothing to vendor — just run it. With `openresty` on your PATH, from
the repo root:

```sh
mkdir -p examples/openresty/logs
openresty -p "$PWD/examples/openresty" -c nginx.conf
```

Then open <http://127.0.0.1:8080/> and sign the guestbook. The API is also
reachable directly:

```sh
curl -s localhost:8080/api/messages
curl -s localhost:8080/api/messages -d '{"name":"ada","message":"hi"}'
curl -s localhost:8080/api/messages -d '{"message":"no name"}'   # -> 400 + typed errors
```

(`-p` sets the nginx prefix to this directory, so `logs/` and `public/` resolve
here; `init_by_lua` derives the repo root from the prefix to put shen-lua on
`package.path`.)

## How it fits together

```
browser ─ validate-message in a shaken build of rules.shen ─ instant feedback
   │  HTTP (only client-valid requests)
   ▼
nginx location /api/  ──> app.lua: handle()
                              │  JSON  -> Shen `val`
                              ▼
                      (route Method Path Body)   app.shen   [untyped shell]
                              │  └─ (validate-message Body)  rules.shen [typed core]
                              │  └─ (lua.call "host.store_*") -> lua_shared_dict
                              ▼
                          [Status BodyVal]
                              │  Shen `val` -> JSON
                              ▼
                          HTTP response

The browser runs validate-message from a tree-shaken build of rules.shen before
posting; the server re-runs rules.shen as the authoritative check. One source,
both ends.
```

### Boot before workers fork

`init_by_lua` loads the typed application before OpenResty installs the
worker coroutine context. Workers inherit that image and attach their store
in `init_worker_by_lua`. This keeps typed loading off the request path.
Request handling validates raw JSON, decoded keys and values, and the URI
before calling Shen. File-backed request bodies receive HTTP 413.

### Retrying a blacklisted list constructor

If a worker trace reports a blacklist at `runtime.lua` in `cons` immediately
after fork, trace the master during application loading too. For this case,
call `require("shen").prepare_worker()` once in `init_worker_by_lua_block`
after application loading. For a bundle, call the same method on the bundle
module. This asks LuaJIT to re-enable only the shared list constructor.
It returns false when the JIT is absent, switched off or refuses the request.
It also overrides an intentional per-function disable on that constructor,
so leave it out if the host manages that policy. Never run it per request.

To locate aborts in generated code, set `SHEN_JIT_LINES=1` before startup
and preserve it with `env SHEN_JIT_LINES;` at nginx main scope. See the
[trace guide](../../README.md#diagnosing-luajit-trace-aborts).

### Verify the application cache in CI

Run `examples/openresty/scripts/check-cache.sh /path/to/new-cache` with
OpenResty and curl in a clean build at the deployment path. The check uses
an isolated kernel cache and an empty application cache, starts two servers
in sequence on a private Unix socket, verifies HTTP behavior and requires
cold misses and warm hits for both files. Omit the argument for a smoke test.

Warm FASL loads skip typechecking. Ship only the output from a successful
trusted build paired with the same source, paths, runtime and architecture.
Mount it read-only and set `SHEN_FASL_DIR` to that directory before starting
OpenResty. Never seed it from a workstation. Rebuild when inputs change.

### Typed core, untyped shell

- **`rules.shen` loads under `(tc +)`.** Its field rules are checked by
  Shen's sequent-calculus typechecker *at load time* — a type error in a
  validator aborts startup, before the server ever takes a request (the same
  guarantee as [`examples/config_rules.shen`](../config_rules.shen)). It is
  pure, portable Shen (`cn`/`str`/`tlstr` only, no host bridges), which is
  exactly why the browser can load the same file.
- **`app.shen` loads under `(tc -)`.** Routing and storage are effectful (they
  touch nginx and a shared dict), so this half is untyped on purpose. It still
  calls the typed validators directly — both files load into one environment.

### Crossing the Lua boundary

`app.lua` marshals a cjson-decoded request body into the tagged `val` shape
(`"x"` → `[s "x"]`, `8080` → `[n 8080]`, objects → `[obj [[k v] ...]]`) that the
Shen rules pattern-match, and marshals the `[Status BodyVal]` result back to
JSON. Storage is reached the other way: the Shen router calls
`(lua.call "host.store_add" ...)` against plain Lua functions backed by a
`lua_shared_dict`. See [`lua_interop.lua`](../../lua_interop.lua) for the
marshaling rules. (The browser does the same marshaling in JS — see
`public/index.html`, where two form strings become a `val` for the in-browser
`validate-message`.)

## Things to know before building on this

- **Never use Shen's native file I/O for DB/network calls** — it's blocking and
  would stall nginx's event loop. Reach the outside world through OpenResty's
  non-blocking cosocket libraries (`lua-resty-mysql`, `lua-resty-http`, …)
  called from Shen via `lua.call`, exactly as storage is here.
- **CPU-bound Shen blocks the worker.** A heavy Prolog query or typecheck holds
  the worker until it returns. Fine for routing/validation; mind anything long.
- **Kernel state is per worker.** Globals don't cross workers — use
  `lua_shared_dict`, Redis, or a DB for shared state (storage here is a shared
  dict, so it's visible to every worker).
- **The bytecode cache** (`.shen-kernel-cache.<build>.bin`, one per exact
  LuaJIT build) is separate from the application FASLs. Set
  `SHEN_KERNEL_CACHE` to select a specific file.

## The front end: Shen in the browser, tree-shaken

`public/index.html` runs Shen **in the browser**. It imports
`public/vendor/shen-rules.client.js`, calls `createValidator()`, and uses the
result to check the form *in the browser* (an invalid entry never reaches the
network); only a client-valid entry is POSTed, where the server re-runs
`rules.shen` as the authoritative check.

That client module is not the whole ShenScript kernel — it is a **tree-shaken
build of `rules.shen`**:

1. [Yggdrasil](https://github.com/pyrex41/yggdrasil), a Shen tree-shaker, walks
   the kernel call graph and emits only the ~100 kernel functions these rules
   can reach. Because the rules never touch `eval`/`read`/`tc`, the reader, the
   macro expander, the typechecker and `eval` itself all fall away
   (`needs-eval=false` in the manifest).
2. [ShenScript](https://github.com/pyrex41/ShenScript) compiles that slice to
   JavaScript ahead of time, and `scripts/build-client.mjs` wraps it as a
   self-contained ES module that exports `createValidator()`.

The result is ~140 KB and inits in tens of milliseconds, versus ~660 KB and
~2.3 s for the full ShenScript kernel bundle. It embeds ShenScript's pure
`runtime.js`/`overrides.js`, so it needs no ShenScript checkout or npm install
at runtime — just the committed file.

This is the payoff of shen-lua (server) and ShenScript (browser) being two
ports of the **same language**: the field rules live in one typed `.shen` file,
typechecked at server startup and *generated into* the client build — one type
system, with less opportunity for client/server rule drift when the generated
module is rebuilt after changes. The browser-only code is the marshaling
glue ([`scripts/client.glue.shen`](scripts/client.glue.shen), four lines that
turn two form strings into the tagged `val` the rules match); everything about
*what counts as valid* lives in `rules.shen`.

### Regenerating the client module

The committed `shen-rules.client.js` is generated; rerun the build whenever
`rules.shen` changes so client and server stay in lockstep:

```sh
examples/openresty/scripts/build-client.sh
```

It needs sibling checkouts of [Yggdrasil](https://github.com/pyrex41/yggdrasil)
(the `yggdrasil` binary) and [ShenScript](https://github.com/pyrex41/ShenScript),
plus `luajit` (the shake host) and Node 20+. Override locations with
`$YGGDRASIL` and `$SHENSCRIPT_DIR`. The script concatenates `rules.shen` +
`scripts/client.glue.shen`, shakes the slice, and compiles it to the module.

The running page is self-documenting too: a "What this demonstrates" panel with
a browser→server flow diagram, links to the live `/rules.shen`, and an
expandable view of the rule source — so anyone opening the example sees the
rules and the architecture without reading the code.
