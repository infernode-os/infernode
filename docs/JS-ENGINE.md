# A JavaScript engine for InferNode

Status (§13): the parser, the interpreter tier with the built-ins, the
`js` command, the realm sandbox and the DOM binding in Charon are built,
on branch feat/js-engine; Charon runs pages' scripts with `scripts on`.
`/mnt/js`, the origin filter and webfs sessions, lazy compilation and
the compiled tiers are to come.

This is InferNode's script engine, not Charon's. Charon is its first and
largest user. The same engine should serve a `js` command beside `sh`,
scripting inside other applications, and Veltro tools. The design follows
[DESIGN-PRINCIPLES.md](DESIGN-PRINCIPLES.md): the namespace is the
capability, mechanism lives in the engine, and policy is expressed as
files.

The decisions asked for are listed at the end. The first of them, whether
to write the engine or embed one, waits on a measured spike (§9).


## 1. Goals and non-goals

Goals, in order:

1. **Safe with hostile input.** Every web page is untrusted code. A
   page must not be able to reach anything it was not given, and a bug in
   the engine must not become a hole in InferNode.
2. **Fast.** Native code on the platforms that have a Dis JIT (amd64,
   arm64, riscv64) without InferNode maintaining a JavaScript JIT of its
   own.
3. **Conformant.** test262 is the scoreboard, as WPT is for Charon. Live
   sites are the acceptance test.
4. **Decoupled.** The engine knows nothing about HTML. Hosts give it
   objects; the namespace gives it authority.

Non-goals for the first year: WebAssembly, SharedArrayBuffer and Atomics,
and matching V8 on compute benchmarks. The target is "page scripts run
correctly and feel instant", not peak arithmetic throughput.


## 2. What is already in the tree

- **`appl/lib/ecmascript`**, the original Inferno ECMAScript engine: a
  late-1990s, ES3-era design (its own bytecode, boxed values,
  string-keyed property lookup). Charon's binding to it went with the old
  Charon engine; an old `js` command (`appl/cmd/js.b`) and acme's `Jwin`
  still load it. The new engine starts fresh and takes nothing from it.
  The new `js` command replaces the old one, and the library is removed
  once nothing loads it.
- **`nsconstruct`** (`module/nsconstruct.m`,
  [appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md)). Veltro's proven
  sandbox. `restrictdir(target, allowed, writable)` forks the namespace
  and bind-replaces a directory with a view of only the allowed names.
  Combined with `NEWPGRP`, `NEWENV`, `NEWFD` and `NODEVS`, it is the
  mechanism the script sandbox reuses (§6). Veltro's v2 model, which built
  the sandbox with `NEWNS` from scratch, was abandoned for v3's
  fork-and-restrict. The reasons are written up in
  [VELTRO_NAMESPACE_SECURITY.md](VELTRO_NAMESPACE_SECURITY.md) and apply
  here too.
- **`webfs`** (`/mnt/web`). HTTP as files, with clone-based connections.
  Today it is **one session**: one cookie jar for every client, readable
  through `/mnt/web/cookies`. Binding it into a page's namespace as it is
  would hand every page every cookie, HttpOnly ones included. A
  per-origin view is required (§6.2).


## 3. The central decision: write it, or embed it

### Option A: a Limbo engine that compiles JavaScript to Dis

A parser, a bytecode interpreter tier, and a compiler tier that emits Dis
modules, loaded at runtime and made native by the existing Dis JIT.

- **Speed without a JIT of our own.** Compiling to Dis gets machine code
  on three architectures, and JIT improvements benefit Limbo and
  JavaScript alike.
- **Memory safety, with one qualification.** Limbo code cannot corrupt
  emu's memory: bounds, nil and type errors are exceptions. That covers
  the parser, the interpreter tier, the runtime and the built-ins, which is
  most of the engine and most of where engine bugs live.

  The qualification: **the Dis loader does not type-check bytecode.**
  `libinterp/load.c` checks a module's structure (sizes, branch targets,
  heap type ids, and signatures when required) but not that instructions
  respect the pointer maps. A Dis module's safety comes from the compiler
  that produced it. A compiler
  that emits Dis at runtime is therefore trusted code, exactly as a
  browser's JIT is. A bug there that emits a wrong type map or a
  mismatched pointer slot is a memory-safety bug. Mitigations:
  - the compiler emits from a small fixed set of instruction templates,
    not free-form code;
  - a verifier pass type-checks each generated module before `load`
    (pointer slots, frame maps, and that no call goes outside the module's
    import table). This is affordable because the generator, not a human,
    is its only client;
  - the interpreter tier is the reference: compiled and interpreted
    results are differentially fuzzed against each other.

  This is still a much smaller trusted base than a C engine, where
  everything is trusted.
- **Cost: compatibility takes years.** test262 has roughly 50,000 tests,
  and the built-in library (RegExp, Intl, Date, typed arrays, Proxy) is
  most of the work. Real sites start working well before conformance is
  complete, as with Charon and WPT.

### Option B: embed QuickJS (MIT) in emu

- **Near-complete modern JavaScript in weeks.**
- **Interpreter only.** That is adequate for DOM glue, but slow for
  framework-heavy pages.
- **Unsafe where it matters most.** It is C inside the single emu
  process, parsing hostile input. One memory bug compromises the whole
  instance, and no namespace contains it. It also puts a large foreign
  runtime in the kernel-equivalent.

### Option B′: QuickJS as an external 9P service

QuickJS runs as a separate host process, confined by the host OS sandbox
(seccomp on Linux, sandbox-exec on macOS), and serves 9P. Emu mounts it.
This keeps emu safe, and it matches the principle that a service in any
language meets the system at a mount point. The cost: every DOM access
becomes a cross-process message, which is far too slow for the hot path
(§4.3). It is viable for a `js` command or a Veltro tool, not for
Charon.

### Recommendation

**A, if the spike (§9) shows the compiled tier is within reach of
QuickJS.** It is the only option that is safe for untrusted input,
fast, and consistent with the system. If the spike fails, B′ for
non-browser use and a hard rethink for Charon. B is not recommended under
any outcome.


## 4. Architecture (Option A)

```
   Charon (DOM, CSSOM, events)   js(1) command   Veltro tool   other app
          │ host objects               │              │              │
          └────────────┬───────────────┴──────────────┴──────────────┘
                       ▼
               Js module  (appl/lib/js, module/js.m)
       parse → bytecode → interpreter ──hot──► Dis codegen → verify → load
               runtime: values, shapes, GC roots, built-ins, job queue
                       │
                       ▼
       the realm's namespace (§6): /mnt/web view, storage, granted devices
```

### 4.1 Realms and processes

A **realm** is one global object, with its built-ins and job queue. Each
realm runs on **one Dis thread** and executes to completion, which is
JavaScript's model, so the engine needs no locks on its object graph.
Workers are separate realms on separate threads, communicating by
channel-carried messages; there is no shared memory.

The process structure is the security boundary (§6): the realm thread,
the host objects it calls, and the state those objects mutate all live in
the restricted process group.

### 4.2 The host interface

The host boundary is a module the host implements:

```
Host: module {
    get:       fn(r: ref Realm, o: ref Obj, key: Key): Val;
    set:       fn(r: ref Realm, o: ref Obj, key: Key, v: Val): int;
    has:       fn(r: ref Realm, o: ref Obj, key: Key): int;
    delete:    fn(r: ref Realm, o: ref Obj, key: Key): int;
    keys:      fn(r: ref Realm, o: ref Obj): array of Key;
    call:      fn(r: ref Realm, f: ref Obj, this: Val, args: array of Val): Val;
    construct: fn(r: ref Realm, f: ref Obj, args: array of Val): Val;
};
```

Most DOM properties are plain data, and the binding should not pay a
dynamic dispatch for each one. The host therefore declares **shaped
classes** (Node, Element, CSSStyleDeclaration): fixed slot layouts and
native accessor functions, registered once. The compiler can then inline
cache them exactly as it caches script objects (§5.2). `Host` is the
fallback for truly dynamic objects (named properties, `document.all`).

### 4.3 Where the file interface goes, and where it does not

Every capability the engine *reaches* is a file: network, storage,
devices (§6). The engine's *control* surface is a file server:

```
/mnt/js/
    clone            read: allocates realm N
    N/ctl            write: kill | limit heap 64m | limit cpu 5s | pause | resume
    N/status         read: running|idle|paused|dead, heap, cpu, job counts
    N/console        read: the realm's console output, one line per call
    N/eval           write source, then read the result (a debugging capability)
    N/ns             read: the realm's namespace, as ns(1) prints it
```

`N/eval` is authority: it runs code inside the realm. It is mode 600,
and Charon's server does not export it outside the user's own
namespace.

**The DOM is not served as files.** A page script makes millions of
property accesses; a 9P round-trip for each would be ruinous. The DOM
binding is a direct module interface within one process group. This is
mechanism under a file-shaped policy, not an exception to the principle:
the authority boundary is still the namespace.


## 5. Execution and performance

### 5.1 Values

Dis has no untyped machine word, so NaN-boxing is out. Values are a
`ref` pick ADT (number, string, object, symbol, bigint) with shared
singletons for undefined, null, true and false. Small integers and common
reals are cached to cut allocation. In compiled code, a function whose
locals are type-stable (observed by the interpreter tier) is specialised:
locals become Dis `int` and `real` registers, guarded on entry and at each
call that could change them. A failed guard deoptimises to the
interpreter at that bytecode offset; the interpreter frame is
reconstructed from a side table, the same deoptimisation design V8 and
JSC use.

### 5.2 Property access

Objects carry a **shape** (hidden class): an immutable map from key to
slot, shared by every object built the same way. Each property-access
site has an inline cache. Dis cannot patch code, and does not need to:
the cache is an entry in the compiled module's data (shape, slot),
checked with one pointer compare and refilled on a miss.
Polymorphic sites keep up to four entries, then go megamorphic to a
global lookup cache.

### 5.3 Tiering

1. **Interpreter**: register bytecode, written in Limbo, JIT-compiled
   once with the rest of the engine. It collects type and shape feedback.
2. **Baseline Dis**: per function, after N calls or loop iterations.
   Generic values with inline caches; removes dispatch overhead.
3. **Optimised Dis**: type-specialised (§5.1), with inlining of small
   callees, for the hottest functions.

The compiler emits one Dis module per compilation unit into a
per-realm in-memory file tree and `load`s it. **Spike questions:**
the cost of `load` plus JIT translation per module; whether batching
several functions per module is needed; and how much memory the JIT's
code allocation uses with thousands of small modules.

### 5.4 Memory

Dis frees by reference counting, with a mark-and-sweep pass for cyclic
structures. JavaScript object graphs are pervasively cyclic: every
function's prototype points back to it, and closures capture their
creators. Two consequences, both for the spike to measure:

- Most JavaScript garbage will be collected by the cycle pass, not the
  reference count, so its pause behaviour sets the page's jank.
- Reference-count traffic on every store is a cost V8 does not pay.

If either is bad, the fallback is an engine-managed heap (objects in
arrays, indices not pointers) for JavaScript objects. That is faster for
GC but gives up some of Dis's safety for free; decide only on numbers.

### 5.5 Preemption

The Dis scheduler reschedules at backward branches in both the
interpreter and the JIT (`schedcheck` in `comp-arm64.c`). A tight
JavaScript loop therefore cannot starve emu. Killing a runaway realm is
`kill` on its process group.


## 6. Security: the namespace is the sandbox

### 6.1 The realm's namespace

The host (Charon, the `js` command) builds the realm's process from its
own namespace, Veltro-style: `NEWPGRP`, `FORKNS`, `restrictdir` for each
granted tree, `NEWENV`, `NEWFD` keeping nothing but the host channel,
then `NODEVS`. What a web page's realm sees:

```
/dis/lib/js/...         the engine and built-ins, read-only
/mnt/web/               an origin-scoped web view (§6.2), not the real webfs
/mnt/store/             this origin's storage: cookies, localStorage, IndexedDB
/mnt/perm/              only what the user granted this origin: clipboard,
                        geolocation, camera, notifications. Absent by default.
```

That is all. There is no `/n/local`, `/mnt/llm`, `/mnt/wallet`, `/prog`,
`/net` or other origins' storage, and `NODEVS` stops `#U`, `#p` and `#c`
from being attached to get them back. Charon's own chrome (the URL bar,
other tabs, saved passwords, history) lives in a different process group,
and the page cannot name any of it.

### 6.2 Same-origin as a file server

`/mnt/web` in a realm is an **origin filter** in front of webfs, started
per page with the page's origin as its argument:

- requests are tagged with the page's origin;
- cookies come from and go to that origin's jar in `/mnt/store`, with
  SameSite applied;
- CORS is evaluated in the filter. A cross-origin response a script may
  not read comes back opaque, its body file empty;
- there is no `cookies` file; HttpOnly cookies are never visible to the
  realm;
- Content-Security-Policy `connect-src` becomes the filter's allowlist.

A forgotten check in the engine cannot leak another origin's data,
because that data is not in the realm's namespace. This requires a
change to webfs itself: **per-attach sessions** (an attach name selects
a jar), so that the filter is thin and webfs keeps one implementation.

*As built (originfs(4), 2026-10-10):* the filter is a 9P server the
realm starts while confining itself, in the realm's process group but
its own name space, mounted at the realm's `/mnt/web`. It applies CORS
(preflights included), Opaque Response Blocking for no-cors requests,
the forbidden request headers, and cookie scoping over webfs's one jar
(only the page's host's cookies, never HttpOnly ones). Per-origin jars
in `/mnt/store`, and so webfs's per-attach sessions, are not done:
cookies are scoped, not partitioned. SameSite and CSP are not applied.

### 6.3 Threats and the mechanism that answers each

