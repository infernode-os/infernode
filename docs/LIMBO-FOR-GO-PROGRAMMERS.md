# Limbo for Go Programmers

Limbo is InferNode's application language. If you know Go, you
already know most of Limbo's ideas — because Go inherited them.
Limbo (1995) sits in the Newsqueak → Alef → Limbo lineage at Bell
Labs that later produced Go's concurrency model: channels,
lightweight processes, and `select` all appear here first, often
under different names.

This page maps what you know onto what you'll write, then lists
the differences that actually bite. The authoritative reference
is the original paper, in-tree at `doc/limbo/limbo.ms`. The best
way to learn remains reading `appl/cmd/` for small utilities and
`module/sys.m` for the system interface.


## The mapping

| Go | Limbo | Notes |
|---|---|---|
| `go f(x)` | `spawn f(x)` | Preemptively scheduled Dis threads |
| `ch := make(chan int)` | `ch := chan of int` | Unbuffered by default |
| `make(chan int, 8)` | `ch := chan[8] of int` | Buffered |
| `ch <- v` / `v := <-ch` | `ch <-= v` / `v := <-ch` | |
| `select { case ... }` | `alt { v := <-ch => ... }` | `alt` predates `select` |
| package | module: `.m` interface + `.b` implementation | Like a header, but typed and checked |
| `import "x"` | `include "x.m";` then `x = load X X->PATH;` | Loading is explicit and at runtime |
| `struct` | `adt` | Can carry functions (methods) |
| `&T{}` / `new(T)` | `ref T` | Zero-filled, like Go; `ref T(a, b, ...)` sets every member |
| `interface` + type switch | `pick` (tagged union) + `pick` statement | Closed set of variants, not structural |
| `x := 5` | `x := 5` | Same type-inferring declaration |
| `func f() (int, error)` | `f(): (int, string)` | Tuples; error is conventionally a string, `nil` = ok |
| `panic` / `recover` | `raise "fail:..."` / `exception` blocks | Exception strings are matched by pattern |
| slices | `array of byte`, sliced `a[1:5]` | Also `list of T` with `hd`/`tl`/`::` |
| `range` | `for(l := lst; l != nil; l = tl l)` | No range statement |
| garbage collection | garbage collection | Reference counting + cycle collection, deterministic finalization |
| `int64` | `big` | `int` is 32-bit; `byte`, `real` also exist |
| `rune` | `int` | Strings index to code points as `int` |

Modules are the load-bearing difference. A Limbo program is a set
of modules linked *at runtime* with `load`, each declaring a
`PATH` constant naming its compiled `.dis` file:

```limbo
include "sys.m";
    sys: Sys;

init(nil: ref Draw->Context, args: list of string)
{
    sys = load Sys Sys->PATH;
    sys->print("hello\n");
}
```

`load` returning `nil` is a real and common failure — check it.
This explicitness is what lets a namespace decide which
implementation of an interface a process gets: loading a module
is a filesystem operation, so *module access is a capability*
like any other file.

Concurrency will feel like home:

```limbo
worker(results: chan of string)
{
    results <-= "done";
}

init(...)
{
    results := chan of string;
    spawn worker(results);
    alt {
    r := <-results =>
        sys->print("%s\n", r);
    <-timeout =>
        sys->print("timed out\n");
    }
}
```


## Modules are composed, not only imported

Go's nearest idea is an interface, satisfied when the program is
compiled. Limbo's is satisfied when the program runs, by whatever
`.dis` file is at the path given to `load`. This is the part of
the language a Go programmer does not go looking for, and the
tree is built on it.

**A `.m` file is an interface, and `load` takes any path.** The
`PATH` constant is a convention for a module with one
implementation. The type named in `load` is what is checked: any
module whose functions match it loads, whatever file it came
from.

```limbo
include "tlsgroup.m";

groups: list of Tlsgroup;

# every group this name space holds
(dirs, nil) := readdir->init(Tlsgroup->DIR, Readdir->NAME);
for(i := 0; i < len dirs; i++){
	g := load Tlsgroup Tlsgroup->DIR + "/" + dirs[i].name;
	if(g != nil && g->init() == nil)
		groups = g :: groups;
}
```

`g` is a value. It goes in a list, a table or an adt, and is
called as `g->keygen()`. Five modules implement `Tlsgroup` in
`appl/lib/crypt/group/`, and `tls.b` names none of them.

**The path is a name in the name space, so a bind chooses the
module.** A machine that must speak one key-exchange group has
one file bound over `/dis/lib/crypt/group`. `tls.b` has no mode
for it and nothing checks: what is not there is not loaded. The
same holds for any path a program loads from, which is why
"module access is a capability", above, and why a variant is
better as a file than as a `case`.

**Where this is used already.** Look here before writing one
more of something:

