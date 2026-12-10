---
name: compose-first
description: Before writing any new program, service, tool, driver, daemon, module or kernel/emulator code in InferNode, adding a feature, option or mode to an existing one, or adding a dependency — sketch the composition the job needs at the levels it has (name space lines, a pipeline of commands, modules behind an interface; what exists and what is missing), compose what exists, and write only the missing primitive, at the lowest level that does the job. Use whenever asked to build, add, make, implement, extend or port something, before any code is written.
---

# Compose first

Solve the problem by finding the right primitive operations and putting
them in the right place. Here most primitives already exist, as
commands, modules, file servers and other machines, and most of the
work is arranging them. Writing software is right when a primitive is
missing, and then the job is to add that primitive where everything
else can use it.

Do this before writing anything new, and before adding a feature, an
option or a mode to something that exists.

## 1. Sketch the composition first

There are three levels of composition here, and a job may use one,
two or all of them. The name space is not one more level beside the
others: it chooses the parts at each.

| Level | What is composed | Written as | What chooses the parts |
|---|---|---|---|
| Name space | machines, devices, services | `mount` and `bind` lines | mount and bind |
| Commands | processes on a stream | the pipeline | the shell |
| Modules | functions in one process | a `.m` interface and the modules that implement it | the path given to `load`, so a bind |

Before deciding what to build, write what the user will have when the
job is done, at each level the job has, every part marked have or
missing:

    # name space (the machine each line comes from)
    mount -k key 'tcp!pi!5640' /mnt/video       # the Pi's camera     have
    mount -k key 'tcp!jetson!5641' /mnt/vision  # the Jetson's GPU    have
    bind -a /mnt/vision/1/layer /mnt/video/0/layer   # boxes over it  have
    # commands
    ; mpeg/vidplay9p /mnt/video/0                                   # have

A job with no name space to speak of says so in a line and is
sketched as its pipeline, or as an interface and its modules:

    # name space: nothing new
    ; grep 'class=dog' found | vision/rank | vision/detjson -p > out.json
    #                          missing       missing

    # name space: nothing new
    # modules: RImagefile (module/imagefile.m); readqoi.b missing;
    #          one row in imgload's table; view, Xenith, Charon unchanged

Do not draw mounts a job does not need. A filter, an option, a codec
or an agent's tool is not a service, and a sketch that makes it look
like one has chosen the answer before the question was asked.

The name space part carries the weight when the job touches another
machine, a device, an outside service, state several programs share,
control, or what an agent may reach. Then write it in full.

Read the sketch back:

- Everything exists: the job is a composition. Run it and show it.
- Something is marked missing: that is the only thing to consider
  writing (steps 2 and 3).
- One machine in it: is that the requirement, or habit? See "Other
  machines", below. This is asked of every job, the ones with
  "nothing new" too.
- Something you were about to make a flag (a host, a key, a place to
  save, a way to page or select): if it can be a line of the name
  space or a stage of the pipeline, it is not a flag.
- Something you were about to make a mode or a table of variants
  (which codecs, which protocols, which tools): if the variants are
  modules behind one interface, the set is a directory, and a bind
  chooses it.

### Other machines

The camera, the GPU, the disks and the display may each be elsewhere,
and a job built whole on the machine the request arrived at is the
network's monolith.

- Look: `ns`, registry(4), a description the user keeps of their
  machines.
- If that does not settle it, ask the user, early and beside the first
  sketch: what other machines are there, what does each have, and
  which may this job use? Carry on meanwhile with what does not depend
  on the answer.
- Propose, whether or not you know such a machine exists, where a part
  of the job plainly sits better elsewhere, with the sketch line that
  would change:
  - it needs hardware this machine lacks (GPU, camera, radio, screen);
  - it must go on while this machine sleeps or is closed (a watch, a
    schedule, a log);
  - the data is large and already somewhere: take the program to it
    (`cpu`) or mount it, do not copy it;
  - two machines want the same state: one copy, mounted;
  - a key should stay where it is kept: use that machine's factotum.
- Say what it costs: what the other machine is trusted with, the round
  trips over the link, and what happens when it is away.

These are proposals. Using a machine the user did not name is theirs
to approve, and when everything the job needs is here, a second
machine adds only a way to fail.

### Modules compose too

Limbo links at run time. A `.m` file is an interface, `load` takes a
path, and any module at that path that implements the interface will
do. So one interface can have many modules behind it, and since the
path is a name in the name space, a bind chooses which. The tree is
built this way already:

- factotum's protocols, by name from `/dis/auth/proto`;
- TLS's key-exchange groups, whatever is in `/dis/lib/crypt/group`
  (a machine that must speak one group has one file bound there);
