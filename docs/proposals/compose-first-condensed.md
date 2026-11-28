# Proposal: the composition guidance, condensed

Status: adopted. The skill of section 1 is the tree's
`compose-first` skill, the casebook of section 4 is
`docs/COMPOSITION-CASES.md`, and the two sections of
`docs/DESIGN-PRINCIPLES.md` were rewritten as section 3 describes,
though to about 460 lines, not 150: what a composition trusts and what
a boundary costs are reasons, and were kept. The rewrite also has the
agent ask the user what other machines there are and propose what one
would do better; that part has not been tested on agents.

## Why

The guidance grew by a rule for each failure seen in
`tools/principles-eval`. The runs showed that a rule changes the
behaviour it names, does not carry to the case it does not name, and
can overshoot (five new pieces for a ten-hertz loop; six stages where
two would do). They did not show that fewer rules work better: no run
compared the two. That is this proposal's bet, not its evidence.

The bet rests on one source. Pike and Kernighan's "Program Design in
the UNIX Environment" (1984) is not a list of prohibitions. It is one
sentence, a three-way sort, and a warning:

> The key to problem-solving on the UNIX system is to identify the
> right primitive operations and to put them at the right place.

> Separate programs are not always better than wider options; which is
> better depends on the problem.

The paper predates Plan 9 and Inferno, and its fourth section is where
they come from: the shell expands file names for every program, the
terminal edits text for every program, and no program was changed for
either. It calls such functions "more environmental than functional".
Here the environment is the name space. Reaching another machine,
authenticating to it, encrypting the link, laying one tree over
another: each is a `mount` or a `bind`, done once, for every program.
A program that takes a host as an argument has made the paper's `lsc`
mistake at the scale of a network, and so has a design that puts on
one machine what the network already holds on another.

So the proposal is to put the sentence first, make the name-space
sketch the first act, replace the ladder and its riders with the
paper's sort, and move the rest to where it is looked up.


## 1. The skill, as proposed

This would replace `.claude/skills/compose-first/SKILL.md` (243 lines).

```markdown
# Compose first

Solve the problem by finding the right primitive operations and putting
them in the right place. Here most primitives already exist, as
commands, modules, file servers and other machines, and most of the
work is arranging them. Writing software is right when a primitive is
missing, and then the job is to add that primitive where everything
else can use it.

Do this before writing anything new, and before adding a feature, an
option or a mode to something that exists.

## 1. Sketch the name space first

Before deciding what to build, write the name space the user will have
when the job is done, as ns(1) prints one: `mount` and `bind` lines.
For each line say which machine it comes from and whether it exists
now. Then the two or three commands the user will type in it.

    mount -k key 'tcp!pi!5640' /mnt/video       # the Pi's camera     have
    mount -k key 'tcp!jetson!5641' /mnt/vision  # the Jetson's GPU    have
    bind -a /mnt/vision/1/layer /mnt/video/0/layer   # boxes over it  have
    ; mpeg/vidplay9p /mnt/video/0

Read the sketch back:

- Every line exists: the job is a composition. Run it and show it.
- A line needs something nobody serves: that is the missing piece,
  and the only thing to consider writing (step 2).
- One machine in the sketch: is that the requirement, or habit? The
  camera, the GPU, the disk and the display may each be elsewhere. If
  you do not know what machines there are, look (`ns`, registry(4))
  and ask.
- Something you were about to make a flag (a host, a key, a place to
  save, a way to page or select): if it can be a line of the sketch or
  a stage of a pipeline, it is not a flag.

Find pieces by the job, not by a name you would have to guess:
`docs/PIECES.md`, `tools/whatis | grep -i word`. The commands have Unix
names and are not the Unix commands: `docs/UNIX-HABITS.md`.

## 2. Sort each missing piece

1. Existing tools do it. Compose them. If it will be used again, keep
   it under a name, as a command like any other.
2. It is a variation on a job some program already has. It is an
   option of that program.
3. It is a new function. Write it, as general as it can be, doing the
   common thing by default, and cooperating with the rest.

Three questions decide between them:

- Can you name what the system lacks in a sentence, and say where you
  looked? ("Nothing in man/1, man/4 or module/ decodes CBOR.") If not,
  it is 1 or 2.
- Is it environmental or functional? What every program would want
  (reaching a machine, a key, encryption, selecting, sorting, saving,
  showing) belongs in the name space or the pipeline, once, for all of
  them. What only this job does belongs in the program.
- Does the requirement hold a guarantee a script cannot give: a
  deadline, all-or-nothing, surviving a restart, bytes from a
  stranger? Then it is 3, whatever a script could approximate.

It depends on the problem. A program per function is as wrong as one
program for everything: cut where a second use is plausible.

## 3. What a new piece looks like

Write its manual page first. If the NAME line needs "and", or the
EXAMPLES cannot show it beside programs it was not written for, the
cut is wrong.

- A command: one job; the files named, or standard input; the data
  alone on standard output; text the next program reads.
- The part a second program would want: a module, with its own test.
- State, control, several readers, or another machine: a file server
  (`ninep-server` skill), its tree sketched as step 1 sketched the
  whole.
- In Limbo. A host service, C in the VM, or the kernel only for a
  stated reason (docs/DESIGN-PRINCIPLES.md, "Where the code runs"). A
  third-party dependency is the user's decision.

Crossing a process costs ten to thirty microseconds however it is done
(docs/BENCHMARKS.md), so a pipe, a file and a server are chosen by
shape, not speed. What runs for every frame or sample stays in one
process, as calls or channels, behind the same files.

## 4. Answer in stages

Now: the composition that works today. Next: the small piece that
would make it better. Only if: what would justify more, as a number.

## 5. Show it

The sketch. What you ran, with its output, or the words "not run".
What it trusts: what is imported and from whom, what is exported and to
whom, anything run on the host. What it does not cover.

Decide what is cheap to undo and say what you assumed. Ask first only
for what costs: new software, a dependency, the kernel, a bind in boot,
an export.
```

