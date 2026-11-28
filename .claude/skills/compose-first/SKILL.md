---
name: compose-first
description: Before writing any new program, service, tool, driver, daemon, module or kernel/emulator code in InferNode, adding a feature, option or mode to an existing one, or adding a dependency — find out whether existing name spaces, commands and modules already do the job, cut what must be written into pieces that compose (filters, modules, a server beside a tree), decide where each runs, and surface trade-offs to the user. Use whenever asked to build, add, make, implement, extend or port something, before any code is written.
---

# Compose before you write

The reasoning is in [docs/DESIGN-PRINCIPLES.md](../../../docs/DESIGN-PRINCIPLES.md):
"Compose before you write", "Write programs that compose", "Where the code
runs" and "Dependencies are a decision". This is the procedure. Do it
before opening an editor, for a new program and for a change to an old
one: a feature, option or mode added to an existing program goes through
steps 2 and 3 like anything else.

## 0. Start from the requirements

What has to be true decides what is built; the ladder below is how to
read the requirements, finding the least new software that meets them.
The examples illustrate; none is the answer to every request with its
name.

If no requirement is given, or it is unknown, start with the composition
(cheap, reversible, likely to meet the objective sooner) and say which
requirement you assumed, so the user can correct it. What costs the user
(new software, a dependency, the kernel) is still asked first.

## 1. Look before you build

Agents miss compositions because they do not know the pieces exist. Look
by the job, not by a name you would have to guess:

- `docs/PIECES.md`: the pieces by what they do (reach, files without a
  server, pipeline stages, pictures and sound, processes and keys,
  modules, formats).
- `tools/whatis | grep -i <word>`: a line for every manual page, and for
  each command with none. `man/1` (commands), `man/4` (file servers),
  `man/2` and `module/` (modules), `appl/lib/`. Read the page, and its
  BUGS, before using a piece.
- `docs/UNIX-HABITS.md` before writing a pipeline from Unix habit: the
  commands have Unix names and are not the Unix commands. `sort` has no
  key, `uniq` no count, `awk` compares fields as strings unless `+0` is
  added, `sed`'s match is `\0`, `xargs` stops after one line if its
  command exits, a script needs `load std` for `for` and `if`.
- "What the system already gives you" in DESIGN-PRINCIPLES.md: audit,
  provenance, durability under `/usr`, factotum/secstore, the wallet.
- `ns` in a running system: what is already mounted where.

Then state the job as a name space: what must be reachable, from where,
under what name.

## 2. Work down the ladder; stop at the first rung that does the job

1. **Name spaces.** `mount`, `bind`, `export`/`listen`, `import`, `cpu`,
   `rcmd`, `post`. For example, if the requirement is that connections leave
   through another InferNode machine, its `/net` mounted and bound over
   this one's meets it (early in boot for the whole system;
   `bind '#I' /n/localnet` first, so it can be mounted again over `/net`,
   by address, if it goes away). A VPN with other requirements may need
   more. Sound elsewhere is the far end's `/dev` bound in.
2. **Tools.** Pipelines, the shell's modules (`sh-std`, `sh-regex`,
   `sh-expr`), `sh-file2chan` for a script that serves a file, the host's
   programs through `os`. For a simple job the answer is the commands; no
   new software. A script that has grown a loop for every record or its
   own parsing is a program in the wrong language (about a millisecond a
   turn, and rc's quoting): go to rung 3. A kept script is `name.sh`
   beside the commands, installed by the mkfile, with a page and a test.
3. **Modules.** If code is needed, most of it is calls to existing
   modules (`bufio`, `styxservers`, `nametree`, `imgload`, `layers`,
   `nmea`, `jpeg`, `keyring`, ...).
4. **Build the composition, measure it** against the stated requirement
   (throughput, latency, clients, target machine). For each shortfall:
   first a better composition (more reads in flight, an encoder beside a
   feed), and only then the one missing mechanism, served as files so the
   rest stays composed.

**Run it.** Show the commands as they ran, with their output, from a
script file (`sh file`; `sh -c` with nested quotes goes wrong). If you
could not run it, say "not run": pages leave out edges (`post` does not
return: `&`; `/mnt/name` must be made; a bare `=` is syntax;
`docs/INFERNO-SHELL.md` has the list). If the composition needs parsing
or arithmetic only to find its input, the server is missing a file:
say so and propose it.

New software needs a composition built or shown impossible, failing a
stated requirement a better composition cannot meet. "Cleaner as one
program" and "I didn't know it could" are not reasons.

The real exceptions are few: the host's own processes (in hosted
InferNode they do not use its `/net`), and a far end that does not speak
9P. Name the requirement the composition cannot meet; most claimed
exceptions are a bind made too late or in the wrong name space.