- the image readers behind `RImagefile`, the document engines behind
  `Docengine`, the character sets behind convcs(2), the compressors
  behind filter(2), the shell's loadable builtins, an agent's tools.

Before writing a program, a table of variants or a mode, look for the
interface the job is one more implementation of: `ls module`,
`docs/PIECES.md`. One more reader, protocol, engine or tool is a
module and perhaps a row, and every program that loads the interface
has it without being changed.

### Finding the pieces

Find pieces by the job, not by a name you would have to guess:
`docs/PIECES.md`, `tools/whatis | grep -i word`. The commands have Unix
names and are not the Unix commands: `docs/UNIX-HABITS.md`.

## 2. Sort each missing piece

1. Existing tools do it. Compose them. If it will be used again, keep
   it under a name, as a command like any other.
2. It is a variation on a job some program already has. It is an
   option of that program, or one more module behind an interface the
   program already loads.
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
program for everything: cut where a second use can be named.
`docs/COMPOSITION-CASES.md` has these decisions made, with what was
weighed: read the two or three nearest your job before deciding.

## 3. What a new piece looks like

Take the lowest of these that does the job. Each one down the list
is more to own, to start, to secure and to keep running.

1. A function in a program that exists, or a module behind an
   interface that exists.
2. A module of its own: the part a second program would call, with
   its own test.
3. A command: one job; the files named, or standard input; the data
   alone on standard output; text the next program reads.
4. A file server (`ninep-server` skill), only for what a command
   cannot hold: state between calls, control, several readers at
   once, a late joiner, another machine. Its tree is sketched as
   step 1 sketched the whole.
5. A process that stays running when nobody has asked it for
   anything. This is the one to doubt. See below.

A daemon is a smell, a 9P server included. Ask of anything that would
be started at boot, or left running: what state, control, clients or
deadline does it hold that a command run when wanted, a file, or a
server started by the mount that uses it (`mount {cmd} dir`) would
not? If the answer is "it watches" or "it keeps things in step", look
for the file that already says what it would watch, the one copy that
could be mounted in place of two, or the machine that is always on.
Name the answer in a sentence, and put the choice to the user
("Where a rule bites, ask", below).

### Where a rule bites, ask

These rules are strong, and some of them can be wrong for the job in
hand: a server that is earned looks like one that is not until the
requirement is known. So while designing, before any code, stop and
ask when:

- the user asked for a kind of thing (a daemon, a service, a
  program with these flags, a sync, a tunnel) and the rules point to
  another kind (a mount, a filter, a module, one copy);
- you are about to choose a level above the lowest (a server, a
  process left running) or to refuse one;
- two rules pull apart, or the answer turns on a fact about the
  user's machines or use that you do not have.

Do not quietly build what was asked, and do not quietly build
something else. The user may not know the alternative exists, or why
it would be wanted, so the question carries the explanation:

- what they asked for, in their words;
- the alternative, and how it works here, in two or three plain
  sentences with the commands they would type;
- what each gives and costs them: what must be started, kept
  running and watched; what happens when it fails or a machine is
  away; what else can then use it;
- what would make the thing they asked for the right one;
- your recommendation, and what you will carry on with meanwhile.

This is the phase to be interactive in. A question here costs a
minute; the wrong kind of thing built costs the work and leaves
something to own. It is not a licence to ask about everything: what
the rules settle, and what is cheap to undo, is decided and said.

Whatever the level, the piece respects the name space:

- it takes the files it is given, or standard input, and has no
  host, key, device or mount point written into it;
- what it may reach is what is bound, and it adds no check of its
  own on a path its caller can name;
- it loads its variants by a path, so the set can be bound.

Write its manual page first. If the NAME line needs "and", or the
EXAMPLES cannot show it beside programs it was not written for, the
cut is wrong.

In Limbo. A host service, C in the VM, or the kernel only for a
stated reason (docs/DESIGN-PRINCIPLES.md, "Where the code runs"). A
third-party dependency is the user's decision.

Crossing a process costs ten to thirty microseconds however it is done
(docs/BENCHMARKS.md), so a pipe, a file and a server are chosen by
shape, not speed. What runs for every frame or sample stays in one
process, as module calls or channels, behind the same files.

## 4. Answer in stages

Now: the composition that works today. Next: the small piece that
would make it better. Only if: what would justify more, as a number.

## 5. Show it

The sketch. What you ran, with its output, or the words "not run".
What it trusts: what is imported and from whom, what is exported and to
whom, anything run on the host. What it does not cover.

Decide what is cheap to undo and say what you assumed. Ask first for
what costs (new software, a dependency, the kernel, a bind in boot,
something started at boot, an export, another machine put to use) and
where a rule bites (step 3), with the explanation that lets the user
choose.