| Threat | Mechanism | Strength |
|---|---|---|
| Script reads another site's data | origin filter; per-origin `/mnt/store` | structural: not in the namespace |
| Script reads local files or secrets | fork + restrict + `NODEVS` | structural |
| Script uses a device it wasn't granted | `/mnt/perm` holds only grants; revoking means unmounting | structural |
| Engine bug (parser, runtime, built-ins) | Limbo memory safety: a bug is an exception that kills the realm | structural |
| Engine bug in the Dis code generator | a page's engine has no code generator: it is a separate module, loaded only for trusted scripts (`Js->jit`), and not in the page's name space | structural for pages; for trusted scripts, verifier before `load` and differential fuzzing |
| Bug in a host object (Charon's DOM binding) | it runs inside the realm's restricted process group, so it holds only the realm's authority | contained |
| Runaway CPU | preemption (§5.5); `/mnt/js/N/ctl limit cpu`; kill the group | structural |
| Runaway memory | per-realm heap accounting in the engine. **emu has none per process today;** `-pheap` is global | needs work (§10) |
| Cross-origin frames | each frame is its own realm, process group and namespace; `postMessage` is a channel the host mediates | structural |
| Timing side channels (Spectre-class) | coarsened `performance.now()`; no SharedArrayBuffer; one origin per process group | mitigated, never solved |
| Bugs in emu's C code | outside this design; small and stable compared with a JS engine | unchanged |

### 6.4 What a browser cannot easily offer

- **The policy is legible.** `cat /mnt/js/N/ns` shows exactly what a
  page can do. It does not have to be inferred from engine internals.
- **Audit and provenance are free.** The realm's network and storage
  operations are file operations, so they go through the existing audit
  machinery like any other.
- **One sandbox for every untrusted script.** A downloaded script, a
  Veltro tool or a userscript gets the same construction with a different
  grant list.

### 6.5 What the namespace does not cover

Within one realm, what script may do to the DOM is language-level policy:
the host binding enforces it, not the namespace. Same-origin frames share
a realm, as browsers require. The namespace guarantees the blast radius of
a mistake, not the absence of mistakes.


## 7. Event loop

The realm thread's loop is an `alt` over its sources:

```
alt {
    t := <-timers   => run(t.callback)
    r := <-fetches  => resolve(r.promise, r.response)
    e := <-events   => dispatch(e)        # input, from the host
    m := <-messages => deliver(m)         # postMessage, workers
    c := <-control  => obey(c)            # /mnt/js/N/ctl
}
```

After each task the realm drains its microtask queue (promise jobs), then
yields to the host for rendering. A fetch is a thread in the realm's
group that reads the filtered `/mnt/web` and sends its result on
`fetches`; nothing blocks the realm thread.


## 8. Language level, the measured subset, and conformance

### 8.1 What live sites use (measured 2026-10-09)

Thirty sites were loaded in Chromium on minipc with JavaScript on, every
built-in and Web API wrapped in a counting Proxy before any page script
ran, and every script the page ran (inline ones included) saved and
parsed. Bot walls and challenges were excluded (NYT, Stack Overflow,
npm, Reddit, CNN, IMDb), as was one site that never finished loading.
That left 20 sites with scripts, plus two (LWN, Debian) that run none.
The sites were GitHub (home and a repository), BBC News, the Guardian,
English and Thai Wikipedia, Google, YouTube, Amazon, MDN, mozilla.org,
NASA, Python docs, Pantip, Apple, Microsoft, Hacker News, Lazada,
Medium and Booking.

**Syntax.** It cannot be subset: one construct the parser does not know
and that whole script runs nothing. Every site with scripts uses ES2015
syntax (arrows, `let`/`const`, classes, templates, destructuring,
spread). Most use 2017 to 2020: `async`/`await` on 18 of 23,
optional chaining on 17, object spread on 15, `??` on 13. Ten need
ES2022, with class fields and private names on nine. The less common
constructs still appear: generators on 9, direct `eval` on 13, modules
and `import()` on 5, `with` on one. The parser has to accept current
ECMAScript from the first day.

**Built-ins.** 273 distinct built-in methods were called anywhere; 100
of them by half the sites or more. The core is the expected one:
String, Array, Object, RegExp, JSON, Math, Map/Set, WeakMap, Promise,
Date and Symbol, with `Proxy` on 10 of 20 and `Reflect.construct` on
11. Used by two sites or fewer: WeakRef, FinalizationRegistry, and
most of Intl.

**Web APIs.** 1,308 distinct APIs were called anywhere, 163 of them by
half the sites. The head is DOM querying and mutation, events,
attributes and classList, inline style, timers, localStorage and
sessionStorage, cookies, URL and URLSearchParams, fetch and
XMLHttpRequest, history, matchMedia, getComputedStyle,
getBoundingClientRect, requestAnimationFrame and requestIdleCallback,
IntersectionObserver, the Performance timing APIs, and `crypto`. Used
by two sites or fewer: IndexedDB, Web Workers, WebRTC, speech,
notifications, the file system APIs, OffscreenCanvas, Web Animations,
and canvas 2D.

**Coverage.** Each site calls a long tail of its own, so "every API a
site calls" is a poor target: implementing APIs in order of how many
sites use them, the median site has 60% of what it calls after 250 APIs,
83% after 500 and 97% after 1,000. Much of the tail is analytics and
feature detection that fails harmlessly. The measure that matters is
whether the page works, which is the live-site acceptance below.

### 8.2 A minimum viable engine

From the measurements:

- the full current syntax;
- the core built-ins above, plus Proxy and Reflect;
- the head of the Web API list: about 250 DOM, event, storage, network,
  timer and observer APIs;
- the interpreter tier only.

Most page script runs once, at load. The compiled tiers (§5.3) wait
until profiles of real pages show where time goes.

### 8.3 Conformance

Scoreboard: test262 pass count, kept per directory as WPT is for
Charon, run on minipc, with no regressions accepted silently. test262's
feature flags let unimplemented features (Intl, WeakRef, Atomics) be
skipped explicitly rather than counted as failures. Acceptance: the
live-site set Charon already measures, plus pages whose layout depends
on script (GitHub menus, BBC).


## 9. The spike: does Dis go fast enough?

Done on 2026-10-09; the method and every figure are in
[tests/js-spike/README.md](../tests/js-spike/README.md). The decision is
Dis, for the safety reasons above, and the spike says what the VM and
the engine need for it to be fast:

- **Where the JIT is good, the optimised tier is a good target.** On
  arm64 it is level with QuickJS or within 2.5× of it, and faster on
  property access, calls and floating point. On amd64 pure arithmetic
  is 3× faster than QuickJS.
- **The amd64 JIT punts struct copies that hold pointers** (`IMOVMP`),
  calling the interpreter's routine for each one, so a value with any
  pointer in it costs 8× a value without, slower even than
  interpretation. JavaScript copies values at every assignment,
  argument and return.
- **A generic (baseline) tier is 9–39× slower than QuickJS on amd64**,
  3–13× on arm64. Type-specialised code is needed early, not as the
  last phase (§5.3, §11).
- **Strings need the engine's own representation**; Limbo strings used
  directly are 8–40× slower at this work.
- **Generated modules are cheap:** 25–35 µs to load and translate one.
- **The collector is paced by the scheduler, not by allocation:** a
  thread making cyclic garbage outruns it and exhausts the heap.

Those findings come from values that hold Limbo pointers, with
JavaScript's objects left to Dis's collector.  Dis is built that way
for Limbo programs: reference counting so a file or window goes the
moment nothing refers to it, an idle-time collector for the rare cycle
(Limbo makes a cyclic type say so), and a small JIT that punts the
rarer instructions.  JavaScript's heap is nothing like that, which is
why V8 and QuickJS manage their own.

**So the engine has its own heap, and Dis is not changed** (spike2,
2026-10-10):

- **Values** are a tag, a handle and a number, with no pointers, so a
  copy is a plain move.
- **Objects** are rows of the engine's own arrays.
- **Locals** live on the engine's value stack.
- **Collection** is the engine's own mark-and-sweep.

On amd64 the optimised tier is then:

- 1.7–3.2× faster than QuickJS on calls, allocation and floating point;
- level with it on closures;
- 1.7–2.5× off it on polymorphic calls and property access;
- 10× off it on strings, which need their own representation.

Six rounds of half a million cyclic objects take about 165 ms, with
pauses of 5–6 ms.

The baseline tier is 3–11× off, so it emits each operation's common
case in line, and specialised code comes early.  §5.1 and §5.4 are
superseded by this.  One amd64 JIT gap shows: real-to-integer
conversions are punted where arm64 compiles them in line, which is a
small separate fix should profiles of Limbo programs justify it.


## 10. Work this needs elsewhere in the system

- **webfs: per-attach sessions** (one jar per attach name), and the
  origin filter (§6.2).
- **Per-realm memory accounting.** Either the engine counts its own
  allocations against a budget (simple, leaky for host objects), or emu
  accounts heap by process group (exact, a C change). Start with the
  former.
- **A Dis bytecode verifier** for generated modules: a small Limbo pass
  over the instruction stream and type maps. It is useful beyond
  JavaScript, for any other runtime code generator.
- **An in-memory file tree for generated modules** that only the realm
  can see, so `load` has something to read.


## 11. Phases

1. Spike (§9). Decide A versus B′.
2. Parser to an AST for current ECMAScript; the test262 parse tests pass.
3. Interpreter tier and the measured core built-ins (§8.2); the `js`
   command; `/mnt/js`.
4. The realm sandbox: namespace construction, the origin filter, webfs
   sessions. **Charon runs scripts in a realm only from here on, never
   unsandboxed.**
5. The DOM binding in Charon via shaped host classes, for the head of
   the measured Web API list (§8.1); the event loop; retire
   `appl/lib/ecmascript`. This is the minimum viable engine.
6. Baseline Dis tier, verifier, differential fuzzing, when profiles of
   real pages call for them.
7. Optimised tier, guided by the same profiles.


## 12. Decisions needed

1. **A or B′**, pending the spike. B (QuickJS inside emu) is not offered.
2. **Language target**: the current specification for syntax from day
   one; built-ins in test262 order.
3. **Location**: `appl/lib/js`, `module/js.m`, `appl/cmd/js.b`, the
   control server at `/mnt/js`. The namespace sketch (§4.3, §6.1) goes to
   a Jira issue for review, per the project rule.
4. **webfs sessions**: change webfs (preferred), or run one webfs per
   origin.


## 13. Status

### What is built

| File | What it is |
|---|---|
| `appl/lib/js/jslex.b`, `jsparse.b` | Tokens and the grammar, to an ESTree-shaped tree (`module/jsparse.m`), scripts and modules |
| `appl/lib/js/jscheck.b` | The early errors that need the whole tree |
| `appl/lib/js/jsre.b`, `jsrx.b` | Regular expressions: patterns parsed in all three modes, compiled to a backtracking machine |
| `lib/js/unicode` | Unicode 17 property and case data, read when first needed |
| `appl/lib/js/js.b` | The engine: one module made of included fragments; each loaded instance is a realm |
| `jsval.b` | Values (tag, int, real: no Limbo pointers), strings, property keys, shapes, the collector |
| `jsobj.b` | The object internal methods, conversions, comparisons |
| `jsops.b`, `jscomp.b` | Register bytecode and the compiler that makes it |
| `jsvm.b` | The interpreter |
| `jsopc.b` | The opcodes, shared with the compiled tier |
| `jstier.b` | The engine's half of the compiled tier: counting, and running what it made |
| `jsjit.b` (`jsjit.dis`), `jsjit.m`, `jsjitt.b` | The compiled tier, a module of its own, loaded only when an embedder asks (`Js->jit`): a hot function made into a Dis module (`Dis->writeobj`) the JIT compiles.  Never loaded for a page |
| `jsrt.b` | Generators, async functions, promises and jobs, iteration, eval |
| `jsbuiltin.b` and the rest | The built-ins: Object to Date, typed arrays, Proxy, BigInt, iterator helpers, modules, explicit resource management |
| `tests/js/t262.b` | test262, for parsing or (`-r`) running, each test in a fresh realm; `-I` with a page's Intl |
| `tools/jsdiff/` | `jsdiff` and `gen.py`: random programs run by the engine and by node, outputs compared; `t262cmp.py`: test262 beside V8's run, test by test |
| `lib/js/normalize`, `tools/unicode/mknorm.py` | Unicode 17.0's normalization data for String.prototype.normalize, and what makes it from the UCD |
| `tests/js/jsrun.b` | Run scripts in a realm; `$262.disasm(f)` shows a function's bytecode |
| `appl/cmd/js.b` | js(1): files, `-e`, modules, a read-eval-print loop; `-t` timings, `-P` a profile, `-g n` collection stress, `-L n` lazy compilation from n characters |
| `appl/lib/js/jsdom.b` | A web page's realm (`Js->page`): confinement, the DOM's natives over Charon's `Dom->Doc`, the event loop, fetching through webfs |
| `lib/js/dom.js` | The DOM and the window in JavaScript over those natives: nodes, elements and the HTML element classes, events, selectors, forms, style and style sheets, geometry, URL, fetch and XMLHttpRequest (with CORS), timers, storage, cookies, observers, custom elements, import maps |
| `lib/js/canvas.js` | Its part for `<canvas>`, put in at its `// canvas.js` line when it is read: the 2D context and OffscreenCanvas, their calls written as SVG elements and drawn by the browser on bitmaps it keeps (`web/canvas.b`, `readsvg.b`'s `drawon`) |
| `lib/js/worker.js` | Another part, at `// worker.js`: `Worker`, MessagePorts, and what goes between a page's realm and its workers' written as text and made again. A worker is a realm of its own (browser.b's `hworker`): the same engine and scripts, no document, the page's origin's name space, no lock of the session's |
| `lib/js/intl.js` | Intl, run before the DOM prelude: number, date, plural, relative-time and list formats, collation, segmentation; English words, a few locales' separators, no time zone database |
| `appl/lib/web/originfs.b` | originfs(4): the origin filter a page's realm sees as `/mnt/web` |
| `appl/cmd/jsfs.b` | jsfs(4): realms as files at `/mnt/js` (clone, ctl, status, console, eval, profile) |
| `appl/lib/web/browser.b` | Charon's side: a realm per page with scripts, the host functions (layout, selectors, parsing), clicks and form input through the realm, a watchdog |
| `tests/js/jspage.b`, `tests/js/pages/` | A page loaded headlessly with scripts on; `dom.html` checks 188 behaviours, `confine.html` the namespace, `storage.html` what lasts |
| `tests/js_engine_test.b` | The host interface: values, errors, control flow, lazy compilation, jobs, host functions, realms apart; `FastPaths`: the runtime's paths that make no descriptor, list or argument array, against QuickJS's answers |

`appl/lib/ecmascript`, the old interpreter, is retired: Jwin (Acme's and
Xenith's scripted window) uses `Js->deffn` and `Js->callfn`.

The design is §9's: the engine's own heap, Dis and its JIT unchanged.
The interpreter runs script-to-script calls in one loop without Limbo
recursion; a thrown value is a Limbo exception unwound through each
code's handler table; generators and async functions suspend by saving
their registers; the collector runs only at the interpreter's safe
points.

A script of 16K characters or more is compiled lazily, as V8 does it:
the parser keeps a nested function's extent and the names it mentions,
not its body, and the function is parsed and compiled when first
called.  Every name it mentions that is bound outside is taken as
captured.

### Conformance (test262, 2026-12-25)

`tools/ref/test262.py` runs test262 at the commit
`tools/ref/test262-commit` pins, and CI holds it to
`tools/ref/baseline/test262-fails.txt.gz`
(`.github/workflows/test262.yml`).

| tests | passed | failed | skipped |
|---|---|---|---|
| parse `language` | 23461 | 2 | 524 |
| parse `annexB` | 1074 | 0 | 0 |
| run `language` | 18818 (98.6%) | 262 | 4907 |
| run `built-ins` | 17816 (99.4%) | 117 | 6075 |
| run `annexB` | 893 (84.3%) | 167 | 14 |
| run `staging` | 1309 (89.5%) | 153 | 25 |
| run `intl402` | 589 (45.9%) | 695 | 2152 |

- The early-error tests are counted by the parser's run.  With every
  function compiled lazily (`-L 0`) the results are the same.
- `t262 -g 16` runs them with a collection every sixteen allocations,
  which is how the collector's missing roots were found.

Skipped: proposals no browser ships (decorators, import defer and source
phase imports, Temporal, ShadowRealm, the iterator proposals in
progress, await dictionaries, the error stack accessor, immutable array
buffers), Atomics and SharedArrayBuffer, cross-realm tests.

### Conformance against V8 (2026-12-15)

What matters to pages is not a test262 score but where the engine
differs from the engine pages are written against.  Two measures of
that, kept so they can be run again:

- **test262 beside V8.** The whole of test262 (`tc39/test262` at
  e4a5a93b, 2026-12-12: `language`, `built-ins`, `annexB`, `intl402`,
  `staging`, `harness`) run by the engine (`tests/js/t262 -r`, and a
  parse-only run for the negative syntax tests) and by V8 (node 22,
  V8 12.4, through `test262-harness`), compared test by test by
  `tools/jsdiff/t262cmp.py`.  The gap is the tests V8 passes and the
  engine fails; `ahead` the reverse (V8 12.4 lacks some newer
  features the engine has).
- **jsdiff** (`tools/jsdiff/jsdiff`, `gen.py`): random programs
  whose output the standard fixes (built-ins, operators and their
  conversion order, the internal operations a Proxy sees, enumeration
  order, classes and private members, generators, destructuring,
  promise jobs' order, dates, typed arrays, BigInt) run by the engine
  and by node, their output compared.  Error messages, Math's
  approximated functions, local time and locales are left out.

Of the 45,292 tests both engines run (Temporal and the proposals no
browser ships left out), after the fixes below:

| test262 | tests run by both | engine passes | V8 passes | gap (V8 passes, engine fails) | engine ahead |
|---|---|---|---|---|---|
| language | 23,434 | 23,172 | 22,212 | 112 | 1,072 |
| built-ins | 18,036 | 17,941 | 17,048 | 63 | 956 |
| annexB | 1,079 | 912 | 1,038 | 147 | 21 |
| staging | 1,469 | 1,306 | 1,323 | 135 | 118 |
| intl402 (with a page's Intl) | 1,274 | 582 | 1,047 | 479 | 14 |
| total | 45,292 | 43,913 | 42,668 | 936 | 2,181 |

The engine's own runs: language 18,815 passed and 262 failed (was
18,746 and 331 this morning), built-ins 17,749 and 95 (was 17,671 and
173), annexB 905 and 167 (896 and 176), staging 1,299 and 163 (605 and
857: one runaway test, below, left the runner unable to load the
engine for the rest), intl402 with `-I` 582 (25 without).  The parse
runs: language 23,453 of 23,455.  jsdiff: of the last 2,000 programs
32 differed, 28 of them `typeof (document)`, fixed after.

What they found, each fixed with a test in `js_engine_test`'s Jsdiff
(or the test262 directory named):

- **Faults and runaways.** `decodeURIComponent("%E0%A4%A")` read past
  the string: a Limbo exception out of the engine and the realm
  Broken.  A call as an assignment target (`f() = v`, Annex B) sent
  the compiler round two functions for ever until the emulator's
  main pool was gone.  `Iterator.prototype.flatMap` with a mapper
  returning an object with no `next` asked the mapper for ever,
  filling the heap; the cause, an undefined `next` taken for "done"
  everywhere, also made `for-of`, spread, destructuring,
  `Array.from`, `Map`, `Set` and `Object.fromEntries` over such an
  iterator do nothing where they throw TypeError.  test262 has
  none of the first and the third's cause.
- **Resources a page can take from everything else.** The parser, the
  compiler and the pattern parser recurse a level for each level a
  source nests, on Dis stack from the emulator's shared main pool,
  with no bound: 100,000 `(` took 128 MB of it (and the shell running
  the test broke with the pool), a pattern of a million nested groups
  all of 256 MB.  Now 4,000 levels of statements, expressions and
  unary operators and 2,000 of a pattern's groups and classes; past
  that a SyntaxError.  No script of the mirror and no test262 source
  comes near.  `JSON.stringify` and `join` of 100,000 nested arrays
  took 33 and 42 s (the cycle check and the copies are the square of
  the depth); past 10,000 levels each is a RangeError, as V8's stack
  makes it.  A BigInt product or left shift past a million bits is
  refused up front (two 500,000-bit numbers held the realm for
  minutes: the value is kept as decimal digits).
- **Missing.** `String.prototype.normalize` returned its argument; it
  is UAX #15 over `lib/js/normalize` (Unicode 17.0, made by
  `tools/unicode/mknorm.py`), all 20,034 cases of
  `NormalizationTest.txt` in the four forms in 3 s.  An ordinary
  sloppy function had no `caller` or `arguments` (they threw, through
  Function.prototype's %ThrowTypeError%); they are V8's now, so old
  pages' `arguments.callee.caller` works.
- **V8's readings where the standard leaves it open.** `Date.parse`
  read only the ISO format and Date's own strings: `2020/01/05`,
  `01/05/2020`, `2020-01-05 10:20:30`, `+0200`, AM/PM, EST, two-digit
  years were NaN (16 of 42 common strings); it is V8's legacy parser's
  rules now, 5 of 3,000 random date strings differing (minutes of 60
  and 61, which V8 reads inconsistently).  Number's `toString(radix)`
  is V8's algorithm (0 of 17,994 random doubles differ; 594 did), and
  NaN's bytes in a typed array V8's quiet NaN.
- **Order and checks.** A destructuring assignment's property target
  is evaluated before the value is taken (assignment +19, for-of +16);
  `Array.prototype.sort` asked a proxy `has` before each delete; a
  class's name was not bound when its static blocks ran; Map, Set,
  WeakMap and WeakSet methods took any of the four as receiver;
  `JSON.stringify`'s replacer array dropped the key 0 and wrapped
  keys; `typeof (x)` threw for an undeclared x; a word followed by a
  no-break space or other white space past ASCII was taken for a name
  (`typeof\u00a0x` a syntax error); a method's source text began at
  its name, not at `get`, `async` or `*`; `0n << 2n**64n`, `1n **
  huge` and `(-1n) ** huge` were RangeErrors; BigInt `toString(radix)`
  was a digit at a time (a million bits in hex: minutes, 1 s now).

- **V8's own arithmetic.** `Math.pow` (and `**`), `Math.cbrt` and
  `Math.log2` differed from V8 in the last bit for some arguments
  (pow 160, cbrt 231, log2 957 of 3,000 random ones; the other fdlibm
  functions matched).  The engine's integer powers were correctly
  rounded and V8's are not, but pages are written against Chrome, so
  they are V8's now: `jsv8math.b` is a port of V8 12.4's
  `src/base/ieee754.cc` (FreeBSD's msun), 0 of 60,000 random arguments
  differing from node in value.  `10 ** -5` is `0.000009999999999999999`
  here as in Chrome, and 69 of the powers of ten from 1e-308 to 1e308
  are not the decimal's value.  A NaN's bits differ (V8's pow gives
  `7ff4...`, the engine its one NaN), which only a typed array shows.
  Nothing of layout depends on them: CSS is laid out in Limbo.
- **Two found once Math matched.** `(-0) >>> n` was `-0` (ToUint32 kept
  the sign of zero), and a String object of `""` had no own `length`
  key (`Object.getOwnPropertyNames(Object(''))` was empty).  After them
  3,000 random programs differ from node in nothing.

Left as they are, and why:

- **intl402.** With a page's `Intl` (`t262 -I`) 582 of 1,274 pass, V8
  1,047.  `lib/js/intl.js` formats English with a few locales'
  separators and has no locale data: the gap is CLDR's data and the
  option checks, a project of its own.
- **Direct eval and Annex B's block functions** (137 of the Annex B
  gap): functions declared in blocks inside sloppy direct eval code.
  Rare in pages.
- **Cross-realm tests** (`$262.createRealm`, 69 of staging's): the
  runner has no second realm.
- **The JSON.parse source text proposal** (the reviver's third
  argument, shipped in Chrome 114) and resizable ArrayBuffers in array
  iterators: not done.

To run them again:

```sh
git clone --depth 1 https://github.com/tc39/test262 tmp/t262full
for d in language built-ins annexB staging; do
	./emu/Linux/o.emu -c1 -pheap=1024m -pmain=1024m -r$PWD /tests/js/t262.dis -r -f /tmp/r.$d.fail /tmp/t262full/test/$d
	./emu/Linux/o.emu -c1 -pheap=1024m -pmain=1024m -r$PWD /tests/js/t262.dis -f /tmp/p.$d.fail /tmp/t262full/test/$d
done
./emu/Linux/o.emu -c1 -pheap=1024m -r$PWD /tests/js/t262.dis -r -I -f /tmp/r.intl402.fail /tmp/t262full/test/intl402
npm install test262-harness	# V8's run: node's
test262-harness --host-type=node --host-path=$(which node) --test262-dir=tmp/t262full \
	--reporter=json --reporter-keys=file,result,scenario 'test/language/**/*.js' > v8.language.json
tools/jsdiff/t262cmp.py tmp/t262full DIR DIR	# DIR: DIR.fail, p.DIR.fail, v8.DIR.json
tools/jsdiff/jsdiff -n 2000 -s 1	# needs node; tmp/jsdiff keeps the programs that differ
```

### Web pages

A page's realm is a process that confines itself before running
anything: a new process group, a namespace of only its grants (webfs,
`/lib/js`, a `file:` page's own directory, its origin's store), no
descriptors but standard error, no devices.  `tests/js/pages/confine.html` checks that it can
read nothing else.  The document is Charon's own `Dom->Doc`, shared;
each task holds the session's lock, and the page is laid out again
before the lock is let go.  A script that runs 30 seconds is stopped.

localStorage lasts, in the origin's directory under the user's
`lib/charon/store`; `document.cookie` reads and writes webfs's jar, as
RFC 6265 filters it.  A cross-origin fetch is CORS's: the page's Origin
sent, a preflight when it is needed, the response readable only when the
server allows it, no-cors responses opaque.

The realm's `/mnt/web` is originfs(4), not webfs: CORS, Opaque Response
Blocking, cookie scoping and the forbidden headers are enforced outside
the realm (§6.2); `tests/host/originfs_test.sh` checks them, directly
and from a page.

Shadow DOM is rendered (2026-10-10).  The document keeps its shadow
roots; `Dom->flat` makes the flat tree (a host's children are its shadow
root's, a slot's its assigned light nodes or its fallback) as index
arrays once a pass, and style walks it for inheritance and layout boxes
it, while selectors match in each tree's own structure.  A shadow tree's
rules are the user agent's and its own (`<style>` elements, then adopted
sheets), the document's do not reach in; `:host`, `:host()` and
`::slotted()` apply below the document's rules, as an inner context's
do.  Events cross the boundary with retargeting; slots have
`assignedNodes`, `assignedElements`, `assignedSlot` and `slotchange`;
declarative shadow roots are attached when the page is parsed.  A
document without shadow roots builds no flat tree: restyle and relayout
of Wikipedia, the Python docs, BBC and GitHub measure the same as before
within the noise.  Reddit, built of web components, went from 9 lines of
text to its whole feed.  Style sheets a script adds or changes now apply
(they were read once, at load).

Gaps, in order: cookies scoped but not partitioned, no SameSite or CSP;
Web Workers (MSN needs them); a shadow tree's linked sheets and
`:host-context`; inline elements' getBoundingClientRect (empty: their
geometry is in the line fragments); POST forms from script; no canvas or
media.

Measured on nineteen large sites (2026-10-10): GitHub, YouTube,
Wikipedia, Google, Amazon, MDN, Mozilla, NASA, the Python docs, Pantip,
Hacker News, Lazada, Medium, Booking, BBC and Apple run their scripts
with no error of ours; Microsoft's one error is its own (raw newlines in
a JSON attribute).

### Speed

The interpreter is 10-50x slower than QuickJS on the spike's benchmarks
(calls are the worst).  That is what §9 predicted for an interpreter.

**The compiled tier (phase 6, begun 2026-10-10).**  A function that has
looped a thousand times is translated to a Dis module of its own
(`Dis->writeobj`, written to `/tmp` and loaded), which the JIT compiles like any Limbo
module.  Its `run(st, pc)` enters at any operation through a case on
pc and runs in line: constants and moves, number arithmetic and
comparisons (NaN tested before an ordered branch), `%` and the bitwise
operators on 32-bit integers, increments, `===`, branches on booleans,
property reads and writes on an inline cache's hit, array elements, and
closure variables.  At anything else, or operands of another type, it
returns that operation's pc and the interpreter does it.  Compiled code
so never throws, allocates, calls or changes frames, and nothing else in
the engine knows of it.  test262 run with every function compiled at
once (`-J 0`) passes exactly what the interpreter passes.

**It is for trusted scripts only, and is not in the engine a page gets
(December 2026).**  Making Dis code from a script puts the code
generator in the trusted base: a mistake in it is not an exception in a
Limbo program but an instruction the VM runs, and the verifier is the
engine checking itself.  That is a fair trade for a script the user
runs as they would run a Limbo program (`js -J n`, an application's
own scripts through `Js->jit`), and not for a page's.  It also gave
pages nothing: their time is in starting, not in hot arithmetic.  So:

- The generator and verifier are a module of their own, `Jsjit`
  (`jsjit.dis`).  `js.dis` has none of that code and does not load
  `Dis`; it has `jstier.b`, which counts, gives the tier a function's
  operations and constants (`Jitfn`: nothing else of the engine is the
  tier's to read), and runs what comes back.
- It is loaded only after the embedder calls `Js->jit(n)` with n >= 0.
  Nothing in the environment turns it on (`/env/jsjit` is gone), and no
  script can.
- An engine with a DOM (`jsdom.b`) calls `jitnever()` first: `Js->jit`
  then does nothing.  The page's name space has no `/dis` to load the
  tier from, and no longer has the in-memory `/tmp` that was there only
  for the modules it wrote.
- `tests/host/js_notier_test.sh` holds each of those.

Known issue, from when it could be turned on for pages: reddit.com's
scripts corrupted the heap in about one run in five (amd64,
2026-10-12).  Not found; it is one more reason pages do not have it.

| Loop (Apple M-series, arm64 JIT) | interpreted | compiled |
|---|---|---|
| counter, multiply, add (3,000,000) | 469 ms | 38 ms |
| object property read and write (1,000,000) | 215 ms | 50 ms |
| array elements (300,000) | 73 ms | 14 ms |
| closure variable (1,000,000) | 144 ms | 15 ms |
| `%` and `===` (300,000) | 109 ms | 9 ms |

**Verifier and fuzzing.**  Each module made is checked before it is
loaded: a forward data flow over its instructions keeps what each frame
slot holds, and every instruction must be one the generator makes with
operands of the kinds it takes (addresses only of an engine array's
element, made by INDX, which Dis bounds-checks, or of the frame's
registers below their count; st's fields as their types; jumps within
the code).  A module refused is not loaded.  A test spoils modules four
ways and checks each is refused.  The verifier earned its place at once:
in a test262 run it refused 920 modules, all from a generator whose
operations runto() patches while its parameters run, which the compiler
had walked out of step; that is fixed.  `tests/js/jsfuzz` makes random
programs over what compiled code has in line and what makes it leave,
runs each interpreted and compiled, and compares: 20,000 programs, no
difference; a subtraction made an addition in the compiler shows in 5
programs of 500.  Its first run also found a Limbo compiler bug: an
inlined call's temporary argument freed before its element was read,
corrupting the heap under `-c0` too (fixed in PR #830).  Running more
programs per process then found the emulator abandoning to the
collector everything more than 64 levels into a structure whose last
reference dropped, so each realm made and shut down kept most of its
heap until the emulator idled (fixed in PR #829).

Calls from compiled code were the next thing.  Making one through the
engine's callv, which runs the callee in a loop of its own, was tried
and is slower than leaving the call to the interpreter, whose calls push
a frame (a million calls in a loop: 305 ms interpreted with the loop
compiled around them, 467 ms called from compiled code).  Pushing frames
as the interpreter does was tried too: compiled code asked the engine
(through a function reference) to push the callee's frame, called the
callee's compiled run directly, and its return asked the engine to pop
the frame.  It is correct, and still slower, 357 ms against 245
interpreted, as each call is three calls between Dis modules, which cost
more on this VM than the interpreter's own call.  A compiled call has to
stay inside one module.

So a small function is compiled into its caller, in line.  The
interpreter notes at each call site of a function not yet compiled what
it called there (Code.calltarget).  A call whose function calls nothing,
has at most 256 operations all compiled, and is not a generator, async
or a class constructor, gets that function's code at the call: guarded
by the function being the same object (else the interpreter makes the
call), the arguments moved into registers of the callee's own (st.inl),
this given as the call would give it (an object as it is; anything else
in sloppy code is the interpreter's), its constants put in line, its
property reads and writes on its own inline caches, and its return a
move to the call's register.  Where the callee meets an operation or an
operand compiled code does not have, jitrun gives it the frame the call
would have made, with its registers, and the interpreter goes on in the
callee at that operation.  So inlined code still never throws or calls.

| Loop of 1,000,000 calls (arm64 JIT) | interpreted | compiled |
|---|---|---|
| `f(a, b) { return a + b; }` | 291 ms | 86 ms |

The fuzzer's programs now call functions and methods with arguments of
every kind, and use this in sloppy code; it is compiled after two
iterations, so the interpreter has seen the calls first.  Faults planted
in the inlining (an argument lost when the callee is given its frame,
the sloppy-this guard left out, every site using one function's inline
caches) each show as differences.

Profiles of real pages (prof(1) around `jspage -k`) moved work into the
interpreter too: a shape's many transitions are hashed (objects used as
maps: 216 ms to 33), adding a property is cached at the site with the
prototypes' shapes, a property found on a prototype is cached likewise,
`new` pushes a frame instead of running a nested loop (a loop making
objects by a method: 565 ms to 250), for-of over an array makes no
result objects, and a plain descriptor is read from its shape.  Google
Tag Manager's scripts on NASA's page ran 10.6 s and 7.0 s under the
profiler before, 1.6 s and 2.5 s after.

Compiling a 430 KB bundle takes 100 ms; parsing it 200 ms.  Lazy
compilation took YouTube's 10.9 MB of script from 6.8 s to parse and
980 MB to 3.7 s and 252 MB, and the whole page from 1.4 GB to 387 MB.

### Pages: where the time went (2026-10-11)

Timing whole pages (`jspage -q`, with scripts off and on; `/env/jstime`
has a page's realm say where its time went, `/env/pagetime` Charon's
phases) showed most of a slow page's time outside the engine, in the
browser's handling of what scripts do.  In order of what they cost:

| Fix | Measured |
|---|---|
| `style->match` made a matcher, with caches the length of the document, for every element a querySelectorAll asked of | GitHub: 711 queries, 18.7 s → 911 queries, 160 ms |
| A box laid out again in one layout with the same inputs is not laid out again (flex items were laid out several times, multiplied by nesting) | GitHub repository page layout 8.9 s → 2.2 s; 90 pages render to the same pixels |
| getComputedStyle computes one element from its ancestors, not the document | Apple: 155 calls, 8.5 s → 123 ms |
| A script's changes restyle the subtrees they can affect (`Doc.changed`, `style->restyle`), checked element by element against a whole restyle (`/env/stylecheck`) on nine sites | Apple's 34 restylings 8.5 s → 3.5 s |
| Rule index takes only an element's own keys and indexes attribute selectors; compounds' tag, id and class bits test an ancestor before it is tried; custom properties in one table | GitHub's styling 870 ms → 315 ms |
| A module's imports fetched together, scanned for from its source as it comes | GitHub's 80 module scripts no longer fetched one at a time inside a task |
| Lazy compilation from 16 KB (was 512 KB); a lazily compiled function passes over its own functions' bodies (parsed once already) rather than parsing them again | Lazada's 7,400 lazy compiles 3.1 s → 1.3 s |
| A realm frees itself when it ends: compiled-tier state, lazy functions' compile records and page realms' loaders were cycles only the collector freed | 3.4 MB per compiling realm kept until the emulator idled |
| Emulator: a slice ended on every call between modules after a punted return (stale `R.t`, PR #831); `destroy` abandoned deep structures to the collector (PR #829); `up` a thread-local variable | 2.6 s → 0.6 s on one benchmark; per-realm leak gone; 8% on allocation-heavy code |

GitHub's home page was shown in 44–69 s with scripts on, its scripts
busy for 23.5 s; now 12–14 s and 2–5 s (the rest is the network and
Charon's own layout).  What remains, largest first: geometry queries
after a change still lay the page out again whole (no incremental
layout); parsing big bundles (1–2.5 s on BBC, YouTube, NASA); running
code that runs once (the compiled tier is for loops); and a realm's
heap, 300–500 MB on the heaviest pages, mostly compile-time structures
and many small allocations.

### Toolchain bugs found on the way

- `libmath/dtoa.c` (every Limbo string-to-real conversion) does not
  return, or returns a wrong value, for some subnormal inputs
  (`2.5e-310`, `4.94e-324`, `1e-320`), outside the emulator too.
- The Limbo compiler folded `x - x` to 0 and `x == x`, `x != x`,
  `x <= x`, `x >= x` to constants for reals, and made a branch on an
  ordered real comparison by inverting it (`if(a < b)` as `bgef a, b`
  to the else), all wrong when a value is NaN or infinite: `if(nan <
  1.0)` was taken, and V8's `y - y` (its NaN in pow) came out 0.  Fixed
  in both compilers: `folds` leaves reals alone, and `bcom` branches on
  the comparison over a jump (`tests/limbo_fold_test.b`, RealSelf).
  The engine's `math->isnan` tests before ordered comparisons stay.
- The Limbo compiler's inliner writes a small function's result into
  the destination while building it, so `v = f(v)` can read a field it
  has already written; and it freed a temporary argument before the
  element taken from it was read.  Such functions in the engine have a
  local, which stops inlining.  Both are fixed in PR #830; the locals
  can go once it is merged.
- `destroy()` abandoned a structure's blocks past 64 levels to the
  collector, which a busy VM runs seldom: a realm made and dropped in a
  loop kept most of its heap.  Fixed in PR #829.
- A module implementing two interfaces (`implement A, B`) breaks its
  function references (`invalid mframe`), so the page interface is part
  of `Js`.
- Dis strings hold 16-bit characters (`Rune` is `ushort`, whatever
  `Runemax` says), so a character past the BMP assigned into one is
  cut to 16 bits; the engine keeps UTF-16 as it is.
- emu faults in `poolfree` after an allocation the arena refuses (seen
  once, under collection stress).
- `sprint`'s precision is capped at 20, so `%.*f` cannot format
  `toFixed(100)`; the engine formats exact decimals itself.
- emu with the JIT corrupted its heap loading a page that opens many TLS
  connections at once (a loopback copy of BBC's front page: three runs
  in four, within seconds, with scripts off as well as on).  Found and
  fixed (libinterp/xec.c): xec() released a compiled module's pending
  Modlink before loading the next Prog's registers, and when that
  release closed a file it released the VM, which saved the previous
  Prog's registers as the next one's: two Progs on one stack.  Only
  compiled modules defer the release, so `-c1` only, on every JIT
  (verified on arm64; amd64 has the same code).  Reproducer after: 8 of
  8 clean; tests/jit_unload_test.b has a deterministic case.  It is not
  the GoDis gate's flake, which faults under `-c0` too.


### Where the time goes (December 2026, amd64, `-c1`, compiled tier off)

Measured on one x86-64 host with a sampler on the emulator, Limbo's
`prof`, and Limbo microbenchmarks; workloads are the spike's loops, a
page-shaped script written for the purpose (building and walking trees
of objects, collections, text, JSON, classes and closures) and lodash
and marked run from their distributed files.  QuickJS (2025-09-13)
built on the same host is the comparison: it is an interpreter with no
code generation, as this one is with the compiled tier off.

| ms | before | after | QuickJS |
|---|---|---|---|
| spike: prop | 1805 | 1074 | 246 |
| spike: call | 2223 | 1735 | 197 |
| spike: closure | 1462 | 1072 | 156 |
| spike: alloc | 958 | 728 | 366 |
| spike: poly | 3864 | 2428 | 176 |
| spike: string | 609 | 436 | 107 |
| spike: float | 789 | 451 | 138 |
| page-shaped script, total | 9014 | 6237 | 957 |

"After" is four changes, none of them in the engine's design:

- **amd64 JIT: `movm` of 8 to 64 bytes.**  It was REP MOVSB, whose
  start-up cost is tens of cycles whatever the length, and a load of
  what it has just stored waits for the store.  A `V` is 24 bytes and
  the interpreter copies one in nearly every operation: 17 ns a copy,
  1.1 ns as three loads and stores.  arm64 and riscv64 already copied
  by words.
- **amd64 JIT: a stale `R.t`.**  An `mcall` whose index is not a
  constant (a call through a function reference: every native function
  the engine calls) is left to the VM's C, which sets `R.t` to 1.  The
  instructions amd64 leaves to C with `TCHECK` (string slices and
  conversions among them) return to the scheduler if `R.t` is set
  afterwards, and none of them clears it first.  So a Prog gave up its
  time slice at the first such instruction after each such call: the
  scheduler went round 3.5 million times a second under the tree
  workload, against 29 thousand for a plain loop, each round with a
  `gettimeofday` and a share of a collector pass.  `punt()` now clears
  `R.t` before a call it will test it after.  arm64 and riscv64 test it
  only after instructions that set it.
- **`isnan`** was `math->isnan`, a call out of the module (12 ns); a
  copy compared with its original is not folded by the compiler and is
  one instruction.
- **The loop's look for compiled code** at every operation is behind a
  flag that is set when the first function is compiled.

`tests/jit_movm_test.b` holds the first two.

What is left, by samples of the emulator after those changes:

| | compiled Limbo (the engine) | Limbo heap: allocate and free | other C |
|---|---|---|---|
| trees of objects | 62% | 35% | 3% |
| collections | 79% | 14% | 7% |
| text | 79% | 17% | 4% |
| JSON | 36% | 34% | 30% |
| classes, closures | 84% | 7% | 9% |
| lodash | 84% | 8% | 8% |

Within the engine the profile is flat: `loop` has 54% of the Limbo
time (most of it in its cases for calls, returns and the operations
that go into the runtime, not in the simple ones: see 3 below) and no
line of it more than 5%; `setupframe` 5%, `callv` 2%, then
property lookup and string hashing.  There is no hot spot left to fix.
The cost is the number of Dis instructions an operation takes and what
the template JIT makes of each: a register move
(`vs[base+ops[pc+1]] = vs[base+ops[pc+2]]`) is 15 Dis instructions and
7 more to get to it, 3.8 ns; QuickJS does the same in under 1.  Other
costs measured (ns): an `array[4] of V` allocated and freed 40, a `ref`
adt 62, a call through `ref fn` 11, a Limbo call 6, a store of an adt
with pointers in it (the `Frame` pushed at each call: `movmp`, left to
C) 23, a string slice 52.

So the interpreter is within a factor of 5 to 10 of a C interpreter and
by estimate (not measured) stays within a factor of about 4 whatever is
done to it in Limbo.
The ways past that, in the order they would be tried:

1. **The Limbo heap's allocator: tried, and not worth it.**  The guess
   was that a free list by size in front of the pool would take most
   of the allocation time away.  It does not.  Counted by instruction
   (callgrind, `-c0`, 300,000 arrays of four `V` made and dropped), an
   array's allocation and release is about 400 instructions of C, of
   which the pool's tree is 50: the rest is `destroy`, `destroyh` and
   `freearray` (about 180 with what they call), `nheap`, `newa` and
   `initarray`, the pool's lock taken twice, the consistency checks and
   the record of who freed a block.  Quick lists by size in
   `emu/port/alloc.c` (blocks to 2K kept unjoined, flushed to the tree
   before an arena grows) took the 50 away and changed no time that
   could be measured.  The same idea inside the engine (a swept
   object's slot array kept with its row for the row's next object)
   was slower by a tenth: rows are reused for objects of any kind, so
   the array seldom fits, and handing it on costs two pointer moves an
   object.  Neither is in the tree.  What would count is a short path
   through `heap.c` itself for a small block with no pointers, which
   gives up some of those checks; at best it halves allocation, which
   is a sixth off the tree workload and a few percent off the rest.
2. **The Dis JITs.**  They keep nothing in a register from one
   instruction to the next, check an array's bounds and nil at each
   index, and leave `movmp`, `slicec` and the string operations to C.
   Holding the loop's `vs`, `ops`, `base` and `pc` in registers is not
   something a template JIT can do, but in-line `movmp` and cheaper
   index sequences are; they help all Limbo.  Three JITs to change and
   to fuzz (`tools/disfuzz`).
3. **The engine's inner loop as a built-in module in C: tried, and
   taken out.**  `$Jskern` (500 lines of C in `libinterp`, commit
   `c7cc8cca`) ran the operations that touch only values, registers,
   environments' slots and inline caches that hit (moves, constants,
   number arithmetic and comparisons, branches, property and element
   reads and writes) on the engine's own arrays, every index checked,
   and returned the pc of the first operation it had no case for.  It
   was an experiment on one branch: off unless `/env/jskern` existed,
   in the Linux emulator only, never in a release, and used only for
   the table below.  It is gone from the tree because it answers loops
   and not pages, and because it was C in the emulator reading bytecode
   made from a page's script: its safety was its own checks, not the
   Dis VM's.  What it measured stays.

   | ms (best of 2 to 4, same host and hour) | off | on | QuickJS |
   |---|---|---|---|
   | spike: prop | 1442 | 243 | 277 |
   | spike: float | 565 | 121 | 169 |
   | spike: poly | 3094 | 2477 | 233 |
   | spike: call | 1951 | 2161 | 233 |
   | spike: closure | 1636 | 1505 | 155 |
   | spike: alloc | 866 | 913 | 430 |
   | spike: string | 569 | 586 | 104 |
   | page-shaped script, total | 8606 | 8626 | 985 |

   A loop that stays in the kernel ran at QuickJS's speed (5 to 6
   times faster than interpreted in Limbo).  The page-shaped script
   does not move, and the reason corrects what is said above about the
   loop: that script executes only about 45 million operations in 8.5
   seconds.  Some 33 million of them are the kernel's kind and cost
   about 6% of the time between them; the other 12 million (calls,
   returns, property reads the own-shape cache misses, comparisons and
   additions of strings, allocations, calls of built-ins) average 650
   ns each.  The time on a page is in the runtime behind those
   operations (`callv`, `setupframe`, `getownprop`, `slotof`,
   `ownkeys`, `addprop`, `argsobject`, the built-ins, the heap), not in
   dispatch, and it is spread flat across it.  Moving calls and returns
   into the kernel (the second stage that was planned) would have taken the
   `call` and `closure` rows down and perhaps a tenth off a page; the
   rest is the 30,000 lines of runtime, and moving that to C is
   writing QuickJS.  Checked with the kernel on: `js_engine_test`, and
   1,500 of `jsfuzz -p`'s programs giving the same output off and on.
4. **The compiled tier** (§5) is what goes past an interpreter, and it
   is code generated at run time from a script, which is why a page
   cannot have it: it is a module the engine loads for trusted scripts
   only (above, "It is for trusted scripts only").

### Where a page's time was: the heap, by way of the runtime

Samples of the emulator's program counter under `-c1` (a `SIGPROF`
timer, each sample set against the JIT's map of Dis instructions to
code and the engine's `.sbl`, so a sample names a source line and a Dis
operation; C by `addr2line`) put the page-shaped script at 57% compiled
engine, 37% C.  The C was nearly all the Limbo heap: `poolfree`,
`pooladd`, `dopoolalloc`, `destroy`, and 8% of the whole run in `_tas`,
the pool's lock, taken once to allocate and once to free.  Counted, the
script made some 13 million heap allocations for its 45 million
operations.  Counted again by the engine line that asked (the
interpreter's `R.PC` at `dopoolalloc`, with the line that called it),
five things made two thirds of them, and none is an object a script
asked for:

| allocations (of some 13M) | made by | now |
|---|---|---|
| 2.3M `ref Desc` | `getown`, asked only "is it there" or "is it enumerable" (for-in, `Object.keys`, `JSON.stringify`, `has`, `delete`), and by `get`/`set` on any object not plain (a function, a regular expression, a date, `arguments`) | `ownattrs`, `ownenum`: the answer from the shape, no descriptor; `get` and `set` take the shape's slot for every kind that keeps its properties as a plain object does |
| 3.1M list cells and arrays | `ownkeys`: a list of the keys, reversed into a second list, copied to an array, through two more arrays | counted and written once into the array returned, when no index key is among the named ones |
| 1.0M `array of V` | a native's callback (`sort`'s comparison, `forEach`, `map`, `replace`): `call(f, this, array[] of {x, y})` | `call1` to `call4` push the arguments |
| 0.9M list cells | for-in's `seen` list (and a search of it for every key) | the earlier objects' key arrays are searched; the first object's keys need no search |
| 1.0M strings | a fraction's string: `%.*e` at 1, 2, ... digits until one reads back, each parsed | fifteen digits first (a decimal of fifteen digits or fewer comes back from its nearest real unchanged, so those are the fewest, trailing zeros off), then sixteen and seventeen; not for a denormal |

and smaller ones: `JSON.stringify` kept each member's text in a list
and joined it (now appended to one string); `createdata` on an array (a
`map`'s or `filter`'s result) went through `defineown` and two
descriptors an element (now `addelem`, for an extensible array with
writable length and no index properties in its shape); `strindex` made
a slice of the subject at every position to compare it.  The script now
makes under 5 million.

The other change is the inline cache's test.  `code.ics[ic] ==
oshape[o.x] && code.icgen[ic] == oshape[o.x].gen` reads a `ref Shape`
out of an array twice, and each read is a counted reference taken and
dropped: four pointer moves, each two calls in compiled code, for a
property read that hits.  A shape that never changes now has a number
(`Shape.id`; 0 for one an object owns and changes in place), each
object's is kept beside its shape (`ostamp`), and a site keeps the id
it cached (`Code.icst`, -1 for none): the test is one integer compare,
and the old one stands behind it for owned shapes.

| ms, median of 5 to 7 interleaved runs | before | after | | QuickJS |
|---|---|---|---|---|
| page-shaped script: trees of objects | 2184 | 1772 | 1.23 | 305 |
| collections | 3355 | 2516 | 1.33 | 370 |
| text | 849 | 712 | 1.19 | 63 |
| JSON | 1298 | 786 | 1.65 | 146 |
| classes, closures | 1324 | 1162 | 1.14 | 201 |
| total | 8927 | 6991 | 1.28 | 1085 |
| spike: prop | 1378 | 1148 | 1.20 | 277 |
| spike: string | 657 | 552 | 1.19 | 104 |
| spike: call, closure, alloc, poly, float | | | 0.95 to 1.04 | |

The host's clock is noisy at this scale, so the script was also counted
by instruction (callgrind, `--smc-check=all`, `-c1`): 51.1 thousand
million before, 39.8 after, 22% fewer.  Checked: `js_engine_test`
(its `FastPaths` holds each path to QuickJS's answer), `js_dom_test`,
2,400 `jsfuzz` programs, 1,500 more giving the same output from the
engine before and after, and 8,716 test262 tests of the directories
these paths serve (`Object`, `Array.prototype`, `JSON`, `Number`,
`Reflect`, `Map`, `Set`, for-in, the arguments object, `indexOf`,
`split`, `replace`, `exec`): 8,670 pass before and after, the same 46
failing.

**The Dis JIT (way 2 above), tried on amd64 and not kept.**  By the
same samples the compiled engine's time is in `indx` (8%), `movm` (7%),
`indl`, `movw`, and pointer moves with their two macros (14% before
the change above, 9% after).  Two things were tried.  A pointer move
compiled in line (the count, the collector's colour test and the
release of the old value, with the macros called only to recolour and
to free) passed the JIT's tests and 150 `disfuzz` programs, and took
0.7% off the instruction count and nothing a clock could show: the
calls it removes are predicted, and what a pointer move costs is the
write to the cell's header.  A `case` with close values compiled as a
jump through a table found nothing to do: `limbo` already makes the
loop's dispatch a `goto` table, and the largest dense `case` left in
the engine has seven arms.  `indx` is nine instructions, two of them
loads of the array's type and its element size that only the compiler
of the Limbo could remove.  The template JIT is not where a page's
time is.

**A second pass over what still allocated.**  Counted again by line
after the changes above, the page workload made under five million
allocations, and a fifth of those were still the runtime's own.
A number's text is read without `strtod` when it is a sign, digits
and a point with at most fifteen digits in all: the digits make an
integer a real holds exactly, and one divide by a power of ten that
is exact too gives the nearest real (`decimal`, jsval.b).  That path
keeps the sign of zero, so `JSON.parse("-0")` is -0, as the standard
has it; it was 0.  `JSON.stringify` and `for`-`in` use the array of
keys `ownkeys` made, in place, and copy it only when a key is left
out or a prototype adds one.  A call's `arguments` adopts the array
of values the frame already made (`arrayown`), `sort` gathers its
values on the VM's stack and not in a list, and `exec` keeps the
reference to itself that it compared against at every call, which
Limbo made anew each time.  The workload makes three to four million
allocations and is 3 to 8% faster by part than after the first pass
(JSON and text most), within what the host's clock can show; the
test262 subset passes one more, 8,671.  What allocates now is what
the program asked for: strings joined, objects and their slots, the
arrays of keys, numbers made text.

What is left of the heap's share is the pool itself, and its lock is
not worth taking away.  The lock is there because a kernel process may
free into the Dis heap while the VM runs; an emulator built with no
lock at all on the heap pool (unsound, for the measurement only) ran
the page workload 1 to 4% faster by medians and 1 to 2% by the best
of seven runs each, now that the workload allocates a quarter of what
it did.  Proving that nothing frees from outside the VM, in every
device and on every host, is not a trade for that.


### Where real pages' time is: starting, not running

Seventeen pages of the corpus (`tools/ref/corpus/pages`: Python's
docs, Rust's book and standard library, ECMA-262, Bootstrap's site)
loaded in a browsing session (`tests/js/jspage`) with scripts on and
off, the realm's own account taken after every task (`/env/jstime`
set to 0: its value is the interval between reports, in ms).  The
pages were shown in 14.4 s in all with scripts off and 19.0 s with
them on.  What the realms spent, 11.4 s in all:

| | ms | share |
|---|---|---|
| the prelude (`lib/js/dom.js`, `intl.js`), every page | 3,742 | 33% |
| the pages' scripts run | 2,364 | 21% |
| boxes and computed styles asked for by scripts (layout) | 1,512 | 13% |
| tasks after the scripts (handlers, timers) | 1,363 | 12% |
| parsing the pages' scripts | 1,074 | 9% |
| compiling functions at their first call | 1,056 | 9% |
| compiling scripts | 215 | 2% |

The prelude is about 200 ms on every page that has a script, whatever
the script: 115 ms parsing its 247,000 characters (two megabytes a
second), 25 compiling, 60 running it.  On eleven of the seventeen it
is more than everything the page's own scripts did.  Parsing and
compiling, the prelude's and the pages', are half the engine's time
on these pages; running scripts, with their later tasks, is a third,
and the layout they ask for an eighth.  The loop that the work above
made faster is not where a documentation page waits.

Sampled by program counter over the whole load (the emulator's CPU
time, by Dis module), the engine's modules are 2 to 13% of a page and
C is 42 to 60%: the heap's allocator and releases 11 to 20%, its lock
3 to 8%, the collector 8 to 30% (much of it run while the VM waits
for the network, which costs no one time).  Layout is up to 19%.
A page is every module's allocations, not the engine's.

**Script-heavy sites people read.**  Twenty-one live sites through a
caching mirror (`tools/ref/mirror.py --scripts`, with the hosts that scripts
name rewritten too, so their chunks load): BBC News, Wikipedia,
react.dev, YouTube, the Guardian, MDN, CNN, Hacker News, NASA,
weather.com, ESPN, LinkedIn, x.com, Instagram, Twitch, Walmart,
Target, Apple, Microsoft, Ars Technica, the Verge.  They send 41
million characters of script, up to 6 million a page.  Shown in 38 s
in all with scripts off and 69 s with them on; the realms spent 75 s
(the time is the clock's, shared with the page's loading and layout,
so each figure is larger than it would be alone):

| | ms | share |
|---|---|---|
| parsing the pages' scripts | 23,472 | 31% |
| the pages' scripts run | 12,653 | 17% |
| the prelude | 12,038 | 16% |
| tasks after the scripts (handlers, timers, modules) | 11,673 | 15% |
| compiling functions at their first call | 7,742 | 10% |
| compiling scripts | 4,257 | 6% |
| boxes and computed styles asked for by scripts | 3,162 | 4% |

Parsing is the first cost on fourteen of the twenty-one, at 1.8
million characters a second: x.com's 2.9 million characters took 2.7 s
to parse and 0.03 s to run, Instagram's 6.2 million 3.1 s and 0.5 s.
Parsing, compiling and the prelude are 63% of the engine's time on
these sites; running, with the later tasks, 32%.  Some of these pages'
scripts stop early for want of something (`Path2D`; a mirrored JSONP
answer; React's hydration error 418 on react.dev), so what they would
run if they went on is not counted; what they parse is.

What this says to do, in order: make the parser faster, and have it
pass over the body of a function that is not called (most of what a
site sends never is) until it is; keep the prelude from being parsed
and compiled again for every page; then the first-call compiles.
### Parsing: a function's body is passed over until it is called

Done first, as the table said.  Three changes, measured on twelve
scripts those sites send (11.4 million characters; `tests/js/jsp -t`)
and on the sites again.

**An escape in a string no longer copies it.**  A Limbo string passed
to a function has two references, so appending to it there copies it:
the lexer's helper that appended one character to a literal copied the
literal at each escape, and a 300,000-character string of `\uXXXX`
was quadratic.  The appends are written where the string is.

**A body is passed over from its characters** (`Lex.skim`,
`appl/lib/js/jslex.b`).  In a source of 16,000 characters or more, a
function that is not called where it is written (the character before
it is not `(` or `!`) is not parsed: its body is read once for its
end, the names it mentions, whether it says `this`, `arguments`,
`super` or `new.target`, and a `"use strict"`, with no tokens and no
tree.  That is what the compiler needs of a function it has not been
asked to compile (which variables of the scopes outside the body
holds on to).  At the first call the body is parsed as it always was.
The pass keeps a stack of what each open bracket is (a block, a
function's body, an object, a class, a parenthesis, a template's hole)
and whether a value or an operator is expected, which is enough to
tell a regular expression from a division and a block from an object;
where it cannot be sure it says so, and the body is parsed.  It
refuses a body with a direct `eval` (`eval(` and nothing else: `(0,
eval)(s)` and `x.eval(s)` see no local), and the parser's own rule is
now the same, so one such call no longer makes a whole bundle eager.

What changes for a script: a syntax error inside a body that is passed
over is reported when the function is first called, as a SyntaxError
thrown there, and not when the script loads (V8 and JavaScriptCore
report it at load: they check the syntax as they pass over).  An error
outside any such body is found as before, and a script that fails to
parse is parsed again with nothing passed over, so the error reported
for it is the full parser's.  Scripts under 16,000 characters, which
is every test262 test, are parsed whole.  `js->skim(0)` turns it off;
`js->skim(2)` parses each body anyway and compares what the pass found
with what the parse found (`jsp -k`): over the twelve scripts and the
mirror of the twenty-one sites, 1,200 files, they do not differ.

**Tokens carry a code.**  The parser asked what a token was by
comparing strings (`p.t.s == "=>"`), a dozen times a token on the way
down through the expression grammar.  The lexer now gives each
punctuator and each word the grammar knows an integer (`Tok.op`,
`module/jslex.m`), found once when the name is interned; the parser
switches on it, takes an operator's precedence from a table, and
keeps the token `peek` read for the `next` that follows.

| the twelve scripts, 11.4M characters | ms | characters/s |
|---|---|---|
| before | 4,500 | 2.5M |
| token codes, nothing passed over | 3,703 | 3.1M |
| bodies passed over | 1,167 | 9.8M |

The pass itself reads 15 million characters a second; the parser about
1.5 million tokens.  The twenty-one sites, before and after the first
two changes (the codes came after this run), ms in all:

| | before | after |
|---|---|---|
| characters of script reached | 41.4M | 48.8M |
| parsing the pages' scripts | 23,472 | 9,886 |
| the prelude | 12,038 | 9,425 |
| compiling functions at their first call | 7,742 | 9,596 |
| compiling scripts | 4,257 | 3,490 |
| the pages' scripts run | 12,653 | 12,224 |
| the realms busy | 63,368 | 53,832 |

The sites get further in the same time (seven million characters more
are fetched), and what was parsed and never run is now not parsed.
The first-call compiles grew, since each now parses its body: seven
tenths of a first call's cost is parsing, the rest making code.

### The prelude: compiled once for a session

A page's realm started by parsing and compiling `lib/js/intl.js` and
`lib/js/dom.js` (247,000 characters) and running them: 120 to 170 ms
on a quiet machine before the page's first script, 35 of it parsing
(most bodies passed over), 20 compiling, 20 more parsing and compiling
the hundred functions the start calls, and the rest running.  A realm
is a module instance of its own, so nothing one realm made was
another's.

**The image** (`appl/lib/js/jsimage.b`).  The first realm a host
starts compiles the two scripts whole, with no function left for
later, and writes the code out as three arrays (integers, strings,
reals: `Js->Image`), which hold nothing of the realm that made them.
The host keeps them (`Js->Shared`, a field of `Js->Host`; the browser
has one for its session) and gives them to every page's realm.  A
realm that has the image makes a script's code from it, with each
function in it a stub, as a lazy function is; a stub's code is read
from the image when it is first called.  Nothing is parsed and nothing
compiled, at the start or at a first call of any of the 1,426
functions.

What makes it safe to share between pages of different origins is that
it is not written: the image is made whole before any other realm can
see it (one reference, assigned once), no realm writes it after, and
what a realm takes from it is a copy (the operations too, which a
generator's resumption patches in place).  It is made before any
script of the first page runs, from the engine's own files.  A realm
compares the image's sources with the files it read, so a changed
`dom.js` is compiled afresh, and the maker reads its image back and
compares it with the code it came from before giving it to anyone.

Compiled code names strings by atom, a realm's own number for a
string.  The maker notes how many atoms it had before compiling (914,
the built-ins') and the 2,140 strings compiling interned, in order; a
user interns the same strings in the same order first, and has the
same numbers.  It checks: the count before, a sum over the atoms
before, and the number each string gets.  A realm for which any of
them differs compiles for itself, as before.

**Two things the start ran.**  With compiling gone, a sampled profile
of what was left had `toLowerCase` at half of it: case mapping loaded
the Unicode tables (20 ms, in every realm) to lower the ASCII names of
reflected attributes.  ASCII is now mapped with no tables.  And
`dom.js`'s own `lower`, called for every tag, attribute and event
name, made a regular expression and a closure at each call; it keeps
its answers.

| a page's realm, to its first script | ms |
|---|---|
| before | 120 to 170 |
| the session's first realm (it makes the image) | 170 to 210 |
| every realm after | 19 to 30 |

The first page of a session pays 40 ms for the rest.  Beside a page
that is loading the clock is shared, and the figures are larger: eight
of the sites above loaded one after another in one session
(`tests/js/jspage url ...`) spent 284 ms on the first (Wikipedia) and
32 to 43 ms on each of the others (BBC News, react.dev, MDN, NASA,
Hacker News, Microsoft, Ars Technica), which took 236 to 605 ms each
when every realm compiled for itself.
`tests/host/js_dom_test.sh` loads its page twice in one session and
requires both: the realm that made the image and one run from it.

**localStorage read when first used.**  The mirror serves every site
from one origin, and after two sites each page's start was 250 to 470
ms again: `dom.js` read and unescaped the origin's whole localStorage
as the realm started (Wikipedia keeps 900 KB of its modules there),
and wrote all of it, escaped again, after any change.  It is now read
at a page's first use of it, unescaped with `split` and `join` and no
regular expression, and each key's stored line is kept until the key
changes.  With that store present a page that does not use it starts
in 30 ms, not 290; Wikipedia, which does, spends 45 ms reading it, not
260.  `js_dom_test` writes a value with every character the store
escapes and requires it back on its second load.

The twenty-one sites again, each loaded second in a session with a
store of its own, ms in all (the first column is the table above's):

| | before | bodies passed over | and the image |
|---|---|---|---|
| characters of script reached | 41.4M | 48.8M | 50.8M |
| the prelude | 12,038 | 9,425 | 678 |
| parsing the pages' scripts | 23,472 | 9,886 | 8,519 |
| compiling scripts | 4,257 | 3,490 | 2,408 |
| compiling functions at their first call | 7,742 | 9,596 | 8,946 |
| the pages' scripts run | 12,653 | 12,224 | 13,786 |
| tasks run | 1,954 | 2,103 | 2,428 |
| the realms busy | 63,368 | 53,832 | 48,514 |

A quarter less time for a quarter more script and a quarter more
tasks.  Parsing, compiling and the prelude were 63% of it and are 42%.

What is left, in order.  The first
call (on BBC News 2,135 first calls took 830 ms, 590 of it parsing,
and two thirds of the characters in those bodies were inner functions
passed over once more).  Leaving each inner function's extent and
names behind at the first pass, so that it is not passed over again,
was built and measured: passing over is 15 million characters a
second, the second passes were 20 to 50 of the 830 ms, and the records
cost as much to make as they saved.  It was left out; the time of a
first call's parse is the parser's own.
Then the parser proper, where four tenths of the time is allocation
(a token, a node and a list cell at a time).  A site's own scripts
could have an image too, kept by their text's hash across the pages of
a session that load the same bundle; that needs code whose atoms are
found again by name, since a page's scripts are not compiled from the
same start.

### The parser's allocations

Counted by the allocator, by the Limbo line that asked (an emulator
built to count, `-c0`): the lexer is a tenth of a parse and the tree's
building nine tenths, and the C allocator and its free are 40 to 50%
of the parser's time.  Two things were most of what was allocated and
at once dropped.

**A token for every token.**  A `Tok` is 136 bytes and the lexer made
one for each name and punctuator: a third of all the allocations of a
parse with nothing passed over.  The parser now lends the lexer a
token to fill (`Lex.nextin`), from a ring of eight it owns; tokens
with a value of their own (numbers, strings, templates, regular
expressions) and the ones read ahead with `Lex.next` are still new.  A
token the parser takes is good until seven more have been read, and
what a function wants of one after parsing more of the source (its
position, its text) it now takes first.  How long the parser really
keeps a token was measured, not argued: `jsp -H` prints a hash of each
script's whole tree, and with a ring of three every one of 10,115
scripts (the sites' mirror and test262) has the tree, or the error, it
has with every token new, in each of the three modes; with two, a
shorthand property's name is lost, which is the one place a token is
made current again after the token past it was read.

**A passed-over body's names, four times.**  The pass over a body
collected the names in it, then removed the duplicates into a second
list; the parser noted each for the functions around (a cell and a
search each), and the function's own list was copied and de-duplicated
twice more: of 2.1 million allocations parsing the twelve scripts, 0.6
million were those copies.  The lexer's name table now stamps a name
with the pass that last met it, so the pass makes the list with each
name once and nothing copies it; names are noted for the functions
around only where one of them is collecting its own.  The lists
come out in another order and hold the same names (`jsp -H` hashes
them as sets: the same 10,115 scripts, the same hashes).

**A number's digits.**  Each number made a token and a string of its
digits, built a character at a time, for `strtod`.  A number's token
is now the lent one too, and a decimal integer of fifteen digits or
fewer, which is most numbers in a script, is summed where it stands
(it is below 2^53, so the sum is exact).  The tree's hash has every
number to seventeen digits: the same for all the scripts.

| the twelve scripts, 11.4M characters, ms | before | tokens and names |
|---|---|---|
| bodies passed over | 1,517 | 1,283 |
| nothing passed over | 5,483 | 4,894 |

| | tokens and names | and numbers |
|---|---|---|
| bodies passed over | 1,079 | 983 |
| nothing passed over | 3,662 | 3,653 |

(Each table is the least of four runs of each kind, taken in turn in
the same minutes; the two tables were taken hours apart on a machine
whose speed changes by a fifth between them, so only a row's two
figures compare.)

On pages, the old parser and the new in turn on five of the sites
(least of three loads each, second in a session), ms:

| | parsing, before | after | first calls, before | after |
|---|---|---|---|---|
| BBC News | 319 | 246 | 444 | 413 |
| Instagram | 1,205 | 880 | 212 | 184 |
| LinkedIn | 819 | 681 | 209 | 246 |
| Target | 589 | 542 | 1,243 | 1,116 |
| X | 1,201 | 1,030 | 76 | 59 |
| in all | 4,133 | 3,379 | 2,184 | 2,018 |

A fifth less parsing and a twelfth less in first calls.  (All
twenty-one sites were loaded again, but in an hour when what had not
changed ran 30% slower, the prelude from its image among it; their
sums say nothing, and are not in the table above.)

### Scripts run: the time was in our own `document.cookie`

With parsing and the first calls measured, what is left of a page is
its scripts running.  The engine's own sampler (`/env/jsprofile`: the
JavaScript function in hand every millisecond) says where, and it is
the one to believe: a SIGPROF sampler over the whole emulator, with
Limbo lines taken from the program counter, named `for in`'s key list
as 7% of a news page, and counting its calls showed 74 of them and
6 ms.

BBC News, the samples that fall in script (773 of 4,083; the rest the
page is waiting): 240 in `document.cookie`'s getter and setter, 106
more in `parseurl`, `pct` and `baseurl` under them and under every URL
a script resolves; nearly half.  Target: 217 of 1,043.  None of that
is the page's code.  It is `lib/js/dom.js` and the files behind it:

- Every read of `document.cookie` parsed the page's URL again in
  JavaScript, read all of the cookie file and split, tested and sorted
  every line of it; the setter read the whole file to learn whether
  there was one.
- The file is two file servers away (originfs, which gives a page its
  own origin's cookies, then webfs, which has the jar), and each read
  was an open, two reads and a clunk through both.  Moving the
  choosing into the host took the JavaScript away and left the
  samples where they were: counted, BBC News reads the cookies fewer
  than a hundred times a load, and each asking of the file took 3 to
  6 ms of the script's time while the page loaded (see below: not the
  servers' work, the scheduler's).
- `baseurl()` searched the document for a `<base>` at each URL, the
  base was parsed again for each URL resolved against it, and `pct`
  built every part of every URL a character at a time.

What is done:

- **The jar counts its changes.**  `Jar.vers` (webclient) is the
  version of webfs's `cookies` file; originfs keeps its origin's text
  while that is unchanged, and gives its own file a version that
  counts the changes to *that* text (webfs's would tell a page when
  another site's cookies changed).  The realm keeps the file open, the
  text, and its last answer.
- **Asked once a task.**  The realm asks the version at a task's first
  read of `document.cookie` (and again if the task runs past 100 ms),
  not at each: within a task a script sees the cookies it saw, and
  its own changes to them.  The choosing (RFC 6265's
  rules, as the prelude had them) is the host's, `N.cookies`, and is
  done again only when the text has changed or a cookie in it has run
  out.
- **Cookies a script sets are written when its task ends**, all in
  one write (and before the jar is read again, or anything fetched);
  until then they are in the text in hand, as the jar will have them.
- The page's URL is parsed once for each URL it has, the base kept
  until the document or the address changes, a string base parsed once
  for the addresses resolved against it, and percent-encoding is the
  host's (`N.pct`), which gives back a string that needs none as it
  is.

A tree built from before these changes and this one, loaded in turn
(four loads each, the least; ms):

| | scripts run, before | after | all the tasks, before | after |
|---|---|---|---|---|
| BBC News | 752 | 424 | 1,408 | 840 |
| Target | 887 | 480 | 2,444 | 1,056 |
| the Guardian | 23 | 24 | 1,302 | 1,023 |
| Instagram | 243 | 306 | 2,537 | 2,429 |

(Instagram's four were 243 to 446 before and 306 to 369 after: its
spread.  Its profile lost `pct` and `parseurl`, 80 of 1,704 samples in
script.)  `tests/host/js_cookie_test.sh` holds what `document.cookie`
gives, against a server that sets cookies before and after the page
reads them; `dom.html` has 145 awkward URLs parsed and resolved, with
the hash they gave before.  Both gave the same before the change,
except that a cookie a script set with `max-age=0` was read back for
the rest of that second, which is fixed.

**A round trip to a file server, while others work.**  A `fstat` of
a file served by a Limbo file server (memfs) takes 0.16 ms on an idle
emulator.  Beside two processes that only build and drop lists it
took 5 ms; beside two that allocate 4 MB arrays, more than 60 ms.
That was the scheduler's doing and not the servers', and is the
subject of "The scheduler: a time slice bounded in time" below.

### Script evaluation: a site's code kept for the session

With the cookie reads gone, what the realm does while a page loads is
mostly not running the page's scripts but getting them ready to run.
BBC News, one load (ms; `/env/jstime`): parse 151, compile 32, and
2,074 functions compiled at their first call in 501 more; 1,450 ms of
tasks in all.  The same bundles, to the byte, come with every page of
the site, and each page's realm did all of it again.

Two things are done about it.

**A script's code is kept for the session, by origin**
(`appl/lib/js/jspagecode.b`, `Js->Pagecode` in the host's
`Js->Shared`, beside the prelude's image).

- *What is kept.*  For each script or module of 1,024 characters or
  more: its text, the page's origin, and a tree of slots shaped as the
  script's functions are, one `Js->Fncode` a function (its
  instructions, constants, scopes, declarations, templates, regular
  expressions and literals as arrays of ints, strings and reals, and a
  stub for each function inside it).  A module's import and export
  entries are kept with it.
- *How it is found.*  By a hash that samples the text (some 125
  characters of it, so megabytes are not read to look), and then the
  whole text compared, with the origin and the kind (script or
  module).  Nothing is taken on the hash alone.
- *Functions are compiled when first called* (see "Parsing" above), so
  the code arrives a function at a time.  The realm that first calls a
  function compiles it as it always did and stores the record in the
  function's slot (`lazycompile1` → `pgattach`).  A later realm given
  the same text takes the root's record with no parse, and each
  function's record at its first call with no compile (`pgfill`).
- *A function no realm has called yet* is the cache's weak place.  The
  realm that took the script has no syntax tree to compile it from.
  It parses and compiles the script once for itself (its "shadow":
  `pgshadow`), compiles each function on the way down to the one
  wanted, records it and fills from the record.  The parse is paid
  once a realm and script, whatever number of functions follow; the
  cost is in `/env/jstime` as "functions compiled here in N ms".
  That parse does not read the bodies of functions again: what the
  first parse found in passing over each (where it ends, the names in
  it, what of `this` and `arguments` it takes: the parser's `Lazyfn`)
  is kept in the function's slot (`Fnslot.skim`, written by
  `pgrecord`), and the shadow's parse starts from a table of them
  (`pgseed`, `Jsparse->usetab`), as does the parse of each function's
  body on the way down.  See "The shadow's parse" below.
- *Atoms.*  Instructions name properties by atom, a number of the
  realm's.  Atoms the realm had before any page script ran (below
  `pgbase`: the image's, the same in every realm of the session,
  checked by count and a sum of their strings) are written as they
  are; any other is written as `pgbase` plus an index into the
  record's own strings, and the realm taking the record interns them.
  `atomarg` (jspagecode.b) is the table of which operand of which
  instruction is an atom; **an instruction added with an atom operand
  is added there**, and `/env/jspagecode=2` finds one that was not.
- *Bounded.*  Two generations of 24 M characters of source each: a
  script met again in the old one moves to the new, and when the new
  one is full the old is dropped.  After BBC News and Instagram a
  session held 9.7 M characters of scripts and 1.0 M words of code.

*Why this and not compiled functions.*  What is kept is the engine's
own bytecode, the same the realm would make, and data only: arrays of
numbers and strings the interpreter reads.  No Dis code is made, the
page's name space gains nothing (the table is the host's memory, not a
file), and `js_notier_test.sh` still holds.  The points a review
should look at:

- *By origin.*  A page takes only code another page of its own origin
  (scheme, host, port: `originfs->origin`) put there.  A script from a
  CDN is kept once for each origin that loads it.  Kept by text alone,
  how long a script took to start would tell a page whether another
  site's page had loaded the same library.
- *Immutable, and no lock.*  A record is made whole and then published
  with one assignment; nothing writes it after, and a realm copies out
  of it into arrays of its own (instructions are patched in place when
  they run, so they cannot be shared).  Two realms filling one slot
  store the same thing.  A realm cannot change what another will run:
  it has no reference to the table (scripts have none to anything of
  the engine's), and a record depends only on the text.
- *The text is compared whole*, so a script that differs by a byte is
  another script.
- *Realms that do not start from the session's image* (count or sum of
  atoms different) keep and take nothing.

`js->pagecode(mode)`, or `/env/jspagecode` for a page: 0 keeps
nothing; 1 is a page's default when the host gave it a `Shared`; 2
also interns some atoms of its own first (so that the realm's numbers
are not the keeping realm's) and compares every function taken with
the realm's own compile of it, printing any that differ; 3 gives the
realm a table of its own, keeps every script of any length and runs
each from the record read back (`t262 -P`: the whole of test262
through the writer and the reader).

**A function passed as an argument is not "called at once".**  The
parser passes over a function's body until it is called, except one
it takes to be called where it stands: `(function(){…})()`,
`!function(){…}()`.  The test was the `(` before `function`.
Instagram's and Facebook's bundles are thousands of
`__d("name",[deps],(function(a,b,c){…}),98)`, the function in
brackets to say "compile me now" to engines that pre-parse; nearly all
of 6.9 M characters were parsed and compiled in full for modules most
of which the page never asks for.  A `(` that follows `,` `:` or `[`
(blanks and `/* */` passed over) opens an argument, an element or a
property's value, and its function is now passed over like any other
(`calledatonce`, jsparse.b).

A module's function compiled at its first call also lost the module it
belongs to (`import.meta`, dynamic `import()` relative to it): the
freshly compiled `Code` replaced the stub and its `modid` with it.
`lazycompile1` now keeps it.

**Measured** (amd64, `-c1`, the mirror; each configuration loaded in
turn in the same minutes, three rounds, the least; ms).  "Before" is
the parser as it was with nothing kept; "first" is a site's first page
in a session, which pays for the recording; "again" is the same page
loaded again in that session.  Evaluation is parse + compile + the
compiles at first calls; tasks is all the realm did.

| | parse | compile | first calls | evaluation | tasks |
|---|---|---|---|---|---|
| BBC News, before | 149 | 26 | 301 | 476 | 876 |
| first | 160 | 33 | 271 | 470 | 893 |
| again | 3 | 5 | 20 | 29 | 387 |
| Target, before | 450 | 102 | 133 | 717 | 1,338 |
| first | 453 | 101 | 114 | 668 | 1,193 |
| again | 42 | 15 | 121 | 204 | 734 |
| the Guardian, before | 34 | 9 | 133 | 189 | 1,242 |
| first | 37 | 8 | 122 | 171 | 1,690 |
| again | 1 | 1 | 16 | 20 | 992 |
| Instagram, before | 620 | 411 | 142 | 1,173 | 2,587 |
| first | 444 | 106 | 269 | 819 | 2,543 |
| again | 1 | 16 | 31 | 58 | 1,882 |
| X, before | 666 | 95 | 43 | 804 | 1,197 |
| first | 692 | 92 | 50 | 834 | 1,343 |
| again | 13 | 0 | 7 | 24 | 360 |
| LinkedIn, before | 533 | 259 | 326 | 1,082 | 4,397 |
| first | 536 | 253 | 349 | 1,138 | 4,547 |
| again | 54 | 12 | 174 | 240 | 3,865 |

Reading it:

- Kept, evaluation is 3% to 30% of what it was; the page's tasks are
  a third (X) to nine tenths (LinkedIn) of what they were, by what
  else the page does.
- Recording costs a first visit some 5% of its evaluation (the new
  parser with nothing kept: X 810, LinkedIn 1,082, Instagram 772
  against 834, 1,138 and 819).
- Instagram's first visit is the `calledatonce` change: parse 620 to
  444, compile 411 to 106, and 400 more functions compiled at first
  calls for 120 ms.
- The remainder on a kept page is Target's and LinkedIn's: 42 to 74 ms
  of "parse" is their inline scripts, which differ from page to page
  (state, tokens) and are parsed each time, and one or two functions
  nobody had called cost 105 to 168 ms each visit, because finding one
  means parsing its whole bundle again (the shadow).
- **These loads are not steady.**  BBC News is one of two pages by its
  own timing (tasks about 650 or about 900 ms, cache on or off, turn
  about); the Guardian 1,200 or 1,850; Target sometimes goes on to
  compile 3,600 functions instead of 540 (tasks 2,500; taken from the
  table instead, 1,400).  Compare evaluation, which is the same work
  each time, and take the least of several for tasks.

A page of the same site that is not the same page shares the bundles
and not the functions called: `tests/host/js_pagecode_test.sh`'s
second page takes 22 functions and compiles 72 itself, and its third
(the first again) takes 67 and compiles none.

**Checked.**  `/env/jspagecode=2` over the 23 sites of the mirror,
each loaded twice: no function taken differed from the realm's own
compile of it (it found default class constructors, whose text is
not their place in the script, refused as "a function of another
source": they are now recorded with their class).  test262 through
mode 3 (`t262 -P`, and `-P -L 0` with every function compiled at
once): 8,671 pass and 45 fail, the same 45 as with nothing kept.
`js_engine_test`'s PageCode, `js_pagecode_test.sh` (three pages in a
session under mode 2, then with `jspagecode=0`), jsfuzz's 1,000
programs and the skim check (95,945 bodies passed over, none
different) pass.

**The shadow's parse** (2026-12-12).  A function nobody had called
cost a parse of its bundle: Instagram's second load once spent 905 ms
on 38 such functions, Target and LinkedIn 105 to 226 ms on one to
fifty-five.  Most of that parse was the lexer passing over function
bodies to find their ends and the names in them (`Lex.skim`), which
the first realm had already done and thrown away.  Now each skim is
put in the parse's table (`skim` in jsparse.b; `lazyfound` takes it
where the lexer would be asked again, and nowhere else, so a parse
makes the tree it made before), `pgrecord` copies it to the
function's slot, and a later realm's shadow parse is seeded from the
slots.  The same lexer result is used, not a second derivation: the
free names reach the compiler in the same order, so the scopes the
shadow makes are the ones the kept code was compiled against.

The shadow's parse of each script, as measured in one session
(Instagram, Target, LinkedIn from the mirror, each loaded twice,
three runs; ms):

| script, characters | before | seeded |
|---|---|---|
| 1,562,512 | 102 | 13 |
| 617,466 | 39 | 6 |
| 345,511 | 23 | 3 |
| 259,614 | 20 | 4 |
| 311,431 | 32 | 10 to 15 |
| 445,498 | 37 | 16 to 17 |
| 252,934 | 34 | 22 to 25 |
| 1,166,051 | 277 | 252 to 259 |
| 4,750,297 | (not met) | 94 |

What is left is what is not in a function: the top level's own
statements, parsed as before.  The 1,166,051-character one is a
LinkedIn module whose top level is some 900,000 characters of object
literals with template strings (a style table): no function body to
pass over, and the parser's ordinary 4.5 million characters a second.
After the parse the shadow still compiles the top level (1 to 15 ms
for these, 138 for that module) and each function down to the one
wanted.

Checked as the cache was: `/env/jspagecode=2` over 14 sites of the
mirror, each loaded twice, no function differing; test262 through
`t262`, `-L 0`, `-P` and `-P -L 0`, 8,671 pass and the same 45 fail;
jsfuzz's 1,000 programs; `js_pagecode_test.sh`, whose second page
compiles 72 functions through a seeded shadow.

Which functions a second load calls that the first did not is not
steady (Target's second load compiled 0, 1 or 2,739 functions in
three runs), so compare the table above, not the page totals.

**Open, in the order they would pay:**

1. *A function nobody has called still costs a parse and compile of
   its script's top level*, and nothing more.  For bundles that are
   functions this is now 3 to 25 ms; for one that is a megabyte of
   data at the top level it is 250 ms of parsing and 140 of compiling
   that data's code again.  Keeping with each function what its
   compile needs from outside it (the scope chain with its bindings,
   the enclosing functions' flags, where its parameters begin) would
   let the realm parse that function alone.  It is the compiler's
   `CScope` and `CFunc` written out and read back: some 300 lines,
   and every flag that compiling a function reads from its parents
   must be in it, which mode 2 would check.  The other half of the
   same cost is on first visits too: object literals and template
   strings parse no faster than code.
2. *The table dies with the session.*  Written to a file, a site's
   first page next day would start as its second does now.  It would
   be the first thing in the engine read back from disk and run, so
   it wants what the session's table does not: a check that the file
   is the one this build wrote (the engine's version, the image's
   atoms), a place only the browser's host can write (not the page's
   name space, and not anything `Shared`), by origin, and a bound.
   Until someone asks for it, a session is the unit.
3. *Inline scripts that differ by a token* are parsed whole.  They
   are small; their sum on Target is 40 ms.
4. *First visits* are untouched but for Instagram's kind: parse is
   still 150 to 700 ms a site.  See "The parser's allocations".

### The scheduler: a time slice bounded in time

A page's scripts ask file servers things (cookies, storage, fetches),
and while the page loaded each asking cost milliseconds that were
nobody's work.  The cause is not in the engine.

**What was wrong.**  A Prog's time slice is a count: `PQUANTA`, 2,048
instructions interpreted, 2,048 backward branches and calls compiled.
A kproc that comes back from a system call must get the VM back, and
`vmachine` (`emu/port/dis.c`) gives it only after the Progs running
have had three more slices (`++cycles > 2`).  The count takes no
account of what an instruction costs.  `array[4<<20] of byte` is one
instruction that finds and clears 4 MB (70 to 450 µs); the last
reference to a list of 300,000 dropped is one (some 20 ms).  2,048 of
the first are a slice of a quarter of a second.

`tests/slice_time_test.b` times 200 `fstat`s of `/dev/null` (each
leaves the VM and comes back for it) beside two Progs that do nothing
but one of these.  Before (ms a call; amd64):

| beside two Progs that | `-c0` | `-c1` |
|---|---|---|
| only count | 0.07 | 0.05 |
| append to strings | 0.08 | 0.08 |
| build and drop lists of 300,000 | 0.27 | 1.6 |
| make 4 MB arrays | 244 (worst 314) | more than 500 |

**What is done**, two mechanisms, each covering what the other
cannot:

- *A large block is charged to the slice that asks for it*
  (`libinterp/heap.c:/^nheapok`).  A block of 32 KB or more takes an
  instruction from the count for each 2,048 bytes, so a slice is at
  most some 4 MB of new large blocks.  It is exact and immediate, and
  holds for a Prog's first slice.  The count is left at 2 at least:
  to the interpreter that is "run on to where a slice may end" (1
  would stop it between an `indx` and its use, see
  `tests/host/slice_end_test.sh`), to compiled code its next backward
  branch or call.
- *A slice is timed, and the count follows the time*
  (`vmachine`).  A Prog that ran its last slice out has its next one
  timed, from when the VM was last given to it (so time blocked in a
  call is not counted).  Past 500 µs (`Slicelong`) its count
  (`Prog.quanta`, which was always `PQUANTA`) is cut to what would
  have taken 250 µs at that rate; under 125 µs it is doubled, up to
  `PQUANTA`.  This covers what no charge sees: copies, conversions,
  builtins that do not let the VM go, long frees.  It cannot act
  before a Prog's first long slice, and a single instruction is not
  divided by either.
- The busy collector's turn (once in 256 passes) comes round by the
  instructions allowed, as before, so shorter slices do not bring it
  sooner.

After (the same table; ms a call, and the worst single call):

| beside two Progs that | `-c0` | `-c1` |
|---|---|---|
| only count | 0.07 | 0.05 |
| build and drop lists of 300,000 | 0.27 | 1.6 (worst 27) |
| make 4 MB arrays | 1.2 to 1.5 (worst 3) | 1.2 to 1.5 (worst 3 to 6) |

What was tried on the way, so that it is not tried again:

- *Timing alone* (no charge): 1.5 ms interpreted and 3 to 6 compiled
  on average, but the worst call was still 340 ms, a new Prog's first
  2,048 allocations.  Hence the charge.
- *Halving the count* at each long slice: eleven slices to come down
  from 2,048, their times summing to twice the first.  Cut in
  proportion, it is one.
- *Reading the clock at every pass*: a pass of `vmachine` for Progs
  that hand values over a channel is 28 ns, and two clock readings
  doubled it (three Progs passing 300,000 values each to a partner:
  103 ms to 210).  Only a Prog that ran its last slice out is timed;
  the same test is then 110.
- *`Slicelong` of 200 µs*: no different from 500 for any of the
  loads above.
- *`++cycles > 0`* (a returning kproc waits one slice, not three):
  20% to 40% off every figure in the table (lists compiled 1.6 to
  0.9 ms), and a page load measured no different.  Left at three:
  it decides how the VM is shared between Progs that compute and
  Progs that make calls, and nothing measured asks for the change.

**What it costs.**  Three Progs each doing a fixed amount of work, the
time for all (ms; before and after in turn, three rounds, the range):

| three Progs each | `-c1` before | after | `-c0` before | after |
|---|---|---|---|---|
| 100 M additions | 639–749 | 655–750 | | |
| 300,000 values to a partner and back | 99–108 | 102–107 | 125–163 | 121–127 |
| 3 M arrays of 64 bytes | 447–497 | 446–496 | 587–631 | 618–644 |
| 3,000 arrays of 4 MB | 1,349–1,826 | 1,367–1,863 | 1,509–1,971 | 1,630–1,832 |
| 12 lists of 300,000 | 1,421–1,491 | 1,471–1,757 | 1,820–2,064 | 1,819–2,055 |
| 20 strings of 200,000 | 60–101 | 59–90 | 265–354 | 279–322 |

Nothing outside the spread of either.  One Prog alone adding: 226–236
before, 227–231 after.

**What it did for a page.**  Nothing that can be measured: BBC News,
Target, Instagram and the Guardian loaded in turn on the emulator
before and this one, three rounds, are inside each other's spread
(tasks 880–1,070 against 820–1,050 on BBC News, and so on).  The
cookie work had already taken away the asking; what is fixed here is
the bound.  A `fstat` through memfs beside the same Progs (ms):
counting 0.27 and 0.29, strings 0.44 and 0.40, lists 6.3 and 6.2,
4 MB arrays more than 60 and 4.4.

**Open:**

1. *An instruction that frees a great deal* (the last reference to a
   long list, a large tree of objects, a realm's heap) still holds the
   VM for as long as the freeing takes: 20 ms for 300,000 cells, and
   the 6 ms above is that.  Nothing counted can divide it.  It needs
   the freeing itself put off: the block handed to the collector's
   sweep, or `destroy` given a budget and a list of what is left.
   That is `libinterp/heap.c` and `gc.c`, shared with the native
   kernel, and wants the collector's tests and the sanitizer runs
   (`tools/sanemu suite`) behind it.
2. *The native kernel* (`os/port/dis.c`) has the charge (it is
   libinterp's) and not the timing: its `vmachine` has its own
   per-VM scheduling (`Vmcycles`, `Idlequanta`) and its changes are
   measured on boards (docs/NATIVE-FUZZING.md).  The change is the
   same 20 lines with `slicet0` in the `Vm`.
3. *Windows*: `osusectime` there is the system time in milliseconds,
   so a slice is found long only when it passes a millisecond
   boundary, and the count settles where slices are a few
   milliseconds.  A `QueryPerformanceCounter` clock would make it
   what it is elsewhere.  Not built or run here.
4. *Three slices, or one* (`++cycles > 2`): see above.  If a
   measurement ever shows calls waiting behind compute, that is the
   knob, and the fairness between the two kinds of Prog is what to
   measure with it.

**The clock it needs (2026-12-13).**  The timing reads `osusectime()`
twice round a slice of tens of microseconds.  The Windows emulator's
counted in whole milliseconds (`GetSystemTime`), so a slice measured
0, or 1000 or more when a tick fell inside it, and the count was cut
to a quarter or less at random: far more hand-offs of the VM than
the rule intends, on Windows alone.  Windows CI ended in `alloc:D2B`
(#1364, a use-after-free there since November that nobody has
reproduced off Windows) in 3 of 4 runs of this branch and in none of
master's last 10; more hand-offs are more chances for it, though
that this is why is not shown.  `emu/Nt/os.c` now reads
`GetSystemTimePreciseAsFileTime`.  A port with a coarse
`osusectime` has the same fault.

### A first visit: where the time is, and the lexer (2026-12-12)

With kept code, a site's second page costs little; its first still
parses everything.  Target's first page from the mirror, by
`/env/jstime`, whose lazy compiles are now divided by what they do:

    parse 597 ms, compile 149, run 1046; lazy compiles 3569, 1055 ms
    (parsing 593, scopes 115, code 251, keeping 70);
    9249 bodies of 5,485,323 characters passed over

So parsing is 1,190 ms of the 2,850 that are the engine's: 597 for the
scripts as they arrive (mostly passing over bodies) and 593 parsing the
bodies of functions as they are first called.

**Whose time the VM's is.**  An emulator built to add up the time the
VM is held, by the module running when it is given up (C called from
a module is that module's; two loads of that page, seconds):

| module | VM held |
|---|---|
| Js | 1.93 |
| Style | 1.4 to 1.6 |
| Jslex | 1.09 to 1.15 |
| RImagefile | 0.42 to 0.45 |
| Layout | 0.36 to 0.39 |
| Css | 0.24 |
| Jsparse | 0.17 |
| `$Sys` | 0.13 |
| the idle collector | 0.76 to 0.97 |
| in all | about 6.5 |

and 3.9 to 4.0 s were spent waiting for the VM, in some 31,000
takings of it.  (A sampler of the program counter gives the same
order but puts C called from Limbo under C, a third of the samples:
the collector 12%, the allocator 15%, `sem_post` 7%.  Believe the
table.)  The lexer is second among the engine's modules.  Style, at
1.5 s, is not the engine's, and is the largest thing here nobody has
looked at.

While that page loads the emulator calls `sem_post` 68,192 times
(18,000 from `iyield`, 15,000 from `Sys->readn`: Styx's `readmsg`
reads a message's size and then its body, two reads a message; 8,400
pipe writes), and 5,100 9P requests go through mounts (1,500 walks,
1,476 clunks, 1,162 reads asking for 12.5 MB, 731 opens, 269 writes).
None of that was pursued: it is the fetch path's, flagged below.

**A benchmark for first calls.**  `tests/js/jsp.dis -t -b file`
parses a script as a page would, then every function body in it as a
first call would (`parsebody`, with the script's table of bodies
passed over), until no body is left: on a 4,750,297-character bundle,
the top level and then 16,901 bodies of 9,104,268 characters between
them (a body nested three deep is passed over three times and parsed
once: 4.37 million characters are parsed and 4.73 million passed
over, on top of the 4.37 million the top level passes over).  Passing
over costs about 55 ns a character and parsing 275.

Where that went, by the sampler under `-c1`: Jslex 35%, Jsparse 27%, C
28% (nearly all the allocator and its free), type initialisers 4%;
`name1`, the name table's lookup, was 10% alone.  Allocations, counted
by the Limbo line that asked: 2,359,296 for the run, 195 MB.

What was changed, all in `jslex.b` and `jsparse.b`:

- *Passing over a body*: a name after a `.` is a property's and is
  not looked up; whether a name is a word is the table's `kwcode`
  (an int kept with the name), where it was a string `case` over
  forty words for every lower-case name of 2 to 10 letters; a number
  made a 136-byte token nobody read (83,512 of them here: a tenth of
  the top level's allocations), and now digits alone are stepped
  over and anything else is read into one lent token.
- *White space*: `skip` returns at once before the usual token of a
  minified script (a character above space that begins no comment).
- *The name table*: the sum that finds a name's chain is made in the
  loop that finds the name's end, not in a second pass; an entry
  keeps its sum, so a chain's other names are refused without their
  characters being read; the chain is chosen by a mask, not a
  remainder.
- *String tokens* are the parser's lent ones, as names and numbers
  were.
- *Lists* (statements, declarations, parameters, arguments, array and
  object literals, comma expressions) were built as Limbo lists and
  reversed into arrays: a cell for each item, made and dropped.  They
  are now kept on one stack of the parser's (`push`, `take`), each
  above the lists it is inside, and taken off as the array.

| least of eight, taken in turn, ms | before | after |
|---|---|---|
| the bundle's top level (4.75M characters) | 314 | 241 |
| its 16,901 bodies | 1,588 | 1,432 |
| LinkedIn's module (1.17M, a megabyte of object literals) | 291 | 275 |

Allocations for the bundle's run: 1,835,008 and 153 MB, a fifth
fewer.  What is left is the tree: an `Ident` node for each name (22%
of what remains), the lists' arrays, `Member`, `Str`, `Prop`, `Call`,
and the list of names each body passed over leaves (9%).

Checked: `jsp -H` (a hash of every script's tree, or its error) over
the 10,115 scripts of the mirror and test262 in the three modes
(nothing passed over, the default, bodies parsed where they stand),
the same 30,345 lines before and after; `jsp -k` (what passing over
a body found against parsing it), none differing; and the tests of
"Script evaluation".

**The code generator**, measured by compiling every function of that
bundle where it stands (`js -t -L 100000000 file`: 1,450 ms of parsing
and some 1,100 of compiling, 65 µs a function).  Its profile has no
one place: `emit`, the first pass's walk, `intern`, the scope lookups.
Two things were plainly waste:

- each function was emitted into two new 2K arrays (its operations
  and a source position for each), and when it was finished the
  positions were read through twice to make the (pc, position) runs
  kept.  `emit` now keeps the runs as it goes, and a finished
  function's buffers are the next one's;
- `patnames` makes a list of the names a pattern binds, and
  "is this name a parameter" (`lastparam`), asked of each parameter
  and each `var`, made one for every parameter each time: 424,397
  list cells for the bundle, a third of all the code generator
  allocated.  It is asked now without a list (`patbinds`): 72,871.

The code generator's allocations for the bundle went from 1,318,029
to 1,055,885, and the whole run from 2,563 to 2,501 ms (least of ten,
in turn; the machine's speed moves more than that from hour to hour,
so it is the allocations that are the measure).  What it allocates
now is spread thin: a `Bind` and its cell for each binding, a cell
for each constant, and some fifteen small arrays for each `Code`, most of
them empty.

**Tried, and not kept:**

- *A string or template literal taken as a slice of the source* up
  to its first escape: 286 to 275 ms on LinkedIn's module, nothing on
  the bundle, and in a source with a character beyond ASCII every
  such literal would be four bytes a character.
- *Recording the bodies inside a body as it is passed over*, so that
  parsing the outer one later does not pass over them again.  It
  would save the 4.73 million characters above (some 18% of the
  bodies' time when every function is called).  But each inner body
  wants its own list of names and its own `this` and `arguments`,
  kept as the outer is read, for every function of the script, and a
  page calls few of them (Target compiled 3,569, and passed over
  9,249 bodies at its scripts' top levels alone, each with more
  inside): it would cost on every script's arrival about what it
  saves in first calls.

### The VM lock: what several cores would give (2026-12-12)

One Prog runs at a time, whatever the machine's cores.  On a first
visit to Target the threads of a page load wait 4 s to take the VM
back after a system call and 7 s more in the run queue, summed over
threads, which looks like time to be had.  Most of it is not.

**The measurement.**  An emulator built with `tools/vmtrace/trace.patch`
writes, with `VMTRACE=file`, every change of who holds the VM, every
Prog made ready and by whom, and every kernel sleep and the thread
that ended it (500,000 events a page load).
`tools/vmtrace/vmreplay.py file` replays the trace with each thread's
work and each wait outside the VM as long as it was, each wait for
another thread ending when that thread gets there, and the waits for
the VM itself removed where a core is free: on 1 to 4 cores, on any
number, and as several VMs with a lock each.  The load is from the
open of the page to `jspage`'s "shown" (mirror, `-c1`, amd64, a page
loaded second in its session):

| page | measured | 1 core | 2 cores | any number | scripts in a VM of their own | image decoders in theirs |
|---|---|---|---|---|---|---|
| Target | 3.6 s | 2.61 | 2.08 | 2.04 | 2.32 | 2.17 |
| BBC News | 2.4 | 1.83 | 1.41 | 1.39 | 1.70 | 1.56 |
| LinkedIn | 1.3 | 1.25 | 1.25 | 1.25 | 1.25 | 1.25 |
| Guardian | 7.3 | 6.20 | 5.76 | 5.75 | 6.19 | 6.20 |

So: 0 to 0.6 s a load, 0 to 24%, nearly all of it with a second
core, and nothing more from a third.

**Why so little.**  The threads that do the work do not want to run
together.  A page's scripts and its style and layout each take the
session's lock (`browser.b`, `lock`) for the whole of a task, because
both read and write the one document: on Target the script thread
spent 2.5 s of 7.7 blocked on that lock while Style ran, and waited
for the VM for 0.7.  What does overlap is image decoding (0.5 s of
Target's load, in six threads), the 9P servers between the page and
the network (`webfs`, `originfs`, Styx: little work, but 1 to 3 s of
the summed waiting is theirs, each reply late by a slice or three),
and the collector.  With any number of cores the load is its longest
chain: on Target Style 1.2 s, scripts 0.4, an image 0.15; on the
Guardian Style 3.9 and Layout 1.5; on BBC News Layout 1.1.  That
chain is one thread's work after another's, and no VM change
shortens it: making Style and Layout cheaper does.

**What the replay does not know.**  It is one run of each page.  The
"1 core" column is the model's own replay of the trace, and is
shorter than the load measured (2.61 for 3.6) because the two 250 ms
tickers (`lockticker`, and the batch tick that lays out what has
arrived) are not counted as causes: they wake a waiter that then
waits again for the thread it was really waiting for, and counted as
causes they pin every row to the times measured.  A thread that
polls (`trylock`, 10 ms) replays as many polls as it made.  The
replay keeps the order of the run it was given: a parallel VM would
also need its reference counts and its collector made safe for
several cores, which costs every Prog something and is not in the
table.  Read the table as an upper bound on what the lock costs.

**What it found on the way.**  A load's last paint waits for the
next 250 ms batch tick, and a script waiting for the session's lock
is woken four times a second to look whether its holder has died:
the difference between the measured column and the 1 core column
(0.1 to 1.1 s) is waiting of that kind, which no core recovers and a
wake at the event would.  Not measured further here.

### A live page in a window: what is seen, and when (2026-12-21)

The measurements above are of a page from the mirror to `jspage`'s
"shown".  A person watches a window, on the site as it is that day,
and BBC News with scripts on was called slow.  Screenshots of the
window a second apart (`scap`, an offscreen SDL display on amd64)
against the same load with scripts off:

| | text painted | photographs shown |
|---|---|---|
| scripts off | 2 s | 2 s |
| scripts on | 2 s | 21 to 24 s |

The photographs are there at 1 s and gone at 2: each sits under a
grey placeholder image, which the page's components take away once
they are made and the picture says it has loaded.  So what is seen is
when the page's own code has run that far, and three things were in
the way that were not its code:

- **A paint lost to the scripts every time.**  A paint asked every
  10 ms, for 100, whether the session was free, and gave up.  Scripts
  let it go for microseconds between two tasks, so while tasks came
  one after another (950 in this load, 13 ms each on average) the
  paint never had it, and a paint refused was dropped: six seconds at
  a time with nothing drawn, and nothing of a scroll.  The timed wait
  now stands in the lock's queue (`browser.b`, `trylock`) and the
  window tries a refused paint again (`charon.b`, `retry`).  What is
  left is a task that is itself long: hydration's are 1 to 2 s.
- **`img.complete` false whenever the document had changed since it
  was laid out**, which while scripts build the page is nearly
  always.  Components made over the server's markup ask it as they
  are made, the load event having come before they could hear it.
  It is now answered by the element's sources against the pictures
  the page has (`himage`).
- **A style sheet written whole at every `insertRule`.**
  styled-components inserts a rule at a time: 600 in this load, the
  sheet joined again each time (16 MB of text) and read back and
  compared at the next, and the page's sheet parsed again when a
  script then asked for a box.  Written once a task now, or before
  the page is asked what its styles decide (`lib/js/dom.js`,
  `flushsheets`).

None of these moved the 21 seconds, and the reason is the next
measurement.  A trace of the VM lock over the load
(`tools/vmtrace/vmsum.py`, slices of 2 s): the VM is held 95% of the
time from the open to the last task.  Nothing waits for the network;
a fetch that takes 70 ms alone (the same as curl) takes 100 to
1,400 ms here because it waits its turn.  Of 22 s: threads running
`Js` 14.0 s, `Layout` (with Style) 4.6, the idle collector 1.6.
`/env/jstime` now says the same from inside: 11.1 s in tasks and
4.1 s more waiting for the page.

Where in the engine, by `prof -f` over every module (which now works
under the JIT on Linux amd64: the sampler reads the VM thread's pc by
SIGPROF as on macOS, and the amd64 compiler keeps its table of
offsets as the arm64 and riscv64 ones do, 8 bytes an instruction in
the main pool): `Js` 57% of all samples, `Layout` 17, `Style` 10,
`Jslex` and `Jsparse` 5.  Inside `Js`: the interpreter's loop 27%,
the collector 10, own-property lookup 8, and then nothing over 2.
It is the profile of an interpreter running a megabyte of React and
styled-components, and it is flat: the same work in the same engine
with each piece a little cheaper is all that is on offer here, and
"Flagged" below and "Future work" are still the list.  Per operation
(`js` on amd64, ns): an empty loop turn 44, a call 184, a function
expression made 780 (two objects and four properties, added one at a
time: `closure`), `arguments` 900 over the call, `for in` 545 a key,
`charCodeAt` 277, `fn.apply` 722.

How to see it again: `prof -b -m Js -s 5` before the page is opened,
`prof -f` after (its lines are by source file, and `js.b` is made of
includes: only the functions are right); `VMTRACE=file` with an emu
built from `tools/vmtrace/trace.patch`, then `vmsum.py file 8 34 2`.
Headless (`wm/charon -h`) is not this: with no display every rebuild
tries the page's inline SVGs again, 200 ms each, and the engine's own
sampler at 1 ms (`/env/jsprofile=1`) stretches a load three times.

### Flagged: where the time still is

One list, most promising first, of what the measurements in the
sections above leave.  Each says where its numbers are.

1. **A function nobody has called costs a parse and compile of its
   script's top level** ("Script evaluation", "The shadow's parse" and
   open 1): the function bodies are no longer read again (3 to 25 ms
   a bundle where it was 20 to 100), which leaves scripts whose top
   level is large: 250 + 140 ms for a LinkedIn module that is a
   megabyte of object literals.  Keep the compile context with the
   code, or parse literals faster (which first visits would have too).
2. **First visits parse everything**: 150 to 700 ms a site, the
   largest single cost left on a first page ("The parser's
   allocations" and "A first visit" have where the parser's time
   goes; "Parsing" what is already passed over).  Parsing is 275 ns
   a character, and what is left of it is the tree's allocations: a
   `Member` that held its name rather than an `Ident` node, and
   names' nodes shared, are the next fifth.
3. **First calls**: 0.3 ms a function, 1,100 to 3,600 functions a
   page (BBC News 270 to 430 ms, Target 900 to 1,180 when it goes
   on); `/env/jstime` now says how much is parsing the body (56% on
   Target), finding its scopes (11%), making its code (24%) and
   keeping it (7%).  The code generator has not had the attention
   the parser and the interpreter have.
4. **Kept code across sessions** ("Script evaluation", open 2), with
   the integrity questions written there.
5. **Frees that hold the VM** (above, open 1): bounded only by the
   size of what a page drops at once.
6. **What a page does besides scripts.**  On LinkedIn evaluation is
   240 ms of 3,865 once kept, on the Guardian 20 of 992: the rest is
   the realm's tasks outside script (DOM work in `lib/js/dom.js`,
   layout asked for by scripts, fetches).  `/env/jsprofile` says
   which JavaScript function; nothing yet says which host call.  A
   per-host-call tally in `/env/jstime` would be the next
   measurement to build before optimising anything there.
7. **Inline scripts that differ by a token** are parsed whole each
   page (40 to 75 ms on Target and LinkedIn).
8. **Not the engine's, on the same page** ("A first visit"): Style
   holds the VM 1.5 s of Target's 6.5; the idle collector 0.8 to 1.0;
   Styx's `readmsg` reads each 9P message in two reads, 15,000 of
   them a page load, each a hand-off of the VM.

Ruled out, with the measurement, so that they are not tried again:
compiling hot functions to Dis ("Tiering": the gain was small and it
is code made from a page's input); a scheduler change as a page-load
speed-up (above); `Slicelong` below 500 µs; halving in place of the
proportional cut; a clock reading at every scheduler pass.

### Future work: the large pieces

The changes of December 2026 took what could be had a function or a
table at a time; the last of them were worth 5 to 20% each on their
own benchmark, and nothing of that size is left that is known.  What
remains is larger: each of these is a design of its own, days to
weeks, and is written here so that it starts from the measurements
and not from a guess.  The numbers in brackets are items of the list
above.

- **A function's compile context kept with its code** (1).  Kept
  code is found by the function's text, but a function nobody has
  called still needs its script's top level parsed and compiled to
  find its scopes.  Recording, with each kept function, the scope
  chain it was compiled in (the names and slots of each enclosing
  scope) would let a later page take a function with no parse at
  all.  Worth 250 + 140 ms on a LinkedIn module, 20 to 200 ms a
  page elsewhere; the risk is a kept function compiled against
  scopes that are no longer the page's, which `jspagecode=2`
  checks today and would have to go on checking.
- **Kept code across sessions** (4).  A second visit tomorrow costs
  what a first visit costs today (150 to 700 ms of parsing, 300 to
  1,200 of first calls).  It needs a file format for `Code`, a key
  that cannot be forged by another origin, and a decision about who
  may write the store: code read from a file is code made from
  input, the objection to the compiled tier in another form.  The
  questions are in "Script evaluation", open 2; the answer is a
  security review before it is code.
- **A syntax tree that costs less to make** (2).  Parsing is 275 ns
  a character and most of it is allocation: a tree in arrays (nodes
  as indices into a few growing arrays rather than a heap cell
  each) would take perhaps half of it, and is a rewrite of
  `jsparse.b`, `jscheck.b` and the tree's readers in `jscomp.b`,
  about 9,000 lines, with test262 and `jsp -H` over the 10,115
  mirrored scripts as its check.  The smaller steps first: a
  `Member` holding its name, names' nodes shared.
- **A code generator that makes one pass** (3).  A first call is
  0.3 ms: 56% parsing the body, 11% scopes, 24% code.  Scopes and
  code walk the tree separately; one walk, and code emitted from
  the parser for the plain cases, is the same size of work as the
  tree above and is better done with it.
- **Host calls** (6).  Once code is kept, evaluation is a tenth or
  less of a realm's time on the pages measured; the rest is DOM
  work, layout asked for by scripts, and fetches.  The first step
  is small and is the one to do next: a tally by host call in
  `/env/jstime`.  What follows from it (DOM operations moved from
  `lib/js/dom.js` to Limbo, layout answers kept until something
  changes) cannot be sized until that table exists.
- **Outside the engine** (5, 8).  On a first visit to Target the
  engine holds the VM 3.2 s of 6.5 (as measured before the lexer
  changes); Style 1.5 s, the idle collector 0.8 to 1.0, and 15,000
  9P messages are each two reads.  Style matching (rules indexed by
  what an element can match, results shared between like siblings)
  is likely the largest single gain left for a page's time to first
  paint, and is not JavaScript work: it and Layout are the longest
  chain of every load measured ("The VM lock").  A read of a whole
  9P message in one call is small and touches every mount.  Frees
  that hold the VM want a free list drained a slice at a time, in
  `libinterp/heap.c`.
- **A VM that runs on several cores**: measured ("The VM lock"), 0
  to 24% of a load and no more, because scripts and layout exclude
  each other by the session's lock.  Not worth its cost until that
  changes.  The cheap part of it is the waiting on 250 ms ticks
  found there.

Not on the list, deliberately: making machine code or Dis from a
page's functions ("Tiering"), and any C in the emulator for the
engine's sake (`js_notier_test.sh` holds both).

How to measure again (with the mirror, `tools/ref/mirror.py --scripts --offline`, so no network):
`/env/jstime=0` prints a realm's times when it ends; `jspagecode`
0, 1 or 2 turns keeping off, on, or on and checked;
`tests/js/jspage.dis -q -w ms url...` loads pages in turn in one
session; load each configuration in turn in the same minutes, three
rounds at least, and compare evaluation rather than tasks.
`tests/slice_time_test.dis -v` prints the scheduler's table.  The
mirror's cache (`tmp/mirror`, the sites as they were when fetched) is
not in the tree: fetched again the pages are other pages, so a figure
here is compared with one taken from the same cache in the same
sitting, never with a figure in this document.

### Many workers: what a realm holds (2026-12-30)

A page of twenty-six workers (web-platform-tests'
`html/canvas/offscreen/compositing/*.w.html`) no longer fitted a 1 GB
heap once the prelude had grown: each worker's realm held 32.5 MB.  It
holds 26 now.  What was done, by `/dev/heaptypes` with eight idle
workers:

- **The allocator's quantum** (`emu/port/alloc.c`) is 64 bytes, as the
  native kernel's is, and was 128: a slot array of one value took 128
  bytes for 40.  3 MB a realm.  No difference in speed was measured.
- **A shape's index** was an array of lists, a list cell for each key.
  It is one array of int, open addressing, a slot's number plus one, a
  third full at most when made (`reindex`); shapes along a chain still
  share it, a slot past a shape's own `n` being another's.
- **The prelude's own code** (one function of some 100,000 operations) is let
  go once it has run from the session's image; it never runs again.
- **The object and string tables** grow by half once they are past 32768
  rows, not by doubling.
- **Workers start two at a time** (`maystart`, `Js->Shared.starts`), and
  not while the heap is nearly full: a realm starting holds more than one
  started.  Either wait has an end.
- **`shutdown` lets go of everything large.**  The patterns parsed and the
  engine's own copies of `Jsre`, `Jslex` and `Jsparse` (Unicode's tables among
  them) waited for the collector: 1.3 MB for each realm ended, 35 MB for
  each such page, so the third or fourth in one session was refused memory.
  After three of these pages the heap is 64 MB; it was 177.