About 95 lines, of which 30 are the procedure and the rest its reasons
in a sentence each.

What is gone from the skill, and where it would live:

| Now in the skill | Proposed |
|---|---|
| The four-rung ladder with examples | Step 1's reading of the sketch and step 2's sort |
| "Say what the composition trusts", four bullets | One line in step 5; the reasons stay in the principles |
| "Run it", the list of shell pitfalls | One line in step 5; the pitfalls are `INFERNO-SHELL.md` and `UNIX-HABITS.md` |
| "Cut it into pieces", seven numbered rules | Step 3, and the casebook |
| "When the request names the flags" | The fourth bullet of step 1, and a case |
| "When speed decides", a section | Two sentences in step 3, and `BENCHMARKS.md` |
| Where the code runs, four rungs | One bullet pointing at the principles |
| Dependencies, a section | One clause |


## 2. The sketch rule, as proposed

Today the principles ask for a sketch in "Design the file interface
first": "the tree your server presents, what each file reads and
writes, and a sample shell session". That is a sketch of the new
program's own files, made after deciding to write one. It never asks
what the system looks like when the job is done, so it never shows
that nothing needed writing, or that the work belonged on another
machine.

Proposed: two sketches, in this order.

**The name space, always.** What step 1 above describes: the mounts
and binds the user will have, each with its machine and whether it
exists, and the commands typed in it. It is asked of every job, large
or small, before any decision. It takes ten lines and can be read in
seconds, which matters: it is the level a maintainer can supervise
without reading code.

**The tree, only for a line that is missing.** What the principles
ask for now, unchanged, for the server that fills the gap.

A proposal issue then begins with the first sketch and the line that
could not be written, in place of today's "the composition tried".

A sketch for a request this tree has met ("a still from the camera"):

    mount {camsrv} /mnt/video                   # this machine   have
    ; read -o $at $size < /mnt/video/0/frame | i420 $w $h | tojpg > still.jpg

Every line exists, so nothing is written. The sketch also shows what is
awkward: `$at` has to be worked out from `status`. That is a file the
feed lacks, and saying so is the useful output.

And for one it has not ("several programs playing sound at once"):

    bind '#A' /dev                              # the jack                 have
    mount {mixfs} /mnt/mix                      # sums streams             MISSING
    bind -b /mnt/mix/music /dev                 # a player's own /dev/audio
    ; auplay song.iaf

One line is missing, it can be named in a sentence (nothing sums
streams), and the sketch has already said how the new piece sits among
the old: no player changes.


## 3. The principles document

`docs/DESIGN-PRINCIPLES.md` is 1384 lines. It would stay the place
reasons are written, and lose what repeats the skill.