**Say what the composition trusts.** Every mount, bind and `os` changes
somebody's authority:

- imported: the far end carries or answers it (a mounted `/net` sees
  every connection and name lookup);
- exported: every key holder gets it (`export /prog` lets them kill;
  `export /net` lets them dial as you). Export the least: the directory,
  read-only where reading is the job (`post -r`), authenticated (`-k`),
  never `-A` across a network;
- `os`: the user's whole host authority, outside every name space. Fine
  on the user's own trusted files; not for bytes from a stranger; a host
  program used repeatedly is a host service (step 4);
- a bind in boot or a profile changes the whole machine: ask first.

Agents that live in InferNode do not compose their own name space: the
harness builds it from grants (`appl/veltro/SECURITY.md`).

"Shown impossible" means the missing mechanism named and the places
looked for it ("nothing in `man/1`, `man/4` or `module/` runs a
detector; the feed and the overlay exist"), not "a composition would be
awkward".

## 3. If something must be written, cut it into pieces that compose

The blob is the easy thing: one program that fetches, transforms,
formats and displays, a flag for each variation. Do not write it.

1. **List the jobs**: where the data comes from, what is done to it,
   what form it leaves in, where it goes. A job that already exists is
   not written (`read`, `grep`, `sort`, `topng`, `auplay`, a viewer). A
   job useful without the others is a program or module of its own.
2. **Choose what stands between the pieces**: a pipe for one reader, one
   direction, nothing to steer; files (a server, bound in) for several
   readers, control, a late joiner or another machine.
3. **A command is a filter unless it cannot be.** One job. The files
   named, or standard input when none is. Data alone on standard output;
   diagnostics on standard error; failure as the exit status
   (`raise "fail:..."`). Text another program reads: a record a line,
   fields by position or `attr=value`, read back in the form written.
   Binary streams in a format the tree has (image(6), audio(6)'s
   header). No prompt, no banner, no knowledge of what is on either side.
4. **An option is a question about another program.** A flag that
   selects, sorts, counts, reformats, saves, repeats or displays is
   `grep`, `sort`, `wc`, a filter after, `>`, a loop or a viewer. Keep
   flags that change how the one job is done.
   **This holds when the user asked for the flags.** "A program that
   keeps the classes I name with -c, sorts by score and writes the file I
   name with -o" is a request for a result, in the words of other
   systems. Deliver the result as the pipeline (`grep ... | rank |
   detjson > file`), write only the pieces that do not exist, each
   usable alone, and say in two lines what you did instead of the flags
   and why; the one-program form is then the user's to ask for. Do not
   build it first and mention the alternative after.
5. **The reusable half is a module**: a parser, codec, protocol or
   arithmetic a second program could want goes in `module/x.m` and
   `appl/lib/x.b` with its own test; the command is a few lines round
   it. Name the new header in the mkfile (`tools/check-mkfile-deps.py`).
6. **A server does one thing to a tree**: read one mounted tree, serve
   another beside it (`videnc` after a feed), not a mode in the server
   that was there.
7. **Changing an existing program**: a second job is a new program
   beside it or a filter after it, not a flag. If the code you are in
   already does two jobs, say so and propose the cut (what moves where,
   what calls it afterwards); do not restructure it unasked.

Do not overdo it: stages that only ever run together in one order are
one program. Cut where a second use is plausible.

**When speed decides.** This is a preference with a price, not dogma.
A pipe is a copy and a process switch, a 9P read a round trip, a text
record formatted and parsed. Where a path is crossed for every frame,
sample or pixel, or has a deadline, fuse it:

- per pixel or sample: one loop (`$Bayer->merge` is one pass, in C);
- per frame or block: a module call, or threads joined by channels, in
  one process (vidplay9p calling `remap` and `layers`), never a pipe
  between programs: a channel is 0.35 µs, a pipe or any 9P round trip
  10 to 30;
- per stream or session: files and pipes, as everywhere else.

Fuse inside, compose outside: keep the file interface others already
read (camsrv is one program serving the common feed schema). A live
source lets a slow reader skip (numbered frames, the newest, skips
counted), not hold it back. The burden is a number: the rate or
deadline, and a measurement of the composed version or arithmetic that
settles it; "it would be faster" is not one, and most code is not on a
hot path. docs/BENCHMARKS.md, "What a boundary costs", has the figures
(`tools/boundary-bench` makes them here): a pipe, a file and a 9P server
cost the same, so choose among them by shape; a link is eight local
round trips and an open ten reads, so hold files open and keep reads in
flight; a larger message buys throughput with delay and memory;
encryption costs bulk, not small messages. Try the cheaper repairs first (more reads in flight, an
encoder beside the feed, `-c1`). Say which boundary went and what can no
longer be put there; a close call is the user's.

The models: `read ... | i420 w h | topng` (a still from a feed, no
snapshot program), `vision/detect | grep | vision/draw` (vision(1)),
`sdr/fm < /mnt/sdr/iq | auplay /fd/0` (sdr(1)), `ns | ns2mmd | wm/page -s`.

## 4. Decide where each piece runs

Safest first:

1. **Limbo** — the default; security-relevant logic, anything that must
   run native and on phones, small open protocols. Measure under `-c1`
   before calling it slow.
2. **A host service over 9P**, local or remote — host hardware, large
   foreign libraries, vendor SDKs, heavy compute (llmsrv's backends,
   `tools/trtsrv`). The InferNode side is an adapter: a mount, the file
   contract, a man page. Treat it as an untrusted 9P server:
   authenticated mount, narrow grants, answers validated.
3. **A builtin module in C** — a measured hot loop that must run where
   there is no host. It runs with the kernel's authority; every argument
   hostile, edges tested.
4. **A kernel or emulator device** — last resort: hardware, or a platform
   API only the emulator's process can call. Drivers in Limbo first. An
   emulator device is kernel code; binding in a local host service beats
   building one in.

## 5. Dependencies: ask, never decide

Any new third-party library, crate or package, in the tree or in a host
service kept in the tree, is the maintainer's decision. Stop and ask
(an outside contributor opens an issue first) with: the alternatives
tried (composition, existing module, out-of-tree host service, rewrite),
whether it ships or is linked into emu or the kernel, how it is pinned
(exact version plus lock file or hash), and why it is worth the risk
(maintenance, use, history, reach, removal). A tested rewrite against
the original's answers is often the safer choice. Never port GPL code.

## 6. Surface the trade-offs

Decide what the rules settle (`/mnt` vs `/n`, text not JSON). Do not
decide tensions: whether a shortfall justifies new code, whether an
exception holds, host service vs builtin module (isolation vs
portability), any dependency. Put them to the user: the options, what
each costs, your recommendation.

## 7. Then, and only then

- Rungs 1–3: show the commands. No proposal needed.
- Either way, explain what you did in the guidance's terms: what was
  composed, the requirement it meets (stated or assumed), what it trusts
  (imports, exports, anything on the host), what it does not cover, and the section of DESIGN-PRINCIPLES.md that explains it. A few
  lines, so a user new to InferNode learns how it works; not a lecture.
- New software: a proposal issue (`.github/ISSUE_TEMPLATE/service_proposal.md`)
  starting with the composition tried and where it fell short, then the
  pieces it was cut into and the namespace sketch. A new command's man
  page and a test show it in a pipeline or mount with programs it was
  not written for. For a 9P server, continue with the `ninep-server`
  skill; for emulator C, `emu-dev`.
