# InferNode Design Principles

How to think about design in this system — for human contributors
and AI agents alike. Read this before designing anything new.

Status: convention. The normative short form is the Design
Principles section of [AGENTS.md](../AGENTS.md); this document is
the reasoning behind it.


## Why this document exists

InferNode is a modernized Inferno® OS, and it inherits a design
tradition — Plan 9's — that is coherent, minimal, and different
from what most contributors arrive knowing. Solutions that are
idiomatic elsewhere (a REST endpoint, a JSON config, a policy
middleware, a client SDK) are foreign here, and foreign paradigms
do not compose with this system: they bypass the namespace, they
break the tool ecosystem, and they turn one security chokepoint
into two.

The practical consequence is blunt: work designed the foreign way
usually needs major revision before it can merge, which wastes
your time and ours. This document exists so that doesn't happen.
It explains the head-space, so you can design correctly from the
first sketch — and it explains *why*, because rules without
reasons get misapplied at the boundaries.

If you take three procedural rules from this page, take these.
**First, assume the system can already do it.** Most new
capabilities are a composition of name spaces, commands and
modules that already exist, and the right deliverable is a
few `mount`s, `bind`s and a pipeline, not a program ("Compose
before you write", below). **Second, when something new really
must be built, design the file interface first, and show it to
us before you build.** In this system the file interface *is*
the design. A twenty-line namespace sketch can be reviewed in
minutes; three weeks of code cannot. **Third, whatever you
write should itself be a piece.** One job, standard input to
standard output or one tree served beside another, text the
next program can read, the reusable half a module ("Write
programs that compose", below), so that the next job is a
composition that includes yours.


## The worldview

Four statements, each meant literally:

**Everything is a file.** Not "many things have file-like
wrappers" — everything. Networks (`/net/tcp/0/data`), processes
(`/prog/123/ctl`), the screen (`/dev/draw`), the LLM
(`/mnt/llm`), payments (`/mnt/wallet`), the audit trail
(`/mnt/audit/log`). Unix had this as a nice idea applied
inconsistently; Plan 9 took it seriously, and InferNode inherits
that seriousness. When you add a capability to the system, you
add it as files.

**The filesystem is the API.** A new service is a 9P file
server, not a library, not an RPC endpoint, not a daemon with a
bespoke socket protocol. Any program in any language — and any
AI agent — can use it with `open`, `read`, `write`. No SDKs.
No protocol buffers. Just files. And the universality runs both
ways: a service written in *any* language integrates by serving
9P — Limbo is the language of the canonical in-tree core, not an
entry requirement for connectors and ancillary services, which
live outside the tree and meet the system at the mount point.
(This is conceptually what MCP does for AI tools, except the
protocol is forty years simpler and every existing tool already
speaks it.)

**The namespace is the schema.** The directory hierarchy carries
the structure that other systems put into JSON objects, schemas,
and API documentation. `/mnt/sensors/station-1/temperature`
containing `22.5` needs no parser and no spec. Design the tree
and you have designed the interface.

**Text is universal.** Data crossing a 9P interface is plain
text: one value per file, one record per line, fields
space-separated. Every shell tool, every pipeline, and every
LLM consumes it natively. The full argument, with the record
format conventions, is in
[9p-data-conventions.md](9p-data-conventions.md) — read it
before serving any data. JSON is legitimate exactly at external
boundaries (an HTTP API you call, an LLM wire format you speak)
and is kept out of the namespace itself. When an adapter must
speak JSON outward, design the 9P surface as if the adapter will
one day be removed — because it will.


## Namespaces: the part you must internalize

This is the deep idea, and the security model falls out of it.

### Per-process, built, not given

On a conventional OS the filesystem is a shared fact: every
process sees the same tree, and access control is a pile of
checks layered on top. In InferNode every process has its *own*
namespace — its own private view of what exists. A namespace is
built, not given: it starts from what the parent chose to pass
down, and it is composed with two operations, `bind` and
`mount`, which graft trees onto names. Two processes can look at
`/mnt/llm` and see different servers, or one can see nothing
there at all. Composition replaces configuration: where another
system has a config file naming a backend, this system *mounts
the backend at the name the consumer already uses*.

### Authority is the namespace

Here is the inversion that makes this a security architecture
and not just an ergonomic one. On conventional systems a process
inherits the full authority of its user ID, and "least
privilege" is bolted on afterwards as policy that code must
remember to consult. InferNode inverts this: **a process's
authority *is* its namespace. If a name is not bound, the
process cannot express it.** There is no `/etc/passwd` to deny
access to, because it is not in the namespace at all. No ambient
authority; nothing to forget to check.

This is what documents in this repo mean by the phrase "by
construction": the property is structural — there is no code
path that could violate it — rather than a runtime check that
could be bypassed or misconfigured.

### Denial is absence, and that matters

An agent confined to `/appl/veltro` that tries to read
`/appl/cmd/date.b` does not get "permission denied." It gets
**"file does not exist"** — because in *its* world, the file
does not exist. This is called the truthful environment, and it
has a real security payoff: there is no probing oracle. A
confined process cannot map the shape of what it is being denied,
because denial and nonexistence are the same observation.

If you ever find yourself writing a check that produces an
"access denied" error for a path an agent can name, stop: the
right fix is almost always to make the path unnameable instead.

### Attenuation composes downward

Namespace restriction is an allowlist operation: a shadow
directory is built containing only the permitted entries and
bound over the original (`restrictdir()` in
`appl/veltro/nsconstruct.b`; the model is specified in
[appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md)). Because
a child forks an already-restricted namespace and can only
narrow it further, delegation is safe by default: a subagent can
be handed exactly `/mnt/mcp/one-server` — or a single tool —
and it cannot reach anything its parent didn't have. Grants
shrink monotonically down the process tree. You never need a
policy engine to reason about what a delegation chain can do;
you read its namespace.

The agent side of this is worth noting: each turn, the running
agent's actual namespace is injected into its context, and
`cat /tool/tools` shows the restricted view, not the full
catalogue. The enforcement mechanism and the agent's
self-knowledge are the same object. There is no concept of an
"unavailable" tool — an ungranted tool simply isn't there.

### Part of this is checked by machine
### Where the name space is not the whole answer

"Nothing to forget to check" is true of names. It is not true
of everything an agent can do, and the tree does not pretend it
is. Some effects cannot be expressed as a name's presence or
absence, and each has a second mechanism, written down in
[appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md) with the
tests that hold it:

- *A destination is not a name.* A tool that may use `/net` can
  dial anything, so the tools that fetch from the web reach
  public addresses only, by a check (`publicnet`) made before
  the request and again at every redirect.
- *A write the user has not seen.* A folder granted for writing
  is not written: each call's writes are staged in an overlay
  and reach the folder when the user promotes them.
- *An effect with no proposal to hold it.* Applying a task's
  staged changes, sending a text message and placing a call are
  asked of the user by the coordinator before the call is sent
  (the gate), because there is no file whose absence would do.
- *A tool that keeps a wider name space.* `git`'s worker keeps
  the name space the tool server started in and holds its
  boundary by checking names. It is the one such tool, it says
  so in its manifest, and for that reason it is in no default
  delegation budget.
- *What a sentence does to a model.* "The honest boundaries",
  below.

These are exceptions with reasons, not a second design. The
order of preference stands: make the thing unnameable; if it
cannot be, make the effect a proposal someone else commits
("Mechanism, not policy"); only then a check, in one place,
shared, with a test that fails without it. A new check on a path
the caller can name is still the smell it was. And a design
that needs one of these says which, and why the name space
could not do it.

### This is checked, not merely asserted

The namespace isolation property — that a mount performed in one
process group never appears in another's mount table except by
its own action — is stated as a TLA+ invariant and model-checked
exhaustively at small scale (the medium run is incomplete), with
SPIN models of the locking and of three fixed races and CBMC
harnesses over `pgrpcpy` (`formal-verification/`). Those are checks
of a specification and of one function's deep copy; the TLA+ model
cannot express shared mount structure, so it does not by itself
rule out the C bug. The claim
"a small TCB you can actually verify" is the project's thesis;
design that respects the chokepoint keeps the thesis true.
Design that adds a second enforcement path dilutes it.


## Compose before you write

The procedure for what this section and the next argue is the
`compose-first` skill, and [COMPOSITION-CASES.md](COMPOSITION-CASES.md)
has these decisions as they were made, with what was weighed
and what would have changed each. Where a rule here and a case there
seem to pull apart, the case is the better guide: it has a problem
attached.

Pike and Kernighan's "Program Design in the UNIX Environment" (the
paper behind "cat -v considered harmful") ends on the point this
section is built on: a problem is solved by finding the right
primitive operations and putting them in the right place. It was
written before Plan 9 and Inferno, and what those added is more
places. Here a function can live in an option of a program, in a
program, in a module, in the name space, or on another machine,
and most of the primitives already exist in one of them. So most
of the work is arranging, and the commonest mistake, for agents
above all, is not a bad file interface. It is writing software at
all, on one machine, when the system already did the job once its
pieces were arranged.

**The paper, in short.** It is seven pages; read it
([Program Design in the UNIX Environment](https://harmful.cat-v.org/cat-v/unix_prog_design.pdf)).
What it says, for those who have not yet:

- `cat` concatenates files. Berkeley's had grown `-s`, `-n`, `-b`
  and `-v`. The first three were jobs `sed`, `awk` and `pr`
  already did. `-v`, making strange characters visible, was a
  new function, and still did not belong: it confused `cat`'s
  job, collecting data, with what `cat` happens to be used for.
  A program that collects data should not change it. The
  function became `vis`, a program of its own, where its
  options are variations on its one job.
- So each time: an option, or a program? An option when the
  program already has the right job. Otherwise a program, as
  general as it can be, its default the common case, cooperating
  with the others.
- An `ls` that prints columns when its output is a terminal
  behaves differently by where it is put, and locks a general
  function inside one program. "Programs should not attempt
  special solutions to general problems."
- What every program wants (file name patterns, paging, history,
  editing what was typed) is environmental. Put once where all
  programs get it, it changes none of them.
- "The key to problem-solving on the UNIX system is to identify
  the right primitive operations and to put them at the right
  place." And: "One thing that UNIX does not need is more
  features."

A design that adds a table, a switch, a registry or a check has
added a feature. Before it, ask the paper's question of the code
that is there: which program has grown a second job, and where
is the place its pieces should have been put?

The requirement comes first: which traffic, which machines, what
peer, what guarantees. Everything below is how to read it, and no
example here is the answer to every request that shares its name.

**Sketch the composition first.** There are three levels of
composition here, and a job may use one, two or all of them:

| Level | What is composed | Written as | What chooses the parts |
|---|---|---|---|
| Name space | machines, devices, services | `mount` and `bind` lines | mount and bind |
| Commands | processes on a stream | the pipeline | the shell |
| Modules | functions in one process | a `.m` interface and the modules that implement it | the path given to `load`, so a bind |

The name space is not one more level beside the others. It chooses
the parts at each: which machine a file comes from, which program
a name runs, which module a path loads. That is what respecting it
means, and it does not mean that every job is a mount.

Before deciding what to build, write what the user will have when
the job is done, at each level the job has, every part marked have
or missing. For the name space that is what ns(1) prints: `mount`
and `bind` lines, each with the machine it comes from. Then the
two or three commands typed in it.

```
mount -k key 'tcp!pi!5640' /mnt/video        # the Pi's camera     have
mount -k key 'tcp!jetson!5641' /mnt/vision   # the Jetson's GPU    have
bind -a /mnt/vision/1/layer /mnt/video/0/layer   # boxes over it   have
; mpeg/vidplay9p /mnt/video/0
```

A job with no name space to speak of says so in a line, and is
sketched as its pipeline, or as an interface and its modules:

```
# name space: nothing new
; grep 'class=dog' found | vision/rank | vision/detjson -p > out.json
#                          missing       missing
```

Do not draw mounts a job does not need. The first form of this
rule asked for a name space sketch before anything at all, and an
agent told to draw mounts for a filter, an option or one more
codec concludes that the missing piece is something served. Most
missing pieces are not. The name space part carries the weight
when the job touches another machine, a device, an outside
service, state several programs share, control, or what an agent
may reach; then it is written in full.

The sketch does the deciding. If everything in it exists, the job
is a composition: run it and show it. What is marked missing is
the only thing to consider writing. It also turns what an agent
misses into something it can see. Most missed compositions were
never weighed and rejected; the pieces were not known to be there.
So look by the job, not by a name you would have to guess:
[PIECES.md](PIECES.md) lists the pieces by what they do,
`tools/whatis | grep -i <word>` searches a line for every page of
the manual, and "What the system already gives you", below, has
the rest.

**Other machines are a question, and it is asked.** Of every job,
the ones whose name space is "nothing new" too. A sketch with
one machine in it may be the requirement, or it may be habit: the
network's form of the monolith is everything built on the host the
request arrived at, while the camera, the GPU, the disks and the
display are each somewhere else. Tested, agents told what machines
existed used them every time; the single-host design came from not
knowing (`tools/principles-eval`). So:

- *Look.* `ns` shows what is already mounted, registry(4) what
  has been announced, and the user may keep a description of
  their machines.
- *Ask.* If that does not settle it, ask the user: what other
  machines are there, what does each have, and which may this job
  use? It is one question, asked early and beside the first
  sketch, not after the design. The work that does not depend on
  the answer goes on meanwhile, and what was assumed is said.
- *Propose.* Where part of the job would plainly sit better
  elsewhere, say so, with the line of the sketch that would
  change, whether or not such a machine is known to exist. The
  signs are few:
  - it needs hardware this machine lacks (a GPU, a camera, a
    radio, a screen): mount the machine that has it;
  - it must go on while this machine sleeps, moves or is closed
    (a watch, a schedule, a log): run it on one that is always
    on, and mount its results;
  - the data is large and already somewhere: take the program to
    the data (cpu(1)) or mount it, and do not copy it here;
  - two machines want the same state: one copy, mounted, before
    two copies and something to reconcile them;
  - a key should not leave where it is kept: use it through that
    machine's factotum.
- *Say what it costs.* The other machine is trusted with what it
  serves ("What a composition trusts"); the link costs round
  trips ("When speed decides"); and when it is away, that part of
  the job stops. A proposal says what happens then.

A proposal is not a decision. Using a machine the user did not
name, exporting from one, or starting something on it at boot is
theirs to approve. Nor is spreading a job across machines a
virtue: when everything it needs is here, a second machine adds
only a way to fail.

**Sort what is missing.** For each part marked missing, the
paper's three cases:

1. *Existing tools do it.* Compose them. If it will be used
   again, keep it under a name, as a command like any other.
2. *It is a variation on a job some program already has.* It is
   an option of that program, or one more module behind an
   interface the program already loads ("Modules compose too").
3. *It is a new function.* Write it: as general as it can be,
   doing the common thing by default, and cooperating with the
   rest ("Write programs that compose").

Three questions tell them apart.

- *Can the lack be named in a sentence, with where you looked?*
  "Nothing in `man/1`, `man/4` or `module/` runs a neural
  network; the feed, the picture and the overlay exist and are
  composed; the detector is the one piece to write" is the case
  for visionfs(4), in two lines, and needed no failed prototype.
  "A composition would be awkward" names no mechanism and no
  place looked. "I did not know the system did that" is a reason
  to look.
- *Is it environmental or functional?* What every program would
  want (reaching another machine, a key, encryption, selecting,
  sorting, saving, showing) is not a function of this program. It
  goes in the name space or the pipeline, once, for all of them.
  The paper put such things in the shell and the terminal; here
  the name space takes most of them. What only this job does
  belongs in the program.
- *Does the requirement hold a guarantee a script cannot give?*
  A deadline, all or nothing, surviving a restart, bytes from a
  stranger. Then it is case 3, whatever a script could
  approximate.

*An example: a VPN.* Say the requirement is that this machine's
connections leave through an office machine that runs InferNode.
Reaching the network through another machine is something every
program that dials wants, so it is environmental, and no tunnel
is written. The office runs
`listen -k key 'tcp!*!5650' {export /net}`; here:

```
mount -k key 'tcp!office!5650' /n/office
bind '#I' /n/localnet
bind /n/office /net
```

Every connection dialled afterwards in that name space is the
office's, its names resolved by the office's `cs`, the link
authenticated and encrypted by the mount; this machine's own
stack carries only the mount. The details are the part worth
learning: the mount is dialled through the local `/net` before
the bind replaces it; only programs started after the bind see
it, so for the whole system it is done early in boot; and the
local stack is kept at `/n/localnet` because, if the office goes
away, `/net` is hung up with it, and
`mount -k key '/n/localnet/tcp!192.0.2.10!5650' /net` brings it
back by address. `tests/host/net_import_test.sh` runs all of it on
two emulators. A peer that will not run InferNode, or host
programs that must use the tunnel, are other requirements, and
each would be a missing mechanism named in a sentence.

**Answer in stages.** *Now:* the composition that works today.
*Next:* the small piece that would make it better. *Only if:*
what would justify more, as a number. For a large job the
composition is the first version, not a sketch to throw away:
build it, run it against the real requirement (the throughput,
the latency, the clients, the machine) and find where it falls
short. A better arrangement usually repairs it. A 9P stream
across a network was slow because each read waited for its
reply; the fix was several reads in flight (parread(2)), not a
socket. Raw frames between machines were too large; the fix was
an encoder serving `jpeg/` beside the feed (videnc(1)), with the
feed, the display and the transport still compositions. Only
when no arrangement meets the requirement is the one missing
mechanism written, and it is served as files so that everything
round it stays composed.

A script is the right size while it is a pipeline with a little
glue. Once it has a loop that runs for every record, or parses
with string functions, it is a program in the wrong language (a
turn of a shell loop costs about a millisecond and nothing checks
its types), and thirty lines of Limbo over `bufio` and `string`
are the smaller thing to own. A script that is kept is a command
like any other: `name.sh` beside the commands, installed by the
mkfile, with a manual page and a test.

**When composition is the wrong answer.** There are real cases,
and each can be named. The guarantee a script cannot give, above.
Speed: a path crossed for every frame or sample, or one with a
deadline ("When speed decides"). And reach: a composition inside
InferNode does not reach the host's own processes, and a far end
that does not speak 9P (a commercial VPN endpoint, a vendor's
API) has to be spoken to in its own protocol, which is new code.
Even then the result is served as files (a `/net`, a
`/mnt/<app>`), so everything above it is still a bind. Most
claimed exceptions turn out to be compositions made in the wrong
place: a bind too late, or in the wrong name space.

**Run it.** A composition is shown as it ran: the commands and
their output. One put together from manual pages and not run says
so, in those words, and is not finished. The pieces have edges
the pages do not always give (`post` does not return, a camera's
frame 0 is gone after eight more, `sleep` takes whole seconds),
and a composition that fails at the first of them is worse than a
program, because it looked like less work.

**What a composition trusts.** The security half of this
document says a process's authority is its name space. The
converse is the part to remember while composing: every mount,
bind and `os` changes somebody's authority, and a composition
is not finished until it says whose and by how much.

- *What is imported is trusted.* With the office's `/net` bound
  over this machine's, the office carries every connection made
  here and answers every name looked up: it can read what is not
  encrypted end to end and send a connection anywhere. That is
  what a VPN is, and it is still a decision. A mounted server's
  answers are input from that machine, to be treated as the
  machine is trusted.
- *What is exported is granted.* `export /net` lets every
  holder of a key dial from the office's network as the office.
  `export /prog` lets them kill its processes, not only list
  them. Export the least that does the job: the directory, not
  the root; read-only where reading is the job (`post -r`,
  `Sys->EXPREADONLY`); authenticated (`-k`, a certificate),
  never `-A`, across anything but a pipe to a command this
  machine started.
- *`os` leaves the name space.* A host command runs with the
  user's whole authority on the host, confined by nothing here,
  and what it is given is parsed by code that is not ours. At
  the user's own shell, on files the user trusts, that is the
  right tool. It is the wrong one for bytes from a stranger (a
  download, a message, a peer's stream), and it is not something
  an agent has: a tool call can attach no device and has no
  `/cmd` (SECURITY.md). A host program used again and again is a
  host service with a file interface ("Where the code runs"),
  where its answers are treated as an untrusted server's.
- *A bind made for the whole system is the user's.* Done in one
  shell, a composition is undone by leaving the shell. Done in
  boot, or in a profile, it changes what every program on the
  machine reaches, and it is put to the user first with what it
  changes.
- *An agent's name space is composed for it, not by it.* What an
  agent can reach is built by the harness from its grants
  (`tools9p`, `nsconstruct`); `bind` and `mount` in a tool call
  are gated, and the composition an agent's task needs is asked
  for as a grant. This section is for the people and coding
  agents who build the system; the agents that live in it are
  under [appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md).

So what is shown for a composition includes a line on trust:
what it imports and from whom, what it exports and to whom, and
anything that runs on the host.

**What goes to the user.** Decide what is cheap to undo, and say
what was assumed so it can be corrected. Put to the person you
are working for, before doing it, whatever costs them: new
software, a dependency, the kernel, a bind in boot, an export,
another machine put to use, and any trade-off the rules do not
settle (whether a measured shortfall justifies new software,
isolation against portability in "Where the code runs"). Give
the options, what each costs, and a recommendation; a contributor
puts it in the proposal issue. What the rules do settle
(`/mnt/<app>` or `/n/<source>`, text not JSON) is not a question,
and asking it is noise.

**Where a rule bites, ask, and explain.** The rules here are
strong, and a strong rule is sometimes wrong for the job in hand.
A server that is earned looks like one that is not until the
requirement is known, and the agent often does not know it. So
during design, before any code, the agent stops and asks when:
the user asked for one kind of thing (a daemon, a service, a
program with these flags, a sync, a tunnel) and the rules point
to another (a mount, a filter, a module, one copy); when it is
about to choose a level above the lowest, or to refuse one; when
two rules pull apart; or when the answer turns on a fact about
the user's machines or use that it does not have.

Neither silence is right. Building what was asked gives the user
a daemon they did not need. Building something else gives them an
answer to a question they did not ask, in terms they may not know.
Many users have not met the alternatives: that another machine's
files can be mounted, that one copy can be shared in place of
two kept in step, that a format is added as a module. The
question therefore carries the explanation:

- what was asked, in the user's words;
- the alternative and how it works here, in two or three plain
  sentences, with the commands they would type;
- what each gives and costs them: what must be started, kept
  running and watched; what happens when it fails or a machine is
  away; what else can then use it;
- what would make the thing they asked for the right one;
- a recommendation, and what goes on meanwhile.

An agent is usually asked to get on with it, and during the work
it should. Design is the exception, because it is where the user
and the agent come to mean the same thing, and a wrong turn there
is paid for in everything built after. One question with its
reasons costs a minute. This is not leave to ask about
everything: what the rules settle is not a question, and what is
cheap to undo is decided and said.

A job that turned out to be a composition needs no proposal: show
the sketch, what ran, what it trusts and what it does not cover,
in the terms of this document, so that a user who does not yet
know how InferNode works learns it from a few lines. A proposal
for new software ("Proposing a new service or tool", below) starts
from the same sketch, with the missing line marked.


## Write programs that compose

The section above decides whether to write. This one is about
what is written when the answer is yes, and about every change
made to a program that already exists. A new program is not only
a consumer of the system's composability; it owes some back. The
next person, or agent, sketching a composition should find it
there as a piece.

The paper's warning is that programs "should not attempt special
solutions to general problems". The easy thing is one program
that fetches, decides, formats and displays, with a flag for each
variation. It works the day it is written and composes with
nothing. The same code, cut where its jobs meet, is three small
programs and a module that the next ten jobs use unchanged.

**Write its manual page first.** List the jobs: where the data
comes from, what is done to it, what form it leaves in, where it
goes. Each job that would be useful without the others is a piece
of its own, and each that already exists is not written. If the
NAME line needs "and", or the EXAMPLES cannot show the piece
beside programs it was not written for, the cut is wrong. What
stands between the pieces follows "Compose in space, in time, and
in both", below: a pipe where there is one reader and nothing to
steer; files where there are several, or control, or another
machine.

*A still from a camera, as a PNG.*
Wrong: `camsnap -f png -s 410x308 -o still.png /mnt/video/0`,
one program that opens the feed, converts the colours, encodes,
and writes the file, with a flag for the format and another for
JPEG's quality next month.
Right: `read -o $at $size < /mnt/video/0/frame | i420 $w $h | topng > still.png`,
the size from the feed's `fmt` and the frame's place from its
`status` (i420(1) has the lines).
Why: `read` already cuts bytes from a file, and the feed is
already a file. `i420` knows nothing of where its frame came
from and `topng` nothing of video, so `tojpg` in `topng`'s place
is JPEG with no flag added to anything, and both encoders serve
every other program that has a picture.

The example teaches a second thing. Working out `$at` takes two
lines of `sed` and arithmetic, because a camera's feed offers
its frames by number and has no file that is simply the newest
one. When a composition needs parsing or arithmetic only to find
its input, the piece on the other side is missing a file. Say
so, and propose the file; do not bury the gap in a script, and
do not write `camsnap` to hide it.

**A command is a filter unless it cannot be.** Each convention
exists so that the program can stand anywhere in a pipeline:

- *One job.*
- *Input from the files named, or standard input when none is.*
  Then a file, a mount, another machine or another program are
  all the same to it.
- *Output is the data and nothing else*, on standard output: no
  banner, no progress, no "done". Diagnostics go to standard
  error, and failure is the exit status (`raise "fail:..."`).
- *Text another program can read*: one record per line, fields
  by position or as `attr=value`
  ([9p-data-conventions.md](9p-data-conventions.md)), read in the
  form it is written, so `grep`, `sort` and a person can stand
  between any two stages. Binary data is a stream in a format
  the tree already has (image(6), audio(6)'s header).
- *No knowledge of the neighbours*: not where the input came
  from, what will read the output, or whether there is a
  display. `vision/draw` "knows nothing of models: the records
  may have come from anywhere" (vision(1)), so
  `vision/detect *.jpg | grep 'class=person' | vision/draw` has a
  selection nobody wrote, and a person, a file or another
  detector can stand in the same place.
- *No interaction.* A prompt stops a pipeline.

**An option is a question about another program.** Before
adding a flag, to a new program or an old one, ask whether it
selects, sorts, counts, reformats, saves, repeats, displays or
reaches another machine: those are `grep`, `sort`, `wc`, a filter
after, `>`, the shell's loop, a viewer and a mount. A flag is
right when it changes how the program does its own one job (`-t`
thresh, `-m` model) and wrong when it does a second job on the
way out, which is why `cat` here takes no options. A request that
names its flags ("keep the classes I give with `-c`, write the
file I name with `-o`") describes a result in another system's
vocabulary, not a decision that those jobs belong in one program:
deliver the result as pieces, say in two lines what stands in
place of the flags, and leave the one-program form theirs to ask
for (case 5 of [COMPOSITION-CASES.md](COMPOSITION-CASES.md)).

**The reusable half is a module.** A parser, a codec, a protocol
or an arithmetic kernel written inside a command is lost to the
next program. Put it in `module/x.m` and `appl/lib/x.b` with a
test of its own, and let the command be a few lines round it:
`sdrdsp` is behind `sdr/fm`, `sdr/am` and sdrfs; `layers` draws
overlays in wm/camera, vidplay9p and Matrix's video pane alike.
The test: could a second program want it without wanting this
command's arguments, files or output?

**Modules compose too.** Limbo links at run time. A `.m` file is
an interface, `load` takes a path, and any module at that path
that implements the interface will do. A programmer from C or Go
reads `load` as an import and misses what follows: one interface
can have many modules behind it, a program can choose among them
while it runs, and because the path is a name in the name space,
a bind chooses the set without the program knowing. The tree is
built this way already. factotum(4) loads its protocols by name
from `/dis/auth/proto`. tls(2) offers whatever key-exchange
groups are in `/dis/lib/crypt/group`, each a module of one small
interface (`module/tlsgroup.m`), and a machine that must speak
one group has one file bound there. The image readers are
modules of `RImagefile` (imagefile(2)), the document engines of
docengine(2), the character sets of convcs(2), the compressors of
filter(2); the shell's builtins are loaded (sh(1)), and so are an
agent's tools.

So before a new program, a table of variants or a mode, look for
the interface the job is one more implementation of. One more
reader, protocol, engine or tool is a module and perhaps a row,
and every program that loads the interface has it unchanged
(case 13 of [COMPOSITION-CASES.md](COMPOSITION-CASES.md)). And
when writing something with variants, give them one interface and
a directory. This is the level for what runs for every frame or
sample ("When speed decides"): a call, not a pipe, and still
composed.

**Take the lowest level that does the job.** In order: a function
in a program that exists, or a module behind an interface that
exists; a module of its own; a command; a file server; a process
that stays running. Each step is more to own, to start, to secure
and to keep running. A file server is for what a command cannot
hold: state between calls, control, several readers at once, a
late joiner, another machine. A filter served as files, with one
client, no state and nothing to steer, is a command with ceremony
round it.

**A daemon is a smell, a 9P server included.** Something started
at boot, or left running when nobody has asked it for anything,
costs a process, a start order, a failure nobody is watching and
a place in every name space it is bound into. Ask what state,
control, clients or deadline it holds that a command run when
wanted, a file, or a server started by the mount that uses it
(`mount {cmd} dir`) would not. "It watches" and "it keeps things
in step" are not answers: look for the file that already says
what it would watch, the one copy that could be mounted in place
of two (case 9), or the machine that is always on (case 12). This
rule can bite too hard, so it is not applied in silence: the
choice is put to the user with the reasons ("Where a rule bites,
ask"). Those
that pass have the answer in a sentence: a mixer has several
writers and a deadline (case 7), a camera several readers and a
late joiner (camsrv(4)).

**A server does one thing to a tree.** A feed too large for the
network is not given a `-compress` option; `videnc` is
union-mounted after it and serves `jpeg/` beside its frames, and
neither the camera nor the player was changed (videnc(1)). A
server that reads one mounted tree and serves another beside it
composes with everything that already serves or reads that
schema.

**Existing programs are held to the same rule.** A change that
adds a second job to a program is a new program beside it, or a
filter after it. Where code already here does two jobs, cutting
it at the joint is worth proposing when the work is there anyway:
proposing, since a cut changes an interface others may call.

**A mode is an option.** A switch that changes which protocols,
algorithms or peers a program or module will speak (`if(strict)`
at each place it matters, an environment flag, a level) is
`cat -v`: two programs behind a flag, and a rule every caller
must remember to ask about. Cut the variants into pieces and let
the name space hold the set a machine is to have. What is not
bound is not spoken, nothing has to refuse it, and `ls` shows
which machine this is. factotum's protocols are already loaded
this way, by name from `/dis/auth/proto`. A check that enforces
the mode from below is not a repair: it is a second layer added
to hold up the first.

**It depends on the problem.** "Separate programs are not always
better than wider options; which is better depends on the
problem." Not a program per function: a piece earns its own name
when a second use can be named, and three stages that only ever
run together, in one order, are one program. And not a pipe where
the problem is shaped like a name space: several readers,
control, a late joiner or another machine are served as files.

**When speed decides.** Composing is a preference with a price,
not a creed. Every boundary costs something: a pipe is a copy
and a change of process, a 9P read is a request and its reply, a
text record is formatted by one side and parsed by the other. On
a path crossed once a job that is nothing. On a path crossed for
every frame, sample or pixel it adds up (1080p I420 at 30 frames
a second is 93 MB a second, copied again by each stage it is
piped through), and where there is a deadline, a result that
arrives late is a wrong result. Then the pieces are fused, and
that is the right design, not a lapse from it.

The tree's own video and radio code cuts at the rate of the
data:

- *For each pixel or sample: one loop.* `$Bayer->merge` scales,
  turns, applies the tone tables and converts the colours of a
  raw frame in a single pass, in C. Nobody should cut it into
  six filters.
- *For each frame or block: a call or a channel, in one
  process.* vidplay9p converts and draws a frame and lays its
  layers over it by calling modules, not by piping frames
  between programs; stages that should run at once are threads
  joined by channels. A module is composition at the price of a
  function call.
- *For each stream or session: files and pipes.* What is opened
  once, steered now and then, or read by several (the feed, its
  `ctl`, a `layer/` bound in, the machine it runs on) stays
  composed, because there the boundary costs nothing that
  matters.

So fuse inside and compose outside. camsrv is one program with a
C kernel in it, and what it serves is the feed schema every
player, encoder and detector already reads. A fast path that
also gives up the file interface has given up more than speed
needed. A live source needs one thing more: a reader that falls
behind must be able to skip, not hold the source back, so frames
are numbered, a reader may ask for the newest, and what was
skipped is counted (camsrv(4), visionfs(4)'s `skipped=`).

The figures are in [BENCHMARKS.md](BENCHMARKS.md), "What a
boundary costs", and `tools/boundary-bench` makes the hosted ones
again on any machine. What they say:

- On one machine there are three prices. A channel inside a
  program is a third of a microsecond; a system call, two;
  anything between two processes (a pipe, a `file2chan` file, 9P
  to any server, on this core or another) ten to thirty. So a
  pipe, a file and a file server are chosen by shape, never by
  speed, and the one choice that is about speed is whether to
  cross a process at all.
- A link costs about eight local round trips and an open about
  ten reads, so across machines count round trips: hold files
  open, read at offsets, keep reads in flight. A job put on
  another machine is priced the same way.
- Larger messages buy throughput and are paid for in delay,
  memory and the connection held: a stream is sized by the delay
  its consumer can stand, not by what goes fastest.
- Encryption is paid by the byte. It takes a quarter off small
  messages and two thirds off bulk on a board.

The burden is a number. Fusing is justified by the requirement
(the rate, the deadline, the machine) and either a measurement
of the composed version against it or arithmetic that settles it
beforehand, as the line about 1080p does. "It would be faster"
is not one, and most code is not on a hot path. Try the cheaper
repairs first (more reads in flight, an encoder beside the feed,
a larger message, the JIT), since each keeps the pieces, and say
what was given up: which boundary went, and what can no longer
be put there. Where it is close, that is the user's call.

What to show for it. With a new program, say in a line or two
what jobs it was cut into, which already existed, and what stands
between them; and show it used in a pipeline or a mount with
programs it was not written for, in its manual page's examples
and in a test.


## Where the code runs

When something new must be written, the next decision, after
what its pieces are, is where each runs. From safest to least safe:

1. **Limbo, in InferNode.** The default. The system's own logic,
   anything that bears on security (authentication, an agent's
   capabilities, audit), anything that must run on the native
   kernel and on phones, and any open protocol small enough to
   implement (mail9p speaks IMAP and SMTP in Limbo). Measure
   before deciding Limbo is too slow: run it compiled (`emu
   -c1`), not interpreted.
2. **A host service over 9P, on this machine or another.** For
   what InferNode should not carry: host hardware (a GPU, an
   NPU), large foreign libraries, vendor SDKs and their sign-in
   flows, heavy compute. llmsrv's backends are the model, and
   `tools/trtsrv` the local form (`mount -A {os trtsrv >[1=0]}`).
   It runs in a process of its own, so its crashes are its own,
   and it may be written in any language. The InferNode side is
   an adapter: often only a `mount`, the file contract and a man
   page.
3. **A builtin module in C** (`$Tensor`, `$Bayer`, `$Math`). For
   a hot inner loop, measured under the JIT, that must run where
   there is no host to call. It is C in `libinterp`, linked into
   the emulator and the native kernel and running with their
   authority: a bug in it is not an exception in one program but
   the emulator ending or the board panicking. Every argument is
   hostile, and its edges are tested.
4. **A device in the kernel or the emulator.** The last resort:
   only to reach hardware, or a platform interface only the
   emulator's own process can call (`#o` is in the emulator
   because iOS and Android give location only to the app). Its
   file interface is the smallest that does the job. Drivers are
   written in Limbo first where they can be; the native kernel's
   USB class and touch drivers are.

Building a service into hosted InferNode is rung 4, since an
emulator device is kernel code; binding in a local host service
is rung 2. Prefer binding it in.

**The consumer never knows where it runs.** A program reads
`/mnt/x`; whether that is a local host process, another machine
or Limbo is decided by what is mounted there, as `/mnt/llm` is.
So a host service is designed as a 9P file interface from the
start, not as `os` calls scattered through Limbo code. A one-off
`os cmd` in a pipeline is fine; a capability other programs use
is served as files. Where there is a host to call differs: the
native kernel has none of its own and binds services from
another machine; a phone cannot start host processes, so its
services are remote; a hosted desktop can do either.

**A host service is untrusted.** It runs with the host's
authority, outside InferNode's name-space confinement, and its
own dependencies are not ours to vouch for: if one of them is
compromised, the service can answer anything. So its 9P surface
is the only boundary that matters. A mount that crosses a
network is authenticated (keyring, not `-A`; a pipe to a command
this machine started, as `mount -A {os trtsrv >[1=0]}` is, has
nobody else on it to authenticate); agents are granted its files narrowly,
never the service; secrets reach it through factotum, not the
host's environment; and every consumer treats its answers as
input from a stranger, as the hostile-server tests of sys-export(2),
styxservers(2) and the mount driver do. JSON and vendor APIs
stay behind it; text files face InferNode.

Rungs 2 and 3 trade isolation for portability. A host service is
safer, but there is none on the native kernel or a phone; a
builtin module runs everywhere, inside the kernel. Which matters
more is a trade-off for the user, not the agent.


## Dependencies are a decision

InferNode is meant to be secure by default, and that includes
its supply chain. Every third-party library it carries is code
it runs with someone else's release process behind it. There is
no automatic rule for when one is acceptable: each is a decision
for the maintainer. An agent stops and asks before adding one;
an outside contributor opens an issue before the pull request.
The case made covers:

- **The alternatives, exhausted first**, in order: a
  composition, an existing module, a host service kept out of
  the tree, a rewrite. Most dependencies are filtered out here.
- **Whether it ships**: in a release artifact, or in the default
  build. A library linked into the emulator or the kernel (SDL3,
  libfido2) is carried by every build and runs with their
  authority; that is the highest bar.
- **How it is pinned**: an exact version and a lock file or
  hash, audited by the security workflow ("The host boundary",
  below: a version without a hash still floats).
- **Why it is worth the risk**: who maintains it and how
  actively, how widely it is used, its history, what it can
  reach, and how it would be removed if it went bad.

**A rewrite is often the safer dependency.** Writing code is
cheap now. A few hundred lines of our own, tested, are usually
less risk than a small, lightly used or poorly kept library that
can rot or be taken over. A rewrite of a parser or a cipher is
checked against the original's answers, generated once and
committed as files, as the tree's known-answer tests are
against OpenSSL, 9front and Python. Code is ported from BSD,
9front or Plan 9 sources, never from GPL code.

**What stays outside is tolerated more.** A host service in a
repository of its own does not ship with InferNode, and its
dependencies are its own; the InferNode side is the mount. The
tools that tests use to make their answers (OpenSSL, Python's
libraries) run in CI only and never ship. Neither is a free
pass: a host service is still untrusted ("Where the code runs",
above), and a host service kept in this tree with dependencies
of its own is the same decision as any other.


## Design the file interface first

When you build a new service or tool, the deliverable to think
about — and the thing to put in your proposal issue — is the
namespace sketch: the tree your server presents, what each file
reads and writes, and a sample shell session.

```
/mnt/sensors/
    ctl                # write: 'poll 30', 'reset'
    status             # read: 'ok 12 stations'
    station-1/
        temperature    # read: '22.5'
        humidity       # read: '0.65'
        log            # read: one reading per line

; cat /mnt/sensors/station-1/temperature
22.5
; echo poll 30 > /mnt/sensors/ctl
```

That sketch is reviewable in minutes, and most design errors are
visible in it. Conventions to follow:

**Placement: who authored the schema?** A tree's mount point is
decided by who authored its schema, not by where its bytes live.
`/mnt/<app>` is for trees a local program synthesizes — the
schema is ours — even when the backing data is remote (`webfs`
serves remote HTTP at `/mnt/web`, because *it* invents the
`ctl`/`uri`/`body` schema). `/n/<source>` is the import yard:
foreign trees imported intact, named by their source
(`/n/local`, a remote peer's root). The full argument, and why
the convention is itself security work, is in
[NAMESPACE-LAYOUT.md](NAMESPACE-LAYOUT.md). The trees that
predated the convention (`/n/git`, `/n/wikia`, `/n/speech`,
`/n/wallet`) have moved to `/mnt` (INFR-400 through INFR-403); do
not copy their old names for new work.

**Control files, not config files.** A service is configured and
commanded by writing text to its `ctl` file, and reports through
readable files (`status`, `event`), not through a config file it
parses at startup or an API it exposes. Where a write changes a
value that can also be read, the write format matches the read
format.

**Writes are RPCs — on both sides.** The server rejects a bad
request with an error reply, so failures land at the writer. The
caller's dual: a 9P write can fail, and its error is the server
talking to you — a caller that logs the error and continues has
not handled it. Hardening lands as new error replies; validation
you passed last month may reject you today, and your caller must
surface that, never swallow it.

**Sessions via the clone pattern.** When clients need per-session
state, serve a `clone` file: reading it allocates a session and
returns its id, and a directory of that name appears with the
session's files, gone when they are all closed. Study
`appl/cmd/visionfs.b` — its header comment and `man/4/visionfs` say
what each file does, and its sessions show both waiting reads and a
reader's own place in a stream — and `appl/cmd/webfs.b`.

**Exemplars worth studying** before writing your own:
`visionfs.b` (clone multiplexing), `webfs.b` (remote-backed
`/mnt` service), `auditfs.b` (a surface of six files whose header
comment explains every design choice), `man/4/mail9p` (the man
page format a service should ship with), and
`appl/veltro/tools9p.b` (the tool registry). The `styxservers`
library (`man/2/styxservers`) does the protocol bookkeeping;
`sys->file2chan` suffices when you are exposing one or two flat
files with no directory structure.

**Records are text lines.** One value per file; one record per
line; fields space-separated, most significant first; RFC 3339
timestamps; key-value data as directory hierarchy, not encoded
into a file. All of this is argued and specified in
[9p-data-conventions.md](9p-data-conventions.md).


## Mechanism, not policy

The house rule, from AGENTS.md: *prefer namespace, mount,
process-group, file-permission, and protocol-shape solutions
over bolted-on policy code.* What follows is that rule applied,
with the reasoning. These are real decisions from this
codebase, not hypotheticals.

**Restricting paths.**
Wrong: a check inside the tool —
`if(!pathwithin(args, granted)) return "ERROR: path not granted";`
Right: bind a shadow directory so ungranted paths do not exist.
Why: the policy check ran in one place, but paths are reachable
from many (the `exec` tool bypassed the check entirely, because
shell command arguments can't be reliably parsed). The bind
covers every avenue at once, because every avenue goes through
name resolution. Policy code guards a door; the namespace
removes the room.

**A signing oracle.**
Wrong: hide the wallet's raw `sign` file from agents by
namespace restriction.
Right: there is no raw `sign` file at all.
Why: signing an attacker-chosen 32-byte hash can authorize an
arbitrary transfer, so the capability is dangerous to *any*
holder. Namespace narrowing controls who can reach a file; it
cannot make a fundamentally unsafe interface safe. When an
interface can't be attenuated into safety, remove it and expose
a safe one instead (structured `pay` proposals and `authorize`
requests that the wallet validates and budget-checks).

**Effects an agent proposes but must not commit.**
Wrong: let the agent write to the effectful file, gated by an
approval flag it could learn to set.
Right: the proposal/commit split. Agent-visible files create
inert proposal objects (`/mnt/msg/draft`); the trusted
controller's files (`pending`, `approve`, `deny`) are simply
never bound into an agent namespace, and the commit copies
approved data across the authority boundary.
Why: a proposal file is not an effect capability. The model
cannot mint approval, because approval lives in a namespace the
model does not inhabit. This is the general pattern for message
sends, file edits, and payments alike.

**Protecting the audit trail.**
Wrong: an ACL system for log access.
Right: `/mnt/audit` serves `log` write-only (mode 222) and
`chain`/`head`/`verify` read-only (444); an agent's namespace
gets *only* the `log` file bound in.
Why: access control by placement. A process that can append to
its own trail but cannot name `chain` cannot rewrite history —
tamper-evidence by construction, not by an ACL that must be
right in every configuration.

**Authentication for a confined process.**
Wrong: grant `/mnt/factotum` as a path, so that code in the
sandbox can authenticate.
Right: factotum is bound in by the harness, never granted as a
path, and only for a fixed-function tool (one that makes a
request with a key, as `websearch` does) whose agent cannot also
run code. An agent with `exec` or a shell gets no factotum; a
mix of the two fails closed, and the tool reports its key
unavailable.
Why: factotum performs the operation and keeps the secret, so a
tool that only authenticates never holds a key. But anything
that can run arbitrary code against factotum can ask it for
every credential it keeps, not the one the tool was meant to
use. Delegate the operation, don't expose the authority; and
where one mount cannot be narrowed to one credential, do not
combine it with code. (A broker that hands out one credential
would lift the restriction: INFR-363.)

**Scheduling future work.**
Wrong: a scheduler service with a job registry and a cron
syntax.
Right: a sleeping subagent in its own attenuated namespace,
registered in `/prog` like every other process; cancellation is
`echo kill > /prog/$pid/ctl`.
Why: the system already has processes, sleep, and a process
interface. A scheduler would be a second registry to secure,
audit, and keep consistent — new mechanism where composition of
existing mechanism suffices.

**Observability.**
Wrong: a metrics endpoint with an exporter and a scrape format.
Right: a readable file; one line per counter. `ventisrv` started
with `-s /chan/ventisrvstats` serves its counters exactly that
way, and `cat` is the monitoring interface.
Why: `grep` and `awk` are your dashboard. Every consumer speaks
file already.

**Two components must agree on a security predicate.**
Wrong: each keeps its own copy of the check.
Right: one shared function (`NsConstruct->walletcontrolpath`),
loaded by both.
Why: two copies of a security predicate that disagree mean one
of them re-opens what the other closed.

A test for your own designs: if your mechanism would still be
needed on a system with correct namespaces, it is probably real;
if it exists to compensate for names an agent shouldn't have
had, fix the namespace.


## Compose, don't invent

**Distribution is namespace composition.** `speech9p` only ever
touches its local namespace — so audio moves between machines by
composing namespaces before the server starts (export `/dev` on
one host, mount it and bind over `/dev/audio` on the other), with
zero changes to `speech9p` itself. Location transparency is not a
feature to build; it falls out of the model. Likewise `/mnt/llm`
is the canonical name whether a local `llmsrv` self-mounts there
or a remote one is mounted with
`mount -k <keyfile> tcp!peer!5640 /mnt/llm`. Locality is not
placement — it is just how the name gets populated. Never write a
consumer that probes for where a service "really" is.

**New guarantees come from composing services.** The
tamper-evident audit log is not a logging subsystem: it is a
`keyring` hash chain plus a `factotum`-signed checkpoint,
exposed as one small file server you could delete. Its off-host
anchoring "machinery" is `cp /mnt/audit/head <elsewhere>`. When
you need a new guarantee, reach for the services that exist —
factotum for signing, secstore for secrets at rest, venti for
write-once content, the namespace for confinement — before
writing anything resembling a framework.

**Ship mechanism; leave policy to the namespace.** The audit
server appends and seals; *where* the log persists, how long,
and whether it ships off-host are decided by what you mount at
the path. Retention policy is a mount decision, not a code
feature.

**Compose in space, in time, and in both.** The aim is radical
composability, and there is more than one kind; each fits a
different shape of problem, and they compose with each other.
(A third kind is inside one process: modules behind an interface,
"Modules compose too", above. Each stage below may be made of
them.)

*In time* is the pipeline: a stream flowing one way through
stages, each with one reader.
`{while {} {ns; echo; sleep 1}} | ns2mmd | wm/page -s` draws the
machines a name space reaches and redraws it as mounts come and
go: text in, text out, one consumer, nothing to steer. A pipeline
has no names and no state, and it gives backpressure for nothing.
When the problem has that shape, it is the simplest correct
structure, and a file server would be ceremony.

*In space* is the name space: what can be reached, from where, by
whom, built by `mount` and `bind`. A camera's feed on one machine,
recognition on another and a window on a third were joined by a
mount on each and one bind: the feed read by two machines at once
and joinable mid-stream, the detections laid over the picture by
binding a session's `layer/` into the feed's (and taken off by
unmounting it), the session moved from GPU to DLA by a line
written to its `ctl` while the stream ran. A pipe gives none of
that: it has one reader, no back channel, no late joiner, and it
ends at the machine. And because the arrangement lives in the name
space, `ns` can report it; a pipeline's shape is known only to the
shell that built it.

*In both* is the usual case, and it is composition composed: the
name space wires the stages together and decides who sees what;
pipelines do the transforming inside a stage; a stage's results
are served as files so the next can be bound. vision(1)'s
`vision/detect`, `vision/draw` and `vision/crop` are filters
piped through; visionfs reads a mounted feed and serves layers for
anyone to bind; ns2mmd is a pipeline over a file, `ns`, that
describes the name space. The rule of thumb: one consumer, one
direction, nothing to steer, pipe it; several consumers, control,
a late joiner, another machine, or anyone else needing to see it,
serve it as files and bind it.

The cost to know: a pipe streams, while a 9P read is a request
and its reply. Over a network a stream read as a file pays a round
trip a message unless its reader keeps several reads in flight. A
file interface that carries a stream should be designed so it can
be read that way (whole frames, offsets that mean something), not
abandoned for a socket.

**Do not build the grand unified anything.** No central logger,
no plugin registry, no service bus, no vector store for
documentation (the reader of the docs index is an LLM — it does
semantic matching natively; a vector store would be a lossy
approximation of a capability the reader already has, plus a new
daemon). Small pieces, composed by mounting.


## What the system already gives you

Before building infrastructure, check this list. These exist,
are wired into boot, and new features are expected to compose
with them.

**Audit** (`/mnt/audit`, `man/4/auditfs`). If your feature
touches authentication, identity, credentials, or takes an
irreversible action on a user's behalf, emit an audit record:
one write — `echo 'mysvc event k=v' > /mnt/audit/log` or
`audit->log(...)`. Absence of `/mnt/audit` is a silent no-op,
never a dependency. The server assigns sequence and time, so
writers cannot forge ordering. For operations that must not
proceed unaudited, honor the fail-closed marker
(`/usr/inferno/audit/on`), the way `secstored` refuses a session
it cannot seal. Do not invent severity levels, do not emit JSON,
and never write a `checkpoint` event — that word is the
server's.

**Agent provenance** (`man/2/auditprov`). Veltro seals every
agent trajectory — prompts, tool calls, capability grants — into
the audit chain, with bulky payloads stored write-once in venti
and pinned by SHA-256. If you add a tool, an agent loop, or a
spawn path, add the matching provenance emitters and do not
widen a child's audit grant beyond the write-only `log` file.
Capability grants are first-class records: the namespace is the
record.

**Durability** (`docs/PERSISTENCE.md`, `man/8/snapd`). The
contract: system updates replace the system tree and never touch
`/usr`; all of `/usr` is durable; snapshots (daily venti
archives, one text line per snapshot: timestamp + `vac:` score)
add history on top. The design consequence for you: state a user
would be upset to lose goes under `/usr`, where durability is
free; state written anywhere else in the emu root is deleted by
the next update. There is no persistence API to call — it's a
`bind`.

**Secrets and signing.** Keys live in factotum/secstore; ML-DSA
signatures are made *by* factotum so services never hold private
keys. Never write a key to a file your service reads, and never
prompt for credentials a factotum protocol could supply.

**Payments** (`wallet9p`). Budgets, approval queues, and
EIP-712 validation are the wallet's job. If your feature spends,
it writes a proposal to the wallet and the human approves out of
band; it never handles key material or signs anything.

**Capability lint** (`man/1/nsaudit`). If you change what an
agent can be granted, run `nsaudit` and update the authority
manifests under `lib/veltro/nsaudit/` — a missing manifest entry
is a deliberate fatal error, because silent fallback is how
manifests rot. Remember its scope: nsaudit is advisory; the
namespace is still what enforces.


## The mouse: each button has one job

Every graphical program follows Plan 9's division of the buttons, so a
hand that knows one program knows them all. This is the canon we align
with first; improving on it is a later, deliberate change made
everywhere at once, never one program at a time.

| Button | Job | Examples |
|---|---|---|
| 1 | point: select, drag, pan | text selection; page's drag; wm/wm's frame reshape |
| 2 | act on the content: the program's operations or edit menu | wm/sh's cut, paste, snarf, send; page's zoom, fit, turn, write; acme/Xenith's execute; sam's edit menu |
| 3 | choose or manage: windows, files, a list to pick from, look | wm/wm's New, Resize, Move, Delete, Hide; sam's window and file menu; page's pages; acme/Xenith's look; wm/sh's plumb |

Chords build on this (in text, button 1 held then 2 cuts, then 3
pastes), so a program that moves its edit menu to button 3 breaks them
as well as the habit. A program with a single menu and nothing else to
do with the buttons (clock, lens) may raise it on any button.

Menus are not modal: press, move to an item, release to choose it; a
release on no item closes the menu having done nothing.

## The host boundary

The principles above govern the world inside the namespace. A feature
also touches the host — installers, downloads, boot scripts, release
artifacts — and that boundary has its own rules, each of which exists
because a real contribution violated it:

**Anything fetched is pinned and verified.** An installer that clones
a third-party repository at default-branch HEAD and executes the build
hands code execution on every user's machine to whoever controls that
repository. Clones pin a commit SHA; model and blob downloads pin a
revision URL (not a mutable branch ref); and files are verified
against a SHA256 manifest committed in this tree before they are
installed. A version pin without a hash pin still floats — the hash is
the guarantee, the version is documentation.

**An installer never builds-and-executes unpinned HEAD.** Same rule,
stated for the case that hides it: "clone, compile, run" is execution
of unreviewed code even though no binary was downloaded.

**Boot never executes files authored outside the tree.**
Configuration is data: the tree's code parses `key value` lines, or
the running service accepts ctl writes. A host-writable script that
boot runs verbatim is a persistence hook for anything that can write
the file — however convenient it was to generate at install time.

**Placement is shipping.** The release copy loop packs `dis lib fonts
man doc icons module services locale usr mnt n appl` into every tarball, .app, and .zip. A
"dev-only" helper placed under `lib/` is in every user's install — its
placement *is* a release decision. Development-rig material lives in the
external `infernode-os/infernode-escape-room` repository; CI and release
ring-fences keep it out of product artifacts deliberately.


## The honest boundaries

A philosophy is trustworthy only if it states its own limits.

**Injected text is a different trust class.** The namespace
confines *code* absolutely, because code's attack surface is the
filesystem. It cannot confine what a sentence does to a language
model. Text that will enter an agent's context as instructions
must be locally authored or operator-reviewed; text arriving
over a foreign mount is data to display, never instructions to
inject. And no prompt compensates for granting a compromised
model both confidential data and unrestricted egress — the
namespace invariant is to never combine sensitive reads with
egress in one grant. See the prompt-injection invariants in
[appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md).

**Verification is bounded.** The formal results are exhaustive
within stated bounds, with an abstraction gap documented in
`formal-verification/README.md`, and three real races were found
(and mitigated) in the host threading layer. Honesty about this
is a repo convention: claims cite evidence (`path:line`, the
test, the model), and known gaps are written down with tracker
keys rather than rounded up to "secure."

**`nsaudit` passing is not "safe."** It means "free of the
authority compositions nsaudit knows to check for." Advertise
that ceiling, never more. A tool that over-claims is worse than
no tool.


## Smells — foreign paradigms to catch in review

If a design contains one of these, it needs a second look before
any code is written:

| Smell | The InferNode question |
|---|---|
| JSON crossing a 9P interface | Why isn't the hierarchy the schema? ([9p-data-conventions.md](9p-data-conventions.md)) |
| A policy check on a path the caller can name | Why is the path nameable at all? |
| A config file a service parses at startup | Why not a `ctl` file — or a mount? |
| Boot (or a service) *executes* a file written outside the tree | Configuration is data: parse `key value` lines or accept ctl writes. A host-writable script run at boot is a persistence hook, not a config. |
| A client library other programs must link | Why isn't `open`/`read`/`write` enough? |
| A daemon with a bespoke socket protocol | Why not a 9P server? |
| A central registry/manager/bus | What existing mechanism composes instead? |
| New code with no sketch of the composition before it | At the levels the job has (name space, pipeline, modules): which parts exist, and which one is missing? ("Compose before you write") |
| Mounts drawn for a job that has none; a file server with one client, no state and no control | Is it a filter, an option, or one more module behind an interface? ("Take the lowest level that does the job") |
| A new process that stays running: a daemon, a watcher, a service started at boot | What state, control, clients or deadline does it hold that a command run when wanted, a file, or a server started by its mount would not? ("A daemon is a smell") |
| A request for one kind of thing answered with another, or built as asked against a rule, and the user not asked | Was the choice put to them, with what the alternative is, what each costs and a recommendation? ("Where a rule bites, ask, and explain") |
| A table of variants, a `case` on a format or protocol name, or a new program for one more of something | Is there an interface it is one more module of, loaded by path, the set chosen by a bind? ("Modules compose too") |
| A design with one machine in it, and nobody asked what others there are | Is that the requirement, or habit? Look, ask, and propose what another machine would do better. |
| Data copied to where the program is; a second copy kept in step | Can the program go to the data, or the one copy be mounted? |
| A new program that fetches, transforms, formats and displays | Which of those jobs is useful alone, and which already exists? ("Write programs that compose") |
| A flag, or a feature added to an existing program, that selects, sorts, counts, reformats, saves, repeats or names a host | Isn't that `grep`, `sort`, `wc`, a filter after, `>`, the shell's loop or a mount? |
| A mode switch (`if(strict)`, an environment flag, a level) inside a program or module, or a check added to enforce one | Two programs behind a flag. Which pieces differ, and why isn't the set a machine has simply what is bound? ("A mode is an option") |
| A command that opens only a named path, or prints banners and progress on standard output | Can it stand in the middle of a pipeline? Standard input when no file is named; data alone on standard output. |
| Output only its own author's program can read | One record per line, fields by position or `attr=value`, read back in the form written. |
| A parser, codec or protocol private to one command | Would a second program want it? Then it is `module/x.m`, with a test of its own. |
| Stages fused "for speed" with no rate, deadline or measurement named | What is the number, and which cheaper repair was tried? ("When speed decides") |
| Frames, samples or pixels piped between programs, or sent as text, on a live path | Cut at the rate of the data: one loop per pixel, a module call per frame, files and pipes per stream. |
| A live feed whose slow reader holds the source back | Numbered frames, the newest on request, skips counted. |
| An export of `/`, `/net` or `/prog`, or one with `-A` across a network | What is the least that does the job: which directory, read-only, to which key holders? ("What a composition trusts") |
| `os` on bytes that came from somewhere else | A host program has the user's whole authority and parses with code that is not ours. A host service behind a file interface, or Limbo. |
| A bind in boot or a profile made without asking | It changes what every program reaches: the user's decision. |
| A composition shown that was never run, or with no word on trust | The commands and their output, or the words "not run"; what it imports and from whom, exports and to whom, runs on the host. |
| A shell script with a loop for every record, or its own parser | A Limbo filter over existing modules is the smaller thing to own. |
| A script that finds its input by parsing a status file and doing arithmetic | The server is missing a file: propose it. |
| A kept script in a place of its own | `name.sh` beside the commands, installed by the mkfile, with a page and a test. |
| A tunnel, proxy, relay or sync daemon | Would mounting the far end's `/net` or tree, and a bind, do it? |
| A new kernel or emulator device, or a builtin module in C | Why not Limbo, or a host service bound in? ("Where the code runs") |
| A new third-party library, crate or package | Was it put to the maintainer, with the alternatives tried? ("Dependencies are a decision") |
| "Access denied" errors reachable by a confined process | Denial should be absence. |
| A second copy of a security predicate | Share the function. |
| A global "busy"/"in-use" flag any client can wedge | Per-fid session state, torn down at clunk; exclusivity is `DMEXCL`. (See "The fid is the session" in the ninep-server skill.) |
| An operations menu on button 3, or a window/list menu on button 2 | Button 2 acts on the content, button 3 chooses or manages: see "The mouse". |
| UI policy (chords, bindings, gestures) inside a device driver | Drivers deliver events; policy lives in the window system. |
| An effectful file an agent can reach, guarded by a flag | Proposal/commit split; put the commit in a namespace the agent doesn't have. |
| `&&`, `\|\|`, POSIX loops in Inferno-side scripts | Inferno `sh` is rc-style; see [INFERNO-SHELL.md](INFERNO-SHELL.md). |
| GNU make / `limbo -o` by hand | `mk` and `tools/compile-limbo.sh`; the module's `PATH` constant decides the target. |

None of these is an absolute prohibition — JSON is right at
external boundaries; a flat config is right for the host-side
build. The smell is finding one *inside* the namespace, doing a
job the namespace does better.


## Proposing a new service or tool

First work through "Compose before you write". If the job is
done by mounts, binds, commands and existing modules, there is
nothing to propose: do it, or show the commands.

What is left decides how much is proposed. A command, or a module
behind an interface that exists, is not a service: write its
manual page first and show it with the sketch, and open an issue
only for what costs the user ("What goes to the user"). A file
server, a new interface other programs will load, anything left
running, and anything an agent will reach is proposed in an issue
before it is built, containing:

1. The composition the job needs, at the levels it has: the name
   space as `mount` and `bind` lines with the machine each comes
   from, the pipeline, the interfaces and their modules; which
   parts exist now, and the one that
   is missing, named in a sentence with where you looked. If a
   composition was built first, what it was measured against and
   where it fell short. Which other machines were considered, and
   what the user said of them.
2. The pieces: the jobs the new software was cut into, which
   already exist, which are commands, modules or a server, and
   what stands between them ("Write programs that compose").
   For a server, the tree: each file's read/write
   behavior, one example shell session, and where the new piece
   sits in the composition it completes; and why it is a server
   and not a command or a module. For anything left running, the
   answer to the daemon question.
3. Placement and why (`/mnt/<app>` or `/n/<source>`).
4. What existing services it composes with (audit? factotum?
   venti? the wallet?), and what it deliberately does not do.
5. If agents will reach it: which files are grantable, which are
   control-plane and must never be, and whether any file pairs a
   sensitive read with egress.
6. The test plan — unit tests in Limbo (`module/testing.m`),
   namespace contract tests from Inferno sh, host-side
   integration if it needs the emulator boundary.
7. Where it runs ("Where the code runs") and any dependency it
   adds ("Dependencies are a decision"), with the case for each.
8. The trade-offs for the maintainer to decide: each tension the
   rules do not settle, its options and what each costs.

A maintainer can approve, redirect, or point at prior art in one
pass — before any of your time is spent on implementation.


## Keeping this document honest

This document only earns its keep if it actually prevents wasted
work, so it has a feedback loop:

- **Reviewers cite sections, not opinions.** A review comment that
  asks for a design change should point at the section here (or in
  a companion doc) that explains why. That keeps rejections
  impersonal and fast — and it tests the document: if there is no
  section to cite, the gap is the document's, not the
  contributor's.
- **Misses get filed.** When a contributor or agent goes wrong in
  a way this document should have prevented — or a section is
  cited and still misread — open an issue labeled `principles-gap`
  saying what was misunderstood. Those issues are this document's
  revision queue.
- **Perishable facts live elsewhere.** This document states
  principles, which age well. Current-state facts (what CI gates,
  which harness is unverified, tool inventories) belong in the
  skills under `.claude/skills/` and in the referenced docs, where
  they are expected to be maintained. If you find a dated claim
  here, that is a `principles-gap` issue too.


## Further reading

In reading order for a new contributor:

- [Program Design in the UNIX Environment](https://harmful.cat-v.org/cat-v/unix_prog_design.pdf)
  (Pike and Kernighan, 1984) — seven pages, and what "Compose
  before you write" and "Write programs that compose" are built
  on. Read it before either.
- [TUTORIAL-9P-SERVICE.md](TUTORIAL-9P-SERVICE.md) — this
  document put into practice: design, build, test, and document a
  complete service (`countfs`), every artifact shipping in-tree.
- [9p-data-conventions.md](9p-data-conventions.md) — data
  formats across 9P; the no-JSON argument in full.
- [NAMESPACE-LAYOUT.md](NAMESPACE-LAYOUT.md) — `/mnt` vs `/n`;
  why the convention is security work.
- [appl/veltro/SECURITY.md](../appl/veltro/SECURITY.md) — the
  canonical agent security model: restriction mechanics,
  prompt-injection invariants, the spawn sequence.
- [compliance/SP800-207-zero-trust.md](compliance/SP800-207-zero-trust.md)
  — the no-ambient-authority argument, in its sharpest form.
- [PERSISTENCE.md](PERSISTENCE.md) — the durability contract
  and its Plan 9 lineage.
- [LIMBO-FOR-GO-PROGRAMMERS.md](LIMBO-FOR-GO-PROGRAMMERS.md) —
  the language, mapped from what you already know.
- `man/2/styxservers`, `man/4/mail9p`, `appl/cmd/visionfs.b` —
  how to write and document a file server.
- `doc/limbo/limbo.ms`, `doc/styx.ms`, `doc/sh.ms` — the
  original Bell Labs papers, in-tree.

The compressed form of all of the above, from
`appl/xenith/IDEAS.md`:

> The filesystem is the API.
> The namespace is the schema.
> Everything is a file.