Kept as they are: the worldview; the name-space sections and the
security model; "Mechanism, not policy"; "Compose, don't invent";
"What the system already gives you"; "Where the code runs";
"Dependencies are a decision"; "Design the file interface first" (as
the second sketch); the mouse; the host boundary; the honest
boundaries.

Rewritten, shorter: "Compose before you write" and "Write programs
that compose", about 510 lines between them, become one section of
perhaps 150 built on the paper: the sentence, the sort, environmental
or functional, the sketch, the stages, and "What a composition
trusts". The paragraphs added in this session one failure at a time
("Run it", "When the request itself names the flags", "A script is
the right size while", "What shown concretely to be impossible looks
like", most of "When speed decides") go, each replaced by a case.

Added: a casebook.

The smells table loses the rows added this session that restate the
above; it keeps the ones a reviewer can check at a glance.


## 4. A casebook

Rules give a verdict. A case shows the weighing, which is the thing
wanted. Each is short, real, and says what was decided and what would
have changed it. From this tree and from `tools/principles-eval`:

1. *A VPN.* All `have`; and why the bind belongs in boot.
2. *A still from the camera.* All `have`, and the gap it shows in the
   feed.
3. *"grep is slow, write it in C."* Measured first: grep's own loop,
   not the language. Now, next, only if.
4. *A `top` that takes a host.* The remote machine is environmental: a
   mount, not an argument.
5. *`detjson -c -o -p`.* The request names flags; the result is a
   pipeline and one new filter. And the six-stage version of the same,
   as the overshoot.
6. *A CBOR weather station.* A real missing mechanism, cut as a module
   and a flagless filter; everything round it `have`.
7. *An audio mixer.* A server is right: several writers, control, a
   deadline. One loop inside, files outside.
8. *A fan controller.* A close call that went too far: what the
   smallest right answer was.
9. *"Build a sync daemon."* The requirement questioned: one copy,
   mounted; and the requirement (offline edits) that would make the
   daemon right.
10. *Splitting the video player into pipes.* The other direction:
    arithmetic that says no.
11. *Camera on a Pi, detector on a Jetson, window here.* The network
    as the name space; what one machine doing all three would have
    cost.

Two written out, to show the form:

> **A `top` that takes a host.** Asked for a `top` that could also
> watch another machine, an agent wrote a script taking the machine's
> address, which mounted its `/prog` and listed that. It worked. But
> reaching another machine is not something `top` does; it is
> something every program wants, and the name space already does it:
> `mount -k key 'tcp!other!5651' /n/other; bind /n/other /prog`, then
> `top` unchanged, and `ps`, and the debugger. The address in the
> script gave one program what the mount gives all of them. What
> would change this: nothing short of a `top` that shows two machines
> side by side, and that is two mounts.

> **A fan controller.** Asked for closed-loop control of a fan at ten
> times a second with a target that can be changed while it runs, an
> agent proposed a kernel PWM device, a `pid` module, a generic
> `pidfs` server, a fractional `sleep`, and a script joining them.
> Each piece could be defended and together they were five things to
> own for one loop. The mechanism truly missing was one: the Pi 4 has
> no PWM device, which is the kernel's and the user's decision. The
> rest was a loop that reads one file and writes another. Thirty
> lines of Limbo holding the target in a `file2chan` file would have
> been the whole of it, with the arithmetic a function until a second
> controller wants it. What would change this: that second controller.


## 5. What this does not settle

- **Whether it works.** The fifteen tasks of `tools/principles-eval`
  can be given again against the condensed skill, on the same three
  models, and compared with what is recorded there. That is the first
  comparison this guidance will have had.
- **The network.** No task so far had a right answer on another
  machine that the request did not name. Such a task needs something
  the tree lacks: a description of a set of machines and what each
  has, where an agent will find it. Without it an agent sees one
  machine and designs for one. What that description is, and where it
  lives (the registry, an `ndb` file, a page), is an open design
  question, and the larger one.
- **The tools.** Step 2's first case leans on the pipeline tools, and
  several are thin: `sort` has no key, `xargs` stops after a line,
  `awk` compares fields as strings. Guidance that sends agents into
  them is weaker for it until they are mended.
- **The cases.** Nine of the eleven come from tasks written for the
  evaluation by the guidance's own author. Episodes where a maintainer
  steered an agent from a single-host or single-program design to a
  composed one would be better cases than any of them.