| Interface | The modules behind it | Chosen by |
|---|---|---|
| `Authproto` | factotum's protocols, `/dis/auth/proto/*.dis` | the protocol's name |
| `Tlsgroup` (`module/tlsgroup.m`) | key-exchange groups, `/dis/lib/crypt/group` | what the directory holds |
| `RImagefile` (`module/imagefile.m`) | PNG, JPEG, GIF, WebP, AVIF, SVG readers | a table in `appl/lib/imgload.b` |
| `Docengine` (`module/docengine.m`) | PDF, image, Markdown, Mermaid, HTML | the document registry |
| `Filter` (`module/filter.m`) | deflate, inflate, slip | the caller |
| `Btos`, `Stob` (`module/convcs.m`) | character sets | `/lib/convcs/charsets` |
| `Command` | every command in `/dis` | the name typed |
| `Shellbuiltin` | the shell's `load std`, `load expr`, ... | the script |
| `Tool` (`module/tool.m`) | an agent's tools, `/dis/veltro/tools` | the agent's grants |

One more reader, protocol, engine or tool is a module that
implements the interface, and every program that loads the
interface has it unchanged. It is not a new program and it is not
a service.

**What it costs and what to mind.**

- A call through a module is a call: no process, no copy. This is
  the level to compose at for work done on every frame or sample.
- Each `load` gives a fresh instance with its own globals. Two
  users of a decoder that keeps state in globals each load their
  own (`appl/lib/imgload.b` does this for every picture).
- `load` returns `nil` when the file is absent or its functions
  do not match the type. Both are ordinary: check, and treat an
  absent variant as "not offered", not as an error to report.
- The type named in `load` may ask for fewer functions than the
  module has. The shell runs every command this way, through
  `Command`, an interface of one function, `init` (sh(1)): each
  command is a module of it, which is why a command can be loaded
  and called by another program as well as run.
- Name the header in the mkfile too (CLAUDE.md, "The stale
  bytecode problem"), or a changed interface leaves stale `.dis`
  files that fail to link.

"Modules compose too" in
[DESIGN-PRINCIPLES.md](DESIGN-PRINCIPLES.md) has the design side
of this.


## The gotchas that actually bite

**`>>` is a logical shift.** On Go you sign-extend with
`(x << n) >> n`; in Limbo `>>` does not sign-extend, so that
idiom silently produces the wrong value. Sign-extend explicitly
(`if(x > 128) x -= 256;` for a byte). This has caused real bugs
in this tree.

**`ref T` is zero-filled, but only since this tree fixed it.** A Go
programmer writes `b := ref Box; b.kind = kind;` expecting the other
members to be zero, as `&Box{}` would make them, and in InferNode
they are. They were not in Inferno: the compiler turned the
initializer-less form into the Dis `new` instruction, which sets
reference members to `nil` and leaves every `int`, `big`, `real`
and `byte` holding whatever the recycled heap block last held. The
paper says as much ("undefined if it occurs within a function"),
and the garbage differed between `emu -c0` and `emu -c1` because
their allocation histories differ, which made a layout bug in
Charon look like a JIT bug. The compiler now emits `newz` for this
form and the VM zero-fills `new` as well, so both modes agree;
`tests/refadt_zero_test.b` (driven under both by
`tests/host/refadt_zero_test.sh`) keeps it that way. If a module
compiled elsewhere must run on an older emulator, use the full
positional constructor `ref Box(0, 0, ...)` as Charon's `newbox`
does.

**No `defer`.** Clean up at exit points, or structure with a
single return path. Exceptions (`{ ... } exception e { ... }`)
exist for the error path.

**`int` is 32 bits.** Use `big` for 64-bit values, and mind the
conversions — they are explicit (`big x`, `int b`).

**Errors are strings by convention.** `nil` means success;
functions that can fail return `(result, string)` or raise
`"fail:reason"`. The runtime prints `%r` for the last system
error: `sys->fprint(sys->fildes(2), "open failed: %r\n");`.

**`spawn` is cheap, not free.** Dis threads cost more to create
than goroutines (channel operations are comparably fast). Spawn
for structure, not per-datum.

**Compile with the right toolchain, to the right target.** Use
the native `limbo` compiler on the host (never the hosted
`dis/limbo.dis`), and never invoke `limbo -o` by hand: the
module's `PATH` constant decides where the runtime loads from,
and a `.dis` compiled to any other path is silently ignored.
`tools/compile-limbo.sh <file.b>` reads the constant and emits to
the right place; `mk install` in the source directory does the
same. When a `.m` interface changes, every `.dis` built against
the old interface is stale and fails at load time with `link
typecheck` errors — rebuild the dependents (the post-merge git
hook does this after pulls).


## The shell

You will also write Inferno `sh`. It is rc-style, not POSIX — no
`&&`/`||`, `for i in x y { ... }`, different quoting — and POSIX
habits in it are the most common review comment we make. The
dialect has its own reference:
[INFERNO-SHELL.md](INFERNO-SHELL.md) — the POSIX→Inferno
translation table, the two runtime gotchas that have shipped as
real bugs, and the script conventions.


## Where tests go

Unit tests are Limbo modules in `tests/` using
`module/testing.m` — the API is `t.assert`/`t.asserteq`/
`t.fatal`/`t.skip`, deliberately close to Go's `testing.T`. See
the testing section of [CLAUDE.md](../CLAUDE.md) for the full
template, and `tests/example_test.b` for a copyable starting
point. Namespace-contract tests are written in Inferno sh under
`tests/inferno/`; host-boundary integration tests in POSIX sh
under `tests/host/`.
